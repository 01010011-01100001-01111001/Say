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

test "buildNative timeout kills the compiler and cleans its workspace" {
    const io = std.testing.io;
    const alloc = std.testing.allocator;
    const cwd = std.Io.Dir.cwd();
    const root = ".zig-cache/say-native-timeout-test";
    cwd.createDirPath(io, root) catch {};
    const out_path = root ++ "/out-exe";

    var lexed = try say.source.lex(alloc, "say \"timeout\"\n");
    defer lexed.deinit(alloc);
    var parsed = try say.syntax.parseProgram(alloc, lexed.tokens.items);
    defer parsed.deinit(alloc);
    var checked = try say.check.checkProgram(alloc, &parsed.program);
    defer checked.deinit(alloc);
    var lowered = try say.icir.lowerProgram(alloc, &checked.hir.?);
    defer lowered.deinit();

    var result = try say.native.buildNative(alloc, io, &lowered, out_path, .{
        .workspace_root = root,
        .timeout_ms = 1,
    });
    defer result.deinit();
    try std.testing.expect(!result.success);
    try std.testing.expect(result.timed_out);
    try std.testing.expect(result.exit_code == null);
    // Workspace must be cleaned up after the timed-out build.
    var workspace_exists = false;
    if (cwd.openDir(io, result.workspace_path, .{})) |dir| {
        dir.close(io);
        workspace_exists = true;
    } else |_| {}
    try std.testing.expect(!workspace_exists);
}

test "optimizer is reachable through the library surface" {
    const alloc = std.testing.allocator;
    var lexed = try say.source.lex(alloc, "say 40 + 2\n");
    defer lexed.deinit(alloc);
    var parsed = try say.syntax.parseProgram(alloc, lexed.tokens.items);
    defer parsed.deinit(alloc);
    var checked = try say.check.checkProgram(alloc, &parsed.program);
    defer checked.deinit(alloc);
    var lowered = try say.icir.lowerProgram(alloc, &checked.hir.?);
    defer lowered.deinit();
    var optimized = try say.optimize.optimize(alloc, std.testing.io, &lowered, .{});
    defer optimized.deinit();
    try std.testing.expectEqual(@as(usize, 2), optimized.report.records.len);
    try std.testing.expectEqualStrings("TFOLD-01", optimized.report.records[0].rule);
    try std.testing.expectEqualStrings("DCE-01", optimized.report.records[1].rule);
    const json = try optimized.report.toJson(alloc);
    defer alloc.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "TFOLD-01") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "DCE-01") != null);
}
