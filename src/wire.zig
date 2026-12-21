//! Wire protocol, slices W1–W2: JSON Lines over stdio (`say serve`).
//!
//! Decision: `docs/agent-ir/wire-api-decision.md`. One request object
//! per line, one flushed response line per request, sequential
//! processing. The serve loop frames lines (4 MiB cap with
//! discard-to-newline resynchronization, blank-line skipping,
//! trailing-CR tolerance, EOF termination) and validates the closed
//! request envelope (id/version/op/params). W2 wires the operations to
//! `say.host`: `validate`, `run`, `run_source`, `export`, `explain`;
//! `compile` stays `SAY-WIRE-003` per the decision. Protocol errors
//! never kill the loop; only stdout write failures and allocation
//! failures end it early.

const std = @import("std");
const Allocator = std.mem.Allocator;
const agent_ir = @import("agent_ir.zig");
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const eval = @import("eval.zig");
const host = @import("host.zig");
const icir = @import("icir.zig");

/// Maximum request line length in bytes, excluding the newline.
pub const max_line_bytes: usize = 4 * 1024 * 1024;

pub const wire_version = "0.1";

pub const WireCode = enum {
    invalid_request,
    request_too_large,
    unsupported_operation,
    internal_error,

    pub fn asStr(self: WireCode) []const u8 {
        return switch (self) {
            .invalid_request => "SAY-WIRE-001",
            .request_too_large => "SAY-WIRE-002",
            .unsupported_operation => "SAY-WIRE-003",
            .internal_error => "SAY-WIRE-004",
        };
    }
};

const known_ops = [_][]const u8{ "validate", "run", "run_source", "export", "explain", "compile" };

fn isKnownOp(op: []const u8) bool {
    for (known_ops) |known| {
        if (std.mem.eql(u8, op, known)) return true;
    }
    return false;
}

// ---------------------------------------------------------------------------
// JSON response helpers (compact, single-line: JSON Lines framing).

/// Builds one compact error response line (including the newline).
/// `id` is echoed when a usable correlation id was extracted.
fn errorResponse(alloc: Allocator, id: ?[]const u8, code: WireCode, message: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try out.appendSlice(alloc, "{\"id\":");
    if (id) |value| {
        try agent_ir.writeJsonString(&out, alloc, value);
    } else {
        try out.appendSlice(alloc, "null");
    }
    try out.appendSlice(alloc, ",\"status\":\"error\",\"error\":{\"code\":");
    try agent_ir.writeJsonString(&out, alloc, code.asStr());
    try out.appendSlice(alloc, ",\"message\":");
    try agent_ir.writeJsonString(&out, alloc, message);
    try out.appendSlice(alloc, "}}\n");
    return try out.toOwnedSlice(alloc);
}

fn appendIdAndStatus(out: *std.ArrayList(u8), alloc: Allocator, id: []const u8, status: []const u8) !void {
    try out.appendSlice(alloc, "{\"id\":");
    try agent_ir.writeJsonString(out, alloc, id);
    try out.appendSlice(alloc, ",\"status\":");
    try agent_ir.writeJsonString(out, alloc, status);
}

fn writeJsonValue(out: *std.ArrayList(u8), alloc: Allocator, value: agent_ir.JsonValue) Allocator.Error!void {
    switch (value.kind) {
        .null_value => try out.appendSlice(alloc, "null"),
        .boolean => |flag| try out.appendSlice(alloc, if (flag) "true" else "false"),
        .number => |raw| try out.appendSlice(alloc, raw),
        .string => |text| try agent_ir.writeJsonString(out, alloc, text),
        .array => |items| {
            try out.append(alloc, '[');
            for (items, 0..) |item, i| {
                if (i != 0) try out.append(alloc, ',');
                try writeJsonValue(out, alloc, item);
            }
            try out.append(alloc, ']');
        },
        .object => |entries| {
            try out.append(alloc, '{');
            for (entries, 0..) |entry, i| {
                if (i != 0) try out.append(alloc, ',');
                try agent_ir.writeJsonString(out, alloc, entry.key);
                try out.append(alloc, ':');
                try writeJsonValue(out, alloc, entry.value.*);
            }
            try out.append(alloc, '}');
        },
    }
}

fn writeSpanBody(out: *std.ArrayList(u8), alloc: Allocator, span: source.Span) !void {
    try out.appendSlice(alloc, "{\"line\":");
    try out.print(alloc, "{d}", .{span.line});
    try out.appendSlice(alloc, ",\"column\":");
    try out.print(alloc, "{d}", .{span.column});
    try out.appendSlice(alloc, ",\"end_line\":");
    try out.print(alloc, "{d}", .{span.end_line});
    try out.appendSlice(alloc, ",\"end_column\":");
    try out.print(alloc, "{d}", .{span.end_column});
    try out.appendSlice(alloc, ",\"byte_offset\":");
    try out.print(alloc, "{d}", .{span.start});
    try out.appendSlice(alloc, ",\"byte_end\":");
    try out.print(alloc, "{d}", .{span.end});
    try out.append(alloc, '}');
}

fn writeValDiagnosticEntry(out: *std.ArrayList(u8), alloc: Allocator, diag: agent_ir.ValDiagnostic, phase: []const u8) !void {
    try out.appendSlice(alloc, "{\"code\":");
    try agent_ir.writeJsonString(out, alloc, diag.code.asStr());
    try out.appendSlice(alloc, ",\"phase\":");
    try agent_ir.writeJsonString(out, alloc, phase);
    try out.appendSlice(alloc, ",\"severity\":\"error\",\"message\":");
    try agent_ir.writeJsonString(out, alloc, diag.message);
    if (diag.span.line > 0) {
        try out.appendSlice(alloc, ",\"span\":");
        try writeSpanBody(out, alloc, diag.span);
    }
    try out.append(alloc, '}');
}

fn writeValDiagnosticsField(out: *std.ArrayList(u8), alloc: Allocator, diags: []const agent_ir.ValDiagnostic) !void {
    try out.appendSlice(alloc, ",\"diagnostics\":[");
    for (diags, 0..) |diag, i| {
        if (i != 0) try out.append(alloc, ',');
        try writeValDiagnosticEntry(out, alloc, diag, "validate");
    }
    try out.append(alloc, ']');
}

const WireDiag = struct {
    code: []const u8,
    phase: []const u8,
    span: source.Span,
    message: []const u8,
};

fn writeSourceDiagnosticEntry(out: *std.ArrayList(u8), alloc: Allocator, diag: WireDiag) !void {
    try out.appendSlice(alloc, "{\"code\":");
    try agent_ir.writeJsonString(out, alloc, diag.code);
    try out.appendSlice(alloc, ",\"phase\":");
    try agent_ir.writeJsonString(out, alloc, diag.phase);
    try out.appendSlice(alloc, ",\"severity\":\"error\",\"message\":");
    try agent_ir.writeJsonString(out, alloc, diag.message);
    if (diag.span.line > 0) {
        try out.appendSlice(alloc, ",\"span\":");
        try writeSpanBody(out, alloc, diag.span);
    }
    try out.append(alloc, '}');
}

fn writeSourceDiagnosticsField(out: *std.ArrayList(u8), alloc: Allocator, diags: []const WireDiag) !void {
    try out.appendSlice(alloc, ",\"diagnostics\":[");
    for (diags, 0..) |diag, i| {
        if (i != 0) try out.append(alloc, ',');
        try writeSourceDiagnosticEntry(out, alloc, diag);
    }
    try out.append(alloc, ']');
}

fn writeRunTail(out: *std.ArrayList(u8), alloc: Allocator, stdout: []const u8, usage: eval.Usage) !void {
    try out.appendSlice(alloc, ",\"output\":");
    try agent_ir.writeJsonString(out, alloc, stdout);
    try out.appendSlice(alloc, ",\"usage\":{\"steps\":");
    try out.print(alloc, "{d}", .{usage.steps});
    try out.appendSlice(alloc, ",\"input_bytes\":");
    try out.print(alloc, "{d}", .{usage.input_bytes});
    try out.appendSlice(alloc, ",\"text_bytes\":");
    try out.print(alloc, "{d}", .{usage.text_bytes});
    try out.appendSlice(alloc, ",\"output_bytes\":");
    try out.print(alloc, "{d}", .{usage.output_bytes});
    try out.appendSlice(alloc, ",\"max_call_depth\":");
    try out.print(alloc, "{d}", .{usage.max_call_depth});
    try out.append(alloc, '}');
}

fn writeRunEnvelope(out: *std.ArrayList(u8), alloc: Allocator, id: []const u8, envelope: *const host.RunEnvelope) !void {
    try appendIdAndStatus(out, alloc, id, @tagName(envelope.status));
    switch (envelope.status) {
        .diagnostics => try writeValDiagnosticsField(out, alloc, envelope.diagnostics),
        .runtime_error => {
            try out.appendSlice(alloc, ",\"error\":{\"kind\":");
            try agent_ir.writeJsonString(out, alloc, envelope.error_kind.?.asStr());
            if (envelope.error_span.line > 0) {
                try out.appendSlice(alloc, ",\"span\":");
                try writeSpanBody(out, alloc, envelope.error_span);
            }
            try out.append(alloc, '}');
        },
        .limit_exceeded => {
            try out.appendSlice(alloc, ",\"limit_kind\":");
            try agent_ir.writeJsonString(out, alloc, envelope.limit_kind.?.asStr());
        },
        .ok, .permission_denied => {},
    }
    try writeRunTail(out, alloc, envelope.stdout, envelope.usage);
    try out.appendSlice(alloc, "}\n");
}

fn writeSourceRunDiagnosticsEnvelope(out: *std.ArrayList(u8), alloc: Allocator, id: []const u8, diags: []const WireDiag) !void {
    try appendIdAndStatus(out, alloc, id, "diagnostics");
    try writeSourceDiagnosticsField(out, alloc, diags);
    try writeRunTail(out, alloc, "", .{});
    try out.appendSlice(alloc, "}\n");
}

// ---------------------------------------------------------------------------
// Parameter validation helpers (closed field sets; all invalid input is
// `SAY-WIRE-001`, never a crash and never silent clamping).

fn field(entries: []const agent_ir.JsonValue.Entry, name: []const u8) ?*agent_ir.JsonValue {
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.key, name)) return entry.value;
    }
    return null;
}

fn stringField(value: ?*agent_ir.JsonValue) ?[]const u8 {
    if (value) |v| {
        if (v.kind == .string) return v.kind.string;
    }
    return null;
}

fn paramsClosed(entries: []const agent_ir.JsonValue.Entry, allowed: []const []const u8) bool {
    for (entries) |entry| {
        var ok = false;
        for (allowed) |name| {
            if (std.mem.eql(u8, entry.key, name)) ok = true;
        }
        if (!ok) return false;
    }
    return true;
}

fn parseLimitValue(value: *const agent_ir.JsonValue, max: ?u64, out: *?u64) ?[]const u8 {
    switch (value.kind) {
        .null_value => {
            out.* = max;
            return null;
        },
        .number => |raw| {
            if (raw.len == 0) return "limits fields must be non-negative integers or null";
            for (raw) |byte| {
                if (byte < '0' or byte > '9') return "limits fields must be non-negative integers or null";
            }
            const parsed = std.fmt.parseInt(u64, raw, 10) catch
                return "limits fields must be non-negative integers or null";
            if (max) |cap| {
                if (parsed > cap) return "limit exceeds the server maximum";
            }
            out.* = parsed;
            return null;
        },
        else => return "limits fields must be non-negative integers or null",
    }
}

/// Parses `params.limits` (closed field set, non-negative integers or
/// null) and applies the lowering-only rule against the confirmed §10
/// profile maxima (`eval.default_limits`). `null` or omitted keeps the
/// server maximum; asking for more is rejected, never clamped.
fn parseLimits(limits_value: *const agent_ir.JsonValue, limits: *eval.Limits) ?[]const u8 {
    if (limits_value.kind != .object) return "params.limits must be an object";
    const entries = limits_value.kind.object;
    limits.* = eval.default_limits;
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.key, "steps")) {
            if (parseLimitValue(entry.value, eval.default_limits.steps, &limits.steps)) |msg| return msg;
        } else if (std.mem.eql(u8, entry.key, "call_depth")) {
            var parsed: ?u64 = if (limits.call_depth) |depth| @as(u64, depth) else null;
            const max_depth: ?u64 = if (eval.default_limits.call_depth) |depth| @as(u64, depth) else null;
            if (parseLimitValue(entry.value, max_depth, &parsed)) |msg| return msg;
            if (parsed) |value| {
                if (value > std.math.maxInt(u32)) return "limits.call_depth is out of range";
                limits.call_depth = @intCast(value);
            } else {
                limits.call_depth = null;
            }
        } else if (std.mem.eql(u8, entry.key, "input_bytes")) {
            if (parseLimitValue(entry.value, eval.default_limits.input_bytes, &limits.input_bytes)) |msg| return msg;
        } else if (std.mem.eql(u8, entry.key, "text_bytes")) {
            if (parseLimitValue(entry.value, eval.default_limits.text_bytes, &limits.text_bytes)) |msg| return msg;
        } else if (std.mem.eql(u8, entry.key, "output_bytes")) {
            if (parseLimitValue(entry.value, eval.default_limits.output_bytes, &limits.output_bytes)) |msg| return msg;
        } else {
            return "unknown field in params.limits";
        }
    }
    return null;
}

// ---------------------------------------------------------------------------
// Source pipeline for `run_source`, `export`, and `explain` (same phase
// order and diagnostics as the CLI's load/check pipeline).

const CheckedSource = union(enum) {
    ok: check.CheckResult,
    diagnostics: []WireDiag,
};

fn compileSource(ra: Allocator, src: []const u8) !CheckedSource {
    var diags: std.ArrayList(WireDiag) = .empty;
    const lexed = try source.lex(ra, src);
    for (lexed.diagnostics.items) |diag| {
        try diags.append(ra, .{
            .code = diag.code.asStr(),
            .phase = "lex",
            .span = diag.span,
            .message = diag.message,
        });
    }
    const parsed = try syntax.parseProgram(ra, lexed.tokens.items);
    for (parsed.diagnostics.items) |diag| {
        try diags.append(ra, .{
            .code = diag.code.asStr(),
            .phase = "parse",
            .span = diag.span,
            .message = diag.message,
        });
    }
    if (diags.items.len > 0) return .{ .diagnostics = try diags.toOwnedSlice(ra) };

    const checked = try check.checkProgram(ra, &parsed.program);
    for (checked.diagnostics.items) |diag| {
        try diags.append(ra, .{
            .code = diag.code.asStr(),
            .phase = "check",
            .span = diag.span,
            .message = diag.message,
        });
    }
    if (diags.items.len > 0) return .{ .diagnostics = try diags.toOwnedSlice(ra) };
    return .{ .ok = checked };
}

fn serializeJsonValue(ra: Allocator, value: *const agent_ir.JsonValue) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(ra);
    try writeJsonValue(&out, ra, value.*);
    return try out.toOwnedSlice(ra);
}

// ---------------------------------------------------------------------------
// Operations (closed params per operation; failures are 001 responses).

fn opValidate(alloc: Allocator, ra: Allocator, id: []const u8, entries: []const agent_ir.JsonValue.Entry) ![]u8 {
    if (!paramsClosed(entries, &.{"document"})) {
        return try errorResponse(alloc, id, .invalid_request, "unknown field in params");
    }
    const document = field(entries, "document") orelse
        return try errorResponse(alloc, id, .invalid_request, "missing params.document");
    if (document.kind != .object) {
        return try errorResponse(alloc, id, .invalid_request, "params.document must be an object");
    }
    const doc_bytes = try serializeJsonValue(ra, document);
    const validated = try host.validate(ra, doc_bytes);

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    if (validated.hasErrors()) {
        var diags: std.ArrayList(agent_ir.ValDiagnostic) = .empty;
        for (validated.parsed.diagnostics.items) |diag| try diags.append(ra, diag);
        for (validated.imported.diagnostics.items) |diag| try diags.append(ra, diag);
        try appendIdAndStatus(&out, alloc, id, "diagnostics");
        try writeValDiagnosticsField(&out, alloc, diags.items);
    } else {
        try appendIdAndStatus(&out, alloc, id, "ok");
    }
    try out.appendSlice(alloc, "}\n");
    return try out.toOwnedSlice(alloc);
}

fn parseStdinParam(entries: []const agent_ir.JsonValue.Entry, stdin: *[]const u8) bool {
    stdin.* = "";
    if (field(entries, "stdin")) |value| {
        if (value.kind != .string) return false;
        stdin.* = value.kind.string;
    }
    return true;
}

fn opRun(alloc: Allocator, ra: Allocator, id: []const u8, entries: []const agent_ir.JsonValue.Entry) ![]u8 {
    if (!paramsClosed(entries, &.{ "document", "stdin", "limits" })) {
        return try errorResponse(alloc, id, .invalid_request, "unknown field in params");
    }
    const document = field(entries, "document") orelse
        return try errorResponse(alloc, id, .invalid_request, "missing params.document");
    if (document.kind != .object) {
        return try errorResponse(alloc, id, .invalid_request, "params.document must be an object");
    }
    var stdin: []const u8 = "";
    if (!parseStdinParam(entries, &stdin)) {
        return try errorResponse(alloc, id, .invalid_request, "params.stdin must be a string");
    }
    var limits = eval.default_limits;
    if (field(entries, "limits")) |limits_value| {
        if (parseLimits(limits_value, &limits)) |msg| {
            return try errorResponse(alloc, id, .invalid_request, msg);
        }
    }
    const doc_bytes = try serializeJsonValue(ra, document);
    const envelope = try host.runDocument(ra, .run_bounded, doc_bytes, stdin, limits);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    try writeRunEnvelope(&out, alloc, id, &envelope);
    return try out.toOwnedSlice(alloc);
}

fn opRunSource(alloc: Allocator, ra: Allocator, id: []const u8, entries: []const agent_ir.JsonValue.Entry) ![]u8 {
    if (!paramsClosed(entries, &.{ "source", "stdin", "limits", "optimized" })) {
        return try errorResponse(alloc, id, .invalid_request, "unknown field in params");
    }
    const source_value = field(entries, "source") orelse
        return try errorResponse(alloc, id, .invalid_request, "missing params.source");
    if (source_value.kind != .string) {
        return try errorResponse(alloc, id, .invalid_request, "params.source must be a string");
    }
    if (field(entries, "optimized")) |optimized| {
        if (optimized.kind != .boolean) {
            return try errorResponse(alloc, id, .invalid_request, "params.optimized must be a boolean");
        }
        if (optimized.kind.boolean) {
            return try errorResponse(alloc, id, .invalid_request, "optimized run_source is not supported in v1");
        }
    }
    var stdin: []const u8 = "";
    if (!parseStdinParam(entries, &stdin)) {
        return try errorResponse(alloc, id, .invalid_request, "params.stdin must be a string");
    }
    var limits = eval.default_limits;
    if (field(entries, "limits")) |limits_value| {
        if (parseLimits(limits_value, &limits)) |msg| {
            return try errorResponse(alloc, id, .invalid_request, msg);
        }
    }

    const compiled = try compileSource(ra, source_value.kind.string);
    switch (compiled) {
        .diagnostics => |diags| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(alloc);
            try writeSourceRunDiagnosticsEnvelope(&out, alloc, id, diags);
            return try out.toOwnedSlice(alloc);
        },
        .ok => |checked_result| {
            var checked = checked_result;
            if (checked.hir) |*hir| {
                const envelope = try host.runHir(ra, .run_bounded, hir, stdin, limits);
                var out: std.ArrayList(u8) = .empty;
                errdefer out.deinit(alloc);
                try writeRunEnvelope(&out, alloc, id, &envelope);
                return try out.toOwnedSlice(alloc);
            }
            return try errorResponse(alloc, id, .internal_error, "internal error");
        },
    }
}

fn opExport(alloc: Allocator, ra: Allocator, id: []const u8, entries: []const agent_ir.JsonValue.Entry) ![]u8 {
    if (!paramsClosed(entries, &.{ "source", "program_id", "source_id" })) {
        return try errorResponse(alloc, id, .invalid_request, "unknown field in params");
    }
    const source_value = field(entries, "source") orelse
        return try errorResponse(alloc, id, .invalid_request, "missing params.source");
    if (source_value.kind != .string) {
        return try errorResponse(alloc, id, .invalid_request, "params.source must be a string");
    }
    var program_id: []const u8 = "say-program";
    if (field(entries, "program_id")) |value| {
        if (value.kind != .string or !agent_ir.isValidId(value.kind.string)) {
            return try errorResponse(alloc, id, .invalid_request, "params.program_id must match the identifier pattern");
        }
        program_id = value.kind.string;
    }
    var source_id: ?[]const u8 = null;
    if (field(entries, "source_id")) |value| {
        if (value.kind != .string or value.kind.string.len == 0) {
            return try errorResponse(alloc, id, .invalid_request, "params.source_id must be a non-empty string");
        }
        source_id = value.kind.string;
    }

    const compiled = try compileSource(ra, source_value.kind.string);
    switch (compiled) {
        .diagnostics => |diags| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(alloc);
            try appendIdAndStatus(&out, alloc, id, "diagnostics");
            try writeSourceDiagnosticsField(&out, alloc, diags);
            try out.appendSlice(alloc, "}\n");
            return try out.toOwnedSlice(alloc);
        },
        .ok => |checked_result| {
            var checked = checked_result;
            if (checked.hir) |*hir| {
                const exported = try host.exportHost(ra, hir, .{
                    .program_id = program_id,
                    .source_id = source_id,
                });
                var parsed_doc = try agent_ir.parseJsonStrict(ra, exported.bytes);
                defer parsed_doc.deinit();
                if (!parsed_doc.valid or parsed_doc.value == null) {
                    return try errorResponse(alloc, id, .internal_error, "internal error");
                }
                var out: std.ArrayList(u8) = .empty;
                errdefer out.deinit(alloc);
                try appendIdAndStatus(&out, alloc, id, "ok");
                try out.appendSlice(alloc, ",\"document\":");
                try writeJsonValue(&out, alloc, parsed_doc.value.?.*);
                try out.appendSlice(alloc, "}\n");
                return try out.toOwnedSlice(alloc);
            }
            return try errorResponse(alloc, id, .internal_error, "internal error");
        },
    }
}

fn opExplain(alloc: Allocator, io: std.Io, ra: Allocator, id: []const u8, entries: []const agent_ir.JsonValue.Entry) ![]u8 {
    if (!paramsClosed(entries, &.{"source"})) {
        return try errorResponse(alloc, id, .invalid_request, "unknown field in params");
    }
    const source_value = field(entries, "source") orelse
        return try errorResponse(alloc, id, .invalid_request, "missing params.source");
    if (source_value.kind != .string) {
        return try errorResponse(alloc, id, .invalid_request, "params.source must be a string");
    }

    const compiled = try compileSource(ra, source_value.kind.string);
    switch (compiled) {
        .diagnostics => |diags| {
            var out: std.ArrayList(u8) = .empty;
            errdefer out.deinit(alloc);
            try appendIdAndStatus(&out, alloc, id, "diagnostics");
            try writeSourceDiagnosticsField(&out, alloc, diags);
            try out.appendSlice(alloc, "}\n");
            return try out.toOwnedSlice(alloc);
        },
        .ok => |checked_result| {
            var checked = checked_result;
            if (checked.hir) |*hir| {
                var lowered = try icir.lowerProgram(ra, hir);
                var verification = try icir.verifyProgram(ra, &lowered);
                defer verification.deinit(ra);
                if (!verification.ok()) {
                    return try errorResponse(alloc, id, .internal_error, "internal error");
                }
                const explained = try host.explain(ra, io, &lowered, .{});
                const report_json = try explained.result.report.toJson(ra);
                var report_parsed = try agent_ir.parseJsonStrict(ra, report_json);
                defer report_parsed.deinit();
                if (!report_parsed.valid or report_parsed.value == null or report_parsed.value.?.kind != .object) {
                    return try errorResponse(alloc, id, .internal_error, "internal error");
                }
                var out: std.ArrayList(u8) = .empty;
                errdefer out.deinit(alloc);
                try appendIdAndStatus(&out, alloc, id, "ok");
                for (report_parsed.value.?.kind.object) |entry| {
                    try out.append(alloc, ',');
                    try agent_ir.writeJsonString(&out, alloc, entry.key);
                    try out.append(alloc, ':');
                    try writeJsonValue(&out, alloc, entry.value.*);
                }
                try out.appendSlice(alloc, "}\n");
                return try out.toOwnedSlice(alloc);
            }
            return try errorResponse(alloc, id, .internal_error, "internal error");
        },
    }
}

fn dispatchOp(
    alloc: Allocator,
    io: std.Io,
    ra: Allocator,
    id: []const u8,
    op: []const u8,
    params: *const agent_ir.JsonValue,
) ![]u8 {
    if (std.mem.eql(u8, op, "compile")) {
        return try errorResponse(alloc, id, .unsupported_operation, "operation not supported by this server version");
    }
    const entries = params.kind.object;
    if (std.mem.eql(u8, op, "validate")) return try opValidate(alloc, ra, id, entries);
    if (std.mem.eql(u8, op, "run")) return try opRun(alloc, ra, id, entries);
    if (std.mem.eql(u8, op, "run_source")) return try opRunSource(alloc, ra, id, entries);
    if (std.mem.eql(u8, op, "export")) return try opExport(alloc, ra, id, entries);
    if (std.mem.eql(u8, op, "explain")) return try opExplain(alloc, io, ra, id, entries);
    return try errorResponse(alloc, id, .unsupported_operation, "operation not supported by this server version");
}

/// Handles one request line and returns the response line (owned).
pub fn handleLine(alloc: Allocator, io: std.Io, line: []const u8) ![]u8 {
    var parsed = try agent_ir.parseJsonStrict(alloc, line);
    defer parsed.deinit();
    if (!parsed.valid or parsed.value == null) {
        return try errorResponse(alloc, null, .invalid_request, "malformed JSON request");
    }
    const root = parsed.value.?;
    if (root.kind != .object) {
        return try errorResponse(alloc, null, .invalid_request, "request must be a JSON object");
    }
    const entries = root.kind.object;

    // The correlation id is echoed whenever it is usable, even when a
    // later envelope check fails.
    const echo_id: ?[]const u8 = blk: {
        const raw = stringField(field(entries, "id")) orelse break :blk null;
        if (!agent_ir.isValidId(raw)) break :blk null;
        break :blk raw;
    };

    const allowed = [_][]const u8{ "id", "version", "op", "params" };
    for (entries) |entry| {
        var ok = false;
        for (allowed) |name| {
            if (std.mem.eql(u8, entry.key, name)) ok = true;
        }
        if (!ok) {
            return try errorResponse(alloc, echo_id, .invalid_request, "unknown field in request envelope");
        }
    }

    if (echo_id == null) {
        return try errorResponse(alloc, null, .invalid_request, "missing or invalid request id");
    }
    const version = stringField(field(entries, "version")) orelse
        return try errorResponse(alloc, echo_id, .invalid_request, "missing or invalid wire version");
    if (!std.mem.eql(u8, version, wire_version)) {
        return try errorResponse(alloc, echo_id, .invalid_request, "unsupported wire version");
    }
    const op = stringField(field(entries, "op")) orelse
        return try errorResponse(alloc, echo_id, .invalid_request, "missing or invalid operation");
    if (!isKnownOp(op)) {
        return try errorResponse(alloc, echo_id, .invalid_request, "unknown operation");
    }
    const params = field(entries, "params") orelse
        return try errorResponse(alloc, echo_id, .invalid_request, "missing params");
    if (params.kind != .object) {
        return try errorResponse(alloc, echo_id, .invalid_request, "params must be an object");
    }

    var request_arena = std.heap.ArenaAllocator.init(alloc);
    defer request_arena.deinit();
    const ra = request_arena.allocator();
    return dispatchOp(alloc, io, ra, echo_id.?, op, params) catch |err| {
        if (err == error.OutOfMemory) return error.OutOfMemory;
        return try errorResponse(alloc, echo_id, .internal_error, "internal error");
    };
}

const LineOutcome = enum { line, too_large, blank, eof };

/// Reads one line (without the newline; a trailing CR is stripped).
/// Lines longer than `max_line_bytes` are discarded to the next
/// newline and reported as `.too_large` without unbounded allocation.
fn readLine(alloc: Allocator, reader: *std.Io.Reader, buf: *std.ArrayList(u8)) !LineOutcome {
    buf.clearRetainingCapacity();
    var discarding = false;
    while (true) {
        const byte = reader.takeByte() catch |err| switch (err) {
            error.EndOfStream => {
                if (discarding) return .too_large;
                if (buf.items.len == 0) return .eof;
                return .line; // final line without a trailing newline
            },
            else => |e| return e,
        };
        if (byte == '\n') {
            if (discarding) return .too_large;
            var content = buf.items;
            if (content.len > 0 and content[content.len - 1] == '\r') {
                content = content[0 .. content.len - 1];
            }
            for (content) |b| {
                if (b != ' ' and b != '\t') return .line;
            }
            return .blank;
        }
        if (discarding) continue;
        if (buf.items.len >= max_line_bytes) {
            discarding = true;
            buf.clearRetainingCapacity();
            continue;
        }
        try buf.append(alloc, byte);
    }
}

/// Serves requests until EOF on `reader`, writing one flushed
/// response line per request to `out_w`. Returns exit code 0 on a
/// clean EOF. Protocol errors are responses, never failures.
pub fn serve(alloc: Allocator, io: std.Io, reader: *std.Io.Reader, out_w: *std.Io.Writer) !u8 {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(alloc);
    while (true) {
        switch (try readLine(alloc, reader, &buf)) {
            .eof => return 0,
            .blank => continue,
            .too_large => {
                const resp = try errorResponse(alloc, null, .request_too_large, "request exceeds the maximum line size");
                defer alloc.free(resp);
                try out_w.writeAll(resp);
                try out_w.flush();
            },
            .line => {
                const resp = try handleLine(alloc, io, buf.items);
                defer alloc.free(resp);
                try out_w.writeAll(resp);
                try out_w.flush();
            },
        }
    }
}

fn runServe(input: []const u8) !struct { code: u8, out: []u8 } {
    var reader = std.Io.Reader.fixed(input);
    var writer = std.Io.Writer.Allocating.init(std.testing.allocator);
    errdefer writer.deinit();
    const code = try serve(std.testing.allocator, std.testing.io, &reader, &writer.writer);
    return .{ .code = code, .out = try writer.toOwnedSlice() };
}

test "wire catalogue: errorResponse emits SAY-WIRE-001..004" {
    const codes = [_]struct { code: WireCode, expected: []const u8 }{
        .{ .code = .invalid_request, .expected = "SAY-WIRE-001" },
        .{ .code = .request_too_large, .expected = "SAY-WIRE-002" },
        .{ .code = .unsupported_operation, .expected = "SAY-WIRE-003" },
        .{ .code = .internal_error, .expected = "SAY-WIRE-004" },
    };
    for (codes) |item| {
        try std.testing.expectEqualStrings(item.expected, item.code.asStr());
        const resp = try errorResponse(std.testing.allocator, "req-1", item.code, "test");
        defer std.testing.allocator.free(resp);
        try std.testing.expect(std.mem.indexOf(u8, resp, item.expected) != null);
        try std.testing.expect(std.mem.indexOf(u8, resp, "\"id\":\"req-1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, resp, "\"status\":\"error\"") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, resp, "\n"));
    }
}

test "wire W1: envelope validation transcripts" {
    // Blank line skipped; compile is always unsupported (003) with id echo.
    {
        const r = try runServe(
            "\n{\"id\":\"req-1\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(u8, 0), r.code);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"req-1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-003") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.out, "\n"));
    }
    // Malformed JSON -> 001 with null id; loop continues afterwards.
    {
        const r = try runServe(
            "not json\n{\"id\":\"a\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":null") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-001") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-003") != null);
    }
    // Bad version and unknown op -> 001 with id echoed.
    {
        const r = try runServe(
            "{\"id\":\"v2\",\"version\":\"0.2\",\"op\":\"run\",\"params\":{}}\n" ++
                "{\"id\":\"u1\",\"version\":\"0.1\",\"op\":\"explode\",\"params\":{}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "SAY-WIRE-001"));
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"v2\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"u1\"") != null);
    }
    // Missing/invalid fields -> 001.
    {
        const r = try runServe(
            "{\"version\":\"0.1\",\"op\":\"run\",\"params\":{}}\n" ++
                "{\"id\":\"x\",\"version\":\"0.1\",\"op\":\"run\"}\n" ++
                "{\"id\":\"x\",\"version\":\"0.1\",\"op\":\"run\",\"params\":[],\"extra\":true}\n" ++
                "{\"id\":\"9bad\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, r.out, "SAY-WIRE-001"));
    }
    // CRLF line endings and a final line without a newline.
    {
        const r = try runServe(
            "{\"id\":\"crlf\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\r\n" ++
                "{\"id\":\"last\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(u8, 0), r.code);
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "SAY-WIRE-003"));
    }
}

test "wire W1: oversized line is rejected and the stream resynchronizes" {
    const alloc = std.testing.allocator;
    var input: std.ArrayList(u8) = .empty;
    defer input.deinit(alloc);
    try input.appendNTimes(alloc, 'a', max_line_bytes + 16);
    try input.appendSlice(alloc, "\n{\"id\":\"ok-1\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\n");
    const r = try runServe(input.items);
    defer alloc.free(r.out);
    try std.testing.expectEqual(@as(u8, 0), r.code);
    try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-002") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"ok-1\"") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "\n"));
}

const hello_doc =
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"hello-world\"," ++
    "\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
    "\"value\":{\"kind\":\"text_literal\",\"id\":\"op-000002\",\"value\":\"Hello, World!\",\"result_type\":\"text\"}}]}";

test "wire W2: validate exposes ok and diagnostics" {
    {
        const r = try runServe(
            "{\"id\":\"v1\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{\"document\":" ++ hello_doc ++ "}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(u8, 0), r.code);
        try std.testing.expectEqualStrings(
            "{\"id\":\"v1\",\"status\":\"ok\"}\n",
            r.out,
        );
    }
    {
        const r = try runServe(
            "{\"id\":\"v2\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{\"document\":{}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"v2\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-VAL-006") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"phase\":\"validate\"") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.out, "\n"));
    }
    // Closed params and object requirement.
    {
        const r = try runServe(
            "{\"id\":\"v3\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{}}\n" ++
                "{\"id\":\"v4\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{\"document\":[]}}\n" ++
                "{\"id\":\"v5\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{\"document\":{},\"extra\":1}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(usize, 3), std.mem.count(u8, r.out, "SAY-WIRE-001"));
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"v5\"") != null);
    }
}

test "wire W2: run document returns host envelope with usage and limits" {
    // ok
    {
        const r = try runServe(
            "{\"id\":\"r1\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++ "}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"r1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"ok\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"output\":\"Hello, World!\\n\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"usage\":{\"steps\":2,") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.out, "\n"));
    }
    // Limit lowered to 1 step -> limit_exceeded, exact kind, partial output.
    {
        const r = try runServe(
            "{\"id\":\"r2\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++
                ",\"limits\":{\"steps\":1}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"limit_exceeded\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"limit_kind\":\"steps\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"steps\":2") != null);
    }
    // Limit above the server maximum is rejected, never clamped; null keeps max.
    {
        const r = try runServe(
            "{\"id\":\"r3\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++
                ",\"limits\":{\"steps\":1000001}}}\n" ++
                "{\"id\":\"r4\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++
                ",\"limits\":{\"steps\":null}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"r3\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-001") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"r4\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"ok\"") != null);
    }
    // Invalid document -> diagnostics envelope with empty output/zero usage.
    {
        const r = try runServe(
            "{\"id\":\"r5\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":{}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-VAL-006") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"output\":\"\"") != null);
    }
    // Wrong stdin type, unknown params field, bad limits shape/type/field.
    {
        const r = try runServe(
            "{\"id\":\"r6\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++ ",\"stdin\":1}}\n" ++
                "{\"id\":\"r7\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++ ",\"bogus\":1}}\n" ++
                "{\"id\":\"r8\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++ ",\"limits\":{\"steps\":-1}}}\n" ++
                "{\"id\":\"r9\",\"version\":\"0.1\",\"op\":\"run\",\"params\":{\"document\":" ++ hello_doc ++ ",\"limits\":{\"nope\":1}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expectEqual(@as(usize, 4), std.mem.count(u8, r.out, "SAY-WIRE-001"));
    }
}

test "wire W2: run_source covers ok, trap, limit, diagnostics, and optimized rejection" {
    const req_ok =
        "{\"id\":\"s1\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say \\\"hi\\\"\\n\"}}\n";
    const req_opt_false =
        "{\"id\":\"s2\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say 1\\n\",\"optimized\":false}}\n";
    const req_opt_true =
        "{\"id\":\"s3\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say 1\\n\",\"optimized\":true}}\n";
    const r_ok = try runServe(req_ok ++ req_opt_false ++ req_opt_true);
    defer std.testing.allocator.free(r_ok.out);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "\"id\":\"s1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "\"output\":\"hi\\n\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "\"id\":\"s2\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "\"status\":\"ok\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "\"id\":\"s3\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, r_ok.out, "SAY-WIRE-001") != null);

    // Trap with exact §8 kind name and span, then a later request still works.
    {
        const r = try runServe(
            "{\"id\":\"t1\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say 5 / 0\\n\"}}\n" ++ req_ok,
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"runtime_error\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"kind\":\"DivisionByZero\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"span\":{\"line\":1,") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"s1\"") != null);
    }
    // Limit.
    {
        const r = try runServe(
            "{\"id\":\"l1\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say \\\"hi\\\"\\n\",\"limits\":{\"steps\":1}}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"limit_exceeded\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"limit_kind\":\"steps\"") != null);
    }
    // Check-phase diagnostics.
    {
        const r = try runServe(
            "{\"id\":\"d1\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say missing\\n\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-SEM-005") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"phase\":\"check\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"output\":\"\"") != null);
    }
    // Parse-phase diagnostics, and parse diagnostics do not reach check.
    {
        const r = try runServe(
            "{\"id\":\"d2\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say\\n\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-PARSE-009") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"phase\":\"parse\"") != null);
    }
}

test "wire W2: export and explain over source" {
    // export ok with default program_id and optional ids.
    {
        const r = try runServe(
            "{\"id\":\"e1\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{\"source\":\"say 1\\n\"}}\n" ++
                "{\"id\":\"e2\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{\"source\":\"say 1\\n\",\"program_id\":\"calc\",\"source_id\":\"main.say\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"e1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"ok\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"document\":{") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"format\":\"say-agent-ir\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"program_id\":\"say-program\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"program_id\":\"calc\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"source_id\":\"main.say\"") != null);
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "\n"));
    }
    // export diagnostics and invalid params.
    {
        const r = try runServe(
            "{\"id\":\"e3\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{\"source\":\"say 1 +\\n\"}}\n" ++
                "{\"id\":\"e4\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{\"source\":\"say 1\\n\",\"program_id\":\"9bad\"}}\n" ++
                "{\"id\":\"e5\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{\"source\":\"say 1\\n\",\"source_id\":\"\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"e3\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"phase\":\"parse\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"e4\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"e5\"") != null);
        try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "SAY-WIRE-001"));
    }
    // explain report fields flatten into the envelope, compact single line.
    {
        const r = try runServe(
            "{\"id\":\"x1\",\"version\":\"0.1\",\"op\":\"explain\",\"params\":{\"source\":\"say 40 + 2\\n\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"x1\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"ok\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"instructions_before\":") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"instructions_after\":") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"records\":[") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "TFOLD-01") != null);
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, r.out, "\n"));
    }
    // explain diagnostics.
    {
        const r = try runServe(
            "{\"id\":\"x2\",\"version\":\"0.1\",\"op\":\"explain\",\"params\":{\"source\":\"let x be true\\nset x to false\\n\"}}\n",
        );
        defer std.testing.allocator.free(r.out);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "\"status\":\"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-SEM-007") != null);
    }
}
