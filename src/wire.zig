//! Wire protocol, slice W1: JSON Lines over stdio (`say serve`).
//!
//! Decision: `docs/agent-ir/wire-api-decision.md`. One request object
//! per line, one flushed response line per request, sequential
//! processing. This slice implements the serve loop, line framing
//! (4 MiB cap with discard-to-newline resynchronization, blank-line
//! skipping, trailing-CR tolerance, EOF termination), and envelope
//! validation (closed fields, id/version/op/params checks) with a
//! dispatch skeleton: known operations answer `SAY-WIRE-003` until
//! W2 wires them to `say.host`. Protocol errors never kill the loop;
//! only stdout write failures and allocation failures end it early.

const std = @import("std");
const Allocator = std.mem.Allocator;
const agent_ir = @import("agent_ir.zig");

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

/// Handles one request line and returns the response line (owned).
pub fn handleLine(alloc: Allocator, line: []const u8) ![]u8 {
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

    // W1 dispatch skeleton: operations are wired to say.host in W2;
    // `compile` stays unsupported per the decision record.
    return try errorResponse(alloc, echo_id, .unsupported_operation, "operation not supported by this server version");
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
pub fn serve(alloc: Allocator, reader: *std.Io.Reader, out_w: *std.Io.Writer) !u8 {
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
                const resp = try handleLine(alloc, buf.items);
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
    const code = try serve(std.testing.allocator, &reader, &writer.writer);
    return .{ .code = code, .out = try writer.toOwnedSlice() };
}

test "wire W1: envelope validation and skeleton dispatch transcript" {
    // Blank line skipped; valid validate request -> 003 with id echo.
    {
        const r = try runServe(
            "\n{\"id\":\"req-1\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{}}\n",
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
            "{\"id\":\"crlf\",\"version\":\"0.1\",\"op\":\"explain\",\"params\":{}}\r\n" ++
                "{\"id\":\"last\",\"version\":\"0.1\",\"op\":\"export\",\"params\":{}}",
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
    try input.appendSlice(alloc, "\n{\"id\":\"ok-1\",\"version\":\"0.1\",\"op\":\"validate\",\"params\":{}}\n");
    const r = try runServe(input.items);
    defer alloc.free(r.out);
    try std.testing.expectEqual(@as(u8, 0), r.code);
    try std.testing.expect(std.mem.indexOf(u8, r.out, "SAY-WIRE-002") != null);
    try std.testing.expect(std.mem.indexOf(u8, r.out, "\"id\":\"ok-1\"") != null);
    try std.testing.expectEqual(@as(usize, 2), std.mem.count(u8, r.out, "\n"));
}
