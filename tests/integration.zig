const std = @import("std");
const say = @import("say");

test "library is importable and reports version" {
    try std.testing.expectEqualStrings("0.1.0", say.version);
}

test "end-to-end compile, explain, and interpret integration" {
    const alloc = std.testing.allocator;
    const src =
        \\Let limit be an integer from input.
        \\Find the sum of the squares of all numbers from 1 to limit as total.
        \\Say total.
        \\
    ;

    var diags: say.source.DiagBag = .{};
    defer diags.deinit(alloc);

    var compiled = (try say.compile(alloc, src, &diags, .{})).?;
    defer compiled.deinit(alloc);

    try std.testing.expect(!diags.hasErrors());
    try std.testing.expectEqual(@as(usize, 1), compiled.report.records.items.len);
    try std.testing.expectEqualStrings("SQ-01", compiled.report.records.items[0].rule);

    var outcome = try say.eval.eval(alloc, &compiled.hir, "4\n", .{});
    defer outcome.deinit(alloc);
    try std.testing.expectEqual(@as(u8, 0), outcome.exit_code);
    try std.testing.expectEqualStrings("30\n", outcome.stdout);
}
