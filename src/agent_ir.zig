//! Agent IR documents: strict JSON parsing and structural schema
//! decoding (Milestone 3, parser slice).
//!
//! Implements the transport rules of design §2 (duplicate keys and lone
//! surrogates rejected, decoded strings always valid scalar sequences),
//! the document limits of §10, and the closed v0.1 schema of
//! `docs/agent-ir/schema-v0.1.schema.json` (envelope, kinds, field sets,
//! identifier patterns, literal forms — design §§3–6). Semantic
//! validation to Typed HIR (uniqueness, scope, `result_type`
//! recomputation, control rules) is the next M3 slice; see
//! `gates-decision-record.md` for the exact split. The format remains
//! experimental at version `0.1` until the `1.0` criteria at M3 exit.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const Span = source.Span;

/// Validator diagnostic codes (`SAY-VAL-###` catalogue, drafted at M3
/// under overview §9). Codes are stable and never reused.
pub const ValDiagCode = enum {
    invalid_utf8,
    duplicate_key,
    lone_surrogate,
    invalid_json,
    limit_exceeded,
    schema_violation,

    pub fn asStr(self: ValDiagCode) []const u8 {
        return switch (self) {
            .invalid_utf8 => "SAY-VAL-001",
            .duplicate_key => "SAY-VAL-002",
            .lone_surrogate => "SAY-VAL-003",
            .invalid_json => "SAY-VAL-004",
            .limit_exceeded => "SAY-VAL-005",
            .schema_violation => "SAY-VAL-006",
        };
    }
};

pub const ValDiagnostic = struct {
    code: ValDiagCode,
    span: Span,
    message: []const u8,
};

/// Document-level limits (design §10 profile, adopted at G1).
pub const DocumentLimits = struct {
    max_bytes: usize = 1024 * 1024,
    max_operations: usize = 20_000,
    /// Hard JSON nesting cap for the parser (stack safety). The
    /// semantic document nesting limit (256) is enforced by the
    /// validator slice over block/expression nesting.
    max_json_depth: usize = 512,
    max_text_literal_bytes: usize = 64 * 1024,
    max_text_literals_total_bytes: usize = 1024 * 1024,
};

pub const AgentType = enum { integer, boolean, text, unit };

pub const AgentBinaryOp = enum {
    add,
    sub,
    mul,
    div,
    mod,
    eq,
    ne,
    lt,
    le,
    gt,
    ge,
    logic_and,
    logic_or,
};

pub const AgentUnaryOp = enum { negate, logical_not };

pub const AgentExpr = struct {
    id: []const u8,
    span: ?Span,
    declared_result_type: AgentType,
    kind: Kind,

    pub const Kind = union(enum) {
        integer_literal: struct { value: []const u8 },
        text_literal: struct { value: []const u8 },
        boolean_literal: struct { value: bool },
        variable: struct { symbol: []const u8 },
        call: struct { function: []const u8, args: []AgentExpr },
        binary: struct {
            operator: AgentBinaryOp,
            left: *AgentExpr,
            right: *AgentExpr,
        },
        unary: struct { operator: AgentUnaryOp, operand: *AgentExpr },
        read_text: struct {},
    };
};

pub const AgentStmt = struct {
    id: []const u8,
    span: ?Span,
    kind: Kind,

    pub const Kind = union(enum) {
        let_stmt: struct {
            name: []const u8,
            symbol: []const u8,
            mutable: bool,
            declared_type: ?AgentType,
            value: AgentExpr,
        },
        set_stmt: struct { symbol: []const u8, value: AgentExpr },
        say: struct { value: AgentExpr },
        expression_statement: struct { value: AgentExpr },
        if_stmt: struct {
            condition: AgentExpr,
            then_body: []AgentStmt,
            else_body: []AgentStmt,
        },
        while_stmt: struct { condition: AgentExpr, body: []AgentStmt },
        repeat_stmt: struct { count: AgentExpr, body: []AgentStmt },
        return_stmt: struct { value: AgentExpr },
        stop_stmt: struct {},
        break_stmt: struct {},
        continue_stmt: struct {},
    };
};

pub const AgentParam = struct {
    symbol: []const u8,
    name: []const u8,
    ty: AgentType,
};

pub const AgentFunction = struct {
    id: []const u8,
    name: []const u8,
    params: []AgentParam,
    result_type: AgentType,
    body: []AgentStmt,
};

pub const AgentDocument = struct {
    arena: std.heap.ArenaAllocator,
    program_id: []const u8,
    source_id: ?[]const u8,
    functions: []AgentFunction,
    entry: []AgentStmt,

    pub fn deinit(self: *AgentDocument) void {
        self.arena.deinit();
    }
};

pub const ParseOutcome = struct {
    document: ?AgentDocument,
    diagnostics: std.ArrayList(ValDiagnostic) = .empty,

    pub fn deinit(self: *ParseOutcome, allocator: Allocator) void {
        if (self.document) |*doc| doc.deinit();
        self.diagnostics.deinit(allocator);
    }

    pub fn hasErrors(self: *const ParseOutcome) bool {
        return self.diagnostics.items.len > 0;
    }
};

// ---------------------------------------------------------------------------
// Strict JSON DOM parser (design §2).

const JsonValue = struct {
    span: Span,
    kind: Kind,

    const Kind = union(enum) {
        null_value: struct {},
        boolean: bool,
        number: []const u8,
        string: []const u8,
        array: []JsonValue,
        object: []Entry,
    };

    const Entry = struct {
        key: []const u8,
        key_span: Span,
        value: *JsonValue,
    };
};

const ParseError = error{ InvalidDocument, OutOfMemory };

const JsonParser = struct {
    src: []const u8,
    pos: usize = 0,
    line: u32 = 1,
    column: u32 = 1,
    arena: Allocator,
    gpa: Allocator,
    limits: DocumentLimits,
    diagnostics: *std.ArrayList(ValDiagnostic),

    fn curSpan(self: *const JsonParser, start_pos: usize, start_line: u32, start_col: u32) Span {
        return .{
            .start = start_pos,
            .end = self.pos,
            .line = start_line,
            .column = start_col,
            .end_line = self.line,
            .end_column = self.column,
        };
    }

    fn fail(self: *JsonParser, code: ValDiagCode, span: Span, message: []const u8) ParseError {
        self.diagnostics.append(self.gpa, .{ .code = code, .span = span, .message = message }) catch
            return error.OutOfMemory;
        return error.InvalidDocument;
    }

    fn peek(self: *const JsonParser) ?u8 {
        if (self.pos >= self.src.len) return null;
        return self.src[self.pos];
    }

    fn advanceByte(self: *JsonParser) void {
        if (self.pos >= self.src.len) return;
        const byte = self.src[self.pos];
        if (byte == '\n') {
            self.pos += 1;
            self.line += 1;
            self.column = 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            self.pos += @min(len, self.src.len - self.pos);
            self.column += 1;
        }
    }

    fn skipWs(self: *JsonParser) void {
        while (self.peek()) |byte| {
            if (byte == ' ' or byte == '\t' or byte == '\n' or byte == '\r') {
                self.advanceByte();
            } else break;
        }
    }

    fn parseHex4(self: *JsonParser, str_start: usize, str_line: u32, str_col: u32) ParseError!u21 {
        var value: u21 = 0;
        for (0..4) |_| {
            const byte = self.peek() orelse
                return self.fail(.invalid_json, self.curSpan(str_start, str_line, str_col), "unterminated unicode escape in string");
            const digit = std.ascii.toLower(byte);
            const valid = (digit >= '0' and digit <= '9') or (digit >= 'a' and digit <= 'f');
            if (!valid) {
                return self.fail(.invalid_json, self.curSpan(str_start, str_line, str_col), "invalid hex digit in unicode escape");
            }
            const d: u21 = if (digit <= '9') digit - '0' else digit - 'a' + 10;
            value = value * 16 + d;
            self.advanceByte();
        }
        return value;
    }

    fn appendScalar(self: *JsonParser, decoded: *std.ArrayList(u8), scalar: u21, str_start: usize, str_line: u32, str_col: u32) ParseError!void {
        var buf: [4]u8 = undefined;
        const len = std.unicode.utf8Encode(scalar, &buf) catch
            return self.fail(.lone_surrogate, self.curSpan(str_start, str_line, str_col), "unicode escape is not a valid scalar value");
        decoded.appendSlice(self.arena, buf[0..len]) catch return error.OutOfMemory;
    }

    fn parseString(self: *JsonParser) ParseError!struct { value: []u8, span: Span } {
        const start_pos = self.pos;
        const start_line = self.line;
        const start_col = self.column;
        // Caller guarantees peek() == '"'.
        self.advanceByte();
        var decoded: std.ArrayList(u8) = .empty;
        errdefer decoded.deinit(self.arena);
        while (true) {
            const byte = self.peek() orelse
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "unterminated string");
            if (byte == '"') {
                self.advanceByte();
                break;
            }
            if (byte == '\\') {
                self.advanceByte();
                const esc = self.peek() orelse
                    return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "unterminated escape in string");
                switch (esc) {
                    '"' => {
                        try decoded.append(self.arena, '"');
                        self.advanceByte();
                    },
                    '\\' => {
                        try decoded.append(self.arena, '\\');
                        self.advanceByte();
                    },
                    '/' => {
                        try decoded.append(self.arena, '/');
                        self.advanceByte();
                    },
                    'b' => {
                        try decoded.append(self.arena, 0x08);
                        self.advanceByte();
                    },
                    'f' => {
                        try decoded.append(self.arena, 0x0C);
                        self.advanceByte();
                    },
                    'n' => {
                        try decoded.append(self.arena, '\n');
                        self.advanceByte();
                    },
                    'r' => {
                        try decoded.append(self.arena, '\r');
                        self.advanceByte();
                    },
                    't' => {
                        try decoded.append(self.arena, '\t');
                        self.advanceByte();
                    },
                    'u' => {
                        self.advanceByte();
                        const first = try self.parseHex4(start_pos, start_line, start_col);
                        if (first >= 0xD800 and first <= 0xDBFF) {
                            // High surrogate: must be followed by \uDC00-\uDFFF.
                            if (self.peek() != '\\') {
                                return self.fail(.lone_surrogate, self.curSpan(start_pos, start_line, start_col), "lone high surrogate in string escape");
                            }
                            self.advanceByte();
                            if (self.peek() != 'u') {
                                return self.fail(.lone_surrogate, self.curSpan(start_pos, start_line, start_col), "lone high surrogate in string escape");
                            }
                            self.advanceByte();
                            const second = try self.parseHex4(start_pos, start_line, start_col);
                            if (second < 0xDC00 or second > 0xDFFF) {
                                return self.fail(.lone_surrogate, self.curSpan(start_pos, start_line, start_col), "high surrogate not followed by a low surrogate");
                            }
                            const scalar: u21 = 0x10000 + ((first - 0xD800) << 10) + (second - 0xDC00);
                            try self.appendScalar(&decoded, scalar, start_pos, start_line, start_col);
                        } else if (first >= 0xDC00 and first <= 0xDFFF) {
                            return self.fail(.lone_surrogate, self.curSpan(start_pos, start_line, start_col), "lone low surrogate in string escape");
                        } else {
                            try self.appendScalar(&decoded, first, start_pos, start_line, start_col);
                        }
                    },
                    else => return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid escape sequence in string"),
                }
                continue;
            }
            if (byte < 0x20) {
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "unescaped control character in string");
            }
            const len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            const end = @min(self.pos + len, self.src.len);
            try decoded.appendSlice(self.arena, self.src[self.pos..end]);
            self.advanceByte();
        }
        const owned = try decoded.toOwnedSlice(self.arena);
        return .{ .value = owned, .span = self.curSpan(start_pos, start_line, start_col) };
    }

    fn parseNumber(self: *JsonParser) ParseError![]const u8 {
        const start_pos = self.pos;
        const start_line = self.line;
        const start_col = self.column;
        if (self.peek() == '-') self.advanceByte();
        const first = self.peek() orelse
            return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number");
        if (first == '0') {
            self.advanceByte();
        } else if (first >= '1' and first <= '9') {
            while (self.peek()) |b| {
                if (b < '0' or b > '9') break;
                self.advanceByte();
            }
        } else {
            return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number");
        }
        if (self.peek() == '.') {
            self.advanceByte();
            const frac_start = self.peek() orelse
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number fraction");
            if (frac_start < '0' or frac_start > '9') {
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number fraction");
            }
            while (self.peek()) |b| {
                if (b < '0' or b > '9') break;
                self.advanceByte();
            }
        }
        if (self.peek()) |b| {
            if (b == 'e' or b == 'E') {
                self.advanceByte();
                if (self.peek() == '+' or self.peek() == '-') self.advanceByte();
                const exp_first = self.peek() orelse
                    return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number exponent");
                if (exp_first < '0' or exp_first > '9') {
                    return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid number exponent");
                }
                while (self.peek()) |b2| {
                    if (b2 < '0' or b2 > '9') break;
                    self.advanceByte();
                }
            }
        }
        return self.src[start_pos..self.pos];
    }

    fn expectLiteral(self: *JsonParser, literal: []const u8) ParseError!void {
        const start_pos = self.pos;
        const start_line = self.line;
        const start_col = self.column;
        for (literal) |expected| {
            if (self.peek() != expected) {
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "invalid literal");
            }
            self.advanceByte();
        }
    }

    fn parseValue(self: *JsonParser, depth: usize) ParseError!*JsonValue {
        if (depth > self.limits.max_json_depth) {
            const span = Span{
                .start = self.pos,
                .end = self.pos,
                .line = self.line,
                .column = self.column,
                .end_line = self.line,
                .end_column = self.column,
            };
            return self.fail(.limit_exceeded, span, "JSON nesting exceeds the document depth limit");
        }
        self.skipWs();
        const start_pos = self.pos;
        const start_line = self.line;
        const start_col = self.column;
        const first = self.peek() orelse
            return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "unexpected end of input");
        const value = try self.arena.create(JsonValue);
        switch (first) {
            '{' => {
                self.advanceByte();
                var entries: std.ArrayList(JsonValue.Entry) = .empty;
                errdefer entries.deinit(self.arena);
                self.skipWs();
                if (self.peek() == '}') {
                    self.advanceByte();
                } else {
                    while (true) {
                        self.skipWs();
                        if (self.peek() != '"') {
                            return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "expected an object key string");
                        }
                        const key = try self.parseString();
                        for (entries.items) |existing| {
                            if (std.mem.eql(u8, existing.key, key.value)) {
                                return self.fail(.duplicate_key, key.span, "duplicate object key");
                            }
                        }
                        self.skipWs();
                        if (self.peek() != ':') {
                            return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "expected ':' after object key");
                        }
                        self.advanceByte();
                        const entry_value = try self.parseValue(depth + 1);
                        try entries.append(self.arena, .{ .key = key.value, .key_span = key.span, .value = entry_value });
                        self.skipWs();
                        if (self.peek() == ',') {
                            self.advanceByte();
                            continue;
                        }
                        if (self.peek() == '}') {
                            self.advanceByte();
                            break;
                        }
                        return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "expected ',' or '}' in object");
                    }
                }
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .object = try entries.toOwnedSlice(self.arena) },
                };
            },
            '[' => {
                self.advanceByte();
                var items: std.ArrayList(JsonValue) = .empty;
                errdefer items.deinit(self.arena);
                self.skipWs();
                if (self.peek() == ']') {
                    self.advanceByte();
                } else {
                    while (true) {
                        const item = try self.parseValue(depth + 1);
                        try items.append(self.arena, item.*);
                        self.skipWs();
                        if (self.peek() == ',') {
                            self.advanceByte();
                            continue;
                        }
                        if (self.peek() == ']') {
                            self.advanceByte();
                            break;
                        }
                        return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "expected ',' or ']' in array");
                    }
                }
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .array = try items.toOwnedSlice(self.arena) },
                };
            },
            '"' => {
                const parsed_string = try self.parseString();
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .string = parsed_string.value },
                };
            },
            't' => {
                try self.expectLiteral("true");
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .boolean = true },
                };
            },
            'f' => {
                try self.expectLiteral("false");
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .boolean = false },
                };
            },
            'n' => {
                try self.expectLiteral("null");
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .null_value = .{} },
                };
            },
            '-', '0'...'9' => {
                const lexeme = try self.parseNumber();
                value.* = .{
                    .span = self.curSpan(start_pos, start_line, start_col),
                    .kind = .{ .number = lexeme },
                };
            },
            else => {
                return self.fail(.invalid_json, self.curSpan(start_pos, start_line, start_col), "unexpected character");
            },
        }
        return value;
    }
};

fn lineColAt(src: []const u8, pos: usize) struct { line: u32, column: u32 } {
    var line: u32 = 1;
    var column: u32 = 1;
    var i: usize = 0;
    const limit = @min(pos, src.len);
    while (i < limit) {
        const byte = src[i];
        if (byte == '\n') {
            line += 1;
            column = 1;
            i += 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(byte) catch 1;
            i += @min(len, limit - i);
            column += 1;
        }
    }
    return .{ .line = line, .column = column };
}

// ---------------------------------------------------------------------------
// Structural decoder against the closed v0.1 schema (G1 artefacts).

const Decoder = struct {
    arena: Allocator,
    gpa: Allocator,
    limits: DocumentLimits,
    diagnostics: *std.ArrayList(ValDiagnostic),
    operations: usize = 0,
    text_total: usize = 0,

    fn fail(self: *Decoder, code: ValDiagCode, span: Span, message: []const u8) Allocator.Error!?void {
        try self.diagnostics.append(self.gpa, .{ .code = code, .span = span, .message = message });
        return null;
    }

    fn countOperation(self: *Decoder, span: Span) Allocator.Error!bool {
        self.operations += 1;
        if (self.operations > self.limits.max_operations) {
            _ = try self.fail(.limit_exceeded, span, "document exceeds the total operations limit");
            return false;
        }
        return true;
    }

    fn asObject(self: *Decoder, value: *const JsonValue) Allocator.Error!?[]JsonValue.Entry {
        if (value.kind != .object) {
            _ = try self.fail(.schema_violation, value.span, "expected an object");
            return null;
        }
        return value.kind.object;
    }

    fn field(entries: []JsonValue.Entry, name: []const u8) ?*JsonValue {
        for (entries) |*entry| {
            if (std.mem.eql(u8, entry.key, name)) return entry.value;
        }
        return null;
    }

    fn checkClosed(self: *Decoder, entries: []JsonValue.Entry, allowed: []const []const u8) Allocator.Error!bool {
        for (entries) |entry| {
            var found = false;
            for (allowed) |name| {
                if (std.mem.eql(u8, entry.key, name)) {
                    found = true;
                    break;
                }
            }
            if (!found) {
                _ = try self.fail(.schema_violation, entry.key_span, "unknown field is not allowed by the closed v0.1 schema");
                return false;
            }
        }
        return true;
    }

    fn requiredField(self: *Decoder, entries: []JsonValue.Entry, name: []const u8, owner_span: Span) Allocator.Error!?*JsonValue {
        if (field(entries, name)) |value| return value;
        _ = try self.fail(.schema_violation, owner_span, "missing required field");
        return null;
    }

    fn asString(self: *Decoder, value: *const JsonValue, what: []const u8) Allocator.Error!?[]const u8 {
        if (value.kind != .string) {
            _ = try self.fail(.schema_violation, value.span, what);
            return null;
        }
        return value.kind.string;
    }

    fn isId(value: []const u8) bool {
        if (value.len == 0 or value.len > 64) return false;
        if (!std.ascii.isAlphabetic(value[0])) return false;
        for (value[1..]) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') return false;
        }
        return true;
    }

    fn expectId(self: *Decoder, value: *const JsonValue, what: []const u8) Allocator.Error!?[]const u8 {
        const text = (try self.asString(value, what)) orelse return null;
        if (!isId(text)) {
            _ = try self.fail(.schema_violation, value.span, what);
            return null;
        }
        return text;
    }

    fn isName(value: []const u8) bool {
        if (value.len == 0) return false;
        if (!std.ascii.isAlphabetic(value[0]) and value[0] != '_') return false;
        for (value) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
        }
        return true;
    }

    fn isReservedWord(value: []const u8) bool {
        const reserved = [_][]const u8{
            "and",       "as",      "be",    "boolean", "break",   "continue",
            "define",    "else",    "false", "if",      "integer", "is",
            "let",       "mutable", "not",   "or",      "read",    "repeat",
            "returning", "say",     "set",   "stop",    "text",    "times",
            "to",        "true",    "while", "with",
        };
        for (reserved) |word| {
            if (std.mem.eql(u8, value, word)) return true;
        }
        return false;
    }

    fn expectName(self: *Decoder, value: *const JsonValue, what: []const u8) Allocator.Error!?[]const u8 {
        const text = (try self.asString(value, what)) orelse return null;
        if (!isName(text) or isReservedWord(text)) {
            _ = try self.fail(.schema_violation, value.span, what);
            return null;
        }
        return text;
    }

    fn expectTypeName(self: *Decoder, value: *const JsonValue, allow_unit: bool, what: []const u8) Allocator.Error!?AgentType {
        const text = (try self.asString(value, what)) orelse return null;
        if (std.mem.eql(u8, text, "integer")) return .integer;
        if (std.mem.eql(u8, text, "boolean")) return .boolean;
        if (std.mem.eql(u8, text, "text")) return .text;
        if (allow_unit and std.mem.eql(u8, text, "unit")) return .unit;
        _ = try self.fail(.schema_violation, value.span, what);
        return null;
    }

    fn decodeSpan(self: *Decoder, value: *const JsonValue) Allocator.Error!?Span {
        const entries = (try self.asObject(value)) orelse return null;
        if (!try self.checkClosed(entries, &.{
            "source_id", "line", "column", "end_line", "end_column", "byte_offset", "byte_end",
        })) return null;
        const source_id_value = (try self.requiredField(entries, "source_id", value.span)) orelse return null;
        const source_id = (try self.asString(source_id_value, "span source_id must be a non-empty string")) orelse return null;
        if (source_id.len == 0) {
            _ = try self.fail(.schema_violation, source_id_value.span, "span source_id must be non-empty");
            return null;
        }
        const line = (try self.expectSpanInt(entries, "line", value.span, 1)) orelse return null;
        const column = (try self.expectSpanInt(entries, "column", value.span, 1)) orelse return null;
        const end_line = (try self.expectSpanInt(entries, "end_line", value.span, 1)) orelse return null;
        const end_column = (try self.expectSpanInt(entries, "end_column", value.span, 1)) orelse return null;
        const byte_offset = (try self.expectSpanInt(entries, "byte_offset", value.span, 0)) orelse return null;
        const byte_end = (try self.expectSpanInt(entries, "byte_end", value.span, 0)) orelse return null;
        return .{
            .start = @intCast(byte_offset),
            .end = @intCast(byte_end),
            .line = @intCast(line),
            .column = @intCast(column),
            .end_line = @intCast(end_line),
            .end_column = @intCast(end_column),
        };
    }

    fn expectSpanInt(self: *Decoder, entries: []JsonValue.Entry, name: []const u8, owner_span: Span, minimum: u64) Allocator.Error!?u64 {
        const value = (try self.requiredField(entries, name, owner_span)) orelse return null;
        if (value.kind != .number) {
            _ = try self.fail(.schema_violation, value.span, "span fields must be integers");
            return null;
        }
        const lexeme = value.kind.number;
        // Integer syntax only (no fraction/exponent), non-negative
        // unless the minimum check below rejects it.
        var digits = lexeme;
        var negative = false;
        if (digits.len > 0 and digits[0] == '-') {
            negative = true;
            digits = digits[1..];
        }
        if (digits.len == 0) {
            _ = try self.fail(.schema_violation, value.span, "span fields must be integers");
            return null;
        }
        for (digits) |byte| {
            if (byte < '0' or byte > '9') {
                _ = try self.fail(.schema_violation, value.span, "span fields must be integers");
                return null;
            }
        }
        if (negative) {
            _ = try self.fail(.schema_violation, value.span, "span field is below its minimum");
            return null;
        }
        const parsed = std.fmt.parseInt(u64, digits, 10) catch {
            _ = try self.fail(.schema_violation, value.span, "span integer is out of range");
            return null;
        };
        if (parsed < minimum) {
            _ = try self.fail(.schema_violation, value.span, "span field is below its minimum");
            return null;
        }
        return parsed;
    }

    fn optionalSpan(self: *Decoder, entries: []JsonValue.Entry) Allocator.Error!?struct { present: bool, span: ?Span } {
        if (field(entries, "span")) |span_value| {
            const span = (try self.decodeSpan(span_value)) orelse return null;
            return .{ .present = true, .span = span };
        }
        return .{ .present = false, .span = null };
    }

    fn decodeStatements(self: *Decoder, value: *const JsonValue) Allocator.Error!?[]AgentStmt {
        if (value.kind != .array) {
            _ = try self.fail(.schema_violation, value.span, "expected a statement array");
            return null;
        }
        var out: std.ArrayList(AgentStmt) = .empty;
        errdefer out.deinit(self.arena);
        for (value.kind.array) |*item| {
            const stmt = (try self.decodeStatement(item)) orelse return null;
            try out.append(self.arena, stmt);
        }
        return try out.toOwnedSlice(self.arena);
    }

    fn decodeStatement(self: *Decoder, value: *const JsonValue) Allocator.Error!?AgentStmt {
        if (!try self.countOperation(value.span)) return null;
        const entries = (try self.asObject(value)) orelse return null;
        const kind_value = (try self.requiredField(entries, "kind", value.span)) orelse return null;
        const kind = (try self.asString(kind_value, "statement kind must be a string")) orelse return null;
        const id_value = (try self.requiredField(entries, "id", value.span)) orelse return null;
        const id = (try self.expectId(id_value, "statement id must match the identifier pattern")) orelse return null;
        const span_info = (try self.optionalSpan(entries)) orelse return null;
        const span = span_info.span;

        const eql = std.mem.eql;
        if (eql(u8, kind, "let")) {
            if (!try self.checkClosed(entries, &.{
                "kind", "id", "span", "name", "symbol", "mutable", "declared_type", "value",
            })) return null;
            const name_value = (try self.requiredField(entries, "name", value.span)) orelse return null;
            const name = (try self.expectName(name_value, "binding name must be a non-keyword identifier")) orelse return null;
            const symbol_value = (try self.requiredField(entries, "symbol", value.span)) orelse return null;
            const symbol = (try self.expectId(symbol_value, "symbol must match the identifier pattern")) orelse return null;
            const mutable_value = (try self.requiredField(entries, "mutable", value.span)) orelse return null;
            if (mutable_value.kind != .boolean) {
                _ = try self.fail(.schema_violation, mutable_value.span, "mutable must be a boolean");
                return null;
            }
            const declared_value = (try self.requiredField(entries, "declared_type", value.span)) orelse return null;
            var declared_type: ?AgentType = null;
            if (declared_value.kind != .null_value) {
                declared_type = (try self.expectTypeName(declared_value, false, "declared_type must be integer, boolean, text, or null")) orelse return null;
            }
            const expr_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const expr = (try self.decodeExpr(expr_value)) orelse return null;
            return .{ .id = id, .span = span, .kind = .{ .let_stmt = .{
                .name = name,
                .symbol = symbol,
                .mutable = mutable_value.kind.boolean,
                .declared_type = declared_type,
                .value = expr,
            } } };
        }
        if (eql(u8, kind, "set")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "symbol", "value" })) return null;
            const symbol_value = (try self.requiredField(entries, "symbol", value.span)) orelse return null;
            const symbol = (try self.expectId(symbol_value, "symbol must match the identifier pattern")) orelse return null;
            const expr_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const expr = (try self.decodeExpr(expr_value)) orelse return null;
            return .{ .id = id, .span = span, .kind = .{ .set_stmt = .{ .symbol = symbol, .value = expr } } };
        }
        if (eql(u8, kind, "say") or eql(u8, kind, "expression_statement")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "value" })) return null;
            const expr_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const expr = (try self.decodeExpr(expr_value)) orelse return null;
            if (eql(u8, kind, "say")) {
                return .{ .id = id, .span = span, .kind = .{ .say = .{ .value = expr } } };
            }
            return .{ .id = id, .span = span, .kind = .{ .expression_statement = .{ .value = expr } } };
        }
        if (eql(u8, kind, "if")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "condition", "then", "else" })) return null;
            const cond_value = (try self.requiredField(entries, "condition", value.span)) orelse return null;
            const condition = (try self.decodeExpr(cond_value)) orelse return null;
            const then_value = (try self.requiredField(entries, "then", value.span)) orelse return null;
            const then_body = (try self.decodeStatements(then_value)) orelse return null;
            const else_value = (try self.requiredField(entries, "else", value.span)) orelse return null;
            const else_body = (try self.decodeStatements(else_value)) orelse return null;
            return .{ .id = id, .span = span, .kind = .{ .if_stmt = .{
                .condition = condition,
                .then_body = then_body,
                .else_body = else_body,
            } } };
        }
        if (eql(u8, kind, "while") or eql(u8, kind, "repeat")) {
            if (eql(u8, kind, "while")) {
                if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "condition", "body" })) return null;
            } else {
                if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "count", "body" })) return null;
            }
            const body_value = (try self.requiredField(entries, "body", value.span)) orelse return null;
            const body = (try self.decodeStatements(body_value)) orelse return null;
            if (eql(u8, kind, "while")) {
                const cond_value = (try self.requiredField(entries, "condition", value.span)) orelse return null;
                const condition = (try self.decodeExpr(cond_value)) orelse return null;
                return .{ .id = id, .span = span, .kind = .{ .while_stmt = .{ .condition = condition, .body = body } } };
            }
            const count_value = (try self.requiredField(entries, "count", value.span)) orelse return null;
            const count = (try self.decodeExpr(count_value)) orelse return null;
            return .{ .id = id, .span = span, .kind = .{ .repeat_stmt = .{ .count = count, .body = body } } };
        }
        if (eql(u8, kind, "return")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "value" })) return null;
            const expr_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const expr = (try self.decodeExpr(expr_value)) orelse return null;
            return .{ .id = id, .span = span, .kind = .{ .return_stmt = .{ .value = expr } } };
        }
        if (eql(u8, kind, "stop") or eql(u8, kind, "break") or eql(u8, kind, "continue")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span" })) return null;
            if (eql(u8, kind, "stop")) return .{ .id = id, .span = span, .kind = .{ .stop_stmt = .{} } };
            if (eql(u8, kind, "break")) return .{ .id = id, .span = span, .kind = .{ .break_stmt = .{} } };
            return .{ .id = id, .span = span, .kind = .{ .continue_stmt = .{} } };
        }
        _ = try self.fail(.schema_violation, kind_value.span, "unknown statement kind");
        return null;
    }

    fn isCanonicalIntegerString(text: []const u8) bool {
        if (text.len == 0) return false;
        var digits = text;
        if (digits[0] == '-') {
            digits = digits[1..];
            if (digits.len == 0) return false;
            if (digits[0] == '0') return false; // "-0" rejected (§4.2.1)
        }
        if (digits.len > 1 and digits[0] == '0') return false;
        for (digits) |byte| {
            if (byte < '0' or byte > '9') return false;
        }
        return true;
    }

    fn decodeExpr(self: *Decoder, value: *const JsonValue) Allocator.Error!?AgentExpr {
        if (!try self.countOperation(value.span)) return null;
        const entries = (try self.asObject(value)) orelse return null;
        const kind_value = (try self.requiredField(entries, "kind", value.span)) orelse return null;
        const kind = (try self.asString(kind_value, "expression kind must be a string")) orelse return null;
        const id_value = (try self.requiredField(entries, "id", value.span)) orelse return null;
        const id = (try self.expectId(id_value, "expression id must match the identifier pattern")) orelse return null;
        const rt_value = (try self.requiredField(entries, "result_type", value.span)) orelse return null;
        const span_info = (try self.optionalSpan(entries)) orelse return null;
        const span = span_info.span;
        const eql = std.mem.eql;

        if (eql(u8, kind, "integer_literal")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "value", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            if (declared != .integer) {
                _ = try self.fail(.schema_violation, rt_value.span, "integer_literal result_type must be integer");
                return null;
            }
            const lit_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const lit = (try self.asString(lit_value, "integer_literal value must be a decimal string")) orelse return null;
            if (!isCanonicalIntegerString(lit)) {
                _ = try self.fail(.schema_violation, lit_value.span, "integer_literal value must match (0|-?[1-9][0-9]*)");
                return null;
            }
            return .{ .id = id, .span = span, .declared_result_type = .integer, .kind = .{ .integer_literal = .{ .value = lit } } };
        }
        if (eql(u8, kind, "text_literal")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "value", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            if (declared != .text) {
                _ = try self.fail(.schema_violation, rt_value.span, "text_literal result_type must be text");
                return null;
            }
            const lit_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            const lit = (try self.asString(lit_value, "text_literal value must be a string")) orelse return null;
            if (lit.len > self.limits.max_text_literal_bytes) {
                _ = try self.fail(.limit_exceeded, lit_value.span, "text literal exceeds the single-literal size limit");
                return null;
            }
            self.text_total += lit.len;
            if (self.text_total > self.limits.max_text_literals_total_bytes) {
                _ = try self.fail(.limit_exceeded, lit_value.span, "text literals exceed the total size limit");
                return null;
            }
            return .{ .id = id, .span = span, .declared_result_type = .text, .kind = .{ .text_literal = .{ .value = lit } } };
        }
        if (eql(u8, kind, "boolean_literal")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "value", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            if (declared != .boolean) {
                _ = try self.fail(.schema_violation, rt_value.span, "boolean_literal result_type must be boolean");
                return null;
            }
            const lit_value = (try self.requiredField(entries, "value", value.span)) orelse return null;
            if (lit_value.kind != .boolean) {
                _ = try self.fail(.schema_violation, lit_value.span, "boolean_literal value must be a boolean");
                return null;
            }
            return .{ .id = id, .span = span, .declared_result_type = .boolean, .kind = .{ .boolean_literal = .{ .value = lit_value.kind.boolean } } };
        }
        if (eql(u8, kind, "variable")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "symbol", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, false, "variable result_type must be integer, boolean, or text")) orelse return null;
            const symbol_value = (try self.requiredField(entries, "symbol", value.span)) orelse return null;
            const symbol = (try self.expectId(symbol_value, "symbol must match the identifier pattern")) orelse return null;
            return .{ .id = id, .span = span, .declared_result_type = declared, .kind = .{ .variable = .{ .symbol = symbol } } };
        }
        if (eql(u8, kind, "read_text")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            if (declared != .text) {
                _ = try self.fail(.schema_violation, rt_value.span, "read_text result_type must be text");
                return null;
            }
            return .{ .id = id, .span = span, .declared_result_type = .text, .kind = .{ .read_text = .{} } };
        }
        if (eql(u8, kind, "call")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "function", "args", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            const fn_value = (try self.requiredField(entries, "function", value.span)) orelse return null;
            const function_id = (try self.expectId(fn_value, "function must match the identifier pattern")) orelse return null;
            const args_value = (try self.requiredField(entries, "args", value.span)) orelse return null;
            if (args_value.kind != .array) {
                _ = try self.fail(.schema_violation, args_value.span, "call args must be an array");
                return null;
            }
            var args: std.ArrayList(AgentExpr) = .empty;
            errdefer args.deinit(self.arena);
            for (args_value.kind.array) |*item| {
                const arg = (try self.decodeExpr(item)) orelse return null;
                try args.append(self.arena, arg);
            }
            return .{ .id = id, .span = span, .declared_result_type = declared, .kind = .{ .call = .{
                .function = function_id,
                .args = try args.toOwnedSlice(self.arena),
            } } };
        }
        if (eql(u8, kind, "binary")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "operator", "left", "right", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, true, "result_type must be a type name")) orelse return null;
            const op_value = (try self.requiredField(entries, "operator", value.span)) orelse return null;
            const op_text = (try self.asString(op_value, "binary operator must be a string")) orelse return null;
            const op: AgentBinaryOp = blk: {
                if (eql(u8, op_text, "+")) break :blk .add;
                if (eql(u8, op_text, "-")) break :blk .sub;
                if (eql(u8, op_text, "*")) break :blk .mul;
                if (eql(u8, op_text, "/")) break :blk .div;
                if (eql(u8, op_text, "%")) break :blk .mod;
                if (eql(u8, op_text, "==")) break :blk .eq;
                if (eql(u8, op_text, "!=")) break :blk .ne;
                if (eql(u8, op_text, "<")) break :blk .lt;
                if (eql(u8, op_text, "<=")) break :blk .le;
                if (eql(u8, op_text, ">")) break :blk .gt;
                if (eql(u8, op_text, ">=")) break :blk .ge;
                if (eql(u8, op_text, "and")) break :blk .logic_and;
                if (eql(u8, op_text, "or")) break :blk .logic_or;
                _ = try self.fail(.schema_violation, op_value.span, "unknown binary operator");
                return null;
            };
            const left_value = (try self.requiredField(entries, "left", value.span)) orelse return null;
            const left = try self.arena.create(AgentExpr);
            left.* = (try self.decodeExpr(left_value)) orelse return null;
            const right_value = (try self.requiredField(entries, "right", value.span)) orelse return null;
            const right = try self.arena.create(AgentExpr);
            right.* = (try self.decodeExpr(right_value)) orelse return null;
            return .{ .id = id, .span = span, .declared_result_type = declared, .kind = .{ .binary = .{
                .operator = op,
                .left = left,
                .right = right,
            } } };
        }
        if (eql(u8, kind, "unary")) {
            if (!try self.checkClosed(entries, &.{ "kind", "id", "span", "operator", "operand", "result_type" })) return null;
            const declared = (try self.expectTypeName(rt_value, false, "unary result_type must be integer or boolean")) orelse return null;
            if (declared == .text) {
                _ = try self.fail(.schema_violation, rt_value.span, "unary result_type must be integer or boolean");
                return null;
            }
            const op_value = (try self.requiredField(entries, "operator", value.span)) orelse return null;
            const op_text = (try self.asString(op_value, "unary operator must be a string")) orelse return null;
            const op: AgentUnaryOp = blk: {
                if (eql(u8, op_text, "-")) break :blk .negate;
                if (eql(u8, op_text, "not")) break :blk .logical_not;
                _ = try self.fail(.schema_violation, op_value.span, "unknown unary operator");
                return null;
            };
            const operand_value = (try self.requiredField(entries, "operand", value.span)) orelse return null;
            const operand = try self.arena.create(AgentExpr);
            operand.* = (try self.decodeExpr(operand_value)) orelse return null;
            return .{ .id = id, .span = span, .declared_result_type = declared, .kind = .{ .unary = .{
                .operator = op,
                .operand = operand,
            } } };
        }
        _ = try self.fail(.schema_violation, kind_value.span, "unknown expression kind");
        return null;
    }

    fn decodeFunction(self: *Decoder, value: *const JsonValue) Allocator.Error!?AgentFunction {
        if (!try self.countOperation(value.span)) return null;
        const entries = (try self.asObject(value)) orelse return null;
        if (!try self.checkClosed(entries, &.{ "id", "name", "params", "result_type", "body" })) return null;
        const id_value = (try self.requiredField(entries, "id", value.span)) orelse return null;
        const id = (try self.expectId(id_value, "function id must match the identifier pattern")) orelse return null;
        const name_value = (try self.requiredField(entries, "name", value.span)) orelse return null;
        const name = (try self.expectName(name_value, "function name must be a non-keyword identifier")) orelse return null;
        const rt_value = (try self.requiredField(entries, "result_type", value.span)) orelse return null;
        const result_type = (try self.expectTypeName(rt_value, true, "function result_type must be a type name")) orelse return null;
        const params_value = (try self.requiredField(entries, "params", value.span)) orelse return null;
        if (params_value.kind != .array) {
            _ = try self.fail(.schema_violation, params_value.span, "function params must be an array");
            return null;
        }
        var params: std.ArrayList(AgentParam) = .empty;
        errdefer params.deinit(self.arena);
        for (params_value.kind.array) |*item| {
            const param_entries = (try self.asObject(item)) orelse return null;
            if (!try self.checkClosed(param_entries, &.{ "symbol", "name", "type" })) return null;
            const symbol_value = (try self.requiredField(param_entries, "symbol", item.span)) orelse return null;
            const symbol = (try self.expectId(symbol_value, "parameter symbol must match the identifier pattern")) orelse return null;
            const pname_value = (try self.requiredField(param_entries, "name", item.span)) orelse return null;
            const pname = (try self.expectName(pname_value, "parameter name must be a non-keyword identifier")) orelse return null;
            const type_value = (try self.requiredField(param_entries, "type", item.span)) orelse return null;
            const ptype = (try self.expectTypeName(type_value, false, "parameter type must be integer, boolean, or text")) orelse return null;
            try params.append(self.arena, .{ .symbol = symbol, .name = pname, .ty = ptype });
        }
        const body_value = (try self.requiredField(entries, "body", value.span)) orelse return null;
        const body = (try self.decodeStatements(body_value)) orelse return null;
        return .{
            .id = id,
            .name = name,
            .params = try params.toOwnedSlice(self.arena),
            .result_type = result_type,
            .body = body,
        };
    }

    fn decodeDocument(self: *Decoder, root: *const JsonValue) Allocator.Error!?AgentDocument {
        const entries = (try self.asObject(root)) orelse return null;
        if (!try self.checkClosed(entries, &.{
            "format", "version", "program_id", "source_id", "functions", "entry",
        })) return null;
        const format_value = (try self.requiredField(entries, "format", root.span)) orelse return null;
        const format = (try self.asString(format_value, "format must be the string \"say-agent-ir\"")) orelse return null;
        if (!std.mem.eql(u8, format, "say-agent-ir")) {
            _ = try self.fail(.schema_violation, format_value.span, "format must be \"say-agent-ir\"");
            return null;
        }
        const version_value = (try self.requiredField(entries, "version", root.span)) orelse return null;
        const version = (try self.asString(version_value, "version must be the string \"0.1\"")) orelse return null;
        if (!std.mem.eql(u8, version, "0.1")) {
            _ = try self.fail(.schema_violation, version_value.span, "unsupported Agent IR version (only \"0.1\" is supported)");
            return null;
        }
        const program_value = (try self.requiredField(entries, "program_id", root.span)) orelse return null;
        const program_id = (try self.expectId(program_value, "program_id must match the identifier pattern")) orelse return null;
        var source_id: ?[]const u8 = null;
        if (field(entries, "source_id")) |source_value| {
            const text = (try self.asString(source_value, "source_id must be a string")) orelse return null;
            if (text.len == 0) {
                _ = try self.fail(.schema_violation, source_value.span, "source_id must be non-empty");
                return null;
            }
            source_id = text;
        }
        const functions_value = (try self.requiredField(entries, "functions", root.span)) orelse return null;
        if (functions_value.kind != .array) {
            _ = try self.fail(.schema_violation, functions_value.span, "functions must be an array");
            return null;
        }
        var functions: std.ArrayList(AgentFunction) = .empty;
        errdefer functions.deinit(self.arena);
        for (functions_value.kind.array) |*item| {
            const func = (try self.decodeFunction(item)) orelse return null;
            try functions.append(self.arena, func);
        }
        const entry_value = (try self.requiredField(entries, "entry", root.span)) orelse return null;
        const entry = (try self.decodeStatements(entry_value)) orelse return null;
        return .{
            .arena = undefined, // replaced by caller with the real arena
            .program_id = program_id,
            .source_id = source_id,
            .functions = try functions.toOwnedSlice(self.arena),
            .entry = entry,
        };
    }
};

/// Parses and structurally validates an Agent IR document.
///
/// On success the returned document borrows decoded strings owned by
/// its arena (the JSON DOM shares the same arena). On failure the
/// document is `null` and `diagnostics` holds the first violation.
pub fn parseDocument(allocator: Allocator, input: []const u8) !ParseOutcome {
    return try parseDocumentWithLimits(allocator, input, .{});
}

pub fn parseDocumentWithLimits(allocator: Allocator, input: []const u8, limits: DocumentLimits) !ParseOutcome {
    var diagnostics: std.ArrayList(ValDiagnostic) = .empty;
    errdefer diagnostics.deinit(allocator);

    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    if (input.len > limits.max_bytes) {
        const loc = lineColAt(input, @min(input.len, limits.max_bytes));
        try diagnostics.append(allocator, .{
            .code = .limit_exceeded,
            .span = .{
                .start = limits.max_bytes,
                .end = limits.max_bytes,
                .line = loc.line,
                .column = loc.column,
                .end_line = loc.line,
                .end_column = loc.column,
            },
            .message = "document exceeds the maximum size limit",
        });
        arena.deinit();
        return .{ .document = null, .diagnostics = diagnostics };
    }

    if (findInvalidUtf8(input)) |bad| {
        const loc = lineColAt(input, bad);
        try diagnostics.append(allocator, .{
            .code = .invalid_utf8,
            .span = .{
                .start = bad,
                .end = @min(bad + 1, input.len),
                .line = loc.line,
                .column = loc.column,
                .end_line = loc.line,
                .end_column = loc.column + 1,
            },
            .message = "document is not valid UTF-8",
        });
        arena.deinit();
        return .{ .document = null, .diagnostics = diagnostics };
    }

    var parser = JsonParser{
        .src = input,
        .arena = arena_alloc,
        .gpa = allocator,
        .limits = limits,
        .diagnostics = &diagnostics,
    };
    const root_opt = parser.parseValue(0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidDocument => null,
    };
    const root = root_opt orelse {
        arena.deinit();
        return .{ .document = null, .diagnostics = diagnostics };
    };
    parser.skipWs();
    if (parser.pos < input.len) {
        try diagnostics.append(allocator, .{
            .code = .invalid_json,
            .span = .{
                .start = parser.pos,
                .end = parser.pos + 1,
                .line = parser.line,
                .column = parser.column,
                .end_line = parser.line,
                .end_column = parser.column + 1,
            },
            .message = "trailing data after the JSON document",
        });
        arena.deinit();
        return .{ .document = null, .diagnostics = diagnostics };
    }

    var decoder = Decoder{
        .arena = arena_alloc,
        .gpa = allocator,
        .limits = limits,
        .diagnostics = &diagnostics,
    };
    const decoded = try decoder.decodeDocument(root);
    if (decoded == null) {
        arena.deinit();
        return .{ .document = null, .diagnostics = diagnostics };
    }
    var document = decoded.?;
    document.arena = arena;
    return .{ .document = document, .diagnostics = diagnostics };
}

fn findInvalidUtf8(src: []const u8) ?usize {
    var i: usize = 0;
    while (i < src.len) {
        const len = std.unicode.utf8ByteSequenceLength(src[i]) catch return i;
        if (i + len > src.len) return i;
        _ = std.unicode.utf8Decode(src[i .. i + len]) catch return i;
        i += len;
    }
    return null;
}

// ---------------------------------------------------------------------------
// Tests: design §11 documents decode cleanly; strict-JSON rejections
// (duplicate keys, lone surrogates, trailing data, limits); closed-schema
// structural rejections. Semantic validation is the next M3 slice.

fn expectCleanDoc(src: []const u8) !ParseOutcome {
    var outcome = try parseDocument(std.testing.allocator, src);
    if (outcome.diagnostics.items.len != 0) {
        for (outcome.diagnostics.items) |diag| {
            std.debug.print("unexpected diagnostic {s} at {d}:{d}: {s}\n", .{ diag.code.asStr(), diag.span.line, diag.span.column, diag.message });
        }
        outcome.deinit(std.testing.allocator);
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(outcome.document != null);
    return outcome;
}

fn expectValCode(src: []const u8, code: ValDiagCode) !void {
    var outcome = try parseDocument(std.testing.allocator, src);
    defer outcome.deinit(std.testing.allocator);
    try std.testing.expect(outcome.document == null);
    for (outcome.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected diagnostic {s} for input starting: {s}\n", .{ code.asStr(), src[0..@min(src.len, 80)] });
    return error.TestUnexpectedResult;
}

const hello_doc =
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"hello-world\"," ++
    "\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
    "\"value\":{\"kind\":\"text_literal\",\"id\":\"op-000002\",\"value\":\"Hello, World!\",\"result_type\":\"text\"}}]}";

test "design §3/§11.1 hello document decodes" {
    var outcome = try expectCleanDoc(hello_doc);
    defer outcome.deinit(std.testing.allocator);
    const doc = outcome.document.?;
    try std.testing.expectEqualStrings("hello-world", doc.program_id);
    try std.testing.expectEqual(@as(usize, 0), doc.functions.len);
    try std.testing.expectEqual(@as(usize, 1), doc.entry.len);
    try std.testing.expectEqualStrings("Hello, World!", doc.entry[0].kind.say.value.kind.text_literal.value);
    try std.testing.expectEqual(AgentType.text, doc.entry[0].kind.say.value.declared_result_type);
}

test "function document with params, call, and span decodes" {
    const src =
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"greet\",\"functions\":[" ++
        "{\"id\":\"fn-greet\",\"name\":\"greet\",\"params\":[{\"symbol\":\"p-name\",\"name\":\"name\",\"type\":\"text\"}]," ++
        "\"result_type\":\"text\",\"body\":[{\"kind\":\"return\",\"id\":\"op-000010\"," ++
        "\"value\":{\"kind\":\"binary\",\"id\":\"op-000011\",\"operator\":\"+\"," ++
        "\"left\":{\"kind\":\"text_literal\",\"id\":\"op-000012\",\"value\":\"Hello, \",\"result_type\":\"text\"}," ++
        "\"right\":{\"kind\":\"variable\",\"id\":\"op-000013\",\"symbol\":\"p-name\",\"result_type\":\"text\"}," ++
        "\"result_type\":\"text\"}}]}]," ++
        "\"entry\":[{\"kind\":\"expression_statement\",\"id\":\"op-000001\"," ++
        "\"span\":{\"source_id\":\"main.say\",\"line\":12,\"column\":1,\"end_line\":12,\"end_column\":16,\"byte_offset\":120,\"byte_end\":135}," ++
        "\"value\":{\"kind\":\"call\",\"id\":\"op-000002\",\"function\":\"fn-greet\"," ++
        "\"args\":[{\"kind\":\"text_literal\",\"id\":\"op-000003\",\"value\":\"Ada\",\"result_type\":\"text\"}],\"result_type\":\"text\"}}]}";
    var outcome = try expectCleanDoc(src);
    defer outcome.deinit(std.testing.allocator);
    const doc = outcome.document.?;
    try std.testing.expectEqual(@as(usize, 1), doc.functions.len);
    try std.testing.expectEqualStrings("greet", doc.functions[0].name);
    try std.testing.expectEqual(AgentType.text, doc.functions[0].params[0].ty);
    const span = doc.entry[0].span.?;
    try std.testing.expectEqual(@as(usize, 120), span.start);
    try std.testing.expectEqual(@as(u32, 12), span.line);
}

test "control-flow documents decode (if/while/repeat shapes)" {
    const src =
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"ctl\",\"functions\":[],\"entry\":[" ++
        "{\"kind\":\"if\",\"id\":\"op-1\",\"condition\":{\"kind\":\"boolean_literal\",\"id\":\"op-2\",\"value\":true,\"result_type\":\"boolean\"}," ++
        "\"then\":[{\"kind\":\"stop\",\"id\":\"op-3\"}],\"else\":[]}]}";
    var outcome = try expectCleanDoc(src);
    defer outcome.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), outcome.document.?.entry[0].kind.if_stmt.else_body.len);
}

test "strict JSON rejections: duplicate keys, surrogates, trailing data, UTF-8" {
    try expectValCode("{\"a\":1,\"a\":2}", .duplicate_key);
    // Lone high surrogate inside an otherwise shaped document string:
    const surrogate_doc =
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
        "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"\\uD800\",\"result_type\":\"text\"}}]}";
    try expectValCode(surrogate_doc, .lone_surrogate);
    const low_doc =
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
        "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"\\uDC00\",\"result_type\":\"text\"}}]}";
    try expectValCode(low_doc, .lone_surrogate);
    try expectValCode(hello_doc ++ " x", .invalid_json);
    try expectValCode("{\"format\": \"say-agent-ir\"", .invalid_json);
    const bad_utf8 = hello_doc ++ "\xFF";
    try expectValCode(bad_utf8, .invalid_utf8);
}

test "closed-schema rejections: fields, kinds, patterns, literals, versions" {
    // Unknown top-level field:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[],\"extra\":1}",
        .schema_violation,
    );
    // Unsupported version:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.2\",\"program_id\":\"p\",\"functions\":[],\"entry\":[]}",
        .schema_violation,
    );
    // Bad program_id pattern:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"0bad\",\"functions\":[],\"entry\":[]}",
        .schema_violation,
    );
    // Unknown statement kind:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"explode\",\"id\":\"op-1\"}]}",
        .schema_violation,
    );
    // Missing required value on say:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\"}]}",
        .schema_violation,
    );
    // Non-canonical integer strings:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"01\",\"result_type\":\"integer\"}}]}",
        .schema_violation,
    );
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"-0\",\"result_type\":\"integer\"}}]}",
        .schema_violation,
    );
    // result_type lie on a literal kind:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"x\",\"result_type\":\"integer\"}}]}",
        .schema_violation,
    );
    // Unknown binary operator:
    try expectValCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"binary\",\"id\":\"op-2\",\"operator\":\"xor\",\"left\":{\"kind\":\"integer_literal\",\"id\":\"op-3\",\"value\":\"1\",\"result_type\":\"integer\"},\"right\":{\"kind\":\"integer_literal\",\"id\":\"op-4\",\"value\":\"2\",\"result_type\":\"integer\"},\"result_type\":\"integer\"}}]}",
        .schema_violation,
    );
}

test "document limits: size, operation count, text sizes, JSON depth" {
    // Size: one byte over 1 MiB.
    const big = try std.testing.allocator.alloc(u8, 1024 * 1024 + 1);
    defer std.testing.allocator.free(big);
    @memset(big, 'a');
    try expectValCode(big, .limit_exceeded);

    // Operations: 20,001 compact stop statements stay under 1 MiB.
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    try buf.appendSlice(std.testing.allocator, "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[");
    for (0..20_001) |i| {
        if (i != 0) try buf.append(std.testing.allocator, ',');
        try buf.appendSlice(std.testing.allocator, "{\"kind\":\"stop\",\"id\":\"op-1\"}");
    }
    try buf.appendSlice(std.testing.allocator, "]}");
    try expectValCode(buf.items, .limit_exceeded);

    // Single text literal over 64 KiB (decoded bytes).
    var big_text: std.ArrayList(u8) = .empty;
    defer big_text.deinit(std.testing.allocator);
    try big_text.appendSlice(std.testing.allocator, "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"");
    try big_text.appendNTimes(std.testing.allocator, 'a', 64 * 1024 + 1);
    try big_text.appendSlice(std.testing.allocator, "\",\"result_type\":\"text\"}}]}");
    try expectValCode(big_text.items, .limit_exceeded);

    // JSON nesting beyond the parser depth cap: diagnostic, not a crash.
    var deep: std.ArrayList(u8) = .empty;
    defer deep.deinit(std.testing.allocator);
    try deep.appendNTimes(std.testing.allocator, '[', 600);
    try deep.appendNTimes(std.testing.allocator, ']', 600);
    try expectValCode(deep.items, .limit_exceeded);
}

test "seeded mutations of a valid document never crash the parser/decoder" {
    const alphabet = "abc01\"{}[],:.-+e \\uD8";
    var state: u64 = 0x9E37_79B9_7F4A_7C15;
    const nextRand = struct {
        fn f(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.f;
    for (0..300) |iter| {
        var buf: [512]u8 = undefined;
        @memcpy(buf[0..hello_doc.len], hello_doc);
        var len = hello_doc.len;
        const mutations = nextRand(&state) % 4;
        for (0..mutations) |_| {
            if (len == 0) break;
            const pos: usize = @intCast(nextRand(&state) % @as(u64, @intCast(len)));
            buf[pos] = alphabet[@intCast(nextRand(&state) % alphabet.len)];
        }
        if (iter % 3 == 0) {
            len = @intCast(nextRand(&state) % @as(u64, @intCast(len + 1)));
        }
        var outcome = try parseDocument(std.testing.allocator, buf[0..len]);
        defer outcome.deinit(std.testing.allocator);
        for (outcome.diagnostics.items) |diag| {
            try std.testing.expect(diag.span.start <= diag.span.end);
            try std.testing.expect(diag.span.end <= len);
        }
    }
}
