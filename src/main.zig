const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const say = @import("say");

const usage_text =
    \\SAY Language Compiler & Engine (v0.1.0, Zig backend)
    \\
    \\Usage:
    \\  say new <dir>                         Create say.toml and main.say in an empty directory
    \\  say check <file>                      Validate source without execution
    \\  say run <file> [--interpret] [--no-opt]
    \\                                        Build and run (or run reference interpreter)
    \\  say build <file> [-o <out>] [--release] [--no-opt] [--emit-c <path>] [--emit-ir]
    \\                                        Compile a native executable without running it
    \\  say explain <file> [--json] [--no-opt]
    \\                                        Emit execution plan, proofs, and rejected rules
    \\  say fmt <file> [--check]              Format source canonically (or verify formatting)
    \\  say test                              Run built-in acceptance fixtures (F01-F14)
    \\
    \\Exit codes:
    \\  0  Success
    \\  1  Source error
    \\  2  CLI usage or build environment error
    \\  3  Runtime trap (R001..R004)
    \\  4  Internal compiler failure
    \\
;

pub fn main(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;

    const args = try init.minimal.args.toSlice(arena);

    var stdout_buf: [4096]u8 = undefined;
    var stdout_fw: Io.File.Writer = .init(.stdout(), io, &stdout_buf);
    const stdout = &stdout_fw.interface;

    var stderr_buf: [4096]u8 = undefined;
    var stderr_fw: Io.File.Writer = .init(.stderr(), io, &stderr_buf);
    const stderr = &stderr_fw.interface;

    if (args.len < 2) {
        try stderr.writeAll(usage_text);
        try stderr.flush();
        return 2;
    }

    const cmd = args[1];
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        try stdout.writeAll(usage_text);
        try stdout.flush();
        return 0;
    }
    if (std.mem.eql(u8, cmd, "--version") or std.mem.eql(u8, cmd, "-V")) {
        try stdout.writeAll("say 0.1.0 (zig)\n");
        try stdout.flush();
        return 0;
    }

    const exit_code: u8 = if (std.mem.eql(u8, cmd, "new"))
        try cmdNew(io, args[2..], stdout, stderr)
    else if (std.mem.eql(u8, cmd, "check"))
        try cmdCheck(gpa, io, args[2..], stderr)
    else if (std.mem.eql(u8, cmd, "run"))
        try cmdRun(gpa, io, args[2..], stdout, stderr)
    else if (std.mem.eql(u8, cmd, "build"))
        try cmdBuild(gpa, io, args[2..], stdout, stderr)
    else if (std.mem.eql(u8, cmd, "explain"))
        try cmdExplain(gpa, io, args[2..], stdout, stderr)
    else if (std.mem.eql(u8, cmd, "fmt"))
        try cmdFmt(gpa, io, args[2..], stdout, stderr)
    else if (std.mem.eql(u8, cmd, "test"))
        try cmdTest(gpa, stdout, stderr)
    else blk: {
        try stderr.print("unknown command '{s}'\n\n{s}", .{ cmd, usage_text });
        break :blk 2;
    };

    try stdout.flush();
    try stderr.flush();
    return exit_code;
}

fn readSourceFile(gpa: Allocator, io: Io, path: []const u8, stderr: anytype) !?[]u8 {
    const data = Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024)) catch |err| {
        try stderr.print("error: could not read '{s}': {s}\n", .{ path, @errorName(err) });
        return null;
    };
    return data;
}

fn cmdNew(io: Io, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    if (args.len != 1) {
        try stderr.writeAll("usage: say new <dir>\n");
        return 2;
    }
    const dir_name = args[0];
    const cwd = Io.Dir.cwd();
    cwd.createDirPath(io, dir_name) catch |err| {
        try stderr.print("error: could not create directory '{s}': {s}\n", .{ dir_name, @errorName(err) });
        return 2;
    };

    var path_buf: [1024]u8 = undefined;
    const toml_path = std.fmt.bufPrint(&path_buf, "{s}/say.toml", .{dir_name}) catch return 2;
    const toml_content =
        \\[package]
        \\name = "demo"
        \\edition = "0.1"
        \\entry = "main.say"
        \\min_compiler = "0.1.0"
        \\
    ;
    cwd.writeFile(io, .{ .sub_path = toml_path, .data = toml_content }) catch |err| {
        try stderr.print("error: could not write '{s}': {s}\n", .{ toml_path, @errorName(err) });
        return 2;
    };

    const main_path = std.fmt.bufPrint(&path_buf, "{s}/main.say", .{dir_name}) catch return 2;
    const main_content =
        \\Let limit be an integer from input.
        \\Find the sum of the squares of all numbers from 1 to limit as total.
        \\Say total.
        \\
    ;
    cwd.writeFile(io, .{ .sub_path = main_path, .data = main_content }) catch |err| {
        try stderr.print("error: could not write '{s}': {s}\n", .{ main_path, @errorName(err) });
        return 2;
    };

    try stdout.print("Created SAY project in '{s}' (say.toml, main.say)\n", .{dir_name});
    return 0;
}

fn cmdCheck(gpa: Allocator, io: Io, args: []const []const u8, stderr: anytype) !u8 {
    if (args.len != 1) {
        try stderr.writeAll("usage: say check <file>\n");
        return 2;
    }
    const path = args[0];
    const src = (try readSourceFile(gpa, io, path, stderr)) orelse return 2;
    defer gpa.free(src);

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(gpa);

    var compiled = (say.compile(gpa, src, &diags, .{}) catch |err| {
        try stderr.print("internal compiler error: {s}\n", .{@errorName(err)});
        return 4;
    }) orelse {
        try diags.render(stderr, path, src);
        return 1;
    };
    defer compiled.deinit(gpa);
    return 0;
}

fn readAllStdin(gpa: Allocator, io: Io) ![]u8 {
    var buf: std.ArrayList(u8) = .empty;
    errdefer buf.deinit(gpa);
    var read_buf: [4096]u8 = undefined;
    var reader: Io.File.Reader = .init(.stdin(), io, &read_buf);
    while (true) {
        const chunk = reader.interface.take(1024) catch |err| switch (err) {
            error.EndOfStream => {
                const rem = reader.interface.buffered();
                if (rem.len > 0) try buf.appendSlice(gpa, rem);
                break;
            },
            else => return err,
        };
        try buf.appendSlice(gpa, chunk);
    }
    return buf.toOwnedSlice(gpa);
}

fn cmdRun(gpa: Allocator, io: Io, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    var file_path: ?[]const u8 = null;
    var interpret = false;
    var no_opt = false;

    for (args) |a| {
        if (std.mem.eql(u8, a, "--interpret")) {
            interpret = true;
        } else if (std.mem.eql(u8, a, "--no-opt")) {
            no_opt = true;
        } else if (a.len > 0 and a[0] == '-') {
            try stderr.print("unknown flag '{s}'\n", .{a});
            return 2;
        } else if (file_path == null) {
            file_path = a;
        } else {
            try stderr.writeAll("usage: say run <file> [--interpret] [--no-opt]\n");
            return 2;
        }
    }

    const path = file_path orelse {
        try stderr.writeAll("usage: say run <file> [--interpret] [--no-opt]\n");
        return 2;
    };

    const src = (try readSourceFile(gpa, io, path, stderr)) orelse return 2;
    defer gpa.free(src);

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(gpa);

    if (interpret) {
        var lex_res = try say.source.lex(gpa, src, &diags);
        defer lex_res.deinit(gpa);
        var ast = try say.syntax.parse(gpa, lex_res.tokens.items, &diags);
        defer ast.deinit();
        if (diags.hasErrors()) {
            try diags.render(stderr, path, src);
            return 1;
        }
        var hir = try say.check.check(gpa, &ast, &diags);
        defer hir.deinit();
        if (diags.hasErrors()) {
            try diags.render(stderr, path, src);
            return 1;
        }

        const stdin_bytes = readAllStdin(gpa, io) catch &.{};
        defer if (stdin_bytes.len > 0) gpa.free(stdin_bytes);

        var outcome = try say.eval.eval(gpa, &hir, stdin_bytes, .{});
        defer outcome.deinit(gpa);

        if (outcome.stdout.len > 0) try stdout.writeAll(outcome.stdout);
        if (outcome.stderr.len > 0) try stderr.writeAll(outcome.stderr);
        return outcome.exit_code;
    }

    // Native build + execute with inherited stdio
    var compiled = (say.compile(gpa, src, &diags, .{
        .enable_sum01 = !no_opt,
        .enable_sq01 = !no_opt,
    }) catch |err| {
        try stderr.print("internal compiler error: {s}\n", .{@errorName(err)});
        return 4;
    }) orelse {
        try diags.render(stderr, path, src);
        return 1;
    };
    defer compiled.deinit(gpa);

    const ext = if (builtin.os.tag == .windows) ".exe" else "";
    const exe_path = try std.fmt.allocPrint(gpa, "{s}.say_run{s}", .{ path, ext });
    defer gpa.free(exe_path);

    var build_res = try say.native.buildNative(gpa, io, &compiled.graph_prog, exe_path, .{ .release = !no_opt });
    defer build_res.deinit(gpa);
    defer Io.Dir.cwd().deleteFile(io, exe_path) catch {};

    if (!build_res.success) {
        try stderr.print("native build failed:\n{s}", .{build_res.stderr});
        return 2;
    }

    var child = std.process.spawn(io, .{
        .argv = &.{exe_path},
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    }) catch |err| {
        try stderr.print("failed to execute native binary: {s}\n", .{@errorName(err)});
        return 2;
    };
    const term = child.wait(io) catch return 4;
    return switch (term) {
        .exited => |code| code,
        else => 3,
    };
}

fn cmdBuild(gpa: Allocator, io: Io, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    var file_path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var keep_c_path: ?[]const u8 = null;
    var release = false;
    var no_opt = false;
    var emit_ir = false;

    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "--release")) {
            release = true;
        } else if (std.mem.eql(u8, a, "--no-opt")) {
            no_opt = true;
        } else if (std.mem.eql(u8, a, "--emit-ir")) {
            emit_ir = true;
        } else if (std.mem.eql(u8, a, "-o") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, a, "--emit-c") and i + 1 < args.len) {
            i += 1;
            keep_c_path = args[i];
        } else if (a.len > 0 and a[0] == '-') {
            try stderr.print("unknown flag '{s}'\n", .{a});
            return 2;
        } else if (file_path == null) {
            file_path = a;
        } else {
            try stderr.writeAll("usage: say build <file> [-o <out>] [--release] [--no-opt]\n");
            return 2;
        }
    }

    const path = file_path orelse {
        try stderr.writeAll("usage: say build <file> [-o <out>] [--release] [--no-opt]\n");
        return 2;
    };

    const src = (try readSourceFile(gpa, io, path, stderr)) orelse return 2;
    defer gpa.free(src);

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(gpa);

    var compiled = (say.compile(gpa, src, &diags, .{
        .enable_sum01 = !no_opt,
        .enable_sq01 = !no_opt,
    }) catch |err| {
        try stderr.print("internal compiler error: {s}\n", .{@errorName(err)});
        return 4;
    }) orelse {
        try diags.render(stderr, path, src);
        return 1;
    };
    defer compiled.deinit(gpa);

    if (emit_ir) {
        const ir_dump = try compiled.graph_prog.dump(gpa);
        defer gpa.free(ir_dump);
        try stdout.writeAll(ir_dump);
    }

    const ext = if (builtin.os.tag == .windows) ".exe" else "";
    const default_out = if (out_path) |o|
        try gpa.dupe(u8, o)
    else blk: {
        const stem = if (std.mem.endsWith(u8, path, ".say")) path[0 .. path.len - 4] else path;
        break :blk try std.fmt.allocPrint(gpa, "{s}{s}", .{ stem, ext });
    };
    defer gpa.free(default_out);

    var build_res = try say.native.buildNative(gpa, io, &compiled.graph_prog, default_out, .{
        .release = release,
        .keep_c_path = keep_c_path,
    });
    defer build_res.deinit(gpa);

    if (!build_res.success) {
        try stderr.print("native build failed:\n{s}", .{build_res.stderr});
        return 2;
    }

    return 0;
}

fn cmdExplain(gpa: Allocator, io: Io, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    var file_path: ?[]const u8 = null;
    var as_json = false;
    var no_opt = false;

    for (args) |a| {
        if (std.mem.eql(u8, a, "--json")) {
            as_json = true;
        } else if (std.mem.eql(u8, a, "--no-opt")) {
            no_opt = true;
        } else if (a.len > 0 and a[0] == '-') {
            try stderr.print("unknown flag '{s}'\n", .{a});
            return 2;
        } else if (file_path == null) {
            file_path = a;
        } else {
            try stderr.writeAll("usage: say explain <file> [--json] [--no-opt]\n");
            return 2;
        }
    }

    const path = file_path orelse {
        try stderr.writeAll("usage: say explain <file> [--json] [--no-opt]\n");
        return 2;
    };

    const src = (try readSourceFile(gpa, io, path, stderr)) orelse return 2;
    defer gpa.free(src);

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(gpa);

    var compiled = (say.compile(gpa, src, &diags, .{
        .enable_sum01 = !no_opt,
        .enable_sq01 = !no_opt,
    }) catch |err| {
        try stderr.print("internal compiler error: {s}\n", .{@errorName(err)});
        return 4;
    }) orelse {
        try diags.render(stderr, path, src);
        return 1;
    };
    defer compiled.deinit(gpa);

    const out = if (as_json)
        try compiled.report.toJson(gpa)
    else
        try compiled.report.toText(gpa);
    defer gpa.free(out);
    try stdout.writeAll(out);
    return 0;
}

fn cmdFmt(gpa: Allocator, io: Io, args: []const []const u8, stdout: anytype, stderr: anytype) !u8 {
    var file_path: ?[]const u8 = null;
    var check_only = false;

    for (args) |a| {
        if (std.mem.eql(u8, a, "--check")) {
            check_only = true;
        } else if (a.len > 0 and a[0] == '-') {
            try stderr.print("unknown flag '{s}'\n", .{a});
            return 2;
        } else if (file_path == null) {
            file_path = a;
        } else {
            try stderr.writeAll("usage: say fmt <file> [--check]\n");
            return 2;
        }
    }

    const path = file_path orelse {
        try stderr.writeAll("usage: say fmt <file> [--check]\n");
        return 2;
    };

    const src = (try readSourceFile(gpa, io, path, stderr)) orelse return 2;
    defer gpa.free(src);

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(gpa);

    var lex_res = try say.source.lex(gpa, src, &diags);
    defer lex_res.deinit(gpa);
    var ast = try say.syntax.parse(gpa, lex_res.tokens.items, &diags);
    defer ast.deinit();

    if (diags.hasErrors()) {
        try diags.render(stderr, path, src);
        return 1;
    }

    const formatted = try say.syntax.formatProgram(gpa, &ast, lex_res.comments.items);
    defer gpa.free(formatted);

    if (check_only) {
        if (!std.mem.eql(u8, src, formatted)) {
            try stderr.print("{s}: not canonically formatted\n", .{path});
            return 1;
        }
        return 0;
    }

    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = formatted });
    try stdout.print("Formatted {s}\n", .{path});
    return 0;
}

const Fixture = struct {
    id: []const u8,
    src: []const u8,
    stdin: []const u8 = "",
    expect_exit: u8,
    expect_stdout: []const u8 = "",
    expect_stderr_contains: []const u8 = "",
};

fn cmdTest(gpa: Allocator, stdout: anytype, stderr: anytype) !u8 {
    const demo_squares =
        \\Let limit be an integer from input.
        \\Find the sum of the squares of all numbers from 1 to limit as total.
        \\Say total.
        \\
    ;
    const demo_functions =
        \\To compute triple using value,
        \\    Return value times 3.
        \\Let count be 0.
        \\Repeat 4 times,
        \\    Increase count by 1.
        \\If count is greater than 3,
        \\    Say triple(count).
        \\Otherwise,
        \\    Say "Too small".
        \\
    ;

    const fixtures = [_]Fixture{
        .{ .id = "F01", .src = "Say \"Hello World\".\n", .expect_exit = 0, .expect_stdout = "Hello World\n" },
        .{ .id = "F02", .src = "Say 2 plus 3 times 4.\n", .expect_exit = 0, .expect_stdout = "14\n" },
        .{ .id = "F03", .src = "Say (2 plus 3) times 4.\n", .expect_exit = 0, .expect_stdout = "20\n" },
        .{ .id = "F04", .src = "Say true is equal to false.\n", .expect_exit = 0, .expect_stdout = "false\n" },
        .{ .id = "F05", .src = "Find the sum of all numbers from 5 to 2 as result.\nSay result.\n", .expect_exit = 0, .expect_stdout = "0\n" },
        .{ .id = "F06", .src = demo_squares, .stdin = "4\n", .expect_exit = 0, .expect_stdout = "30\n" },
        .{ .id = "F07", .src = demo_squares, .stdin = "-3\n", .expect_exit = 0, .expect_stdout = "0\n" },
        .{ .id = "F08", .src = demo_squares, .stdin = "3024617\n", .expect_exit = 3, .expect_stderr_contains = "R001 at 2:1" },
        .{ .id = "F09", .src = demo_squares, .stdin = "4.5\n", .expect_exit = 3, .expect_stderr_contains = "R002 at 1:1" },
        .{ .id = "F10", .src = "Say 9223372036854775807 plus 1.\n", .expect_exit = 3, .expect_stderr_contains = "R001 at 1:25" },
        .{ .id = "F11", .src = "Say missing.\n", .expect_exit = 1, .expect_stderr_contains = "E020" },
        .{ .id = "F12", .src = "Say \"1\" plus 1.\n", .expect_exit = 1, .expect_stderr_contains = "E030" },
        .{ .id = "F13", .src = demo_functions, .expect_exit = 0, .expect_stdout = "12\n" },
        .{ .id = "F14", .src = "Say 9223372036854775808.\n", .expect_exit = 1, .expect_stderr_contains = "E050" },
    };

    var passed: usize = 0;
    var failed: usize = 0;
    for (fixtures) |fx| {
        var diags: say.source.DiagBag = .{};
        defer diags.deinit(gpa);

        var lex_res = try say.source.lex(gpa, fx.src, &diags);
        defer lex_res.deinit(gpa);
        var ast = try say.syntax.parse(gpa, lex_res.tokens.items, &diags);
        defer ast.deinit();

        var actual_exit: u8 = 0;
        var actual_stdout: []u8 = try gpa.dupe(u8, "");
        defer gpa.free(actual_stdout);
        var actual_stderr: []u8 = try gpa.dupe(u8, "");
        defer gpa.free(actual_stderr);

        if (diags.hasErrors()) {
            actual_exit = 1;
            var err_buf: std.ArrayList(u8) = .empty;
            defer err_buf.deinit(gpa);
            for (diags.items.items) |d| try err_buf.print(gpa, "{s} ", .{d.code.asStr()});
            gpa.free(actual_stderr);
            actual_stderr = try err_buf.toOwnedSlice(gpa);
        } else {
            var hir = try say.check.check(gpa, &ast, &diags);
            defer hir.deinit();
            if (diags.hasErrors()) {
                actual_exit = 1;
                var err_buf: std.ArrayList(u8) = .empty;
                defer err_buf.deinit(gpa);
                for (diags.items.items) |d| try err_buf.print(gpa, "{s} ", .{d.code.asStr()});
                gpa.free(actual_stderr);
                actual_stderr = try err_buf.toOwnedSlice(gpa);
            } else {
                var outcome = try say.eval.eval(gpa, &hir, fx.stdin, .{});
                defer outcome.deinit(gpa);
                actual_exit = outcome.exit_code;
                gpa.free(actual_stdout);
                actual_stdout = try gpa.dupe(u8, outcome.stdout);
                gpa.free(actual_stderr);
                actual_stderr = try gpa.dupe(u8, outcome.stderr);
            }
        }

        const ok = actual_exit == fx.expect_exit and
            std.mem.eql(u8, actual_stdout, fx.expect_stdout) and
            (fx.expect_stderr_contains.len == 0 or std.mem.indexOf(u8, actual_stderr, fx.expect_stderr_contains) != null);

        if (ok) {
            passed += 1;
            try stdout.print("  [PASS] {s}\n", .{fx.id});
        } else {
            failed += 1;
            try stderr.print("  [FAIL] {s}: exit={d} (want {d}), stdout=\"{s}\" (want \"{s}\"), stderr=\"{s}\"\n", .{
                fx.id,
                actual_exit,
                fx.expect_exit,
                actual_stdout,
                fx.expect_stdout,
                actual_stderr,
            });
        }
    }

    try stdout.print("\nFixtures: {d} passed, {d} failed.\n", .{ passed, failed });
    return if (failed == 0) 0 else 1;
}
