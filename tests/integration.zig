const std = @import("std");
const say = @import("say");

test "library is importable" {
    try std.testing.expectEqualStrings("0.0.0", say.version);
}

test "public functions are reachable" {
    try std.testing.expectEqual(@as(i32, 10), say.add(3, 7));
}

test "lexer is reachable through the library surface" {
    var result = try say.source.lex(std.testing.allocator, "say \"hi\"\n");
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    try std.testing.expectEqual(say.source.TokenKind.say, result.tokens.items[0].kind);
    try std.testing.expectEqual(say.source.TokenKind.eof, result.tokens.items[result.tokens.items.len - 1].kind);
}
