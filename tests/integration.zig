const std = @import("std");
const say = @import("say");

test "library is importable" {
    try std.testing.expectEqualStrings("0.0.0", say.version);
}

test "public functions are reachable" {
    try std.testing.expectEqual(@as(i32, 10), say.add(3, 7));
}

test "native emitter is reachable through the library surface" {
    var lexed = try say.source.lex(std.testing.allocator, "say 40 + 2\n");
    defer lexed.deinit(std.testing.allocator);
    var parsed = try say.syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    var checked = try say.check.checkProgram(std.testing.allocator, &parsed.program);
    defer checked.deinit(std.testing.allocator);
    var lowered = try say.icir.lowerProgram(std.testing.allocator, &checked.hir.?);
    defer lowered.deinit();
    var emitted = try say.native.emitZig(std.testing.allocator, &lowered, .{});
    defer emitted.deinit();
    try std.testing.expect(std.mem.indexOf(u8, emitted.source, "pub fn main") != null);
    try std.testing.expect(std.mem.indexOf(u8, emitted.source, "sayRtAdd") != null);
}

test "ICIR lowering and verification are reachable through the library surface" {
    var lexed = try say.source.lex(std.testing.allocator, "say 40 + 2\n");
    defer lexed.deinit(std.testing.allocator);
    var parsed = try say.syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    var checked = try say.check.checkProgram(std.testing.allocator, &parsed.program);
    defer checked.deinit(std.testing.allocator);
    var lowered = try say.icir.lowerProgram(std.testing.allocator, &checked.hir.?);
    defer lowered.deinit();
    var result = try say.icir.verifyProgram(std.testing.allocator, &lowered);
    defer result.deinit(std.testing.allocator);
    try std.testing.expect(result.ok());
}

test "agent IR document parser is reachable through the library surface" {
    var outcome = try say.agent_ir.parseDocument(std.testing.allocator, "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[]}");
    defer outcome.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), outcome.diagnostics.items.len);
    try std.testing.expectEqualStrings("p", outcome.document.?.program_id);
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

test "design §11 complete documents (verbatim) parse and import cleanly" {
    // Read verbatim from the repo (the integration test module's
    // package path is tests/, so @embedFile cannot reach ../docs).
    const design = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "docs/agent-ir/design-v0.1.md", std.testing.allocator, .limited(1024 * 1024));
    defer std.testing.allocator.free(design);
    var rest = design;
    var documents: usize = 0;
    while (std.mem.indexOf(u8, rest, "```json\n")) |start| {
        const content_start = start + "```json\n".len;
        const end = std.mem.indexOf(u8, rest[content_start..], "```") orelse break;
        const block = rest[content_start .. content_start + end];
        rest = rest[content_start + end + 3 ..];
        var outcome = try say.agent_ir.parseDocument(std.testing.allocator, block);
        defer outcome.deinit(std.testing.allocator);
        if (outcome.document == null) continue; // span fragment / result envelopes
        documents += 1;
        try std.testing.expectEqual(@as(usize, 0), outcome.diagnostics.items.len);
        var imported = try say.agent_ir.importDocument(std.testing.allocator, &outcome.document.?);
        defer imported.deinit(std.testing.allocator);
        if (imported.diagnostics.items.len != 0) {
            for (imported.diagnostics.items) |diag| {
                std.debug.print("§11 document {d} rejected: {s} {s}\n", .{ documents, diag.code.asStr(), diag.message });
            }
            return error.TestUnexpectedResult;
        }
        try std.testing.expect(imported.hir != null);
    }
    // §3 envelope + §11.1–§11.6 = 7 complete documents.
    try std.testing.expectEqual(@as(usize, 7), documents);
}
