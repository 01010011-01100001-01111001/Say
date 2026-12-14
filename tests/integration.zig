const std = @import("std");
const say = @import("say");

test "library is importable" {
    try std.testing.expectEqualStrings("0.0.0", say.version);
}

test "public functions are reachable" {
    try std.testing.expectEqual(@as(i32, 10), say.add(3, 7));
}

test "interpreter is reachable through the library surface" {
    var lexed = try say.source.lex(std.testing.allocator, "mutable count be 0\nrepeat 4 times:\n    set count to count + 1\nsay count\n");
    defer lexed.deinit(std.testing.allocator);
    var parsed = try say.syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    var checked = try say.check.checkProgram(std.testing.allocator, &parsed.program);
    defer checked.deinit(std.testing.allocator);
    var result = try say.eval.run(std.testing.allocator, &checked.hir.?, .{});
    defer result.deinit();
    try std.testing.expectEqual(say.eval.Outcome.completed, result.outcome);
    try std.testing.expectEqualStrings("4\n", result.stdout);
}

test "checker is reachable through the library surface" {
    var lexed = try say.source.lex(std.testing.allocator, "say \"hi\"\n");
    defer lexed.deinit(std.testing.allocator);
    var parsed = try say.syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    var checked = try say.check.checkProgram(std.testing.allocator, &parsed.program);
    defer checked.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), checked.diagnostics.items.len);
    try std.testing.expect(checked.hir != null);
}

test "parser is reachable through the library surface" {
    var lexed = try say.source.lex(std.testing.allocator, "say \"hi\"\n");
    defer lexed.deinit(std.testing.allocator);
    var parsed = try say.syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), parsed.diagnostics.items.len);
    try std.testing.expectEqual(@as(usize, 1), parsed.program.items.len);
    try std.testing.expectEqualStrings("hi", parsed.program.items[0].statement.say.value.text.value);
}

test "lexer is reachable through the library surface" {
    var result = try say.source.lex(std.testing.allocator, "say \"hi\"\n");
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    try std.testing.expectEqual(say.source.TokenKind.say, result.tokens.items[0].kind);
    try std.testing.expectEqual(say.source.TokenKind.eof, result.tokens.items[result.tokens.items.len - 1].kind);
}
