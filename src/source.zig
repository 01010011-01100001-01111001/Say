//! Source loading and lexing for SAY (Milestone 1, lexer slice).
//!
//! Implements core spec §2 (encoding, comments, whitespace, and the
//! normative indentation algorithm of §2.4) and §3 (identifiers, integer
//! and text literals, operators and punctuation). Indentation tokens
//! (`INDENT` / `DEDENT` / synthesized `NEWLINE`) are purely lexical; the
//! parser (later M1 slice) decides whether their placement is valid.
//!
//! Lexical diagnostic codes are the first entries in the per-code
//! catalogue for the `SAY-LEX-###` phase drafted at M1 (see overview §9).
//! Codes are stable and must never be reused for a different meaning.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A source span. `start`/`end` are byte offsets into the original input
/// (BOM bytes count). `line`/`column` and `end_line`/`end_column` are
/// 1-based and count Unicode scalar values after the BOM, so the first
/// character after a BOM is at line 1, column 1. The end position is
/// exclusive: it points just past the last character of the span.
pub const Span = struct {
    start: usize,
    end: usize,
    line: u32,
    column: u32,
    end_line: u32,
    end_column: u32,
};

/// Lexical diagnostic codes (`SAY-LEX-###` catalogue, drafted at M1).
pub const DiagCode = enum {
    invalid_utf8,
    tab_in_indentation,
    inconsistent_dedent,
    lone_carriage_return,
    invalid_character,
    malformed_integer_literal,
    integer_literal_out_of_range,
    unterminated_text_literal,
    invalid_escape_sequence,

    pub fn asStr(self: DiagCode) []const u8 {
        return switch (self) {
            .invalid_utf8 => "SAY-LEX-001",
            .tab_in_indentation => "SAY-LEX-002",
            .inconsistent_dedent => "SAY-LEX-003",
            .lone_carriage_return => "SAY-LEX-004",
            .invalid_character => "SAY-LEX-005",
            .malformed_integer_literal => "SAY-LEX-006",
            .integer_literal_out_of_range => "SAY-LEX-007",
            .unterminated_text_literal => "SAY-LEX-008",
            .invalid_escape_sequence => "SAY-LEX-009",
        };
    }
};

pub const Diagnostic = struct {
    code: DiagCode,
    span: Span,
    message: []const u8,
};

pub const TokenKind = enum {
    // Reserved words (core spec §3.1). `return`, `equal`, `less`,
    // `greater`, and `than` are not in the reserved list and therefore
    // lex as `.identifier`; the parser matches them contextually in
    // phrase positions (return statements, comparison phrases).
    @"and",
    as,
    be,
    @"break",
    @"continue",
    define,
    @"else",
    false,
    @"if",
    integer,
    is,
    let,
    mutable,
    not,
    @"or",
    read,
    repeat,
    returning,
    say,
    set,
    stop,
    text,
    times,
    to,
    true,
    @"while",
    with,
    boolean,

    identifier,
    integer_literal,
    text_literal,

    plus,
    minus,
    star,
    slash,
    percent,
    l_paren,
    r_paren,
    comma,
    colon,

    newline,
    indent,
    dedent,
    eof,
};

pub const Token = struct {
    kind: TokenKind,
    span: Span,
    /// The raw source slice for this token. For `text_literal` this is
    /// the source text including the surrounding quotes.
    lexeme: []const u8,
    /// Decoded value for `text_literal` tokens (escapes resolved);
    /// `null` for every other kind. Owned by the `LexResult`.
    text_value: ?[]u8 = null,
};

pub const LexResult = struct {
    tokens: std.ArrayList(Token) = .empty,
    diagnostics: std.ArrayList(Diagnostic) = .empty,

    pub fn deinit(self: *LexResult, allocator: Allocator) void {
        for (self.tokens.items) |token| {
            if (token.text_value) |value| allocator.free(value);
        }
        self.tokens.deinit(allocator);
        self.diagnostics.deinit(allocator);
    }

    pub fn hasErrors(self: *const LexResult) bool {
        return self.diagnostics.items.len > 0;
    }

    /// Per spec §2.4, a tab in indentation or an inconsistent dedent
    /// stops tokenizing and produces no token stream.
    fn clearTokens(self: *LexResult, allocator: Allocator) void {
        for (self.tokens.items) |token| {
            if (token.text_value) |value| allocator.free(value);
        }
        self.tokens.clearRetainingCapacity();
    }
};

fn scalarLen(byte: u8) usize {
    // Input is validated UTF-8 before scanning, so this only fails for
    // a byte that cannot start a scalar; treat it as one byte.
    return std.unicode.utf8ByteSequenceLength(byte) catch 1;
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

/// 1-based line/column (counting scalar values) of byte offset `pos`.
fn lineColAt(src: []const u8, pos: usize) struct { line: u32, column: u32 } {
    var line: u32 = 1;
    var column: u32 = 1;
    var i: usize = 0;
    while (i < pos and i < src.len) : (i += scalarLen(src[i])) {
        if (src[i] == '\n') {
            line += 1;
            column = 1;
        } else {
            column += 1;
        }
    }
    return .{ .line = line, .column = column };
}

fn addDiag(
    result: *LexResult,
    allocator: Allocator,
    code: DiagCode,
    span: Span,
    message: []const u8,
) !void {
    try result.diagnostics.append(allocator, .{
        .code = code,
        .span = span,
        .message = message,
    });
}

fn addToken(
    result: *LexResult,
    allocator: Allocator,
    kind: TokenKind,
    span: Span,
    lexeme: []const u8,
    text_value: ?[]u8,
) !void {
    try result.tokens.append(allocator, .{
        .kind = kind,
        .span = span,
        .lexeme = lexeme,
        .text_value = text_value,
    });
}

fn keywordKind(word: []const u8) ?TokenKind {
    const eql = std.mem.eql;
    if (eql(u8, word, "and")) return .@"and";
    if (eql(u8, word, "as")) return .as;
    if (eql(u8, word, "be")) return .be;
    if (eql(u8, word, "break")) return .@"break";
    if (eql(u8, word, "continue")) return .@"continue";
    if (eql(u8, word, "define")) return .define;
    if (eql(u8, word, "else")) return .@"else";
    if (eql(u8, word, "false")) return .false;
    if (eql(u8, word, "if")) return .@"if";
    if (eql(u8, word, "integer")) return .integer;
    if (eql(u8, word, "is")) return .is;
    if (eql(u8, word, "let")) return .let;
    if (eql(u8, word, "mutable")) return .mutable;
    if (eql(u8, word, "not")) return .not;
    if (eql(u8, word, "or")) return .@"or";
    if (eql(u8, word, "read")) return .read;
    if (eql(u8, word, "repeat")) return .repeat;
    if (eql(u8, word, "returning")) return .returning;
    if (eql(u8, word, "say")) return .say;
    if (eql(u8, word, "set")) return .set;
    if (eql(u8, word, "stop")) return .stop;
    if (eql(u8, word, "text")) return .text;
    if (eql(u8, word, "times")) return .times;
    if (eql(u8, word, "to")) return .to;
    if (eql(u8, word, "true")) return .true;
    if (eql(u8, word, "while")) return .@"while";
    if (eql(u8, word, "with")) return .with;
    if (eql(u8, word, "boolean")) return .boolean;
    return null;
}

fn hexDigitValue(byte: u8) ?u32 {
    return switch (byte) {
        '0'...'9' => @as(u32, byte - '0'),
        'a'...'f' => @as(u32, byte - 'a' + 10),
        'A'...'F' => @as(u32, byte - 'A' + 10),
        else => null,
    };
}

/// Lexes `source_text` into a token stream plus diagnostics.
///
/// Lexical errors are reported through `LexResult.diagnostics`, not the
/// error union (which is reserved for `error.OutOfMemory`), and malformed
/// input must never crash the lexer. Token lexemes borrow from
/// `source_text`, which the caller must keep alive; decoded text literal
/// values are owned by the result.
pub fn lex(allocator: Allocator, source_text: []const u8) !LexResult {
    var result: LexResult = .{};
    errdefer result.deinit(allocator);

    if (findInvalidUtf8(source_text)) |bad_pos| {
        const loc = lineColAt(source_text, bad_pos);
        try addDiag(&result, allocator, .invalid_utf8, .{
            .start = bad_pos,
            .end = @min(bad_pos + 1, source_text.len),
            .line = loc.line,
            .column = loc.column,
            .end_line = loc.line,
            .end_column = loc.column + 1,
        }, "source text is not valid UTF-8");
        return result;
    }

    var pos: usize = 0;
    // A single BOM at the very beginning is ignored; spans still refer
    // to byte offsets in the original input (spec §2.1).
    if (std.mem.startsWith(u8, source_text, "\xEF\xBB\xBF")) pos = 3;

    var indent_stack: std.ArrayList(u32) = .empty;
    defer indent_stack.deinit(allocator);
    try indent_stack.append(allocator, 0);

    var line_no: u32 = 1;
    var eof_line: u32 = 1;
    var eof_column: u32 = 1;

    while (pos < source_text.len) {
        const line_start = pos;

        // Find the physical line: content up to LF or EOF, with a CR
        // immediately before LF forming a CRLF terminator.
        var lf_index: ?usize = null;
        var scan: usize = pos;
        while (scan < source_text.len) {
            if (source_text[scan] == '\n') {
                lf_index = scan;
                break;
            }
            scan += 1;
        }
        const has_terminator = lf_index != null;
        var content_end = lf_index orelse source_text.len;
        var terminator_len: usize = if (has_terminator) 1 else 0;
        if (has_terminator and content_end > line_start and source_text[content_end - 1] == '\r') {
            content_end -= 1;
            terminator_len = 2;
        }
        const terminator_start = content_end;

        // Leading spaces/tabs, then classification (§2.4): blank and
        // comment-only lines produce no tokens and leave the stack alone.
        var first_non_ws = line_start;
        while (first_non_ws < content_end and
            (source_text[first_non_ws] == ' ' or source_text[first_non_ws] == '\t')) : (first_non_ws += 1)
        {}

        const is_blank = first_non_ws >= content_end;
        const is_comment_only = !is_blank and source_text[first_non_ws] == '#';

        var content_end_column: u32 = 1;

        if (!is_blank and !is_comment_only) {
            // A tab anywhere in the indentation prefix is fatal (§2.4).
            var tab_at: ?usize = null;
            var t = line_start;
            while (t < first_non_ws) : (t += 1) {
                if (source_text[t] == '\t') {
                    tab_at = t;
                    break;
                }
            }
            if (tab_at) |tab_pos| {
                const col: u32 = @as(u32, @intCast(tab_pos - line_start)) + 1;
                try addDiag(&result, allocator, .tab_in_indentation, .{
                    .start = tab_pos,
                    .end = tab_pos + 1,
                    .line = line_no,
                    .column = col,
                    .end_line = line_no,
                    .end_column = col + 1,
                }, "tab character in indentation");
                result.clearTokens(allocator);
                return result;
            }

            const indent: u32 = @as(u32, @intCast(first_non_ws - line_start));
            const indent_span = Span{
                .start = line_start,
                .end = first_non_ws,
                .line = line_no,
                .column = 1,
                .end_line = line_no,
                .end_column = indent + 1,
            };

            const top = indent_stack.items[indent_stack.items.len - 1];
            if (indent > top) {
                try addToken(&result, allocator, .indent, indent_span, source_text[line_start..first_non_ws], null);
                try indent_stack.append(allocator, indent);
            } else if (indent < top) {
                while (indent_stack.items[indent_stack.items.len - 1] > indent) {
                    indent_stack.shrinkRetainingCapacity(indent_stack.items.len - 1);
                    try addToken(&result, allocator, .dedent, indent_span, source_text[line_start..first_non_ws], null);
                }
                if (indent_stack.items[indent_stack.items.len - 1] != indent) {
                    try addDiag(&result, allocator, .inconsistent_dedent, indent_span, "inconsistent dedent: indentation does not match any enclosing level");
                    result.clearTokens(allocator);
                    return result;
                }
            }

            // Tokenize the code on this line.
            var p = first_non_ws;
            var column: u32 = indent + 1;
            while (p < content_end) {
                const byte = source_text[p];

                if (byte == ' ' or byte == '\t') {
                    p += 1;
                    column += 1;
                    continue;
                }
                if (byte == '#') break; // comment to end of line
                if (byte == '\r') {
                    // A CR that is part of CRLF was stripped above, so
                    // any CR seen here is a lone CR (§2.1).
                    try addDiag(&result, allocator, .lone_carriage_return, .{
                        .start = p,
                        .end = p + 1,
                        .line = line_no,
                        .column = column,
                        .end_line = line_no,
                        .end_column = column + 1,
                    }, "lone carriage return outside a text literal");
                    p += 1;
                    column += 1;
                    continue;
                }
                if (byte == '"') {
                    const lit_start = p;
                    const lit_column = column;
                    p += 1;
                    column += 1;
                    var decoded: std.ArrayList(u8) = .empty;
                    errdefer decoded.deinit(allocator);
                    var bad_literal = false;
                    var closed = false;
                    while (p < content_end) {
                        const ch = source_text[p];
                        if (ch == '"') {
                            p += 1;
                            column += 1;
                            closed = true;
                            break;
                        }
                        if (ch == '\\') {
                            const esc_start = p;
                            const esc_column = column;
                            if (p + 1 >= content_end) {
                                try addDiag(&result, allocator, .invalid_escape_sequence, .{
                                    .start = esc_start,
                                    .end = p + 1,
                                    .line = line_no,
                                    .column = esc_column,
                                    .end_line = line_no,
                                    .end_column = esc_column + 1,
                                }, "incomplete escape sequence at end of line");
                                bad_literal = true;
                                p += 1;
                                column += 1;
                                break;
                            }
                            const esc = source_text[p + 1];
                            const mapped: ?u8 = switch (esc) {
                                '"' => '"',
                                '\\' => '\\',
                                'n' => '\n',
                                'r' => '\r',
                                't' => '\t',
                                else => null,
                            };
                            if (mapped) |m| {
                                try decoded.append(allocator, m);
                                p += 2;
                                column += 2;
                                continue;
                            }
                            if (esc == 'u') {
                                var q = p + 2;
                                var valid = true;
                                var digits: usize = 0;
                                var value: u32 = 0;
                                if (q >= content_end or source_text[q] != '{') {
                                    valid = false;
                                } else {
                                    q += 1;
                                    while (q < content_end) {
                                        const hv = hexDigitValue(source_text[q]) orelse break;
                                        if (digits < 6) value = value * 16 + hv;
                                        digits += 1;
                                        q += 1;
                                    }
                                    if (digits == 0 or digits > 6 or q >= content_end or source_text[q] != '}') {
                                        valid = false;
                                    } else if (value > 0x10FFFF or (value >= 0xD800 and value <= 0xDFFF)) {
                                        valid = false;
                                    } else {
                                        q += 1;
                                    }
                                }
                                if (valid) {
                                    var buf: [4]u8 = undefined;
                                    const encoded_len = std.unicode.utf8Encode(@as(u21, @intCast(value)), &buf) catch unreachable;
                                    try decoded.appendSlice(allocator, buf[0..encoded_len]);
                                    column += @as(u32, @intCast(q - esc_start));
                                    p = q;
                                } else {
                                    var next = q;
                                    if (next < content_end and source_text[next] == '}') next += 1;
                                    if (next <= esc_start + 1) next = esc_start + 2;
                                    try addDiag(&result, allocator, .invalid_escape_sequence, .{
                                        .start = esc_start,
                                        .end = @min(next, content_end),
                                        .line = line_no,
                                        .column = esc_column,
                                        .end_line = line_no,
                                        .end_column = esc_column + @as(u32, @intCast(@min(next, content_end) - esc_start)),
                                    }, "invalid unicode escape sequence");
                                    bad_literal = true;
                                    column += @as(u32, @intCast(next - esc_start));
                                    p = next;
                                }
                                continue;
                            }
                            try addDiag(&result, allocator, .invalid_escape_sequence, .{
                                .start = esc_start,
                                .end = p + 2,
                                .line = line_no,
                                .column = esc_column,
                                .end_line = line_no,
                                .end_column = esc_column + 2,
                            }, "unsupported escape sequence");
                            bad_literal = true;
                            p += 2;
                            column += 2;
                            continue;
                        }
                        // Ordinary scalar (raw CR not followed by LF and
                        // raw tab are allowed inside a literal, §3.3).
                        const clen = scalarLen(ch);
                        const endp = @min(p + clen, content_end);
                        try decoded.appendSlice(allocator, source_text[p..endp]);
                        p = endp;
                        column += 1;
                    }
                    if (!closed) {
                        try addDiag(&result, allocator, .unterminated_text_literal, .{
                            .start = lit_start,
                            .end = p,
                            .line = line_no,
                            .column = lit_column,
                            .end_line = line_no,
                            .end_column = column,
                        }, "unterminated text literal");
                        decoded.deinit(allocator);
                    } else if (bad_literal) {
                        decoded.deinit(allocator);
                    } else {
                        const owned = try decoded.toOwnedSlice(allocator);
                        try addToken(&result, allocator, .text_literal, .{
                            .start = lit_start,
                            .end = p,
                            .line = line_no,
                            .column = lit_column,
                            .end_line = line_no,
                            .end_column = column,
                        }, source_text[lit_start..p], owned);
                    }
                    continue;
                }
                if (std.ascii.isDigit(byte)) {
                    const start = p;
                    const start_column = column;
                    var value: u64 = 0;
                    var out_of_range = false;
                    while (p < content_end and
                        (std.ascii.isDigit(source_text[p]) or source_text[p] == '_')) : (p += 1)
                    {
                        const d = source_text[p];
                        if (d != '_') {
                            const digit: u64 = d - '0';
                            if (value > (9223372036854775807 - digit) / 10) {
                                out_of_range = true;
                            } else if (!out_of_range) {
                                value = value * 10 + digit;
                            }
                        }
                        column += 1;
                    }
                    const lexeme = source_text[start..p];
                    const span = Span{
                        .start = start,
                        .end = p,
                        .line = line_no,
                        .column = start_column,
                        .end_line = line_no,
                        .end_column = column,
                    };
                    if (std.mem.endsWith(u8, lexeme, "_") or std.mem.indexOf(u8, lexeme, "__") != null) {
                        try addDiag(&result, allocator, .malformed_integer_literal, span, "malformed integer literal: underscores must appear singly between digits");
                    } else if (out_of_range) {
                        try addDiag(&result, allocator, .integer_literal_out_of_range, span, "integer literal is outside the signed 64-bit range");
                    }
                    try addToken(&result, allocator, .integer_literal, span, lexeme, null);
                    continue;
                }
                if (std.ascii.isAlphabetic(byte) or byte == '_') {
                    const start = p;
                    const start_column = column;
                    while (p < content_end and
                        (std.ascii.isAlphanumeric(source_text[p]) or source_text[p] == '_')) : (p += 1)
                    {}
                    column += @as(u32, @intCast(p - start));
                    const word = source_text[start..p];
                    try addToken(&result, allocator, keywordKind(word) orelse .identifier, .{
                        .start = start,
                        .end = p,
                        .line = line_no,
                        .column = start_column,
                        .end_line = line_no,
                        .end_column = column,
                    }, word, null);
                    continue;
                }
                const symbol_kind: ?TokenKind = switch (byte) {
                    '+' => .plus,
                    '-' => .minus,
                    '*' => .star,
                    '/' => .slash,
                    '%' => .percent,
                    '(' => .l_paren,
                    ')' => .r_paren,
                    ',' => .comma,
                    ':' => .colon,
                    else => null,
                };
                if (symbol_kind) |kind| {
                    try addToken(&result, allocator, kind, .{
                        .start = p,
                        .end = p + 1,
                        .line = line_no,
                        .column = column,
                        .end_line = line_no,
                        .end_column = column + 1,
                    }, source_text[p .. p + 1], null);
                    p += 1;
                    column += 1;
                    continue;
                }
                // Anything else (including other Unicode whitespace and
                // non-ASCII letters outside literals/comments, §2.3) is
                // a lexical error; skip one scalar and keep going.
                const clen = scalarLen(byte);
                const endp = @min(p + clen, content_end);
                try addDiag(&result, allocator, .invalid_character, .{
                    .start = p,
                    .end = endp,
                    .line = line_no,
                    .column = column,
                    .end_line = line_no,
                    .end_column = column + 1,
                }, "invalid character outside a text literal or comment");
                p = endp;
                column += 1;
            }
            content_end_column = column;

            // One NEWLINE per code line: the real terminator, or a
            // synthesized one when the final line omits it (§2.4).
            if (has_terminator) {
                try addToken(&result, allocator, .newline, .{
                    .start = terminator_start,
                    .end = terminator_start + terminator_len,
                    .line = line_no,
                    .column = content_end_column,
                    .end_line = line_no,
                    .end_column = content_end_column + 1,
                }, source_text[terminator_start .. terminator_start + terminator_len], null);
            } else {
                try addToken(&result, allocator, .newline, .{
                    .start = content_end,
                    .end = content_end,
                    .line = line_no,
                    .column = content_end_column,
                    .end_line = line_no,
                    .end_column = content_end_column,
                }, "", null);
            }
        } else {
            // Blank/comment-only line: only the column matters for EOF
            // span bookkeeping when it is the unterminated final line.
            content_end_column = @as(u32, @intCast(content_end - line_start)) + 1;
        }

        if (has_terminator) {
            pos = terminator_start + terminator_len;
            line_no += 1;
            eof_line = line_no;
            eof_column = 1;
        } else {
            pos = source_text.len;
            eof_line = line_no;
            eof_column = content_end_column;
        }
    }

    // EOF: dedent every level above 0, then EOF (§2.4).
    while (indent_stack.items.len > 1) {
        indent_stack.shrinkRetainingCapacity(indent_stack.items.len - 1);
        try addToken(&result, allocator, .dedent, .{
            .start = source_text.len,
            .end = source_text.len,
            .line = eof_line,
            .column = eof_column,
            .end_line = eof_line,
            .end_column = eof_column,
        }, "", null);
    }
    try addToken(&result, allocator, .eof, .{
        .start = source_text.len,
        .end = source_text.len,
        .line = eof_line,
        .column = eof_column,
        .end_line = eof_line,
        .end_column = eof_column,
    }, "", null);

    return result;
}

// ---------------------------------------------------------------------------
// Tests: normative LEX fixtures from
// docs/architecture/lexer-parser-test-vectors.md (lexer-level expectations;
// vectors whose expected outcome is a *parser* error still pin the token
// stream, which is what is asserted here), plus lexical error cases from
// core spec §11 and §3.2/§3.3.

fn expectKinds(src: []const u8, expected: []const TokenKind) !void {
    var result = try lex(std.testing.allocator, src);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    try std.testing.expectEqual(expected.len, result.tokens.items.len);
    for (expected, result.tokens.items) |kind, token| {
        try std.testing.expectEqual(kind, token.kind);
    }
}

fn expectDiag(src: []const u8, code: DiagCode) !void {
    var result = try lex(std.testing.allocator, src);
    defer result.deinit(std.testing.allocator);
    for (result.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected diagnostic {s} for input {s}, got {d} diagnostics\n", .{ code.asStr(), src, result.diagnostics.items.len });
    return error.TestUnexpectedResult;
}

test "LEX-01 basic block tokens" {
    try expectKinds("if true:\n    say \"x\"\n", &.{
        .@"if", .true, .colon, .newline, .indent, .say, .text_literal, .newline, .dedent, .eof,
    });
}

test "LEX-02 blank and comment-only lines are ignored" {
    try expectKinds("if true:\n\n    # note\n    say \"x\"\n", &.{
        .@"if", .true, .colon, .newline, .indent, .say, .text_literal, .newline, .dedent, .eof,
    });
}

test "LEX-03 and LEX-04 trailing comments are stripped" {
    try expectKinds("say \"x\" # hi\n", &.{ .say, .text_literal, .newline, .eof });
    try expectKinds("if true: # c\n    say \"x\"\n", &.{
        .@"if", .true, .colon, .newline, .indent, .say, .text_literal, .newline, .dedent, .eof,
    });
}

test "LEX-05 nested blocks" {
    try expectKinds("if true:\n    if true:\n        say \"a\"\nsay \"b\"\n", &.{
        .@"if", .true,         .colon,   .newline, .indent,
        .@"if", .true,         .colon,   .newline, .indent,
        .say,   .text_literal, .newline, .dedent,  .dedent,
        .say,   .text_literal, .newline, .eof,
    });
}

test "LEX-06 and LEX-07 synthesized newline at EOF" {
    try expectKinds("say \"x\"", &.{ .say, .text_literal, .newline, .eof });
    try expectKinds("if true:\n    say \"x\"", &.{
        .@"if", .true, .colon, .newline, .indent, .say, .text_literal, .newline, .dedent, .eof,
    });
}

test "LEX-08 and LEX-09 empty block token streams (parser rejects later)" {
    try expectKinds("if true:\n", &.{ .@"if", .true, .colon, .newline, .eof });
    try expectKinds("if true:\nsay \"x\"\n", &.{
        .@"if", .true, .colon, .newline, .say, .text_literal, .newline, .eof,
    });
}

test "LEX-10 tab in indentation is a fatal lexical diagnostic" {
    try expectDiag("\tsay \"x\"\n", .tab_in_indentation);
    try expectDiag("if true:\n\tsay \"x\"\n", .tab_in_indentation);
    var result = try lex(std.testing.allocator, "\tsay \"x\"\n");
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.tokens.items.len);
}

test "LEX-11 tabs as separators after the first token are legal" {
    try expectKinds("let\tx\tbe\t1\n", &.{ .let, .identifier, .be, .integer_literal, .newline, .eof });
}

test "LEX-12 CRLF is equivalent to LF" {
    try expectKinds("say \"x\"\r\nsay \"y\"\r\n", &.{
        .say, .text_literal, .newline, .say, .text_literal, .newline, .eof,
    });
}

test "LEX-13 inconsistent dedent is a fatal lexical diagnostic" {
    try expectDiag("if true:\n        say \"a\"\n    say \"b\"\n", .inconsistent_dedent);
}

test "LEX-14 unexpected indent is lexical INDENT (parser rejects later)" {
    try expectKinds("say \"a\"\n    say \"b\"\n", &.{
        .say, .text_literal, .newline, .indent, .say, .text_literal, .newline, .dedent, .eof,
    });
}

test "LEX-15 comment/blank-only input is an empty program" {
    try expectKinds("# hi\n\n   \n", &.{.eof});
    try expectKinds("", &.{.eof});
}

test "LEX-16 lone CR outside a literal is a lexical error" {
    try expectDiag("say \"x\"\rsay \"y\"\n", .lone_carriage_return);
}

test "LEX-17 raw CR inside a text literal is content" {
    var result = try lex(std.testing.allocator, "say \"a\rb\"\n");
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    try std.testing.expectEqual(TokenKind.text_literal, result.tokens.items[1].kind);
    try std.testing.expectEqualStrings("a\rb", result.tokens.items[1].text_value.?);
}

test "LEX-18 BOM is skipped and spans count from after it" {
    const src = "\xEF\xBB\xBF" ++ "say \"x\"\n";
    var result = try lex(std.testing.allocator, src);
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    const first = result.tokens.items[0];
    try std.testing.expectEqual(TokenKind.say, first.kind);
    try std.testing.expectEqual(@as(usize, 3), first.span.start);
    try std.testing.expectEqual(@as(u32, 1), first.span.line);
    try std.testing.expectEqual(@as(u32, 1), first.span.column);
}

test "LEX-19 same-line block body token stream (parser rejects later)" {
    try expectKinds("if true: say \"x\"\n", &.{
        .@"if", .true, .colon, .say, .text_literal, .newline, .eof,
    });
}

test "LEX-20 else at the if indentation" {
    try expectKinds("if true:\n    say \"a\"\nelse:\n    say \"b\"\n", &.{
        .@"if",        .true,    .colon,   .newline, .indent,  .say,    .text_literal,
        .newline,      .dedent,  .@"else", .colon,   .newline, .indent, .say,
        .text_literal, .newline, .dedent,  .eof,
    });
}

test "text literal escapes decode to their values" {
    var result = try lex(std.testing.allocator, "say \"a\\n\\t\\\"b\\\\\\u{41}\"\n");
    defer result.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 0), result.diagnostics.items.len);
    try std.testing.expectEqualStrings("a\n\t\"b\\A", result.tokens.items[1].text_value.?);
}

test "lexical errors: malformed literals, escapes, characters, UTF-8" {
    try expectDiag("say \"unterminated\n", .unterminated_text_literal);
    try expectDiag("say \"bad\\q\"\n", .invalid_escape_sequence);
    try expectDiag("say \"bad\\u{D800}\"\n", .invalid_escape_sequence);
    try expectDiag("say \"bad\\u{}\"\n", .invalid_escape_sequence);
    try expectDiag("say \"bad\\u{110000}\"\n", .invalid_escape_sequence);
    try expectDiag("say 1__000\n", .malformed_integer_literal);
    try expectDiag("say 100_\n", .malformed_integer_literal);
    try expectDiag("say 9223372036854775808\n", .integer_literal_out_of_range);
    try expectDiag("say $\n", .invalid_character);
    try expectDiag("say \"x\"\x0B\n", .invalid_character); // vertical tab (§2.3)
    try expectDiag("say \xFF\n", .invalid_utf8);
    // Largest in-range literal and underscored forms are accepted.
    try expectKinds("say 9223372036854775807\n", &.{ .say, .integer_literal, .newline, .eof });
    try expectKinds("say 1_000_000\n", &.{ .say, .integer_literal, .newline, .eof });
}

test "seeded mutations of valid sources never crash the lexer" {
    // Deterministic mutation regression that runs in every normal
    // `zig build test` (and therefore in CI), complementing the
    // continuous fuzz test below: byte replacements and truncations of
    // valid SAY sources must only ever yield tokens/diagnostics.
    const seeds = [_][]const u8{
        "say \"hi\"\n",
        "if true:\n    say \"x\"\nelse:\n    say \"y\"\n",
        "let x be 1_000\nrepeat 3 times:\n    set x to x + 1\n",
    };
    const alphabet = "abcxyz01_ \t\n\r\"#:\\u{}+-";
    var state: u64 = 0x2545_F491_4F6C_DD1D;
    const nextRand = struct {
        fn f(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.f;
    for (0..500) |iter| {
        const seed = seeds[iter % seeds.len];
        var buf: [128]u8 = undefined;
        @memcpy(buf[0..seed.len], seed);
        var len = seed.len;
        const mutations = nextRand(&state) % 5;
        for (0..mutations) |_| {
            if (len == 0) break;
            const pos: usize = @intCast(nextRand(&state) % @as(u64, @intCast(len)));
            buf[pos] = alphabet[@intCast(nextRand(&state) % alphabet.len)];
        }
        if (nextRand(&state) % 3 == 0) {
            len = @intCast(nextRand(&state) % @as(u64, @intCast(len + 1)));
        }
        const input = buf[0..len];
        var result = try lex(std.testing.allocator, input);
        defer result.deinit(std.testing.allocator);
        for (result.tokens.items) |token| {
            try std.testing.expect(token.span.start <= token.span.end);
            try std.testing.expect(token.span.end <= input.len);
        }
        for (result.diagnostics.items) |diag| {
            try std.testing.expect(diag.span.start <= diag.span.end);
            try std.testing.expect(diag.span.end <= input.len);
        }
        if (result.tokens.items.len > 0) {
            try std.testing.expectEqual(TokenKind.eof, result.tokens.items[result.tokens.items.len - 1].kind);
        }
    }
}

test "fuzz lexer never crashes on arbitrary or mutated input" {
    return std.testing.fuzz({}, testOneInput, .{});
}

fn testOneInput(_: void, smith: *std.testing.Smith) !void {
    @disableInstrumentation();
    var buf: [256]u8 = undefined;
    const len = smith.sliceWeightedBytes(&buf, &.{
        .rangeAtMost(u8, 0x00, 0xff, 1),
        .rangeAtMost(u8, 'a', 'z', 3),
        .value(u8, '\n', 4),
        .value(u8, '\t', 2),
        .value(u8, '\r', 2),
        .value(u8, ' ', 3),
        .value(u8, '"', 2),
        .value(u8, ':', 2),
        .value(u8, '#', 1),
        .value(u8, '\\', 1),
    });
    const input = buf[0..len];
    var result = try lex(std.testing.allocator, input);
    defer result.deinit(std.testing.allocator);
    for (result.tokens.items) |token| {
        try std.testing.expect(token.span.start <= token.span.end);
        try std.testing.expect(token.span.end <= input.len);
    }
    if (result.tokens.items.len > 0) {
        try std.testing.expectEqual(TokenKind.eof, result.tokens.items[result.tokens.items.len - 1].kind);
    }
}
