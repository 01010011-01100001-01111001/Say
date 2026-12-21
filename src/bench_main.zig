//! Benchmark harness for the G5 cost model (workloads W1–W5).
//!
//! Measures, per workload: B1 reference interpreter (in-process),
//! B2 generated-Zig native (sandboxed `buildNative` + captured runs),
//! and B3 hand-written Zig equivalents for W1/W2 where a fair one
//! exists. Protocol per `docs/architecture/g5-cost-model.md`:
//! median of N runs (default 5) with one warmup repetition excluded,
//! native comparisons at the requested optimize mode, interpreter
//! timings from a ReleaseSafe host build recommended
//! (`zig build bench -Doptimize=ReleaseSafe -- ...`).
//!
//! Usage: `zig build bench -- [--workload <id|all>] [--reps <n>]
//!                              [--native-mode <mode>]`
//! Workloads run with unbounded logical limits (measurement hosts may
//! raise them); compile timing for W5 uses Debug builds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const say = @import("say");

const Workload = struct {
    id: []const u8,
    title: []const u8,
    source: []const u8,
    stdin: []const u8 = "",
    hand: ?HandKind = null,
};

const HandKind = enum { loop_sum, fib };

const unbounded: say.native.NativeLimits = .{
    .steps = null,
    .call_depth = null,
    .input_bytes = null,
    .text_bytes = null,
    .output_bytes = null,
};

const workloads = [_]Workload{
    .{
        .id = "w1_loop",
        .title = "arithmetic loop 10^7",
        .source = "mutable i be 0\n" ++
            "mutable sum be 0\n" ++
            "while i is less than 10000000:\n" ++
            "    set i to i + 1\n" ++
            "    set sum to sum + i\n" ++
            "say sum\n",
        .hand = .loop_sum,
    },
    .{
        .id = "w2_fib",
        .title = "fib(20) recursion",
        .source = "define fib with n as integer returning integer:\n" ++
            "    if n is less than 2:\n" ++
            "        return n\n" ++
            "    return fib(n - 1) + fib(n - 2)\n" ++
            "say fib(20)\n",
        .hand = .fib,
    },
    .{
        .id = "w3_text",
        .title = "text build loop 10^4 concats",
        .source = "mutable s be \"\"\n" ++
            "mutable i be 0\n" ++
            "while i is less than 10000:\n" ++
            "    set i to i + 1\n" ++
            "    set s to s + \"x\"\n" ++
            "say s is equal to s\n",
    },
    .{
        .id = "w4_input",
        .title = "input echo 10^4 lines",
        .source = "mutable total be \"\"\n" ++
            "repeat 10000 times:\n" ++
            "    let line be read text\n" ++
            "    set total to total + line\n" ++
            "say total is equal to total\n",
        // stdin generated at runtime (10^4 x "abcd\n").
        .stdin = "",
    },
    .{
        .id = "w5_compile",
        .title = "§13 compile set (Debug build timing)",
        .source = "say \"Hello, World!\"\n", // placeholder; W5 handled specially below
    },
};

fn medianNs(times: []const u64) u64 {
    if (times.len == 0) return 0;
    const sorted = std.heap.page_allocator.alloc(u64, times.len) catch return 0;
    defer std.heap.page_allocator.free(sorted);
    @memcpy(sorted, times);
    // Insertion sort (tiny n).
    for (sorted, 0..) |_, i| {
        var j = i;
        while (j > 0 and sorted[j - 1] > sorted[j]) : (j -= 1) {
            std.mem.swap(u64, &sorted[j - 1], &sorted[j]);
        }
    }
    return sorted[sorted.len / 2];
}

fn handLoopSum(bound: i64) i64 {
    std.mem.doNotOptimizeAway(&bound);
    var i: i64 = 0;
    var sum: i64 = 0;
    while (i < bound) {
        i += 1;
        sum += i;
    }
    return sum;
}

fn handFib(n: i64) i64 {
    var m = n;
    std.mem.doNotOptimizeAway(&m);
    if (m < 2) return m;
    return handFib(m - 1) + handFib(m - 2);
}

const Pipeline = struct {
    arena: std.heap.ArenaAllocator,
    lexed: say.source.LexResult,
    parsed: say.syntax.ParseResult,
    checked: say.check.CheckResult,
    lowered: say.icir.IcirProgram,

    fn deinit(self: *Pipeline) void {
        self.lowered.deinit();
        self.checked.deinit(self.arena.allocator());
        self.parsed.deinit(self.arena.allocator());
        self.lexed.deinit(self.arena.allocator());
        self.arena.deinit();
    }
};

fn buildPipeline(alloc: std.mem.Allocator, src: []const u8) !Pipeline {
    var arena = std.heap.ArenaAllocator.init(alloc);
    errdefer arena.deinit();
    const a = arena.allocator();
    const lexed = try say.source.lex(a, src);
    const parsed = try say.syntax.parseProgram(a, lexed.tokens.items);
    const checked = try say.check.checkProgram(a, &parsed.program);
    if (checked.hir == null) return error.InvalidProgram;
    const lowered = try say.icir.lowerProgram(a, &checked.hir.?);
    return .{ .arena = arena, .lexed = lexed, .parsed = parsed, .checked = checked, .lowered = lowered };
}

pub fn main(init: std.process.Init) !void {
    // page_allocator: bench pipelines are intentionally leaked (see
    // buildPipeline), and the process is short-lived; this also keeps
    // allocator bookkeeping out of the measurements.
    const alloc = std.heap.page_allocator;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();

    var workload_filter: ?[]const u8 = null;
    var reps: usize = 5;
    var native_mode: say.native.OptimizeMode = .release_fast;
    {
        var args = try init.minimal.args.iterateAllocator(alloc);
        defer args.deinit();
        _ = args.next();
        while (args.next()) |arg| {
            if (std.mem.eql(u8, arg, "--workload")) {
                workload_filter = args.next() orelse "all";
            } else if (std.mem.eql(u8, arg, "--reps")) {
                reps = std.fmt.parseInt(usize, args.next() orelse "5", 10) catch 5;
            } else if (std.mem.eql(u8, arg, "--native-mode")) {
                const value = args.next() orelse "release-fast";
                native_mode = if (std.mem.eql(u8, value, "debug"))
                    .debug
                else if (std.mem.eql(u8, value, "release-safe"))
                    .release_safe
                else if (std.mem.eql(u8, value, "release-small"))
                    .release_small
                else
                    .release_fast;
            } else {
                std.debug.print("unknown argument: {s}\n", .{arg});
                return error.InvalidArgument;
            }
        }
    }
    if (reps < 2) reps = 2; // 1 warmup + at least 1 measured rep

    const workspace_root = ".zig-cache/say-bench";
    cwd.createDirPath(io, workspace_root) catch {};

    // Generated stdin for W4 (10^4 lines of "abcd\n").
    var w4_stdin: std.ArrayList(u8) = .empty;
    defer w4_stdin.deinit(alloc);
    for (0..10_000) |_| try w4_stdin.appendSlice(alloc, "abcd\n");

    std.debug.print("say-bench: reps={d} (incl. 1 warmup), native_mode={s}\n", .{ reps, @tagName(native_mode) });

    for (workloads) |workload| {
        if (workload_filter) |filter| {
            if (!std.mem.eql(u8, filter, "all") and !std.mem.eql(u8, filter, workload.id)) continue;
        }
        const stdin_bytes: []const u8 = if (std.mem.eql(u8, workload.id, "w4_input")) w4_stdin.items else workload.stdin;

        if (std.mem.eql(u8, workload.id, "w5_compile")) {
            try benchCompileSet(alloc, io, workspace_root, reps);
            continue;
        }

        var pipe = try buildPipeline(alloc, workload.source);
        // Pipeline intentionally leaked: it is arena-backed and the
        // bench process is short-lived per invocation.

        // B1: interpreter (in-process, unbounded measurement limits).
        var interp_times = try alloc.alloc(u64, reps);
        defer alloc.free(interp_times);
        var interp_out: []const u8 = "";
        for (0..reps) |rep| {
            const t0 = std.Io.Clock.Timestamp.now(io, .awake);
            var result = try say.eval.run(alloc, &pipe.checked.hir.?, .{ .stdin = stdin_bytes, .limits = .{} });
            defer result.deinit();
            const t1 = std.Io.Clock.Timestamp.now(io, .awake);
            interp_times[rep] = @intCast(@max(0, t1.raw.nanoseconds - t0.raw.nanoseconds));
            if (rep == 0) interp_out = try alloc.dupe(u8, result.stdout);
        }
        defer alloc.free(interp_out);
        const interp_median = medianNs(interp_times[1..]);

        // B2: native generated binary via the sandboxed build path.
        const exe_path = try std.fs.path.join(alloc, &.{ workspace_root, try std.fmt.allocPrint(alloc, "exe-{s}", .{workload.id}) });
        defer alloc.free(exe_path);
        var built = try say.native.buildNative(alloc, io, &pipe.lowered, exe_path, .{
            .limits = unbounded,
            .optimize = native_mode,
            .workspace_root = workspace_root,
            .path_env = init.environ_map.get("PATH"),
        });
        defer built.deinit();
        if (!built.success) {
            std.debug.print("{s} ({s}): NATIVE BUILD FAILED\n", .{ workload.id, workload.title });
            continue;
        }

        const stdin_path = try std.fs.path.join(alloc, &.{ workspace_root, try std.fmt.allocPrint(alloc, "stdin-{s}.txt", .{workload.id}) });
        defer alloc.free(stdin_path);
        try cwd.writeFile(io, .{ .sub_path = stdin_path, .data = stdin_bytes });
        defer cwd.deleteFile(io, stdin_path) catch {};
        var empty_env = std.process.Environ.Map.init(alloc);
        defer empty_env.deinit();
        var native_times = try alloc.alloc(u64, reps);
        defer alloc.free(native_times);
        for (0..reps) |rep| {
            var stdin_file = try cwd.openFile(io, stdin_path, .{});
            defer stdin_file.close(io);
            const t0 = std.Io.Clock.Timestamp.now(io, .awake);
            const ran = try say.native.runProcessCaptured(alloc, io, &.{exe_path}, .{
                .env_map = &empty_env,
                .stdin_file = stdin_file,
                .timeout_ms = 120_000,
            });
            defer alloc.free(@constCast(ran.stdout));
            defer alloc.free(@constCast(ran.stderr));
            const t1 = std.Io.Clock.Timestamp.now(io, .awake);
            native_times[rep] = @intCast(@max(0, t1.raw.nanoseconds - t0.raw.nanoseconds));
            if (ran.timed_out or ran.exit_code == null or ran.exit_code.? != 0) {
                std.debug.print("{s}: native run failed (exit={any} timed_out={})\n", .{ workload.id, ran.exit_code, ran.timed_out });
            }
        }
        const native_median = medianNs(native_times[1..]);

        std.debug.print("{s} ({s}):\n", .{ workload.id, workload.title });
        std.debug.print("  B1 interpreter: median {d} ns ({d:.3} ms) out={any}\n", .{ interp_median, @as(f64, @floatFromInt(interp_median)) / 1e6, interp_out });
        std.debug.print("  B2 native ({s}): median {d} ns ({d:.3} ms)\n", .{ @tagName(native_mode), native_median, @as(f64, @floatFromInt(native_median)) / 1e6 });

        if (workload.hand) |hand| {
            var hand_times = try alloc.alloc(u64, reps);
            defer alloc.free(hand_times);
            for (0..reps) |rep| {
                const t0 = std.Io.Clock.Timestamp.now(io, .awake);
                const value: i64 = switch (hand) {
                    .loop_sum => handLoopSum(10_000_000),
                    .fib => handFib(20),
                };
                const t1 = std.Io.Clock.Timestamp.now(io, .awake);
                hand_times[rep] = @intCast(@max(0, t1.raw.nanoseconds - t0.raw.nanoseconds));
                if (rep == 0) _ = value;
            }
            const hand_median = medianNs(hand_times[1..]);
            std.debug.print("  B3 hand-zig: median {d} ns ({d:.3} ms) [note: compiler may closed-form]\n", .{ hand_median, @as(f64, @floatFromInt(hand_median)) / 1e6 });
        }
    }
}

const compile_set_sources = [_][]const u8{
    "say \"Hello, World!\"\n",
    "mutable count be 0\nrepeat 4 times:\n    set count to count + 1\nsay count\n",
    "let score be 82\nif score is greater than or equal to 90:\n    say \"excellent\"\nelse:\n    if score is greater than or equal to 60:\n        say \"pass\"\n    else:\n        say \"fail\"\n",
    "define fib with n as integer returning integer:\n    if n is less than 2:\n        return n\n    return fib(n - 1) + fib(n - 2)\nsay fib(10)\n",
    "mutable count be 0\nwhile count is less than 10:\n    set count to count + 1\n    if count is equal to 3:\n        break\nsay count\n",
    "let name be read text\nsay \"Hello, \" + name + \"!\"\n",
};

fn benchCompileSet(alloc: Allocator, io: std.Io, workspace_root: []const u8, reps: usize) !void {
    _ = reps;
    var total_ns: u64 = 0;
    for (compile_set_sources, 0..) |src, index| {
        var pipe = try buildPipeline(alloc, src);
        // Pipeline intentionally leaked: it is arena-backed and the
        // bench process is short-lived per invocation.
        const exe_path = try std.fmt.allocPrint(alloc, "{s}/w5-{d}", .{ workspace_root, index });
        defer alloc.free(exe_path);
        const t0 = std.Io.Clock.Timestamp.now(io, .awake);
        var built = try say.native.buildNative(alloc, io, &pipe.lowered, exe_path, .{
            .optimize = .debug,
            .workspace_root = workspace_root,
        });
        defer built.deinit();
        const t1 = std.Io.Clock.Timestamp.now(io, .awake);
        const elapsed: u64 = @intCast(@max(0, t1.raw.nanoseconds - t0.raw.nanoseconds));
        total_ns += elapsed;
        std.Io.Dir.cwd().deleteFile(io, exe_path) catch {};
        std.debug.print("w5_compile case {d}: debug build {d} ns ({d:.3} ms) success={}\n", .{ index, elapsed, @as(f64, @floatFromInt(elapsed)) / 1e6, built.success });
    }
    std.debug.print("w5_compile: total {d} ns ({d:.3} ms) for {d} programs (Debug, cold workspaces)\n", .{
        total_ns, @as(f64, @floatFromInt(total_ns)) / 1e6, compile_set_sources.len,
    });
}
