//! Host operations over Agent IR documents and Typed HIR (Milestone 7).
//!
//! The G3 logical contract as a library surface (the wire binding is
//! `wire.zig` / `say serve`): `validate` (document → Typed HIR or
//! diagnostics), `export` (HIR → canonical document), `run`/`runHir`
//! (document or HIR + stdin + limits → §8.3-style envelope),
//! `explain` (ICIR → optimization report), and `compile` (ICIR →
//! native executable, Level 2).
//!
//! Permission levels (G3 decision record): `inspect` (Level 0:
//! validate/import/export/explain — pure data, no execution),
//! `run_bounded` (Level 1: bounded execution through the interpreter
//! with host-mediated I/O only), and `compile` (Level 2: native
//! compilation through the G4 sandboxed invocation; a separate
//! permission from running). Documents are untrusted input: parsing
//! and validation are total, bounded by the §10 document limits, and
//! never execute anything.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const check = @import("check.zig");
const eval = @import("eval.zig");
const agent_ir = @import("agent_ir.zig");
const icir = @import("icir.zig");
const optimize_mod = @import("optimize.zig");
const native = @import("native.zig");
const Span = source.Span;

pub const PermissionLevel = enum { inspect, run_bounded, compile };

fn permitted(level: PermissionLevel, required: PermissionLevel) bool {
    return @backingInt(level) >= @backingInt(required);
}

pub const ValidateOutcome = struct {
    alloc: Allocator,
    parsed: agent_ir.ParseOutcome,
    imported: agent_ir.ImportOutcome,

    pub fn deinit(self: *ValidateOutcome) void {
        self.imported.deinit(self.alloc);
        self.parsed.deinit(self.alloc);
    }

    pub fn hasErrors(self: *const ValidateOutcome) bool {
        return self.parsed.diagnostics.items.len > 0 or self.imported.diagnostics.items.len > 0;
    }
};

/// Parses and semantically validates a document to Typed HIR (Level 0).
/// Sub-parsers allocate from `allocator` directly (each creates its own
/// arena parented on it), so the outcome stays valid after return.
pub fn validate(allocator: Allocator, doc_bytes: []const u8) !ValidateOutcome {
    const parsed = try agent_ir.parseDocument(allocator, doc_bytes);
    errdefer {
        var copy = parsed;
        copy.deinit(allocator);
    }
    if (parsed.document == null) {
        return .{
            .alloc = allocator,
            .parsed = parsed,
            .imported = .{ .hir = null, .diagnostics = .empty, .export_map = null },
        };
    }
    const imported = try agent_ir.importDocument(allocator, &parsed.document.?);
    return .{ .alloc = allocator, .parsed = parsed, .imported = imported };
}

pub const RunStatus = enum {
    ok,
    diagnostics,
    runtime_error,
    limit_exceeded,
    permission_denied,
};

pub const RunEnvelope = struct {
    arena: std.heap.ArenaAllocator,
    status: RunStatus,
    stdout: []const u8 = "",
    diagnostics: []agent_ir.ValDiagnostic = &.{},
    error_kind: ?eval.RuntimeErrorKind = null,
    limit_kind: ?eval.LimitKind = null,
    error_span: Span = .{
        .start = 0,
        .end = 0,
        .line = 0,
        .column = 0,
        .end_line = 0,
        .end_column = 0,
    },
    usage: eval.Usage = .{},

    pub fn deinit(self: *RunEnvelope) void {
        self.arena.deinit();
    }

    /// Serializes the envelope in the §8.3 result shape (host result,
    /// never part of a program document). Caller owns the bytes.
    pub fn toJson(self: *const RunEnvelope, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        const a = allocator;
        try out.appendSlice(a, "{\n  \"status\": ");
        try agent_ir.writeJsonString(&out, a, @tagName(self.status));
        switch (self.status) {
            .diagnostics => {
                try out.appendSlice(a, ",\n  \"diagnostics\": [");
                for (self.diagnostics, 0..) |diag, i| {
                    if (i != 0) try out.append(a, ',');
                    try out.appendSlice(a, "\n    {\"code\": ");
                    try agent_ir.writeJsonString(&out, a, diag.code.asStr());
                    try out.appendSlice(a, ", \"phase\": \"validate\", \"severity\": \"error\", \"message\": ");
                    try agent_ir.writeJsonString(&out, a, diag.message);
                    if (diag.span.line > 0) {
                        try out.print(a, ", \"span\": {{\"line\": {d}, \"column\": {d}, \"end_line\": {d}, \"end_column\": {d}, \"byte_offset\": {d}, \"byte_end\": {d}}}", .{ diag.span.line, diag.span.column, diag.span.end_line, diag.span.end_column, diag.span.start, diag.span.end });
                    }
                    try out.append(a, '}');
                }
                if (self.diagnostics.len > 0) try out.appendSlice(a, "\n  ");
                try out.append(a, ']');
            },
            .runtime_error => {
                try out.print(a, ",\n  \"error\": {{\"kind\": \"{s}\"", .{self.error_kind.?.asStr()});
                if (self.error_span.line > 0) {
                    try out.print(a, ", \"span\": {{\"line\": {d}, \"column\": {d}, \"end_line\": {d}, \"end_column\": {d}, \"byte_offset\": {d}, \"byte_end\": {d}}}", .{ self.error_span.line, self.error_span.column, self.error_span.end_line, self.error_span.end_column, self.error_span.start, self.error_span.end });
                }
                try out.appendSlice(a, "}");
            },
            .limit_exceeded => {
                try out.print(a, ",\n  \"limit_kind\": \"{s}\"", .{self.limit_kind.?.asStr()});
            },
            .ok, .permission_denied => {},
        }
        try out.appendSlice(a, ",\n  \"output\": ");
        try agent_ir.writeJsonString(&out, a, self.stdout);
        try out.print(
            a,
            ",\n  \"usage\": {{\"steps\": {d}, \"input_bytes\": {d}, \"text_bytes\": {d}, \"output_bytes\": {d}, \"max_call_depth\": {d}}}\n}}\n",
            .{ self.usage.steps, self.usage.input_bytes, self.usage.text_bytes, self.usage.output_bytes, self.usage.max_call_depth },
        );
        return try out.toOwnedSlice(a);
    }
};

fn collectDiagnostics(alloc: Allocator, out: *std.ArrayList(agent_ir.ValDiagnostic), items: []const agent_ir.ValDiagnostic) !void {
    for (items) |diag| try out.append(alloc, diag);
}

/// Runs already-validated Typed HIR under the bounded interpreter
/// (Level 1 required). Shared by `runDocument` and the wire
/// `run_source` operation.
pub fn runHir(
    allocator: Allocator,
    level: PermissionLevel,
    hir: *const check.HirProgram,
    stdin: []const u8,
    limits: eval.Limits,
) !RunEnvelope {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    if (!permitted(level, .run_bounded)) {
        return .{ .arena = arena, .status = .permission_denied };
    }

    var result = try eval.run(a, hir, .{ .stdin = stdin, .limits = limits });
    const stdout = try a.dupe(u8, result.stdout);
    const usage = result.usage;
    const outcome = result.outcome;
    result.deinit();

    return switch (outcome) {
        .completed, .stopped => .{
            .arena = arena,
            .status = .ok,
            .stdout = stdout,
            .usage = usage,
        },
        .runtime_error => |re| .{
            .arena = arena,
            .status = .runtime_error,
            .stdout = stdout,
            .error_kind = re.kind,
            .error_span = re.span,
            .usage = usage,
        },
        .limit_exceeded => |le| .{
            .arena = arena,
            .status = .limit_exceeded,
            .stdout = stdout,
            .limit_kind = le.kind,
            .error_span = le.span,
            .usage = usage,
        },
    };
}

/// Runs a document under the bounded interpreter (Level 1 required).
/// The document is parsed and validated first; diagnostics never
/// execute. Stdout from a trapping/limiting run is preserved.
pub fn runDocument(
    allocator: Allocator,
    level: PermissionLevel,
    doc_bytes: []const u8,
    stdin: []const u8,
    limits: eval.Limits,
) !RunEnvelope {
    if (!permitted(level, .run_bounded)) {
        return .{ .arena = std.heap.ArenaAllocator.init(allocator), .status = .permission_denied };
    }

    var validated = try validate(allocator, doc_bytes);
    defer validated.deinit();

    if (validated.hasErrors()) {
        var arena = std.heap.ArenaAllocator.init(allocator);
        errdefer arena.deinit();
        const a = arena.allocator();
        var diags: std.ArrayList(agent_ir.ValDiagnostic) = .empty;
        errdefer diags.deinit(a);
        try collectDiagnostics(a, &diags, validated.parsed.diagnostics.items);
        try collectDiagnostics(a, &diags, validated.imported.diagnostics.items);
        return .{
            .arena = arena,
            .status = .diagnostics,
            .diagnostics = try diags.toOwnedSlice(a),
        };
    }

    return runHir(allocator, level, &validated.imported.hir.?, stdin, limits);
}

pub const ExportOutcome = struct {
    arena: std.heap.ArenaAllocator,
    bytes: []u8,

    pub fn deinit(self: *ExportOutcome) void {
        self.arena.deinit();
    }
};

/// Exports Typed HIR to a canonical Agent IR document (Level 0).
pub fn exportHost(allocator: Allocator, hir: *const check.HirProgram, options: agent_ir.ExportOptions) !ExportOutcome {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();
    var exported = try agent_ir.exportDocument(a, hir, options);
    const bytes = try a.dupe(u8, exported.bytes);
    exported.deinit();
    return .{ .arena = arena, .bytes = bytes };
}

pub const ExplainOutcome = struct {
    result: optimize_mod.OptimizeResult,

    pub fn deinit(self: *ExplainOutcome) void {
        self.result.deinit();
    }
};

/// Runs the optimizer over ICIR and returns the report (Level 0).
/// The optimizer allocates from `allocator` directly, so its result
/// arena stays parented on a stable allocator after return.
pub fn explain(
    allocator: Allocator,
    io: std.Io,
    program: *const icir.IcirProgram,
    options: optimize_mod.OptimizeOptions,
) !ExplainOutcome {
    const result = try optimize_mod.optimize(allocator, io, program, options);
    return .{ .result = result };
}

pub const CompileOutcome = struct {
    arena: std.heap.ArenaAllocator,
    permitted: bool,
    success: bool = false,
    timed_out: bool = false,
    exit_code: ?u8 = null,
    stderr: []const u8 = "",
    workspace_path: []const u8 = "",

    pub fn deinit(self: *CompileOutcome) void {
        self.arena.deinit();
    }
};

/// Compiles ICIR to a native executable (Level 2 compile permission
/// required; see `native.buildNative` for the sandbox contract).
pub fn compile(
    allocator: Allocator,
    io: std.Io,
    level: PermissionLevel,
    program: *const icir.IcirProgram,
    output_path: []const u8,
    options: native.BuildOptions,
) !CompileOutcome {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    if (!permitted(level, .compile)) {
        const denied_message = try a.dupe(u8, "permission denied: compile requires Level 2");
        return .{
            .arena = arena,
            .permitted = false,
            .stderr = denied_message,
        };
    }
    var built = try native.buildNative(a, io, program, output_path, options);
    defer built.deinit();
    const stderr_copy = try a.dupe(u8, built.stderr);
    const workspace_copy = try a.dupe(u8, built.workspace_path);
    return .{
        .arena = arena,
        .permitted = true,
        .success = built.success,
        .timed_out = built.timed_out,
        .exit_code = built.exit_code,
        .stderr = stderr_copy,
        .workspace_path = workspace_copy,
    };
}

// ---------------------------------------------------------------------------
// Tests: permission gates, validated execution with usage counters,
// trap/limit envelopes, export, explain, and compile denial/allowance.

const hello_doc =
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"hello-world\"," ++
    "\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
    "\"value\":{\"kind\":\"text_literal\",\"id\":\"op-000002\",\"value\":\"Hello, World!\",\"result_type\":\"text\"}}]}";

fn exportSourceTest(src: []const u8) ![]u8 {
    const alloc = std.testing.allocator;
    var lexed = try @import("source.zig").lex(alloc, src);
    defer lexed.deinit(alloc);
    var parsed = try @import("syntax.zig").parseProgram(alloc, lexed.tokens.items);
    defer parsed.deinit(alloc);
    var checked = try check.checkProgram(alloc, &parsed.program);
    defer checked.deinit(alloc);
    var exported = try agent_ir.exportDocument(alloc, &checked.hir.?, .{ .program_id = "test" });
    defer exported.deinit();
    return try alloc.dupe(u8, exported.bytes);
}

test "host validate imports and run requires Level 1" {
    const alloc = std.testing.allocator;

    var validated = try validate(alloc, hello_doc);
    defer validated.deinit();
    try std.testing.expect(!validated.hasErrors());
    try std.testing.expect(validated.imported.hir != null);

    var denied = try runDocument(alloc, .inspect, hello_doc, "", .{});
    defer denied.deinit();
    try std.testing.expectEqual(RunStatus.permission_denied, denied.status);

    var ran = try runDocument(alloc, .run_bounded, hello_doc, "", .{});
    defer ran.deinit();
    try std.testing.expectEqual(RunStatus.ok, ran.status);
    try std.testing.expectEqualStrings("Hello, World!\n", ran.stdout);
    try std.testing.expectEqual(@as(u64, 2), ran.usage.steps);
    try std.testing.expectEqual(@as(u128, 14), ran.usage.output_bytes);

    const json = try ran.toJson(alloc);
    defer alloc.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\": \"ok\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"output\": \"Hello, World!\\n\"") != null);
}

test "host run reports traps and limits with usage" {
    const alloc = std.testing.allocator;

    const trap_doc = try exportSourceTest("say 5 / 0\n");
    defer alloc.free(trap_doc);
    var trapped = try runDocument(alloc, .run_bounded, trap_doc, "", .{});
    defer trapped.deinit();
    try std.testing.expectEqual(RunStatus.runtime_error, trapped.status);
    try std.testing.expectEqual(eval.RuntimeErrorKind.division_by_zero, trapped.error_kind.?);
    try std.testing.expect(trapped.usage.steps >= 4);

    var limited = try runDocument(alloc, .run_bounded, hello_doc, "", .{ .steps = 1 });
    defer limited.deinit();
    try std.testing.expectEqual(RunStatus.limit_exceeded, limited.status);
    try std.testing.expectEqual(eval.LimitKind.steps, limited.limit_kind.?);
    try std.testing.expectEqual(@as(u64, 2), limited.usage.steps);
}

test "host run on invalid document returns diagnostics without executing" {
    var envelope = try runDocument(std.testing.allocator, .run_bounded, "{\"format\":\"say-agent-ir\"}", "", .{});
    defer envelope.deinit();
    try std.testing.expectEqual(RunStatus.diagnostics, envelope.status);
    try std.testing.expect(envelope.diagnostics.len > 0);
    try std.testing.expectEqualStrings("", envelope.stdout);
}

test "host export and explain produce usable results" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;

    var lexed = try @import("source.zig").lex(alloc, "say 40 + 2\n");
    defer lexed.deinit(alloc);
    var parsed = try @import("syntax.zig").parseProgram(alloc, lexed.tokens.items);
    defer parsed.deinit(alloc);
    var checked = try check.checkProgram(alloc, &parsed.program);
    defer checked.deinit(alloc);

    var exported = try exportHost(alloc, &checked.hir.?, .{ .program_id = "arith" });
    defer exported.deinit();
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"format\": \"say-agent-ir\"") != null);

    var lowered = try icir.lowerProgram(alloc, &checked.hir.?);
    defer lowered.deinit();
    var explained = try explain(alloc, io, &lowered, .{});
    defer explained.deinit();
    try std.testing.expectEqual(@as(usize, 2), explained.result.report.records.len);
    try std.testing.expectEqual(RecordStatusAlias.applied, explained.result.report.records[0].status);
}

const RecordStatusAlias = optimize_mod.RecordStatus;

test "host compile is denied below Level 2" {
    const alloc = std.testing.allocator;
    var lexed = try @import("source.zig").lex(alloc, "say 1\n");
    defer lexed.deinit(alloc);
    var parsed = try @import("syntax.zig").parseProgram(alloc, lexed.tokens.items);
    defer parsed.deinit(alloc);
    var checked = try check.checkProgram(alloc, &parsed.program);
    defer checked.deinit(alloc);
    var lowered = try icir.lowerProgram(alloc, &checked.hir.?);
    defer lowered.deinit();

    var outcome = try compile(alloc, std.testing.io, .run_bounded, &lowered, ".zig-cache/say-host-test/out", .{});
    defer outcome.deinit();
    try std.testing.expect(!outcome.permitted);
    try std.testing.expect(!outcome.success);
    try std.testing.expect(std.mem.indexOf(u8, outcome.stderr, "permission denied") != null);
}
