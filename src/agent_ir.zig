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
    duplicate_identifier,
    duplicate_function_name,
    binding_name_matches_function,
    undeclared_symbol,
    undeclared_function,
    redeclaration_in_same_scope,
    assignment_to_immutable,
    type_mismatch,
    operand_type_mismatch,
    argument_count_mismatch,
    argument_type_mismatch,
    result_type_mismatch,
    return_outside_function,
    return_in_procedure,
    return_type_mismatch,
    function_may_fall_off_end,
    break_outside_loop,
    continue_outside_loop,
    unreachable_statement,
    procedure_used_as_value,
    expression_statement_not_call,
    integer_literal_out_of_range,
    span_inconsistent,

    pub fn asStr(self: ValDiagCode) []const u8 {
        return switch (self) {
            .invalid_utf8 => "SAY-VAL-001",
            .duplicate_key => "SAY-VAL-002",
            .lone_surrogate => "SAY-VAL-003",
            .invalid_json => "SAY-VAL-004",
            .limit_exceeded => "SAY-VAL-005",
            .schema_violation => "SAY-VAL-006",
            .duplicate_identifier => "SAY-VAL-007",
            .duplicate_function_name => "SAY-VAL-008",
            .binding_name_matches_function => "SAY-VAL-009",
            .undeclared_symbol => "SAY-VAL-010",
            .undeclared_function => "SAY-VAL-011",
            .redeclaration_in_same_scope => "SAY-VAL-012",
            .assignment_to_immutable => "SAY-VAL-013",
            .type_mismatch => "SAY-VAL-014",
            .operand_type_mismatch => "SAY-VAL-015",
            .argument_count_mismatch => "SAY-VAL-016",
            .argument_type_mismatch => "SAY-VAL-017",
            .result_type_mismatch => "SAY-VAL-018",
            .return_outside_function => "SAY-VAL-019",
            .return_in_procedure => "SAY-VAL-020",
            .return_type_mismatch => "SAY-VAL-021",
            .function_may_fall_off_end => "SAY-VAL-022",
            .break_outside_loop => "SAY-VAL-023",
            .continue_outside_loop => "SAY-VAL-024",
            .unreachable_statement => "SAY-VAL-025",
            .procedure_used_as_value => "SAY-VAL-026",
            .expression_statement_not_call => "SAY-VAL-027",
            .integer_literal_out_of_range => "SAY-VAL-028",
            .span_inconsistent => "SAY-VAL-029",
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

pub const JsonValue = struct {
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        null_value: struct {},
        boolean: bool,
        number: []const u8,
        string: []const u8,
        array: []JsonValue,
        object: []Entry,
    };

    pub const Entry = struct {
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

    pub fn isId(value: []const u8) bool {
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

pub const JsonParseOutcome = struct {
    arena: std.heap.ArenaAllocator,
    value: ?*JsonValue = null,
    valid: bool = false,

    pub fn deinit(self: *JsonParseOutcome) void {
        self.arena.deinit();
    }
};

/// Strict JSON parsing with the same rules as document parsing
/// (invalid UTF-8, duplicate keys, lone surrogates, depth limit,
/// trailing data) for protocol lines such as wire requests. The
/// size/text limits are raised to the 4 MiB wire line cap; document
/// count limits do not apply to a bare JSON value.
pub fn parseJsonStrict(allocator: Allocator, input: []const u8) !JsonParseOutcome {
    var outcome = JsonParseOutcome{ .arena = std.heap.ArenaAllocator.init(allocator) };
    errdefer outcome.deinit();
    const arena_alloc = outcome.arena.allocator();

    if (findInvalidUtf8(input) != null) return outcome;

    var diagnostics: std.ArrayList(ValDiagnostic) = .empty;
    defer diagnostics.deinit(allocator);
    var parser = JsonParser{
        .src = input,
        .arena = arena_alloc,
        .gpa = allocator,
        .limits = .{
            .max_bytes = 4 * 1024 * 1024,
            .max_text_literal_bytes = 4 * 1024 * 1024,
            .max_text_literals_total_bytes = 4 * 1024 * 1024,
        },
        .diagnostics = &diagnostics,
    };
    outcome.value = parser.parseValue(0) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidDocument => null,
    };
    if (outcome.value == null) return outcome;
    parser.skipWs();
    if (parser.pos < input.len) {
        outcome.value = null;
        return outcome;
    }
    outcome.valid = true;
    return outcome;
}

/// The §5 identifier rule (1–64 chars; leading letter; then
/// letters, digits, `_`, or `-`), shared with the wire protocol's
/// correlation-id validation.
pub fn isValidId(value: []const u8) bool {
    return Decoder.isId(value);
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
// ---------------------------------------------------------------------------
// Semantic validator: AgentDocument → Typed HIR (design §8).
//
// Enforces exactly the rules the source checker enforces (design §8.1:
// the duplication is deliberate so neither front door can become a
// loophole into the other's semantics), plus the document-only rules:
// identifier uniqueness, `result_type` recomputation against every
// declared type, the range of integer strings, span internal
// consistency, and the semantic nesting-depth limit (256). On any
// diagnostic there is no HIR, mirroring the source checker.

const eval = @import("eval.zig");
const check = @import("check.zig");
const syntax = @import("syntax.zig");

/// Caller-id correspondence for lossless re-export (G2): operation ids
/// in validator traversal order (functions in array order, each body
/// pre-order, then entry statements), symbol ids indexed by internal
/// HIR symbol id, and function ids indexed by function index. All
/// slices live in the HIR arena owned by the import outcome.
pub const ExportMap = struct {
    op_ids: []const []const u8,
    symbol_ids: []const []const u8,
    function_ids: []const []const u8,
};

pub const ImportOutcome = struct {
    hir: ?check.HirProgram,
    diagnostics: std.ArrayList(ValDiagnostic) = .empty,
    export_map: ?ExportMap = null,

    pub fn deinit(self: *ImportOutcome, allocator: Allocator) void {
        if (self.hir) |*program| program.deinit();
        self.diagnostics.deinit(allocator);
    }

    pub fn hasErrors(self: *const ImportOutcome) bool {
        return self.diagnostics.items.len > 0;
    }
};

const zero_span: Span = .{
    .start = 0,
    .end = 0,
    .line = 0,
    .column = 0,
    .end_line = 0,
    .end_column = 0,
};

fn hirTypeOf(agent_type: AgentType) check.HirType {
    return switch (agent_type) {
        .integer => .integer,
        .boolean => .boolean,
        .text => .text,
        .unit => .unit,
    };
}

const VSymbol = struct {
    internal_id: u32,
    ty: check.HirType,
    mutable: bool,
};

const VScope = struct {
    by_symbol: std.StringHashMap(VSymbol),
    names: std.StringHashMap(void),
    is_function_boundary: bool,
};

const VFuncSig = struct {
    return_type: AgentType,
    param_types: []AgentType,
};

const Validator = struct {
    gpa: Allocator,
    arena: Allocator,
    diagnostics: *std.ArrayList(ValDiagnostic),
    doc: *const AgentDocument,
    functions_by_id: std.StringHashMap(usize),
    functions_by_name: std.StringHashMap(usize),
    sigs: std.ArrayList(VFuncSig),
    seen_op_ids: std.StringHashMap(void),
    seen_symbols_global: std.StringHashMap(void),
    scopes: std.ArrayList(VScope),
    next_symbol: u32 = 0,
    current_return_type: ?AgentType = null,
    loop_depth: usize = 0,
    op_ids: std.ArrayList([]const u8),
    symbol_ids: std.ArrayList([]const u8),

    fn addDiag(self: *Validator, code: ValDiagCode, span: Span, message: []const u8) Allocator.Error!void {
        try self.diagnostics.append(self.gpa, .{ .code = code, .span = span, .message = message });
    }

    fn stmtSpan(stmt: *const AgentStmt) Span {
        return stmt.span orelse zero_span;
    }

    fn exprSpan(expr: *const AgentExpr) Span {
        return expr.span orelse zero_span;
    }

    fn recordOpId(self: *Validator, id: []const u8, span: Span) Allocator.Error!bool {
        if (self.seen_op_ids.contains(id)) {
            try self.addDiag(.duplicate_identifier, span, "duplicate operation id");
            return false;
        }
        try self.seen_op_ids.put(id, {});
        try self.op_ids.append(self.arena, id);
        return true;
    }

    fn checkSpanConsistency(self: *Validator, span: Span) Allocator.Error!void {
        const bad = span.end < span.start or
            span.end_line < span.line or
            (span.end_line == span.line and span.end_column < span.column);
        if (bad) {
            try self.addDiag(.span_inconsistent, span, "span positions are internally inconsistent");
        }
    }

    fn pushScope(self: *Validator, is_boundary: bool) Allocator.Error!void {
        try self.scopes.append(self.arena, .{
            .by_symbol = std.StringHashMap(VSymbol).init(self.arena),
            .names = std.StringHashMap(void).init(self.arena),
            .is_function_boundary = is_boundary,
        });
    }

    fn popScope(self: *Validator) void {
        self.scopes.shrinkRetainingCapacity(self.scopes.items.len - 1);
    }

    fn currentScope(self: *Validator) *VScope {
        return &self.scopes.items[self.scopes.items.len - 1];
    }

    fn lookupSymbol(self: *const Validator, symbol: []const u8) ?VSymbol {
        var index = self.scopes.items.len;
        while (index > 0) {
            index -= 1;
            const scope = self.scopes.items[index];
            if (scope.by_symbol.get(symbol)) |info| return info;
            if (scope.is_function_boundary) break;
        }
        return null;
    }

    /// Declares a binding after the name/symbol checks. Returns the
    /// internal symbol id, or null (diagnostics already recorded).
    fn declareBinding(
        self: *Validator,
        caller_symbol: []const u8,
        name: []const u8,
        ty: check.HirType,
        mutable: bool,
        span: Span,
    ) Allocator.Error!?u32 {
        if (self.seen_symbols_global.contains(caller_symbol)) {
            try self.addDiag(.duplicate_identifier, span, "duplicate symbol id");
            return null;
        }
        if (self.functions_by_name.contains(name)) {
            try self.addDiag(.binding_name_matches_function, span, "variable name matches a defined function");
            return null;
        }
        if (self.currentScope().names.contains(name)) {
            try self.addDiag(.redeclaration_in_same_scope, span, "redeclaration of a name in the same scope");
            return null;
        }
        try self.seen_symbols_global.put(caller_symbol, {});
        try self.currentScope().names.put(name, {});
        const id = self.next_symbol;
        self.next_symbol += 1;
        try self.symbol_ids.append(self.arena, caller_symbol);
        try self.currentScope().by_symbol.put(caller_symbol, .{
            .internal_id = id,
            .ty = ty,
            .mutable = mutable,
        });
        return id;
    }

    fn definitelyExitsBlock(stmts: []const AgentStmt) bool {
        for (stmts) |*stmt| {
            if (definitelyExitsStmt(stmt)) return true;
        }
        return false;
    }

    fn definitelyExitsStmt(stmt: *const AgentStmt) bool {
        return switch (stmt.kind) {
            .return_stmt, .stop_stmt => true,
            .if_stmt => |v| v.else_body.len > 0 and
                definitelyExitsBlock(v.then_body) and
                definitelyExitsBlock(v.else_body),
            else => false,
        };
    }

    fn newHirExpr(self: *Validator, ty: check.HirType, span: Span, kind: check.HirExpr.Kind) Allocator.Error!*check.HirExpr {
        const expr = try self.arena.create(check.HirExpr);
        expr.* = .{ .ty = ty, .span = span, .kind = kind };
        return expr;
    }

    fn collectSignatures(self: *Validator) Allocator.Error!void {
        var seen_function_ids: std.StringHashMap(void) = std.StringHashMap(void).init(self.arena);
        for (self.doc.functions, 0..) |func, index| {
            if (seen_function_ids.contains(func.id)) {
                try self.addDiag(.duplicate_identifier, zero_span, "duplicate function id");
            } else {
                try seen_function_ids.put(func.id, {});
                try self.functions_by_id.put(func.id, index);
            }
            if (self.functions_by_name.contains(func.name)) {
                try self.addDiag(.duplicate_function_name, zero_span, "duplicate function name");
            } else {
                try self.functions_by_name.put(func.name, index);
            }
            var param_types: std.ArrayList(AgentType) = .empty;
            for (func.params) |param| try param_types.append(self.arena, param.ty);
            try self.sigs.append(self.arena, .{
                .return_type = func.result_type,
                .param_types = try param_types.toOwnedSlice(self.arena),
            });
        }
    }

    fn validateFunction(self: *Validator, func: AgentFunction) Allocator.Error!check.HirFunc {
        const saved_return = self.current_return_type;
        const saved_loops = self.loop_depth;
        defer self.current_return_type = saved_return;
        defer self.loop_depth = saved_loops;
        self.current_return_type = func.result_type;
        self.loop_depth = 0;

        try self.pushScope(true);
        defer self.popScope();

        var params: std.ArrayList(check.HirParam) = .empty;
        errdefer params.deinit(self.arena);
        for (func.params) |param| {
            const internal = try self.declareBinding(param.symbol, param.name, hirTypeOf(param.ty), false, zero_span);
            try params.append(self.arena, .{
                .symbol = internal orelse 0,
                .name = param.name,
                .ty = hirTypeOf(param.ty),
                .span = zero_span,
            });
        }

        const body = try self.validateStmtList(func.body, 1);
        if (func.result_type != .unit and !definitelyExitsBlock(func.body)) {
            try self.addDiag(.function_may_fall_off_end, zero_span, "function with a non-unit result type may fall off the end of its body");
        }
        return .{
            .name = func.name,
            .name_span = zero_span,
            .params = try params.toOwnedSlice(self.arena),
            .return_type = hirTypeOf(func.result_type),
            .body = body,
            .span = zero_span,
        };
    }

    fn validateStmtList(self: *Validator, stmts: []const AgentStmt, depth: usize) Allocator.Error![]check.HirStmt {
        var out: std.ArrayList(check.HirStmt) = .empty;
        errdefer out.deinit(self.arena);
        if (depth > 256) {
            const span = if (stmts.len > 0) stmtSpan(&stmts[0]) else zero_span;
            try self.addDiag(.limit_exceeded, span, "document nesting exceeds the depth limit");
            return try out.toOwnedSlice(self.arena);
        }
        var exited = false;
        for (stmts) |*stmt| {
            if (exited) {
                try self.addDiag(.unreachable_statement, stmtSpan(stmt), "unreachable statement after a definitely-exiting statement");
            }
            if (try self.validateStmt(stmt, depth)) |hir_stmt| {
                try out.append(self.arena, hir_stmt);
            }
            if (!exited and definitelyExitsStmt(stmt)) exited = true;
        }
        return try out.toOwnedSlice(self.arena);
    }

    fn validateStmt(self: *Validator, stmt: *const AgentStmt, depth: usize) Allocator.Error!?check.HirStmt {
        if (stmt.span) |span| try self.checkSpanConsistency(span);
        _ = try self.recordOpId(stmt.id, stmtSpan(stmt));
        switch (stmt.kind) {
            .let_stmt => |*v| {
                const value = (try self.validateExpr(&v.value, depth + 1, false)) orelse return null;
                const resolved_ty: check.HirType = if (v.declared_type) |declared| hirTypeOf(declared) else value.ty;
                if (v.declared_type != null and value.ty != resolved_ty) {
                    try self.addDiag(.type_mismatch, value.span, "initializer type does not match the declared type");
                    return null;
                }
                const internal = (try self.declareBinding(v.symbol, v.name, resolved_ty, v.mutable, stmtSpan(stmt))) orelse return null;
                return .{ .let_binding = .{
                    .symbol = internal,
                    .mutable = v.mutable,
                    .name = v.name,
                    .ty = resolved_ty,
                    .value = value,
                    .span = stmtSpan(stmt),
                } };
            },
            .set_stmt => |*v| {
                const info = self.lookupSymbol(v.symbol) orelse {
                    try self.addDiag(.undeclared_symbol, stmtSpan(stmt), "assignment to an undeclared symbol");
                    return null;
                };
                if (!info.mutable) {
                    try self.addDiag(.assignment_to_immutable, stmtSpan(stmt), "assignment to an immutable binding");
                    return null;
                }
                const value = (try self.validateExpr(&v.value, depth + 1, false)) orelse return null;
                if (value.ty != info.ty) {
                    try self.addDiag(.type_mismatch, value.span, "assigned value type does not match the binding type");
                    return null;
                }
                return .{ .set = .{
                    .symbol = info.internal_id,
                    .name = v.symbol,
                    .value = value,
                    .span = stmtSpan(stmt),
                } };
            },
            .say => |*v| {
                const value = (try self.validateExpr(&v.value, depth + 1, false)) orelse return null;
                if (value.ty == .unit) {
                    try self.addDiag(.type_mismatch, value.span, "'say' cannot print a unit value");
                    return null;
                }
                return .{ .say = .{ .value = value, .span = stmtSpan(stmt) } };
            },
            .expression_statement => |*v| {
                if (v.value.kind != .call) {
                    try self.addDiag(.expression_statement_not_call, stmtSpan(stmt), "expression_statement value must be a call");
                    _ = try self.validateExpr(&v.value, depth + 1, false);
                    return null;
                }
                const call = (try self.validateExpr(&v.value, depth + 1, true)) orelse return null;
                return .{ .call_stmt = .{ .call = call, .span = stmtSpan(stmt) } };
            },
            .if_stmt => |*v| {
                const condition = (try self.validateExpr(&v.condition, depth + 1, false)) orelse return null;
                if (condition.ty != .boolean) {
                    try self.addDiag(.type_mismatch, condition.span, "'if' condition must be boolean");
                    return null;
                }
                try self.pushScope(false);
                const then_body = try self.validateStmtList(v.then_body, depth + 1);
                self.popScope();
                try self.pushScope(false);
                const else_body = try self.validateStmtList(v.else_body, depth + 1);
                self.popScope();
                return .{ .if_stmt = .{
                    .condition = condition,
                    .then_body = then_body,
                    .else_body = else_body,
                    .span = stmtSpan(stmt),
                } };
            },
            .while_stmt => |*v| {
                const condition = (try self.validateExpr(&v.condition, depth + 1, false)) orelse return null;
                if (condition.ty != .boolean) {
                    try self.addDiag(.type_mismatch, condition.span, "'while' condition must be boolean");
                    return null;
                }
                self.loop_depth += 1;
                defer self.loop_depth -= 1;
                try self.pushScope(false);
                const body = try self.validateStmtList(v.body, depth + 1);
                self.popScope();
                return .{ .while_stmt = .{ .condition = condition, .body = body, .span = stmtSpan(stmt) } };
            },
            .repeat_stmt => |*v| {
                const count = (try self.validateExpr(&v.count, depth + 1, false)) orelse return null;
                if (count.ty != .integer) {
                    try self.addDiag(.type_mismatch, count.span, "'repeat' count must be integer");
                    return null;
                }
                self.loop_depth += 1;
                defer self.loop_depth -= 1;
                try self.pushScope(false);
                const body = try self.validateStmtList(v.body, depth + 1);
                self.popScope();
                return .{ .repeat_stmt = .{ .count = count, .body = body, .span = stmtSpan(stmt) } };
            },
            .return_stmt => |*v| {
                const value = (try self.validateExpr(&v.value, depth + 1, false)) orelse return null;
                const return_type = self.current_return_type orelse {
                    try self.addDiag(.return_outside_function, stmtSpan(stmt), "'return' outside a function");
                    return null;
                };
                if (return_type == .unit) {
                    try self.addDiag(.return_in_procedure, stmtSpan(stmt), "'return' in a procedure with unit result type");
                    return null;
                }
                if (value.ty != hirTypeOf(return_type)) {
                    try self.addDiag(.return_type_mismatch, value.span, "return value type does not match the function result type");
                    return null;
                }
                return .{ .return_stmt = .{ .value = value, .span = stmtSpan(stmt) } };
            },
            .stop_stmt => return .{ .stop_stmt = .{ .span = stmtSpan(stmt) } },
            .break_stmt => {
                if (self.loop_depth == 0) {
                    try self.addDiag(.break_outside_loop, stmtSpan(stmt), "'break' outside a loop body");
                    return null;
                }
                return .{ .break_stmt = .{ .span = stmtSpan(stmt) } };
            },
            .continue_stmt => {
                if (self.loop_depth == 0) {
                    try self.addDiag(.continue_outside_loop, stmtSpan(stmt), "'continue' outside a loop body");
                    return null;
                }
                return .{ .continue_stmt = .{ .span = stmtSpan(stmt) } };
            },
        }
    }

    fn checkDeclared(self: *Validator, expr: *const AgentExpr, recomputed: check.HirType) Allocator.Error!bool {
        if (hirTypeOf(expr.declared_result_type) != recomputed) {
            try self.addDiag(.result_type_mismatch, exprSpan(expr), "declared result_type does not match the recomputed type");
            return false;
        }
        return true;
    }

    fn validateExpr(self: *Validator, expr: *const AgentExpr, depth: usize, allow_unit: bool) Allocator.Error!?*check.HirExpr {
        if (expr.span) |span| try self.checkSpanConsistency(span);
        _ = try self.recordOpId(expr.id, exprSpan(expr));
        if (depth > 256) {
            try self.addDiag(.limit_exceeded, exprSpan(expr), "document nesting exceeds the depth limit");
            return null;
        }
        switch (expr.kind) {
            .integer_literal => |v| {
                const parsed = std.fmt.parseInt(i64, v.value, 10) catch {
                    try self.addDiag(.integer_literal_out_of_range, exprSpan(expr), "integer literal is outside the signed 64-bit range");
                    return null;
                };
                if (!try self.checkDeclared(expr, .integer)) return null;
                return try self.newHirExpr(.integer, exprSpan(expr), .{ .integer = .{ .value = parsed } });
            },
            .text_literal => |v| {
                if (!try self.checkDeclared(expr, .text)) return null;
                return try self.newHirExpr(.text, exprSpan(expr), .{ .text = .{ .value = v.value } });
            },
            .boolean_literal => |v| {
                if (!try self.checkDeclared(expr, .boolean)) return null;
                return try self.newHirExpr(.boolean, exprSpan(expr), .{ .boolean = .{ .value = v.value } });
            },
            .variable => |v| {
                const info = self.lookupSymbol(v.symbol) orelse {
                    try self.addDiag(.undeclared_symbol, exprSpan(expr), "reference to an undeclared or out-of-scope symbol");
                    return null;
                };
                if (!try self.checkDeclared(expr, info.ty)) return null;
                return try self.newHirExpr(info.ty, exprSpan(expr), .{ .name = .{
                    .symbol = info.internal_id,
                    .name = v.symbol,
                } });
            },
            .read_text => {
                if (!try self.checkDeclared(expr, .text)) return null;
                return try self.newHirExpr(.text, exprSpan(expr), .{ .read_text = .{} });
            },
            .call => |v| {
                const func_index = self.functions_by_id.get(v.function) orelse {
                    for (v.args) |*arg| _ = try self.validateExpr(arg, depth + 1, false);
                    try self.addDiag(.undeclared_function, exprSpan(expr), "call to an undeclared function id");
                    return null;
                };
                const sig = self.sigs.items[func_index];
                var hir_args: std.ArrayList(*check.HirExpr) = .empty;
                errdefer hir_args.deinit(self.arena);
                var any_bad = false;
                for (v.args) |*arg| {
                    if (try self.validateExpr(arg, depth + 1, false)) |hir_arg| {
                        try hir_args.append(self.arena, hir_arg);
                    } else {
                        any_bad = true;
                    }
                }
                if (any_bad) return null;
                if (sig.return_type == .unit and !allow_unit) {
                    try self.addDiag(.procedure_used_as_value, exprSpan(expr), "procedure (unit) call used as a value");
                    return null;
                }
                if (v.args.len != sig.param_types.len) {
                    try self.addDiag(.argument_count_mismatch, exprSpan(expr), "argument count does not match the function definition");
                    return null;
                }
                const owned_args = try hir_args.toOwnedSlice(self.arena);
                for (owned_args, sig.param_types) |hir_arg, expected| {
                    if (hir_arg.ty != hirTypeOf(expected)) {
                        try self.addDiag(.argument_type_mismatch, hir_arg.span, "argument type does not match the parameter type");
                        return null;
                    }
                }
                if (!try self.checkDeclared(expr, hirTypeOf(sig.return_type))) return null;
                return try self.newHirExpr(hirTypeOf(sig.return_type), exprSpan(expr), .{ .call = .{
                    .function = func_index,
                    .callee = v.function,
                    .args = owned_args,
                } });
            },
            .binary => |v| {
                const left = (try self.validateExpr(v.left, depth + 1, false)) orelse return null;
                const right = (try self.validateExpr(v.right, depth + 1, false)) orelse return null;
                const recomputed: ?check.HirType = switch (v.operator) {
                    .add => blk: {
                        if (left.ty == .integer and right.ty == .integer) break :blk .integer;
                        if (left.ty == .text and right.ty == .text) break :blk .text;
                        break :blk null;
                    },
                    .sub, .mul, .div, .mod => blk: {
                        if (left.ty == .integer and right.ty == .integer) break :blk .integer;
                        break :blk null;
                    },
                    .eq, .ne => blk: {
                        if (left.ty == right.ty and left.ty != .unit) break :blk .boolean;
                        break :blk null;
                    },
                    .lt, .gt, .le, .ge => blk: {
                        const ok = (left.ty == .integer and right.ty == .integer) or
                            (left.ty == .text and right.ty == .text);
                        if (ok) break :blk .boolean;
                        break :blk null;
                    },
                    .logic_and, .logic_or => blk: {
                        if (left.ty == .boolean and right.ty == .boolean) break :blk .boolean;
                        break :blk null;
                    },
                };
                const result_type = recomputed orelse {
                    try self.addDiag(.operand_type_mismatch, exprSpan(expr), "binary operand types do not match the operator");
                    return null;
                };
                if (!try self.checkDeclared(expr, result_type)) return null;
                const hir_op: syntax.BinaryOp = switch (v.operator) {
                    .add => .add,
                    .sub => .sub,
                    .mul => .mul,
                    .div => .div,
                    .mod => .mod,
                    .eq => .eq,
                    .ne => .ne,
                    .lt => .lt,
                    .le => .le,
                    .gt => .gt,
                    .ge => .ge,
                    .logic_and => .logic_and,
                    .logic_or => .logic_or,
                };
                return try self.newHirExpr(result_type, exprSpan(expr), .{ .binary = .{
                    .op = hir_op,
                    .left = left,
                    .right = right,
                    .op_span = exprSpan(expr),
                } });
            },
            .unary => |v| {
                const operand = (try self.validateExpr(v.operand, depth + 1, false)) orelse return null;
                const recomputed: ?check.HirType = switch (v.operator) {
                    .negate => if (operand.ty == .integer) .integer else null,
                    .logical_not => if (operand.ty == .boolean) .boolean else null,
                };
                const result_type = recomputed orelse {
                    try self.addDiag(.operand_type_mismatch, exprSpan(expr), "unary operand type does not match the operator");
                    return null;
                };
                if (!try self.checkDeclared(expr, result_type)) return null;
                const hir_op: syntax.UnaryOp = switch (v.operator) {
                    .negate => .negate,
                    .logical_not => .logical_not,
                };
                return try self.newHirExpr(result_type, exprSpan(expr), .{ .unary = .{
                    .op = hir_op,
                    .operand = operand,
                } });
            },
        }
    }
};

/// Validates a decoded Agent IR document and imports it to Typed HIR.
///
/// On any diagnostic the HIR is `null` (mirroring the source checker).
/// On success the returned `ExportMap` preserves every caller id for
/// lossless re-export (G2).
pub fn importDocument(allocator: Allocator, doc: *const AgentDocument) !ImportOutcome {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var diagnostics: std.ArrayList(ValDiagnostic) = .empty;
    errdefer diagnostics.deinit(allocator);

    var validator = Validator{
        .gpa = allocator,
        .arena = arena_alloc,
        .diagnostics = &diagnostics,
        .doc = doc,
        .functions_by_id = std.StringHashMap(usize).init(arena_alloc),
        .functions_by_name = std.StringHashMap(usize).init(arena_alloc),
        .sigs = .empty,
        .seen_op_ids = std.StringHashMap(void).init(arena_alloc),
        .seen_symbols_global = std.StringHashMap(void).init(arena_alloc),
        .scopes = .empty,
        .op_ids = .empty,
        .symbol_ids = .empty,
    };
    errdefer validator.sigs.deinit(arena_alloc);
    errdefer validator.scopes.deinit(arena_alloc);
    errdefer validator.op_ids.deinit(arena_alloc);
    errdefer validator.symbol_ids.deinit(arena_alloc);

    try validator.collectSignatures();

    var items: std.ArrayList(check.HirItem) = .empty;
    errdefer items.deinit(arena_alloc);

    for (doc.functions) |func| {
        const hir_func = try validator.validateFunction(func);
        try items.append(arena_alloc, .{ .function = hir_func });
    }

    try validator.pushScope(false);
    const entry = try validator.validateStmtList(doc.entry, 0);
    validator.popScope();
    for (entry) |stmt| {
        try items.append(arena_alloc, .{ .statement = stmt });
    }

    if (diagnostics.items.len > 0) {
        arena.deinit();
        return .{ .hir = null, .diagnostics = diagnostics, .export_map = null };
    }

    const owned_items = try items.toOwnedSlice(arena_alloc);
    var functions: std.ArrayList(*check.HirFunc) = .empty;
    errdefer functions.deinit(arena_alloc);
    for (owned_items, 0..) |*item, i| {
        if (item.* == .function) {
            try functions.append(arena_alloc, &owned_items[i].function);
        }
    }
    const owned_functions = try functions.toOwnedSlice(arena_alloc);
    check.computeEffects(owned_functions);

    var function_ids: std.ArrayList([]const u8) = .empty;
    errdefer function_ids.deinit(arena_alloc);
    for (doc.functions) |func| try function_ids.append(arena_alloc, func.id);

    const export_map = ExportMap{
        .op_ids = try validator.op_ids.toOwnedSlice(arena_alloc),
        .symbol_ids = try validator.symbol_ids.toOwnedSlice(arena_alloc),
        .function_ids = try function_ids.toOwnedSlice(arena_alloc),
    };

    return .{
        .hir = .{
            .arena = arena,
            .items = owned_items,
            .functions = owned_functions,
        },
        .diagnostics = diagnostics,
        .export_map = export_map,
    };
}

// ---------------------------------------------------------------------------
// Canonical exporter: Typed HIR → Agent IR document (design §7).
//
// Deterministic serialization: keys sorted lexicographically at every
// level, arrays in semantic order, two-space indentation, LF endings,
// exactly one trailing newline, minimal string escapes, raw UTF-8 for
// non-ASCII. Two modes: canonical (fresh `op-`/`sym-`/`fn-` ids in
// §7 traversal order — functions first, then entry) and preserving
// (caller ids from an `ExportMap` are reused verbatim, per G2).
// Spans are emitted when a `source_id` option is supplied and the node
// carries a real (non-zero) span; `let` exports its resolved type as
// `declared_type` because HIR retains the resolved type, not whether
// an annotation was written.

pub const ExportOptions = struct {
    program_id: []const u8 = "say-program",
    source_id: ?[]const u8 = null,
    preserve_ids: ?*const ExportMap = null,
};

pub const ExportResult = struct {
    arena: std.heap.ArenaAllocator,
    bytes: []u8,

    pub fn deinit(self: *ExportResult) void {
        self.arena.deinit();
    }
};

const Exporter = struct {
    arena: Allocator,
    options: ExportOptions,
    op_counter: usize = 0,
    sym_counter: usize = 0,
    symbols: std.AutoHashMap(u32, []const u8),
    function_ids: []const []const u8,

    fn nextOpId(self: *Exporter) Allocator.Error![]const u8 {
        const index = self.op_counter;
        self.op_counter += 1;
        if (self.options.preserve_ids) |map| {
            if (index < map.op_ids.len) return map.op_ids[index];
        }
        return try std.fmt.allocPrint(self.arena, "op-{d:0>6}", .{index + 1});
    }

    fn symbolId(self: *Exporter, internal: u32) Allocator.Error![]const u8 {
        if (self.symbols.get(internal)) |existing| return existing;
        const assigned: []const u8 = blk: {
            if (self.options.preserve_ids) |map| {
                if (internal < map.symbol_ids.len and map.symbol_ids[internal].len > 0) {
                    break :blk map.symbol_ids[internal];
                }
            }
            self.sym_counter += 1;
            break :blk try std.fmt.allocPrint(self.arena, "sym-{d:0>6}", .{self.sym_counter});
        };
        try self.symbols.put(internal, assigned);
        return assigned;
    }

    fn strValue(self: *Exporter, text: []const u8) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{
            .span = zero_span,
            .kind = .{ .string = text },
        };
        return value;
    }

    fn boolValue(self: *Exporter, flag: bool) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{ .span = zero_span, .kind = .{ .boolean = flag } };
        return value;
    }

    fn nullValue(self: *Exporter) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{ .span = zero_span, .kind = .{ .null_value = .{} } };
        return value;
    }

    fn numberValue(self: *Exporter, number: u64) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{
            .span = zero_span,
            .kind = .{ .number = try std.fmt.allocPrint(self.arena, "{d}", .{number}) },
        };
        return value;
    }

    fn objectValue(self: *Exporter, entries: []JsonValue.Entry) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{ .span = zero_span, .kind = .{ .object = entries } };
        return value;
    }

    fn arrayValue(self: *Exporter, items: []JsonValue) Allocator.Error!*JsonValue {
        const value = try self.arena.create(JsonValue);
        value.* = .{ .span = zero_span, .kind = .{ .array = items } };
        return value;
    }

    fn typeNameOf(ty: check.HirType) []const u8 {
        return switch (ty) {
            .integer => "integer",
            .boolean => "boolean",
            .text => "text",
            .unit => "unit",
        };
    }

    fn spanValue(self: *Exporter, span: Span) Allocator.Error!?*JsonValue {
        const source_id = self.options.source_id orelse return null;
        if (span.line == 0) return null;
        var entries: std.ArrayList(JsonValue.Entry) = .empty;
        errdefer entries.deinit(self.arena);
        const add = struct {
            fn f(ex: *Exporter, list: *std.ArrayList(JsonValue.Entry), key: []const u8, val: *JsonValue) Allocator.Error!void {
                try list.append(ex.arena, .{ .key = key, .key_span = zero_span, .value = val });
            }
        }.f;
        // Keys in lexicographic order (§7).
        try add(self, &entries, "byte_end", try self.numberValue(span.end));
        try add(self, &entries, "byte_offset", try self.numberValue(span.start));
        try add(self, &entries, "column", try self.numberValue(span.column));
        try add(self, &entries, "end_column", try self.numberValue(span.end_column));
        try add(self, &entries, "end_line", try self.numberValue(span.end_line));
        try add(self, &entries, "line", try self.numberValue(span.line));
        try add(self, &entries, "source_id", try self.strValue(source_id));
        return try self.objectValue(try entries.toOwnedSlice(self.arena));
    }

    fn exprValue(self: *Exporter, expr: *const check.HirExpr) Allocator.Error!*JsonValue {
        const id = try self.nextOpId();
        var entries: std.ArrayList(JsonValue.Entry) = .empty;
        errdefer entries.deinit(self.arena);
        const add = struct {
            fn f(ex: *Exporter, list: *std.ArrayList(JsonValue.Entry), key: []const u8, val: *JsonValue) Allocator.Error!void {
                try list.append(ex.arena, .{ .key = key, .key_span = zero_span, .value = val });
            }
        }.f;
        const span = try self.spanValue(expr.span);
        const rt = try self.strValue(typeNameOf(expr.ty));
        switch (expr.kind) {
            .integer => |v| {
                // Integer literals are decimal strings (§4.2.1).
                const lit = try self.strValue(try std.fmt.allocPrint(self.arena, "{d}", .{v.value}));
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("integer_literal"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", lit);
            },
            .text => |v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("text_literal"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", try self.strValue(v.value));
            },
            .boolean => |v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("boolean_literal"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", try self.boolValue(v.value));
            },
            .name => |v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("variable"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "symbol", try self.strValue(try self.symbolId(v.symbol)));
            },
            .read_text => {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("read_text"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
            },
            .call => |v| {
                var arg_values: std.ArrayList(JsonValue) = .empty;
                errdefer arg_values.deinit(self.arena);
                for (v.args) |arg| try arg_values.append(self.arena, (try self.exprValue(arg)).*);
                try add(self, &entries, "args", try self.arrayValue(try arg_values.toOwnedSlice(self.arena)));
                try add(self, &entries, "function", try self.strValue(self.function_ids[v.function]));
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("call"));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
            },
            .binary => |v| {
                const op_text: []const u8 = switch (v.op) {
                    .add => "+",
                    .sub => "-",
                    .mul => "*",
                    .div => "/",
                    .mod => "%",
                    .eq => "==",
                    .ne => "!=",
                    .lt => "<",
                    .le => "<=",
                    .gt => ">",
                    .ge => ">=",
                    .logic_and => "and",
                    .logic_or => "or",
                };
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("binary"));
                try add(self, &entries, "left", try self.exprValue(v.left));
                try add(self, &entries, "operator", try self.strValue(op_text));
                try add(self, &entries, "result_type", rt);
                try add(self, &entries, "right", try self.exprValue(v.right));
                if (span) |s| try add(self, &entries, "span", s);
            },
            .unary => |v| {
                const op_text: []const u8 = switch (v.op) {
                    .negate => "-",
                    .logical_not => "not",
                };
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("unary"));
                try add(self, &entries, "operand", try self.exprValue(v.operand));
                try add(self, &entries, "operator", try self.strValue(op_text));
                try add(self, &entries, "result_type", rt);
                if (span) |s| try add(self, &entries, "span", s);
            },
        }
        return try self.objectValue(try entries.toOwnedSlice(self.arena));
    }

    fn stmtListValue(self: *Exporter, stmts: []const check.HirStmt) Allocator.Error!*JsonValue {
        var items: std.ArrayList(JsonValue) = .empty;
        errdefer items.deinit(self.arena);
        for (stmts) |*stmt| {
            try items.append(self.arena, (try self.stmtValue(stmt)).*);
        }
        return try self.arrayValue(try items.toOwnedSlice(self.arena));
    }

    fn stmtValue(self: *Exporter, stmt: *const check.HirStmt) Allocator.Error!*JsonValue {
        const id = try self.nextOpId();
        var entries: std.ArrayList(JsonValue.Entry) = .empty;
        errdefer entries.deinit(self.arena);
        const add = struct {
            fn f(ex: *Exporter, list: *std.ArrayList(JsonValue.Entry), key: []const u8, val: *JsonValue) Allocator.Error!void {
                try list.append(ex.arena, .{ .key = key, .key_span = zero_span, .value = val });
            }
        }.f;
        const span = try self.spanValue(stmt.span());
        switch (stmt.*) {
            .let_binding => |*v| {
                try add(self, &entries, "declared_type", try self.strValue(typeNameOf(v.ty)));
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("let"));
                try add(self, &entries, "mutable", try self.boolValue(v.mutable));
                try add(self, &entries, "name", try self.strValue(v.name));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "symbol", try self.strValue(try self.symbolId(v.symbol)));
                try add(self, &entries, "value", try self.exprValue(v.value));
            },
            .set => |*v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("set"));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "symbol", try self.strValue(try self.symbolId(v.symbol)));
                try add(self, &entries, "value", try self.exprValue(v.value));
            },
            .say => |*v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("say"));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", try self.exprValue(v.value));
            },
            .call_stmt => |*v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("expression_statement"));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", try self.exprValue(v.call));
            },
            .if_stmt => |*v| {
                try add(self, &entries, "condition", try self.exprValue(v.condition));
                const else_value = if (v.else_body) |body| try self.stmtListValue(body) else try self.arrayValue(&.{});
                try add(self, &entries, "else", else_value);
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("if"));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "then", try self.stmtListValue(v.then_body));
            },
            .while_stmt => |*v| {
                try add(self, &entries, "body", try self.stmtListValue(v.body));
                try add(self, &entries, "condition", try self.exprValue(v.condition));
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("while"));
                if (span) |s| try add(self, &entries, "span", s);
            },
            .repeat_stmt => |*v| {
                try add(self, &entries, "body", try self.stmtListValue(v.body));
                try add(self, &entries, "count", try self.exprValue(v.count));
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("repeat"));
                if (span) |s| try add(self, &entries, "span", s);
            },
            .return_stmt => |*v| {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("return"));
                if (span) |s| try add(self, &entries, "span", s);
                try add(self, &entries, "value", try self.exprValue(v.value));
            },
            .stop_stmt => {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("stop"));
                if (span) |s| try add(self, &entries, "span", s);
            },
            .break_stmt => {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("break"));
                if (span) |s| try add(self, &entries, "span", s);
            },
            .continue_stmt => {
                try add(self, &entries, "id", try self.strValue(id));
                try add(self, &entries, "kind", try self.strValue("continue"));
                if (span) |s| try add(self, &entries, "span", s);
            },
        }
        return try self.objectValue(try entries.toOwnedSlice(self.arena));
    }

    fn functionValue(self: *Exporter, func: *const check.HirFunc, index: usize) Allocator.Error!*JsonValue {
        var entries: std.ArrayList(JsonValue.Entry) = .empty;
        errdefer entries.deinit(self.arena);
        const add = struct {
            fn f(ex: *Exporter, list: *std.ArrayList(JsonValue.Entry), key: []const u8, val: *JsonValue) Allocator.Error!void {
                try list.append(ex.arena, .{ .key = key, .key_span = zero_span, .value = val });
            }
        }.f;

        // Params are resolved (and canonical symbol ids assigned)
        // before the body, matching §7 introduction order.
        var param_values: std.ArrayList(JsonValue) = .empty;
        errdefer param_values.deinit(self.arena);
        for (func.params) |param| {
            var param_entries: std.ArrayList(JsonValue.Entry) = .empty;
            errdefer param_entries.deinit(self.arena);
            try add(self, &param_entries, "name", try self.strValue(param.name));
            try add(self, &param_entries, "symbol", try self.strValue(try self.symbolId(param.symbol)));
            try add(self, &param_entries, "type", try self.strValue(typeNameOf(param.ty)));
            try param_values.append(self.arena, (try self.objectValue(try param_entries.toOwnedSlice(self.arena))).*);
        }
        const params_value = try self.arrayValue(try param_values.toOwnedSlice(self.arena));
        const body_value = try self.stmtListValue(func.body);

        try add(self, &entries, "body", body_value);
        try add(self, &entries, "id", try self.strValue(self.function_ids[index]));
        try add(self, &entries, "name", try self.strValue(func.name));
        try add(self, &entries, "params", params_value);
        try add(self, &entries, "result_type", try self.strValue(typeNameOf(func.return_type)));
        return try self.objectValue(try entries.toOwnedSlice(self.arena));
    }
};

pub fn writeJsonString(out: *std.ArrayList(u8), arena: Allocator, text: []const u8) Allocator.Error!void {
    try out.append(arena, '"');
    const hex = "0123456789abcdef";
    for (text) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(arena, "\\\""),
            '\\' => try out.appendSlice(arena, "\\\\"),
            '\n' => try out.appendSlice(arena, "\\n"),
            '\r' => try out.appendSlice(arena, "\\r"),
            '\t' => try out.appendSlice(arena, "\\t"),
            0x08 => try out.appendSlice(arena, "\\b"),
            0x0C => try out.appendSlice(arena, "\\f"),
            else => {
                if (byte < 0x20) {
                    var esc: [6]u8 = .{ '\\', 'u', '0', '0', hex[byte >> 4], hex[byte & 0xF] };
                    try out.appendSlice(arena, &esc);
                } else {
                    try out.append(arena, byte);
                }
            },
        }
    }
    try out.append(arena, '"');
}

fn writeIndent(out: *std.ArrayList(u8), arena: Allocator, level: usize) Allocator.Error!void {
    try out.appendNTimes(arena, ' ', level * 2);
}

fn writeCanonicalValue(out: *std.ArrayList(u8), arena: Allocator, value: *const JsonValue, level: usize) Allocator.Error!void {
    switch (value.kind) {
        .null_value => try out.appendSlice(arena, "null"),
        .boolean => |flag| try out.appendSlice(arena, if (flag) "true" else "false"),
        .number => |lexeme| try out.appendSlice(arena, lexeme),
        .string => |text| try writeJsonString(out, arena, text),
        .array => |items| {
            if (items.len == 0) {
                try out.appendSlice(arena, "[]");
                return;
            }
            try out.append(arena, '[');
            for (items, 0..) |*item, i| {
                if (i != 0) try out.append(arena, ',');
                try out.append(arena, '\n');
                try writeIndent(out, arena, level + 1);
                try writeCanonicalValue(out, arena, item, level + 1);
            }
            try out.append(arena, '\n');
            try writeIndent(out, arena, level);
            try out.append(arena, ']');
        },
        .object => |entries| {
            if (entries.len == 0) {
                try out.appendSlice(arena, "{}");
                return;
            }
            try out.append(arena, '{');
            for (entries, 0..) |entry, i| {
                if (i != 0) try out.append(arena, ',');
                try out.append(arena, '\n');
                try writeIndent(out, arena, level + 1);
                try writeJsonString(out, arena, entry.key);
                try out.appendSlice(arena, ": ");
                try writeCanonicalValue(out, arena, entry.value, level + 1);
            }
            try out.append(arena, '\n');
            try writeIndent(out, arena, level);
            try out.append(arena, '}');
        },
    }
}

/// Exports Typed HIR as a canonical Agent IR document (design §7).
///
/// The DOM is built in §7 traversal order (functions in array order,
/// bodies pre-order, then entry) so canonical id assignment matches
/// the specification regardless of sorted-key emission order; the
/// root object itself is then written with sorted keys.
pub fn exportDocument(allocator: Allocator, hir: *const check.HirProgram, options: ExportOptions) !ExportResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var function_ids: std.ArrayList([]const u8) = .empty;
    errdefer function_ids.deinit(arena_alloc);
    for (hir.functions, 0..) |_, index| {
        const fid: []const u8 = blk: {
            if (options.preserve_ids) |map| {
                if (index < map.function_ids.len) break :blk map.function_ids[index];
            }
            break :blk try std.fmt.allocPrint(arena_alloc, "fn-{d:0>6}", .{index + 1});
        };
        try function_ids.append(arena_alloc, fid);
    }

    var exporter = Exporter{
        .arena = arena_alloc,
        .options = options,
        .symbols = std.AutoHashMap(u32, []const u8).init(arena_alloc),
        .function_ids = try function_ids.toOwnedSlice(arena_alloc),
    };
    errdefer exporter.symbols.deinit();

    // Build functions first (id assignment order), then entry.
    var fn_values: std.ArrayList(JsonValue) = .empty;
    errdefer fn_values.deinit(arena_alloc);
    for (hir.functions, 0..) |func, index| {
        try fn_values.append(arena_alloc, (try exporter.functionValue(func, index)).*);
    }
    const functions_value = try exporter.arrayValue(try fn_values.toOwnedSlice(arena_alloc));

    // Entry statements in source order among the items.
    var entry_stmts: std.ArrayList(check.HirStmt) = .empty;
    errdefer entry_stmts.deinit(arena_alloc);
    for (hir.items) |*item| {
        if (item.* == .statement) try entry_stmts.append(arena_alloc, item.statement);
    }
    const entry_value = try exporter.stmtListValue(entry_stmts.items);

    var root_entries: std.ArrayList(JsonValue.Entry) = .empty;
    errdefer root_entries.deinit(arena_alloc);
    const addRoot = struct {
        fn f(ex: *Exporter, list: *std.ArrayList(JsonValue.Entry), key: []const u8, val: *JsonValue) Allocator.Error!void {
            try list.append(ex.arena, .{ .key = key, .key_span = zero_span, .value = val });
        }
    }.f;
    // Sorted keys: entry, format, functions, program_id, source_id, version.
    try addRoot(&exporter, &root_entries, "entry", entry_value);
    try addRoot(&exporter, &root_entries, "format", try exporter.strValue("say-agent-ir"));
    try addRoot(&exporter, &root_entries, "functions", functions_value);
    try addRoot(&exporter, &root_entries, "program_id", try exporter.strValue(options.program_id));
    if (options.source_id) |source_id| {
        try addRoot(&exporter, &root_entries, "source_id", try exporter.strValue(source_id));
    }
    try addRoot(&exporter, &root_entries, "version", try exporter.strValue("0.1"));
    const root = try exporter.objectValue(try root_entries.toOwnedSlice(arena_alloc));

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena_alloc);
    try writeCanonicalValue(&out, arena_alloc, root, 0);
    try out.append(arena_alloc, '\n');
    const bytes = try out.toOwnedSlice(arena_alloc);
    return .{ .arena = arena, .bytes = bytes };
}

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

test "fuzz Agent IR JSON parser and validator never crash" {
    return std.testing.fuzz({}, testOneJsonInput, .{});
}

fn testOneJsonInput(_: void, smith: *std.testing.Smith) !void {
    @disableInstrumentation();
    var buf: [512]u8 = undefined;
    const len = smith.sliceWeightedBytes(&buf, &.{
        .rangeAtMost(u8, 0x00, 0xff, 1),
        .rangeAtMost(u8, 'a', 'z', 3),
        .rangeAtMost(u8, '0', '9', 2),
        .value(u8, '"', 4),
        .value(u8, '{', 3),
        .value(u8, '}', 3),
        .value(u8, '[', 3),
        .value(u8, ']', 3),
        .value(u8, ':', 3),
        .value(u8, ',', 3),
        .value(u8, '\\', 2),
        .value(u8, ' ', 2),
    });
    const input = buf[0..len];
    var outcome = try parseDocument(std.testing.allocator, input);
    defer outcome.deinit(std.testing.allocator);
    for (outcome.diagnostics.items) |diag| {
        try std.testing.expect(diag.span.start <= diag.span.end);
        try std.testing.expect(diag.span.end <= len);
    }
    if (outcome.document) |*doc| {
        var imported = try importDocument(std.testing.allocator, doc);
        defer imported.deinit(std.testing.allocator);
        if (imported.diagnostics.items.len > 0) {
            try std.testing.expect(imported.hir == null);
        }
    }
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

// ---------------------------------------------------------------------------
// Validator tests: import to Typed HIR, semantic rejections mirroring the
// source checker, and execution equivalence through the interpreter.

const ImportedUnit = struct {
    parsed: ParseOutcome,
    imported: ImportOutcome,

    fn deinit(self: *ImportedUnit) void {
        self.imported.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
    }
};

fn importSource(src: []const u8) !ImportedUnit {
    const parsed = try parseDocument(std.testing.allocator, src);
    errdefer {
        var copy = parsed;
        copy.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 0), parsed.diagnostics.items.len);
    const imported = try importDocument(std.testing.allocator, &parsed.document.?);
    return .{ .parsed = parsed, .imported = imported };
}

fn expectCleanImport(src: []const u8) !ImportedUnit {
    var unit = try importSource(src);
    if (unit.imported.diagnostics.items.len != 0) {
        for (unit.imported.diagnostics.items) |diag| {
            std.debug.print("unexpected validator diagnostic {s} at {d}:{d}: {s}\n", .{ diag.code.asStr(), diag.span.line, diag.span.column, diag.message });
        }
        unit.deinit();
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(unit.imported.hir != null);
    try std.testing.expect(unit.imported.export_map != null);
    return unit;
}

fn expectImportCode(src: []const u8, code: ValDiagCode) !void {
    var unit = try importSource(src);
    defer unit.deinit();
    try std.testing.expect(unit.imported.hir == null);
    for (unit.imported.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected validator diagnostic {s} for document starting: {s}\n", .{ code.asStr(), src[0..@min(src.len, 80)] });
    return error.TestUnexpectedResult;
}

fn runImported(src: []const u8, stdin: []const u8) !eval.RunResult {
    var unit = try expectCleanImport(src);
    defer unit.deinit();
    return try eval.run(std.testing.allocator, &unit.imported.hir.?, .{ .stdin = stdin });
}

const greet_doc =
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"greet\",\"functions\":[" ++
    "{\"id\":\"fn-greet\",\"name\":\"greet\",\"params\":[{\"symbol\":\"p-name\",\"name\":\"name\",\"type\":\"text\"}]," ++
    "\"result_type\":\"text\",\"body\":[{\"kind\":\"return\",\"id\":\"op-000010\"," ++
    "\"value\":{\"kind\":\"binary\",\"id\":\"op-000011\",\"operator\":\"+\"," ++
    "\"left\":{\"kind\":\"text_literal\",\"id\":\"op-000012\",\"value\":\"Hello, \",\"result_type\":\"text\"}," ++
    "\"right\":{\"kind\":\"variable\",\"id\":\"op-000013\",\"symbol\":\"p-name\",\"result_type\":\"text\"}," ++
    "\"result_type\":\"text\"}}]}]," ++
    "\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
    "\"value\":{\"kind\":\"call\",\"id\":\"op-000002\",\"function\":\"fn-greet\"," ++
    "\"args\":[{\"kind\":\"text_literal\",\"id\":\"op-000003\",\"value\":\"Ada\",\"result_type\":\"text\"}],\"result_type\":\"text\"}}]}";

test "validator imports hello and greet documents; execution matches source twins" {
    var hello_run = try runImported(hello_doc, "");
    defer hello_run.deinit();
    try std.testing.expectEqual(eval.Outcome.completed, hello_run.outcome);
    try std.testing.expectEqualStrings("Hello, World!\n", hello_run.stdout);

    var greet_run = try runImported(greet_doc, "");
    defer greet_run.deinit();
    try std.testing.expectEqual(eval.Outcome.completed, greet_run.outcome);
    try std.testing.expectEqualStrings("Hello, Ada\n", greet_run.stdout);
}

test "validator: duplicate ids and names" {
    // Duplicate operation id (two says sharing op-1):
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}," ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-3\",\"value\":\"2\",\"result_type\":\"integer\"}}]}",
        .duplicate_identifier,
    );
    // Duplicate function name:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-a\",\"name\":\"same\",\"params\":[],\"result_type\":\"unit\",\"body\":[]}," ++
            "{\"id\":\"fn-b\",\"name\":\"same\",\"params\":[],\"result_type\":\"unit\",\"body\":[]}],\"entry\":[]}",
        .duplicate_function_name,
    );
    // Variable named like a function:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-f\",\"name\":\"f\",\"params\":[],\"result_type\":\"unit\",\"body\":[]}]," ++
            "\"entry\":[{\"kind\":\"let\",\"id\":\"op-1\",\"name\":\"f\",\"symbol\":\"s-1\",\"mutable\":false,\"declared_type\":null," ++
            "\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}]}",
        .binding_name_matches_function,
    );
}

test "validator: scope, mutability, and reference rules" {
    // Undeclared symbol:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"variable\",\"id\":\"op-2\",\"symbol\":\"s-missing\",\"result_type\":\"integer\"}}]}",
        .undeclared_symbol,
    );
    // Set on immutable binding:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"let\",\"id\":\"op-1\",\"name\":\"x\",\"symbol\":\"s-x\",\"mutable\":false,\"declared_type\":null," ++
            "\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}," ++
            "{\"kind\":\"set\",\"id\":\"op-3\",\"symbol\":\"s-x\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-4\",\"value\":\"2\",\"result_type\":\"integer\"}}]}",
        .assignment_to_immutable,
    );
    // Undeclared function id:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"call\",\"id\":\"op-2\",\"function\":\"fn-nope\",\"args\":[],\"result_type\":\"integer\"}}]}",
        .undeclared_function,
    );
}

test "validator: result_type recomputation and operand rules" {
    // Binary declares boolean but operands are integers:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"binary\",\"id\":\"op-2\",\"operator\":\"+\"," ++
            "\"left\":{\"kind\":\"integer_literal\",\"id\":\"op-3\",\"value\":\"1\",\"result_type\":\"integer\"}," ++
            "\"right\":{\"kind\":\"integer_literal\",\"id\":\"op-4\",\"value\":\"2\",\"result_type\":\"integer\"},\"result_type\":\"boolean\"}}]}",
        .result_type_mismatch,
    );
    // Operand type mismatch (integer + boolean):
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"binary\",\"id\":\"op-2\",\"operator\":\"+\"," ++
            "\"left\":{\"kind\":\"integer_literal\",\"id\":\"op-3\",\"value\":\"1\",\"result_type\":\"integer\"}," ++
            "\"right\":{\"kind\":\"boolean_literal\",\"id\":\"op-4\",\"value\":true,\"result_type\":\"boolean\"},\"result_type\":\"integer\"}}]}",
        .operand_type_mismatch,
    );
    // Integer literal out of signed 64-bit range:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"9223372036854775808\",\"result_type\":\"integer\"}}]}",
        .integer_literal_out_of_range,
    );
}

test "validator: control, return, procedure, and span rules" {
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"break\",\"id\":\"op-1\"}]}",
        .break_outside_loop,
    );
    // Returning function that may fall off the end:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-f\",\"name\":\"f\",\"params\":[],\"result_type\":\"integer\",\"body\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-9\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-10\",\"value\":\"1\",\"result_type\":\"integer\"}}]}],\"entry\":[]}",
        .function_may_fall_off_end,
    );
    // Procedure call used as a value inside say:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-p\",\"name\":\"proc\",\"params\":[],\"result_type\":\"unit\",\"body\":[]}]," ++
            "\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"call\",\"id\":\"op-2\",\"function\":\"fn-p\",\"args\":[],\"result_type\":\"unit\"}}]}",
        .procedure_used_as_value,
    );
    // expression_statement wrapping a non-call:
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"expression_statement\",\"id\":\"op-1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"x\",\"result_type\":\"text\"}}]}",
        .expression_statement_not_call,
    );
    // Internally inconsistent span (end before start):
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[" ++
            "{\"kind\":\"say\",\"id\":\"op-1\",\"span\":{\"source_id\":\"main.say\",\"line\":3,\"column\":9,\"end_line\":3,\"end_column\":2,\"byte_offset\":10,\"byte_end\":12}," ++
            "\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}]}",
        .span_inconsistent,
    );
}

test "validator: semantic nesting depth limit is enforced without crashing" {
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(std.testing.allocator);
    try buf.appendSlice(std.testing.allocator, "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-0\",\"value\":");
    for (0..300) |i| {
        const chunk = try std.fmt.allocPrint(std.testing.allocator, "{{\"kind\":\"unary\",\"id\":\"op-{d}\",\"operator\":\"not\",\"operand\":", .{i + 1});
        defer std.testing.allocator.free(chunk);
        try buf.appendSlice(std.testing.allocator, chunk);
    }
    try buf.appendSlice(std.testing.allocator, "{\"kind\":\"boolean_literal\",\"id\":\"op-leaf\",\"value\":true,\"result_type\":\"boolean\"}");
    for (0..300) |_| try buf.appendSlice(std.testing.allocator, ",\"result_type\":\"boolean\"}");
    try buf.appendSlice(std.testing.allocator, "}]}");
    try expectImportCode(buf.items, .limit_exceeded);
}

test "validator: seeded mutations of a valid document never crash the importer" {
    var state: u64 = 0xD1B5_4A32_D192_ED03;
    const nextRand = struct {
        fn f(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.f;
    const alphabet = "abc01\"{}[],:.-+e \\uD8";
    for (0..300) |iter| {
        var buf: [768]u8 = undefined;
        @memcpy(buf[0..greet_doc.len], greet_doc);
        var len = greet_doc.len;
        const mutations = nextRand(&state) % 4;
        for (0..mutations) |_| {
            if (len == 0) break;
            const pos: usize = @intCast(nextRand(&state) % @as(u64, @intCast(len)));
            buf[pos] = alphabet[@intCast(nextRand(&state) % alphabet.len)];
        }
        if (iter % 3 == 0) {
            len = @intCast(nextRand(&state) % @as(u64, @intCast(len + 1)));
        }
        var parsed = try parseDocument(std.testing.allocator, buf[0..len]);
        defer parsed.deinit(std.testing.allocator);
        if (parsed.document) |*doc| {
            var imported = try importDocument(std.testing.allocator, doc);
            defer imported.deinit(std.testing.allocator);
            if (imported.diagnostics.items.len > 0) {
                try std.testing.expect(imported.hir == null);
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Exporter tests: source → canonical Agent IR → import → execution
// round-trips (§11 equivalence), canonical byte stability, caller-id
// preservation (G2), and string escaping.

const CheckedSourceUnit = struct {
    lexed: source.LexResult,
    parsed: syntax.ParseResult,
    checked: check.CheckResult,

    fn deinit(self: *CheckedSourceUnit) void {
        self.checked.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

fn checkSourceProgram(src: []const u8) !CheckedSourceUnit {
    const lexed = try source.lex(std.testing.allocator, src);
    errdefer {
        var copy = lexed;
        copy.deinit(std.testing.allocator);
    }
    const parsed = try syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    errdefer {
        var copy = parsed;
        copy.deinit(std.testing.allocator);
    }
    const checked = try check.checkProgram(std.testing.allocator, &parsed.program);
    try std.testing.expectEqual(@as(usize, 0), checked.diagnostics.items.len);
    return .{ .lexed = lexed, .parsed = parsed, .checked = checked };
}

fn evalHir(hir: *const check.HirProgram, stdin: []const u8) !eval.RunResult {
    return try eval.run(std.testing.allocator, hir, .{ .stdin = stdin });
}

test "exporter: hello source round-trips source → IR → import → execution" {
    var unit = try checkSourceProgram(hello_doc_src);
    defer unit.deinit();
    var exported = try exportDocument(std.testing.allocator, &unit.checked.hir.?, .{
        .program_id = "hello-world",
        .source_id = "main.say",
    });
    defer exported.deinit();
    // Sorted root keys: entry before format, functions after format.
    const entry_at = std.mem.indexOf(u8, exported.bytes, "\"entry\"").?;
    const format_at = std.mem.indexOf(u8, exported.bytes, "\"format\"").?;
    try std.testing.expect(entry_at < format_at);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"op-000001\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"source_id\": \"main.say\"") != null);
    try std.testing.expect(std.mem.endsWith(u8, exported.bytes, "}\n"));

    var parsed_doc = try parseDocument(std.testing.allocator, exported.bytes);
    defer parsed_doc.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), parsed_doc.diagnostics.items.len);
    var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
    defer imported.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), imported.diagnostics.items.len);
    var run_result = try evalHir(&imported.hir.?, "");
    defer run_result.deinit();
    try std.testing.expectEqual(eval.Outcome.completed, run_result.outcome);
    try std.testing.expectEqualStrings("Hello, World!\n", run_result.stdout);
}

const hello_doc_src = "say \"Hello, World!\"\n";
const fib_doc_src =
    "define fib with n as integer returning integer:\n" ++
    "    if n is less than 2:\n" ++
    "        return n\n" ++
    "    return fib(n - 1) + fib(n - 2)\n" ++
    "\n" ++
    "say fib(10)\n";

test "exporter: fib round-trip and canonical byte stability" {
    var unit = try checkSourceProgram(fib_doc_src);
    defer unit.deinit();
    var first = try exportDocument(std.testing.allocator, &unit.checked.hir.?, .{
        .program_id = "fib",
        .source_id = "main.say",
    });
    defer first.deinit();
    try std.testing.expect(std.mem.indexOf(u8, first.bytes, "\"fn-000001\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, first.bytes, "\"span\"") != null);

    var parsed_doc = try parseDocument(std.testing.allocator, first.bytes);
    defer parsed_doc.deinit(std.testing.allocator);
    var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
    defer imported.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), imported.diagnostics.items.len);

    var run_result = try evalHir(&imported.hir.?, "");
    defer run_result.deinit();
    try std.testing.expectEqualStrings("55\n", run_result.stdout);

    // Re-exporting the imported program with preserved ids is byte-stable.
    const export_map = imported.export_map.?;
    var second = try exportDocument(std.testing.allocator, &imported.hir.?, .{
        .program_id = "fib",
        .source_id = "main.say",
        .preserve_ids = &export_map,
    });
    defer second.deinit();
    try std.testing.expectEqualStrings(first.bytes, second.bytes);
}

test "exporter: caller ids are preserved on re-export (G2)" {
    var parsed_doc = try parseDocument(std.testing.allocator, greet_doc);
    defer parsed_doc.deinit(std.testing.allocator);
    var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
    defer imported.deinit(std.testing.allocator);
    const export_map = imported.export_map.?;
    var exported = try exportDocument(std.testing.allocator, &imported.hir.?, .{
        .program_id = "greet",
        .preserve_ids = &export_map,
    });
    defer exported.deinit();
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"fn-greet\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"op-000010\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"p-name\"") != null);
    // The re-exported document parses and imports cleanly again.
    var reparsed = try parseDocument(std.testing.allocator, exported.bytes);
    defer reparsed.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), reparsed.diagnostics.items.len);
}

test "exporter: string escaping round-trips quotes, newlines, and non-ASCII" {
    var src_buf: std.ArrayList(u8) = .empty;
    defer src_buf.deinit(std.testing.allocator);
    try src_buf.appendSlice(std.testing.allocator, "say \"a");
    try src_buf.append(std.testing.allocator, '\\');
    try src_buf.append(std.testing.allocator, '"');
    try src_buf.appendSlice(std.testing.allocator, "b");
    try src_buf.append(std.testing.allocator, '\\');
    try src_buf.append(std.testing.allocator, 'n');
    try src_buf.appendSlice(std.testing.allocator, "é\"");
    try src_buf.append(std.testing.allocator, '\n');

    var unit = try checkSourceProgram(src_buf.items);
    defer unit.deinit();
    var exported = try exportDocument(std.testing.allocator, &unit.checked.hir.?, .{});
    defer exported.deinit();
    // Minimal escaping: quote and newline escaped, é emitted raw.
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\\\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "é") != null);

    var parsed_doc = try parseDocument(std.testing.allocator, exported.bytes);
    defer parsed_doc.deinit(std.testing.allocator);
    var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
    defer imported.deinit(std.testing.allocator);
    var run_result = try evalHir(&imported.hir.?, "");
    defer run_result.deinit();
    try std.testing.expectEqualStrings("a\"b\né\n", run_result.stdout);
}

test "exporter: INT64_MIN literal exports canonically and round-trips" {
    var unit = try checkSourceProgram("let m be -9223372036854775807 - 1\nsay m % -1\n");
    defer unit.deinit();
    var exported = try exportDocument(std.testing.allocator, &unit.checked.hir.?, .{});
    defer exported.deinit();
    try std.testing.expect(std.mem.indexOf(u8, exported.bytes, "\"-9223372036854775808\"") == null); // computed, not a literal
    var parsed_doc = try parseDocument(std.testing.allocator, exported.bytes);
    defer parsed_doc.deinit(std.testing.allocator);
    var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
    defer imported.deinit(std.testing.allocator);
    var run_result = try evalHir(&imported.hir.?, "");
    defer run_result.deinit();
    try std.testing.expectEqualStrings("0\n", run_result.stdout);
}

test "source and Agent IR executions agree (§13 sources round-tripped)" {
    const cases = [_]struct { src: []const u8, stdin: []const u8, expected: []const u8 }{
        .{ .src = hello_doc_src, .stdin = "", .expected = "Hello, World!\n" },
        .{
            .src = "mutable count be 0\nrepeat 4 times:\n    set count to count + 1\nsay count\n",
            .stdin = "",
            .expected = "4\n",
        },
        .{
            .src = "let name be read text\nsay \"Hello, \" + name + \"!\"\n",
            .stdin = "Ada\n",
            .expected = "Hello, Ada!\n",
        },
        .{ .src = fib_doc_src, .stdin = "", .expected = "55\n" },
    };
    for (cases) |case| {
        var unit = try checkSourceProgram(case.src);
        defer unit.deinit();
        var direct = try evalHir(&unit.checked.hir.?, case.stdin);
        defer direct.deinit();
        var exported = try exportDocument(std.testing.allocator, &unit.checked.hir.?, .{
            .program_id = "equiv",
            .source_id = "main.say",
        });
        defer exported.deinit();
        var parsed_doc = try parseDocument(std.testing.allocator, exported.bytes);
        defer parsed_doc.deinit(std.testing.allocator);
        var imported = try importDocument(std.testing.allocator, &parsed_doc.document.?);
        defer imported.deinit(std.testing.allocator);
        var via_ir = try evalHir(&imported.hir.?, case.stdin);
        defer via_ir.deinit();
        try std.testing.expectEqual(eval.Outcome.completed, direct.outcome);
        try std.testing.expectEqual(eval.Outcome.completed, via_ir.outcome);
        try std.testing.expectEqualStrings(case.expected, direct.stdout);
        try std.testing.expectEqualStrings(direct.stdout, via_ir.stdout);
    }
}

test "validator catalogue: remaining codes are emitted by their triggers" {
    const hdr = "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[],\"entry\":[";
    const f_int = "{\"id\":\"fn-f\",\"name\":\"f\",\"params\":[{\"symbol\":\"p-a\",\"name\":\"a\",\"type\":\"integer\"}],\"result_type\":\"integer\",\"body\":[{\"kind\":\"return\",\"id\":\"op-f1\",\"value\":{\"kind\":\"variable\",\"id\":\"op-f2\",\"symbol\":\"p-a\",\"result_type\":\"integer\"}}]}";
    // redeclaration_in_same_scope: two lets of one symbol in entry.
    try expectImportCode(
        hdr ++
            "{\"kind\":\"let\",\"id\":\"op-1\",\"name\":\"x\",\"symbol\":\"s-x\",\"mutable\":false,\"declared_type\":null," ++
            "\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}," ++
            "{\"kind\":\"let\",\"id\":\"op-3\",\"name\":\"x\",\"symbol\":\"s-x2\",\"mutable\":false,\"declared_type\":null," ++
            "\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-4\",\"value\":\"2\",\"result_type\":\"integer\"}}]}",
        .redeclaration_in_same_scope,
    );
    // type_mismatch: declared integer, text initializer.
    try expectImportCode(
        hdr ++
            "{\"kind\":\"let\",\"id\":\"op-1\",\"name\":\"x\",\"symbol\":\"s-x\",\"mutable\":false,\"declared_type\":\"integer\"," ++
            "\"value\":{\"kind\":\"text_literal\",\"id\":\"op-2\",\"value\":\"a\",\"result_type\":\"text\"}}]}",
        .type_mismatch,
    );
    // argument_count_mismatch: f defined with one parameter, called
    // with none.
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++ f_int ++
            "],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"call\",\"id\":\"op-2\",\"function\":\"fn-f\",\"args\":[],\"result_type\":\"integer\"}}]}",
        .argument_count_mismatch,
    );
    // argument_type_mismatch: text argument for an integer parameter.
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++ f_int ++
            "],\"entry\":[{\"kind\":\"say\",\"id\":\"op-1\",\"value\":{\"kind\":\"call\",\"id\":\"op-2\",\"function\":\"fn-f\"," ++
            "\"args\":[{\"kind\":\"text_literal\",\"id\":\"op-3\",\"value\":\"x\",\"result_type\":\"text\"}],\"result_type\":\"integer\"}}]}",
        .argument_type_mismatch,
    );
    // return_outside_function: return in the entry block.
    try expectImportCode(
        hdr ++
            "{\"kind\":\"return\",\"id\":\"op-1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-2\",\"value\":\"1\",\"result_type\":\"integer\"}}]}",
        .return_outside_function,
    );
    // return_in_procedure: unit function returning a value.
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-p\",\"name\":\"proc\",\"params\":[],\"result_type\":\"unit\",\"body\":[" ++
            "{\"kind\":\"return\",\"id\":\"op-f1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-f2\",\"value\":\"1\",\"result_type\":\"integer\"}}]}],\"entry\":[]}",
        .return_in_procedure,
    );
    // return_type_mismatch: integer function returning text.
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-f\",\"name\":\"f\",\"params\":[],\"result_type\":\"integer\",\"body\":[" ++
            "{\"kind\":\"return\",\"id\":\"op-f1\",\"value\":{\"kind\":\"text_literal\",\"id\":\"op-f2\",\"value\":\"x\",\"result_type\":\"text\"}}]}],\"entry\":[]}",
        .return_type_mismatch,
    );
    // continue_outside_loop.
    try expectImportCode(
        hdr ++ "{\"kind\":\"continue\",\"id\":\"op-1\"}]}",
        .continue_outside_loop,
    );
    // unreachable_statement: statement after a return in a function.
    try expectImportCode(
        "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"p\",\"functions\":[" ++
            "{\"id\":\"fn-f\",\"name\":\"f\",\"params\":[],\"result_type\":\"integer\",\"body\":[" ++
            "{\"kind\":\"return\",\"id\":\"op-f1\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-f2\",\"value\":\"1\",\"result_type\":\"integer\"}}," ++
            "{\"kind\":\"say\",\"id\":\"op-f3\",\"value\":{\"kind\":\"integer_literal\",\"id\":\"op-f4\",\"value\":\"2\",\"result_type\":\"integer\"}}]}],\"entry\":[]}",
        .unreachable_statement,
    );
}
