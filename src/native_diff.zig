//! Interpreter-vs-native differential harness (Milestone 5).
//!
//! For each corpus case: source → lex/parse/check → Typed HIR → lower →
//! verify → emit Zig → sandboxed buildNative → run the produced binary
//! with the case's stdin and limits, and compare stdout, exit code, and
//! stderr against the reference interpreter (`eval.run`) given the same
//! stdin and limits. Exit code mapping: 0 completed/stop, 3 runtime
//! trap (stderr = exact kind name), 4 limit exceeded (stderr = exact
//! limit kind). Any mismatch fails the run.
//!
//! Usage: `zig build native-diff [-- --optimize <mode>] [--smoke] [--optimized] [--timeout-ms <n>]`
//! (`--optimize` ∈ debug | release-safe | release-fast | release-small;
//! `--optimized` additionally runs the ICIR optimizer (TFOLD-01 and
//! DCE-01) over the lowered ICIR before building, still comparing
//! against the interpreter oracle).

const std = @import("std");
const say = @import("say");

const Case = struct {
    name: []const u8,
    source: []const u8,
    stdin: []const u8 = "",
    limits: say.native.NativeLimits = .{},
};

const hello_src = "say \"Hello, World!\"\n";
const loop_src =
    "mutable count be 0\n" ++
    "repeat 4 times:\n" ++
    "    set count to count + 1\n" ++
    "say count\n";
const cond_src =
    "let score be 82\n" ++
    "if score is greater than or equal to 90:\n" ++
    "    say \"excellent\"\n" ++
    "else:\n" ++
    "    if score is greater than or equal to 60:\n" ++
    "        say \"pass\"\n" ++
    "    else:\n" ++
    "        say \"fail\"\n";
const fib_src =
    "define fib with n as integer returning integer:\n" ++
    "    if n is less than 2:\n" ++
    "        return n\n" ++
    "    return fib(n - 1) + fib(n - 2)\n" ++
    "\n" ++
    "say fib(10)\n";
const while_src =
    "mutable count be 0\n" ++
    "while count is less than 10:\n" ++
    "    set count to count + 1\n" ++
    "    if count is equal to 3:\n" ++
    "        break\n" ++
    "say count\n";
const input_src =
    "let name be read text\n" ++
    "say \"Hello, \" + name + \"!\"\n";
const arith_src =
    "mutable count be 40\n" ++
    "set count to count + 2\n" ++
    "say count\n";
const repeat3_src =
    "mutable count be 0\n" ++
    "repeat 3 times:\n" ++
    "    set count to count + 1\n" ++
    "say count\n";
const countdown_src =
    "define countdown with n as integer returning integer:\n" ++
    "    if n is equal to 0:\n" ++
    "        return 0\n" ++
    "    return countdown(n - 1)\n" ++
    "say countdown(2)\n";
const min_prelude = "let m be -9223372036854775807 - 1\n";
const shortcut_src =
    "define t returning boolean:\n" ++
    "    say \"t\"\n" ++
    "    return true\n" ++
    "define f returning boolean:\n" ++
    "    say \"f\"\n" ++
    "    return false\n" ++
    "say f() and t()\n" ++
    "say t() or f()\n" ++
    "say t() and f()\n";
const stop_src =
    "define p:\n" ++
    "    say \"in\"\n" ++
    "    stop\n" ++
    "p()\n" ++
    "say \"after\"\n";
const text_cmp_src =
    "let a be \"abc\"\n" ++
    "let b be \"abd\"\n" ++
    "say a is less than b\n" ++
    "say a is equal to b\n" ++
    "say a is not equal to b\n" ++
    "say b is greater than or equal to a\n";
const line_src = "let line be read text\nsay line + \"!\"\n";
const dce_pure_src =
    "define work with a as integer, b as integer returning integer:\n" ++
    "    let c1 be a is less than b\n" ++
    "    let c2 be not c1\n" ++
    "    let t1 be \"unused\"\n" ++
    "    return a + b\n" ++
    "say work(10, 20)\n";
const dce_trap_src =
    "define f with x as integer returning integer:\n" ++
    "    let dead_div be x / 0\n" ++
    "    return x\n" ++
    "say f(5)\n";

const cases = [_]Case{
    // §13 representative programs.
    .{ .name = "s13_1_hello", .source = hello_src },
    .{ .name = "s13_2_loop", .source = loop_src },
    .{ .name = "s13_3_cond", .source = cond_src },
    .{ .name = "s13_4_fib", .source = fib_src },
    .{ .name = "s13_5_while", .source = while_src },
    .{ .name = "s13_6_input", .source = input_src, .stdin = "Ada\n" },
    .{ .name = "s13_6_input_eof", .source = input_src },
    .{ .name = "s13_6_input_crlf", .source = input_src, .stdin = "Ada\r\n" },
    .{ .name = "s13_6_input_no_nl", .source = input_src, .stdin = "Ada" },
    .{ .name = "s13_6_input_bad_utf8", .source = input_src, .stdin = "\xff\n" },
    // INT fixtures.
    .{ .name = "int01_mod_min", .source = min_prelude ++ "say m % -1\n" },
    .{ .name = "int02_div_min", .source = min_prelude ++ "say m / -1\n" },
    .{ .name = "int03_neg_min", .source = min_prelude ++ "say -m\n" },
    .{ .name = "int04_add_overflow", .source = "say \"before\"\nsay 9223372036854775807 + 1\n" },
    .{ .name = "int05_sub_overflow", .source = "say 9223372036854775807 - -1\n" },
    .{ .name = "int06_mul_min", .source = min_prelude ++ "say m * -1\n" },
    .{ .name = "int06_mul_boundary", .source = "say 3037000500 * 3037000500\n" },
    .{ .name = "int07_bounds", .source = "say 9223372036854775807\n" ++ min_prelude ++ "say m\n" },
    .{ .name = "int08_mod_zero", .source = "say 5 % 0\n" },
    .{ .name = "int08_div_zero", .source = "say 5 / 0\n" },
    // RES fixtures at exact boundaries.
    .{ .name = "res01_fail", .source = hello_src, .limits = .{ .steps = 1 } },
    .{ .name = "res01_pass", .source = hello_src, .limits = .{ .steps = 2 } },
    .{ .name = "res02_fail", .source = arith_src, .limits = .{ .steps = 7 } },
    .{ .name = "res02_pass", .source = arith_src, .limits = .{ .steps = 8 } },
    .{ .name = "res03_fail", .source = repeat3_src, .limits = .{ .steps = 20 } },
    .{ .name = "res03_pass", .source = repeat3_src, .limits = .{ .steps = 21 } },
    .{ .name = "res04_fail", .source = input_src, .stdin = "Ada\n", .limits = .{ .text_bytes = 23 } },
    .{ .name = "res04_pass", .source = input_src, .stdin = "Ada\n", .limits = .{ .text_bytes = 24 } },
    .{ .name = "res05_fail", .source = input_src, .stdin = "Ada\n", .limits = .{ .input_bytes = 3 } },
    .{ .name = "res05_pass", .source = input_src, .stdin = "Ada\n", .limits = .{ .input_bytes = 4 } },
    .{ .name = "res06_fail", .source = countdown_src, .limits = .{ .call_depth = 2 } },
    .{ .name = "res06_pass", .source = countdown_src, .limits = .{ .call_depth = 3 } },
    .{ .name = "res07_fail", .source = hello_src, .limits = .{ .output_bytes = 13 } },
    .{ .name = "res07_pass", .source = hello_src, .limits = .{ .output_bytes = 14 } },
    .{ .name = "res08_fail", .source = while_src, .limits = .{ .steps = 41 } },
    .{ .name = "res08_pass", .source = while_src, .limits = .{ .steps = 42 } },
    // Control/rendering/input extras.
    .{ .name = "shortcut", .source = shortcut_src },
    .{ .name = "stop", .source = stop_src },
    .{ .name = "text_cmp", .source = text_cmp_src },
    .{ .name = "neg_repeat", .source = "repeat -1 times:\n    say 1\n" },
    .{ .name = "output_accum_fail", .source = "say \"ab\"\nsay \"cd\"\n", .limits = .{ .output_bytes = 5 } },
    .{ .name = "output_accum_pass", .source = "say \"ab\"\nsay \"cd\"\n", .limits = .{ .output_bytes = 6 } },
    .{ .name = "text_lit_zero", .source = "say \"hi\"\n", .limits = .{ .text_bytes = 0 } },
    .{ .name = "empty_line_input", .source = line_src, .stdin = "\n" },
    .{ .name = "repeat_zero", .source = "repeat 0 times:\n    say 1\nsay \"done\"\n" },
    .{ .name = "bool_say", .source = "say true\nsay false\n" },
    .{ .name = "dce_pure", .source = dce_pure_src },
    .{ .name = "dce_trap", .source = dce_trap_src },
    .{ .name = "dce_steps_fail", .source = "let unused be 1 is less than 2\nsay 9\n", .limits = .{ .steps = 5 } },
    .{ .name = "dce_steps_pass", .source = "let unused be 1 is less than 2\nsay 9\n", .limits = .{ .steps = 6 } },
};

const smoke_names = [_][]const u8{ "s13_1_hello", "s13_4_fib", "int02_div_min", "res04_fail", "dce_pure" };

fn parseOptimizeMode(text: []const u8) ?say.native.OptimizeMode {
    if (std.mem.eql(u8, text, "debug")) return .debug;
    if (std.mem.eql(u8, text, "release-safe")) return .release_safe;
    if (std.mem.eql(u8, text, "release-fast")) return .release_fast;
    if (std.mem.eql(u8, text, "release-small")) return .release_small;
    return null;
}

fn isSmokeSelected(name: []const u8) bool {
    for (smoke_names) |smoke| {
        if (std.mem.eql(u8, name, smoke)) return true;
    }
    return false;
}

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.gpa;
    const io = init.io;
    const cwd = std.Io.Dir.cwd();

    var optimize: say.native.OptimizeMode = .debug;
    var smoke = false;
    var use_optimizer = false;
    var timeout_ms: i64 = 120_000;
    {
        var args = try init.minimal.args.iterateAllocator(alloc);
        defer args.deinit();
        _ = args.next();
        while (args.next()) |arg| {
            if (std.mem.eql(u8, arg, "--smoke")) {
                smoke = true;
            } else if (std.mem.eql(u8, arg, "--optimized")) {
                use_optimizer = true;
            } else if (std.mem.eql(u8, arg, "--optimize")) {
                const value = args.next() orelse {
                    std.debug.print("missing value for --optimize\n", .{});
                    return 2;
                };
                optimize = parseOptimizeMode(value) orelse {
                    std.debug.print("unknown optimize mode: {s}\n", .{value});
                    return 2;
                };
            } else if (std.mem.eql(u8, arg, "--timeout-ms")) {
                const value = args.next() orelse {
                    std.debug.print("missing value for --timeout-ms\n", .{});
                    return 2;
                };
                timeout_ms = std.fmt.parseInt(i64, value, 10) catch 120_000;
            } else {
                std.debug.print("unknown argument: {s}\n", .{arg});
                return 2;
            }
        }
    }

    const workspace_root = ".zig-cache/say-native-diff";
    cwd.createDirPath(io, workspace_root) catch |err| {
        std.debug.print("workspace root setup failed: {s}\n", .{@errorName(err)});
        return 2;
    };
    const path_env = init.environ_map.get("PATH");
    var empty_env = std.process.Environ.Map.init(alloc);

    var total: usize = 0;
    var failures: usize = 0;

    for (cases) |case| {
        if (smoke and !isSmokeSelected(case.name)) continue;
        total += 1;

        var case_arena = std.heap.ArenaAllocator.init(alloc);
        defer case_arena.deinit();
        const ca = case_arena.allocator();

        // 1. Source frontend to verified ICIR.
        const lexed = try say.source.lex(ca, case.source);
        const parsed = try say.syntax.parseProgram(ca, lexed.tokens.items);
        var checked = try say.check.checkProgram(ca, &parsed.program);
        if (checked.diagnostics.items.len != 0 or checked.hir == null) {
            std.debug.print("FAIL {s}: source did not check\n", .{case.name});
            failures += 1;
            continue;
        }
        const lowered = try say.icir.lowerProgram(ca, &checked.hir.?);
        var verify = try say.icir.verifyProgram(ca, &lowered);
        if (!verify.ok()) {
            std.debug.print("FAIL {s}: ICIR did not verify\n", .{case.name});
            failures += 1;
            continue;
        }

        // 2. Interpreter oracle.
        const eval_limits: say.eval.Limits = .{
            .steps = case.limits.steps,
            .call_depth = case.limits.call_depth,
            .input_bytes = case.limits.input_bytes,
            .text_bytes = case.limits.text_bytes,
            .output_bytes = case.limits.output_bytes,
        };
        const interp = try say.eval.run(ca, &checked.hir.?, .{ .stdin = case.stdin, .limits = eval_limits });
        const Expected = struct { code: u8, stderr: []const u8 };
        const expected: Expected = switch (interp.outcome) {
            .completed, .stopped => .{ .code = 0, .stderr = "" },
            .runtime_error => |re| .{
                .code = 3,
                .stderr = try std.fmt.allocPrint(ca, "{s}\n", .{re.kind.asStr()}),
            },
            .limit_exceeded => |le| .{
                .code = 4,
                .stderr = try std.fmt.allocPrint(ca, "{s}\n", .{le.kind.asStr()}),
            },
        };

        // 3. Build native executable through the sandboxed build path
        //    (optionally over the optimized ICIR).
        var opt_result: ?say.optimize.OptimizeResult = null;
        defer if (opt_result) |*o| o.deinit();
        const build_program: *const say.icir.IcirProgram = if (use_optimizer) blk: {
            opt_result = try say.optimize.optimize(ca, io, &lowered, .{});
            break :blk &opt_result.?.program;
        } else &lowered;
        const exe_path = try std.fs.path.join(ca, &.{ workspace_root, try std.fmt.allocPrint(ca, "exe-{s}", .{case.name}) });
        const built = try say.native.buildNative(ca, io, build_program, exe_path, .{
            .limits = case.limits,
            .optimize = optimize,
            .workspace_root = workspace_root,
            .path_env = path_env,
            .timeout_ms = timeout_ms,
        });
        if (!built.success) {
            std.debug.print("FAIL {s}: buildNative failed (timed_out={} exit={any}): {s}\n", .{
                case.name, built.timed_out, built.exit_code, built.stderr,
            });
            failures += 1;
            continue;
        }
        defer cwd.deleteFile(io, exe_path) catch {};

        // 4. Run the native binary with the same stdin and limits.
        const stdin_path = try std.fs.path.join(ca, &.{ workspace_root, try std.fmt.allocPrint(ca, "in-{s}.bin", .{case.name}) });
        cwd.writeFile(io, .{ .sub_path = stdin_path, .data = case.stdin }) catch |err| {
            std.debug.print("FAIL {s}: writing stdin failed: {s}\n", .{ case.name, @errorName(err) });
            failures += 1;
            continue;
        };
        defer cwd.deleteFile(io, stdin_path) catch {};
        var stdin_file = cwd.openFile(io, stdin_path, .{}) catch |err| {
            std.debug.print("FAIL {s}: opening stdin failed: {s}\n", .{ case.name, @errorName(err) });
            failures += 1;
            continue;
        };
        defer stdin_file.close(io);

        const native_run = say.native.runProcessCaptured(ca, io, &.{exe_path}, .{
            .env_map = &empty_env,
            .stdin_file = stdin_file,
            .timeout_ms = 30_000,
            .max_capture_bytes = 4 * 1024 * 1024,
        }) catch |err| {
            std.debug.print("FAIL {s}: running native binary failed: {s}\n", .{ case.name, @errorName(err) });
            failures += 1;
            continue;
        };

        var ok = true;
        if (native_run.timed_out) ok = false;
        if (native_run.exit_code == null or native_run.exit_code.? != expected.code) ok = false;
        if (!std.mem.eql(u8, native_run.stdout, interp.stdout)) ok = false;
        if (!std.mem.eql(u8, native_run.stderr, expected.stderr)) ok = false;
        if (!ok) {
            failures += 1;
            std.debug.print("FAIL {s} ({s}):\n  interp:  exit={d} out={any} err={any}\n  native:  exit={any} timed_out={} out={any} err={any}\n", .{
                case.name,
                @tagName(optimize),
                expected.code,
                interp.stdout,
                expected.stderr,
                native_run.exit_code,
                native_run.timed_out,
                native_run.stdout,
                native_run.stderr,
            });
        } else {
            std.debug.print("pass {s}\n", .{case.name});
        }
    }

    std.debug.print("native-diff ({s}): {d} cases, {d} failures\n", .{ @tagName(optimize), total, failures });
    if (failures != 0) return 1;
    return 0;
}
