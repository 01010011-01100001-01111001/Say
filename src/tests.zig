const std = @import("std");
const testing = std.testing;
const builtin = @import("builtin");
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const eval = @import("eval.zig");
const graph = @import("graph.zig");
const plan = @import("plan.zig");
const native = @import("native.zig");
const root = @import("root.zig");

fn evalSource(src: []const u8, stdin: []const u8) !struct {
    exit: u8,
    stdout: []u8,
    stderr: []u8,
    first_diag: ?source.DiagCode,
} {
    const alloc = testing.allocator;
    var diags: source.DiagBag = .{};
    defer diags.deinit(alloc);

    var lex_res = try source.lex(alloc, src, &diags);
    defer lex_res.deinit(alloc);
    var ast = try syntax.parse(alloc, lex_res.tokens.items, &diags);
    defer ast.deinit();

    if (diags.hasErrors()) {
        return .{
            .exit = 1,
            .stdout = try alloc.dupe(u8, ""),
            .stderr = try alloc.dupe(u8, ""),
            .first_diag = diags.items.items[0].code,
        };
    }

    var hir = try check.check(alloc, &ast, &diags);
    defer hir.deinit();

    if (diags.hasErrors()) {
        return .{
            .exit = 1,
            .stdout = try alloc.dupe(u8, ""),
            .stderr = try alloc.dupe(u8, ""),
            .first_diag = diags.items.items[0].code,
        };
    }

    const outcome = try eval.eval(alloc, &hir, stdin, .{});
    return .{
        .exit = outcome.exit_code,
        .stdout = outcome.stdout,
        .stderr = outcome.stderr,
        .first_diag = null,
    };
}

test "acceptance fixtures F01-F14" {
    const alloc = testing.allocator;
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

    // F01
    {
        const r = try evalSource("Say \"Hello World\".\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("Hello World\n", r.stdout);
    }
    // F02
    {
        const r = try evalSource("Say 2 plus 3 times 4.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("14\n", r.stdout);
    }
    // F03
    {
        const r = try evalSource("Say (2 plus 3) times 4.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("20\n", r.stdout);
    }
    // F04
    {
        const r = try evalSource("Say true is equal to false.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("false\n", r.stdout);
    }
    // F05
    {
        const r = try evalSource("Find the sum of all numbers from 5 to 2 as result.\nSay result.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("0\n", r.stdout);
    }
    // F06
    {
        const r = try evalSource(demo_squares, "4\n");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("30\n", r.stdout);
    }
    // F07
    {
        const r = try evalSource(demo_squares, "-3\n");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("0\n", r.stdout);
    }
    // F08
    {
        const r = try evalSource(demo_squares, "3024617\n");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 3), r.exit);
        try testing.expectEqualStrings("R001 at 2:1\n", r.stderr);
    }
    // F09
    {
        const r = try evalSource(demo_squares, "4.5\n");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 3), r.exit);
        try testing.expectEqualStrings("R002 at 1:1\n", r.stderr);
    }
    // F10
    {
        const r = try evalSource("Say 9223372036854775807 plus 1.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 3), r.exit);
        try testing.expectEqualStrings("R001 at 1:25\n", r.stderr);
    }
    // F11
    {
        const r = try evalSource("Say missing.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 1), r.exit);
        try testing.expectEqual(source.DiagCode.E020, r.first_diag.?);
    }
    // F12
    {
        const r = try evalSource("Say \"1\" plus 1.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 1), r.exit);
        try testing.expectEqual(source.DiagCode.E030, r.first_diag.?);
    }
    // F13
    {
        const r = try evalSource(demo_functions, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("12\n", r.stdout);
    }
    // F14
    {
        const r = try evalSource("Say 9223372036854775808.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 1), r.exit);
        try testing.expectEqual(source.DiagCode.E050, r.first_diag.?);
    }
}

test "all diagnostic codes E001-E060" {
    const alloc = testing.allocator;

    // E001: tab indentation
    {
        const r = try evalSource("If true,\n\tSay 1.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E001, r.first_diag.?);
    }
    // E001: bad indentation (2 spaces instead of 4)
    {
        const r = try evalSource("If true,\n  Say 1.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E001, r.first_diag.?);
    }
    // E010: comparison chain
    {
        const r = try evalSource("Say 1 is less than 2 is less than 3.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E010, r.first_diag.?);
    }
    // E011: ambiguous compound Add
    {
        const r = try evalSource("Let x be 1.\nAdd 5 to x and multiply by 2.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E011, r.first_diag.?);
    }
    // E021: shadowing
    {
        const r = try evalSource("Let x be 1.\nIf true,\n    Let x be 2.\n", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E021, r.first_diag.?);
    }
    // E040: indirect recursion cycle
    {
        const src =
            \\To compute a using n,
            \\    Return b(n).
            \\To compute b using n,
            \\    Return a(n).
            \\Say a(1).
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E040, r.first_diag.?);
    }
    // E060: excessive nesting (>128)
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);
        try buf.appendSlice(alloc, "Say ");
        for (0..135) |_| try buf.append(alloc, '(');
        try buf.append(alloc, '1');
        for (0..135) |_| try buf.append(alloc, ')');
        try buf.appendSlice(alloc, ".\n");
        const r = try evalSource(buf.items, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(source.DiagCode.E060, r.first_diag.?);
    }
}

test "edge cases: untaken overflow, prior output, CRLF, escapes, INT64_MAX range, negative Repeat, count snapshot" {
    const alloc = testing.allocator;

    // Untaken overflowing branch must not trap
    {
        const src =
            \\If false,
            \\    Say 9223372036854775807 plus 1.
            \\Otherwise,
            \\    Say 42.
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("42\n", r.stdout);
    }

    // Prior output before failure remains observable
    {
        const src =
            \\Say "before".
            \\Say 9223372036854775807 plus 1.
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 3), r.exit);
        try testing.expectEqualStrings("before\n", r.stdout);
        try testing.expectEqualStrings("R001 at 2:25\n", r.stderr);
    }

    // Empty file
    {
        const r = try evalSource("", "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("", r.stdout);
    }

    // CRLF and escaped strings
    {
        const src = "Say \"a\\tb\\n\\\"c\\\\\".\r\n";
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("a\tb\n\"c\\\n", r.stdout);
    }

    // Negative Repeat traps R003
    {
        const src =
            \\Repeat -1 times,
            \\    Say 1.
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 3), r.exit);
        try testing.expectEqualStrings("R003 at 1:1\n", r.stderr);
    }

    // Repeat count snapshot + repeated times token
    {
        const src =
            \\Let n be 2.
            \\Let total be 0.
            \\Repeat n times 2 times,
            \\    Set n to 100.
            \\    Increase total by 1.
            \\Say total.
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("4\n", r.stdout);
    }

    // One-element range at INT64_MAX must not overflow on increment!
    {
        const src =
            \\Find the sum of all numbers from 9223372036854775807 to 9223372036854775807 as s.
            \\Say s.
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("9223372036854775807\n", r.stdout);
    }

    // Input without trailing newline + INT64_MIN
    {
        const src =
            \\Let x be an integer from input.
            \\Say x.
            \\
        ;
        const r = try evalSource(src, "-9223372036854775808");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("-9223372036854775808\n", r.stdout);
    }

    // Forward function call
    {
        const src =
            \\To compute f using x,
            \\    Return g(x) plus 1.
            \\To compute g using y,
            \\    Return y times 2.
            \\Say f(5).
            \\
        ;
        const r = try evalSource(src, "");
        defer alloc.free(r.stdout);
        defer alloc.free(r.stderr);
        try testing.expectEqual(@as(u8, 0), r.exit);
        try testing.expectEqualStrings("11\n", r.stdout);
    }
}

test "canonical formatter normalizes Increase to Add" {
    const alloc = testing.allocator;
    const src =
        \\# header comment
        \\Let count be 0.
        \\Repeat 3 times,
        \\    Increase count by 1.
        \\Say count.
        \\
    ;
    var diags: source.DiagBag = .{};
    defer diags.deinit(alloc);
    var lex_res = try source.lex(alloc, src, &diags);
    defer lex_res.deinit(alloc);
    var ast = try syntax.parse(alloc, lex_res.tokens.items, &diags);
    defer ast.deinit();
    try testing.expect(!diags.hasErrors());

    const formatted = try syntax.formatProgram(alloc, &ast, lex_res.comments.items);
    defer alloc.free(formatted);
    const expected =
        \\# header comment
        \\Let count be 0.
        \\Repeat 3 times,
        \\    Add 1 to count.
        \\Say count.
        \\
    ;
    try testing.expectEqualStrings(expected, formatted);
}

test "graph verifier rejects corrupted graphs" {
    const alloc = testing.allocator;
    const src =
        \\Let x be 1.
        \\Say x.
        \\
    ;
    var diags: source.DiagBag = .{};
    defer diags.deinit(alloc);
    var compiled = (try root.compile(alloc, src, &diags, .{})).?;
    defer compiled.deinit(alloc);

    // Valid initially
    try graph.verify(alloc, &compiled.graph_prog);

    // 1. Corrupt terminator -> MissingTerminator
    const saved_term = compiled.graph_prog.main_func.blocks.items[0].terminator;
    compiled.graph_prog.main_func.blocks.items[0].terminator = .unset;
    try testing.expectError(error.MissingTerminator, graph.verify(alloc, &compiled.graph_prog));
    compiled.graph_prog.main_func.blocks.items[0].terminator = saved_term;

    // 2. Corrupt span -> InvalidSpan
    const saved_span = compiled.graph_prog.main_func.blocks.items[0].nodes.items[0].span;
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[0].span.line = 0;
    try testing.expectError(error.InvalidSpan, graph.verify(alloc, &compiled.graph_prog));
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[0].span = saved_span;

    // 3. Corrupt effect chain -> DisconnectedEffect
    const saved_eff = compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].effect_in;
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].effect_in = 9999;
    try testing.expectError(error.DisconnectedEffect, graph.verify(alloc, &compiled.graph_prog));
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].effect_in = saved_eff;

    // 4. Corrupt value use -> UndefinedValue
    const saved_op = compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].op;
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].op = .{ .print_line = 9999 };
    try testing.expectError(error.UndefinedValue, graph.verify(alloc, &compiled.graph_prog));
    compiled.graph_prog.main_func.blocks.items[0].nodes.items[1].op = saved_op;
}

test "SUM-01 and SQ-01 planner explain and boundary oracle" {
    const alloc = testing.allocator;

    // Verify exact i128 boundary values
    const max_i64: i128 = std.math.maxInt(i64);
    const sum_ok: i128 = @as(i128, plan.sum01_max_n) * (@as(i128, plan.sum01_max_n) + 1) / 2;
    const sum_bad: i128 = @as(i128, plan.sum01_max_n + 1) * (@as(i128, plan.sum01_max_n) + 2) / 2;
    try testing.expect(sum_ok <= max_i64);
    try testing.expect(sum_bad > max_i64);

    const sq_n: i128 = plan.sq01_max_n;
    const sq_ok: i128 = sq_n * (sq_n + 1) * (2 * sq_n + 1) / 6;
    const sq_n1: i128 = plan.sq01_max_n + 1;
    const sq_bad: i128 = sq_n1 * (sq_n1 + 1) * (2 * sq_n1 + 1) / 6;
    try testing.expect(sq_ok <= max_i64);
    try testing.expect(sq_bad > max_i64);

    // Check explain JSON includes SQ-01 applied and proof ID
    const src =
        \\Let limit be an integer from input.
        \\Find the sum of the squares of all numbers from 1 to limit as total.
        \\Say total.
        \\
    ;
    var diags: source.DiagBag = .{};
    defer diags.deinit(alloc);
    var compiled = (try root.compile(alloc, src, &diags, .{})).?;
    defer compiled.deinit(alloc);

    const json = try compiled.report.toJson(alloc);
    defer alloc.free(json);
    try testing.expect(std.mem.indexOf(u8, json, "\"rule\": \"SQ-01\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"status\": \"applied\"") != null);
    try testing.expect(std.mem.indexOf(u8, json, "\"proof\": \"SQ-01-induction-v1\"") != null);

    // Check non-1 lower bound rejects rule and keeps reference loop
    const src_lo2 =
        \\Find the sum of all numbers from 2 to 10 as total.
        \\Say total.
        \\
    ;
    var compiled2 = (try root.compile(alloc, src_lo2, &diags, .{})).?;
    defer compiled2.deinit(alloc);
    try testing.expectEqual(@as(usize, 1), compiled2.report.records.items.len);
    try testing.expectEqual(plan.DecisionStatus.rejected, compiled2.report.records.items[0].status);
}

test "differential parity: interpreter vs unoptimized native vs optimized native" {
    const alloc = testing.allocator;
    const io = testing.io;
    const cwd = std.Io.Dir.cwd();

    const Case = struct {
        name: []const u8,
        src: []const u8,
        stdin: []const u8,
    };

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

    const cases = [_]Case{
        .{ .name = "squares_4", .src = demo_squares, .stdin = "4\n" },
        .{ .name = "squares_neg", .src = demo_squares, .stdin = "-3\n" },
        .{ .name = "squares_bad_input", .src = demo_squares, .stdin = "4.5\n" },
        .{ .name = "functions_demo", .src = demo_functions, .stdin = "" },
        .{ .name = "overflow_trap", .src = "Say 9223372036854775807 plus 1.\n", .stdin = "" },
    };

    const ext = if (builtin.os.tag == .windows) ".exe" else "";

    for (cases, 0..) |c, idx| {
        // 1. Interpreter oracle
        const interp = try evalSource(c.src, c.stdin);
        defer alloc.free(interp.stdout);
        defer alloc.free(interp.stderr);

        // 2. Unoptimized native & Optimized native
        for ([_]bool{ false, true }) |opt| {
            var diags: source.DiagBag = .{};
            defer diags.deinit(alloc);
            var compiled = (try root.compile(alloc, c.src, &diags, .{
                .enable_sum01 = opt,
                .enable_sq01 = opt,
            })).?;
            defer compiled.deinit(alloc);

            const exe_path = try std.fmt.allocPrint(alloc, "zig-cache-test-{d}-{d}{s}", .{ idx, @intFromBool(opt), ext });
            defer alloc.free(exe_path);
            defer cwd.deleteFile(io, exe_path) catch {};

            var bres = try native.buildNative(alloc, io, &compiled.graph_prog, exe_path, .{ .release = opt });
            defer bres.deinit(alloc);
            try testing.expect(bres.success);

            // Spawn child with piped stdin/stdout/stderr
            var child = try std.process.spawn(io, .{
                .argv = &.{exe_path},
                .stdin = .pipe,
                .stdout = .pipe,
                .stderr = .pipe,
            });
            if (c.stdin.len > 0) {
                try child.stdin.?.writeStreamingAll(io, c.stdin);
            }
            child.stdin.?.close(io);
            child.stdin = null;

            var mr_buf: std.Io.File.MultiReader.Buffer(2) = undefined;
            var mr: std.Io.File.MultiReader = undefined;
            mr.init(alloc, io, mr_buf.toStreams(), &.{ child.stdout.?, child.stderr.? });
            defer mr.deinit();

            while (mr.fill(4096, .none)) |_| {} else |err| switch (err) {
                error.EndOfStream => {},
                else => return err,
            }
            const child_out = mr.reader(0).buffered();
            const child_err = mr.reader(1).buffered();
            const term = try child.wait(io);
            const child_exit: u8 = switch (term) {
                .exited => |code| code,
                else => 255,
            };

            try testing.expectEqual(interp.exit, child_exit);
            try testing.expectEqualStrings(interp.stdout, child_out);
            try testing.expectEqualStrings(interp.stderr, child_err);
        }
    }
}
