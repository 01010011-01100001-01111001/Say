const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Span = struct {
    start: usize,
    end: usize,
    line: u32,
    col: u32,

    pub fn formatLoc(self: Span, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d}:{d}", .{ self.line, self.col }) catch "0:0";
    }
};

pub const DiagCode = enum {
    E001, // Invalid token, encoding or indentation
    E010, // Invalid sentence or trailing words
    E011, // Ambiguous compound Add
    E020, // Unknown name or function
    E021, // Duplicate declaration or shadowing
    E030, // Type mismatch
    E040, // Recursive call graph
    E050, // Literal outside signed range
    E060, // Excessive nesting

    pub fn asStr(self: DiagCode) []const u8 {
        return @tagName(self);
    }
};

pub const Diagnostic = struct {
    code: DiagCode,
    span: Span,
    message: []const u8,
    hint: ?[]const u8 = null,
    secondary_span: ?Span = null,
};

pub const DiagBag = struct {
    items: std.ArrayList(Diagnostic) = .empty,
    max_errors: usize = 20,

    pub fn deinit(self: *DiagBag, allocator: Allocator) void {
        for (self.items.items) |d| {
            allocator.free(d.message);
            if (d.hint) |h| allocator.free(h);
        }
        self.items.deinit(allocator);
    }

    pub fn hasErrors(self: *const DiagBag) bool {
        return self.items.items.len > 0;
    }

    pub fn isFull(self: *const DiagBag) bool {
        return self.items.items.len >= self.max_errors;
    }

    pub fn add(
        self: *DiagBag,
        allocator: Allocator,
        code: DiagCode,
        span: Span,
        comptime fmt: []const u8,
        args: anytype,
    ) !void {
        if (self.isFull()) return;
        const msg = try std.fmt.allocPrint(allocator, fmt, args);
        try self.items.append(allocator, .{
            .code = code,
            .span = span,
            .message = msg,
        });
    }

    pub fn addWithHint(
        self: *DiagBag,
        allocator: Allocator,
        code: DiagCode,
        span: Span,
        secondary: ?Span,
        message: []const u8,
        hint: []const u8,
    ) !void {
        if (self.isFull()) return;
        try self.items.append(allocator, .{
            .code = code,
            .span = span,
            .secondary_span = secondary,
            .message = try allocator.dupe(u8, message),
            .hint = try allocator.dupe(u8, hint),
        });
    }

    pub fn render(self: *const DiagBag, writer: anytype, filename: []const u8, src: []const u8) !void {
        for (self.items.items) |d| {
            try writer.print("{s}:{d}:{d}: error[{s}]: {s}\n", .{
                filename,
                d.span.line,
                d.span.col,
                d.code.asStr(),
                d.message,
            });
            if (lineSlice(src, d.span.line)) |line_text| {
                try writer.print("  |\n{d: >4} | {s}\n  | ", .{ d.span.line, line_text });
                var i: u32 = 1;
                while (i < d.span.col) : (i += 1) {
                    try writer.writeByte(' ');
                }
                const width = @max(@as(usize, 1), d.span.end -| d.span.start);
                const cap_w = @min(width, 40);
                for (0..cap_w) |_| try writer.writeByte('^');
                try writer.writeByte('\n');
            }
            if (d.secondary_span) |sec| {
                try writer.print("  note: previous declaration at {s}:{d}:{d}\n", .{
                    filename,
                    sec.line,
                    sec.col,
                });
            }
            if (d.hint) |h| {
                try writer.print("  help: {s}\n", .{h});
            }
        }
    }
};

fn lineSlice(src: []const u8, target_line: u32) ?[]const u8 {
    if (target_line == 0) return null;
    var line: u32 = 1;
    var start: usize = 0;
    var i: usize = 0;
    while (i < src.len) : (i += 1) {
        if (src[i] == '\n') {
            if (line == target_line) {
                var end = i;
                if (end > start and src[end - 1] == '\r') end -= 1;
                return src[start..end];
            }
            line += 1;
            start = i + 1;
        }
    }
    if (line == target_line and start <= src.len) {
        var end = src.len;
        if (end > start and src[end - 1] == '\r') end -= 1;
        return src[start..end];
    }
    return null;
}

pub const TokenKind = enum {
    word,
    integer,
    string,
    period,
    comma,
    lparen,
    rparen,
    newline,
    indent,
    dedent,
    eof,
};

pub const Token = struct {
    kind: TokenKind,
    lexeme: []const u8,
    span: Span,
    int_value: i64 = 0,
    str_value: []const u8 = "",
};

pub const Comment = struct {
    line: u32,
    indent: u32,
    text: []const u8,
    inline_after_code: bool,
};

pub const LexResult = struct {
    tokens: std.ArrayList(Token) = .empty,
    comments: std.ArrayList(Comment) = .empty,
    owned_strings: std.ArrayList([]u8) = .empty,

    pub fn deinit(self: *LexResult, allocator: Allocator) void {
        self.tokens.deinit(allocator);
        self.comments.deinit(allocator);
        for (self.owned_strings.items) |s| allocator.free(s);
        self.owned_strings.deinit(allocator);
    }
};

pub const reserved_words = [_][]const u8{
    "add",
    "all",
    "an",
    "as",
    "be",
    "by",
    "compute",
    "equal",
    "false",
    "find",
    "from",
    "greater",
    "if",
    "increase",
    "input",
    "integer",
    "is",
    "less",
    "let",
    "minus",
    "numbers",
    "of",
    "otherwise",
    "plus",
    "repeat",
    "return",
    "say",
    "set",
    "squares",
    "than",
    "the",
    "times",
    "to",
    "true",
    "using",
};

pub fn isReservedWord(word: []const u8) bool {
    for (reserved_words) |rw| {
        if (std.ascii.eqlIgnoreCase(word, rw)) return true;
    }
    return false;
}

pub fn lex(allocator: Allocator, src: []const u8, diags: *DiagBag) !LexResult {
    var result: LexResult = .{};
    errdefer result.deinit(allocator);

    // 1. Validate UTF-8 first
    if (!std.unicode.utf8ValidateSlice(src)) {
        const bad_pos = findInvalidUtf8Byte(src);
        const loc = computeLineCol(src, bad_pos);
        try diags.add(
            allocator,
            .E001,
            .{ .start = bad_pos, .end = @min(bad_pos + 1, src.len), .line = loc.line, .col = loc.col },
            "invalid UTF-8 byte sequence; SAY source files must be valid UTF-8",
            .{},
        );
        try result.tokens.append(allocator, .{
            .kind = .eof,
            .lexeme = "",
            .span = .{ .start = src.len, .end = src.len, .line = loc.line, .col = loc.col },
        });
        return result;
    }

    var indent_stack: std.ArrayList(u32) = .empty;
    defer indent_stack.deinit(allocator);
    try indent_stack.append(allocator, 0);

    var pos: usize = 0;
    var line: u32 = 1;

    while (pos < src.len) {
        const line_start = pos;
        var line_end = pos;
        while (line_end < src.len and src[line_end] != '\n') : (line_end += 1) {}

        var content_end = line_end;
        if (content_end > line_start and src[content_end - 1] == '\r') {
            content_end -= 1;
        }
        const next_pos = if (line_end < src.len) line_end + 1 else line_end;

        // Measure leading spaces, reject leading tabs
        var i = line_start;
        var col: u32 = 1;
        var spaces: u32 = 0;
        var had_tab_indent = false;
        while (i < content_end) {
            if (src[i] == ' ') {
                spaces += 1;
                i += 1;
                col += 1;
            } else if (src[i] == '\t') {
                if (!had_tab_indent) {
                    had_tab_indent = true;
                    try diags.add(
                        allocator,
                        .E001,
                        .{ .start = i, .end = i + 1, .line = line, .col = col },
                        "tab character is not allowed outside strings; use 4 spaces for indentation",
                        .{},
                    );
                }
                i += 1;
                col += 1;
            } else {
                break;
            }
        }

        // Blank line or comment-only line
        if (i == content_end) {
            pos = next_pos;
            line += 1;
            continue;
        }
        if (src[i] == '#') {
            try result.comments.append(allocator, .{
                .line = line,
                .indent = spaces,
                .text = src[i..content_end],
                .inline_after_code = false,
            });
            pos = next_pos;
            line += 1;
            continue;
        }

        // Emit INDENT / DEDENT based on leading spaces
        const current_indent = indent_stack.items[indent_stack.items.len - 1];
        if (!had_tab_indent) {
            if (spaces > current_indent) {
                if (spaces != current_indent + 4) {
                    try diags.add(
                        allocator,
                        .E001,
                        .{ .start = line_start, .end = i, .line = line, .col = 1 },
                        "expected indentation of {d} spaces (4 more than previous level {d}), found {d}",
                        .{ current_indent + 4, current_indent, spaces },
                    );
                }
                try indent_stack.append(allocator, spaces);
                try result.tokens.append(allocator, .{
                    .kind = .indent,
                    .lexeme = "",
                    .span = .{ .start = line_start, .end = i, .line = line, .col = 1 },
                });
            } else if (spaces < current_indent) {
                while (indent_stack.items.len > 1 and indent_stack.items[indent_stack.items.len - 1] > spaces) {
                    _ = indent_stack.pop();
                    try result.tokens.append(allocator, .{
                        .kind = .dedent,
                        .lexeme = "",
                        .span = .{ .start = line_start, .end = i, .line = line, .col = 1 },
                    });
                }
                if (indent_stack.items[indent_stack.items.len - 1] != spaces) {
                    try diags.add(
                        allocator,
                        .E001,
                        .{ .start = line_start, .end = i, .line = line, .col = 1 },
                        "inconsistent dedent to {d} spaces; expected {d} spaces",
                        .{ spaces, indent_stack.items[indent_stack.items.len - 1] },
                    );
                }
            }
        }

        // Lex tokens on this physical line
        while (i < content_end) {
            const c = src[i];
            if (c == ' ') {
                i += 1;
                col += 1;
                continue;
            }
            if (c == '\t') {
                try diags.add(
                    allocator,
                    .E001,
                    .{ .start = i, .end = i + 1, .line = line, .col = col },
                    "tab character is not allowed outside strings",
                    .{},
                );
                i += 1;
                col += 1;
                continue;
            }
            if (c == '#') {
                try result.comments.append(allocator, .{
                    .line = line,
                    .indent = spaces,
                    .text = src[i..content_end],
                    .inline_after_code = true,
                });
                break;
            }
            if (c == '.') {
                try result.tokens.append(allocator, .{
                    .kind = .period,
                    .lexeme = src[i .. i + 1],
                    .span = .{ .start = i, .end = i + 1, .line = line, .col = col },
                });
                i += 1;
                col += 1;
                continue;
            }
            if (c == ',') {
                try result.tokens.append(allocator, .{
                    .kind = .comma,
                    .lexeme = src[i .. i + 1],
                    .span = .{ .start = i, .end = i + 1, .line = line, .col = col },
                });
                i += 1;
                col += 1;
                continue;
            }
            if (c == '(') {
                try result.tokens.append(allocator, .{
                    .kind = .lparen,
                    .lexeme = src[i .. i + 1],
                    .span = .{ .start = i, .end = i + 1, .line = line, .col = col },
                });
                i += 1;
                col += 1;
                continue;
            }
            if (c == ')') {
                try result.tokens.append(allocator, .{
                    .kind = .rparen,
                    .lexeme = src[i .. i + 1],
                    .span = .{ .start = i, .end = i + 1, .line = line, .col = col },
                });
                i += 1;
                col += 1;
                continue;
            }
            if (c == '"') {
                const start_i = i;
                const start_col = col;
                i += 1;
                col += 1;
                var buf: std.ArrayList(u8) = .empty;
                errdefer buf.deinit(allocator);
                var closed = false;
                while (i < content_end) {
                    const ch = src[i];
                    if (ch == '"') {
                        i += 1;
                        col += 1;
                        closed = true;
                        break;
                    }
                    if (ch == '\\') {
                        if (i + 1 >= content_end) {
                            try diags.add(
                                allocator,
                                .E001,
                                .{ .start = i, .end = content_end, .line = line, .col = col },
                                "unterminated escape sequence in string literal",
                                .{},
                            );
                            i = content_end;
                            break;
                        }
                        const esc = src[i + 1];
                        switch (esc) {
                            '"' => try buf.append(allocator, '"'),
                            '\\' => try buf.append(allocator, '\\'),
                            'n' => try buf.append(allocator, '\n'),
                            't' => try buf.append(allocator, '\t'),
                            else => {
                                try diags.add(
                                    allocator,
                                    .E001,
                                    .{ .start = i, .end = i + 2, .line = line, .col = col },
                                    "unsupported escape '\\{c}'; only \\\", \\\\, \\n, and \\t are allowed",
                                    .{esc},
                                );
                            },
                        }
                        i += 2;
                        col += 2;
                        continue;
                    }
                    const cp_len = std.unicode.utf8ByteSequenceLength(ch) catch 1;
                    const step = @min(cp_len, content_end - i);
                    try buf.appendSlice(allocator, src[i .. i + step]);
                    i += step;
                    col += 1;
                }
                if (!closed) {
                    buf.deinit(allocator);
                    try diags.add(
                        allocator,
                        .E001,
                        .{ .start = start_i, .end = content_end, .line = line, .col = start_col },
                        "unterminated string literal; expected closing '\"'",
                        .{},
                    );
                } else {
                    const owned = try buf.toOwnedSlice(allocator);
                    try result.owned_strings.append(allocator, owned);
                    try result.tokens.append(allocator, .{
                        .kind = .string,
                        .lexeme = src[start_i..i],
                        .span = .{ .start = start_i, .end = i, .line = line, .col = start_col },
                        .str_value = owned,
                    });
                }
                continue;
            }
            // Decimal integer literal with optional adjacent minus sign
            if (std.ascii.isDigit(c) or (c == '-' and i + 1 < content_end and std.ascii.isDigit(src[i + 1]))) {
                const start_i = i;
                const start_col = col;
                if (c == '-') {
                    i += 1;
                    col += 1;
                }
                while (i < content_end and std.ascii.isDigit(src[i])) {
                    i += 1;
                    col += 1;
                }
                const lexeme = src[start_i..i];
                const parsed = std.fmt.parseInt(i64, lexeme, 10) catch |err| switch (err) {
                    error.Overflow => {
                        try diags.add(
                            allocator,
                            .E050,
                            .{ .start = start_i, .end = i, .line = line, .col = start_col },
                            "integer literal '{s}' is outside signed 64-bit range (-9223372036854775808 to 9223372036854775807)",
                            .{lexeme},
                        );
                        try result.tokens.append(allocator, .{
                            .kind = .integer,
                            .lexeme = lexeme,
                            .span = .{ .start = start_i, .end = i, .line = line, .col = start_col },
                            .int_value = 0,
                        });
                        continue;
                    },
                    else => 0,
                };
                try result.tokens.append(allocator, .{
                    .kind = .integer,
                    .lexeme = lexeme,
                    .span = .{ .start = start_i, .end = i, .line = line, .col = start_col },
                    .int_value = parsed,
                });
                continue;
            }
            // ASCII word (keyword or identifier)
            if (std.ascii.isAlphabetic(c)) {
                const start_i = i;
                const start_col = col;
                while (i < content_end and (std.ascii.isAlphanumeric(src[i]) or src[i] == '_')) {
                    i += 1;
                    col += 1;
                }
                try result.tokens.append(allocator, .{
                    .kind = .word,
                    .lexeme = src[start_i..i],
                    .span = .{ .start = start_i, .end = i, .line = line, .col = start_col },
                });
                continue;
            }

            // Invalid character / non-ASCII identifier
            const cp_len = std.unicode.utf8ByteSequenceLength(c) catch 1;
            const step = @min(cp_len, content_end - i);
            try diags.add(
                allocator,
                .E001,
                .{ .start = i, .end = i + step, .line = line, .col = col },
                "unexpected character '{s}'; expected an ASCII word, integer, string, or punctuation",
                .{src[i .. i + step]},
            );
            i += step;
            col += 1;
        }

        // Physical line had tokens => emit synthetic NEWLINE
        try result.tokens.append(allocator, .{
            .kind = .newline,
            .lexeme = "\n",
            .span = .{ .start = content_end, .end = line_end, .line = line, .col = col },
        });

        pos = next_pos;
        line += 1;
    }

    // Close remaining open indentation blocks at EOF
    const eof_span = Span{ .start = src.len, .end = src.len, .line = line, .col = 1 };
    while (indent_stack.items.len > 1) {
        _ = indent_stack.pop();
        try result.tokens.append(allocator, .{
            .kind = .dedent,
            .lexeme = "",
            .span = eof_span,
        });
    }

    try result.tokens.append(allocator, .{
        .kind = .eof,
        .lexeme = "",
        .span = eof_span,
    });

    return result;
}

fn findInvalidUtf8Byte(src: []const u8) usize {
    var i: usize = 0;
    while (i < src.len) {
        const len = std.unicode.utf8ByteSequenceLength(src[i]) catch return i;
        if (i + len > src.len) return i;
        _ = std.unicode.utf8Decode(src[i .. i + len]) catch return i;
        i += len;
    }
    return src.len;
}

fn computeLineCol(src: []const u8, byte_pos: usize) struct { line: u32, col: u32 } {
    var line: u32 = 1;
    var col: u32 = 1;
    var i: usize = 0;
    while (i < byte_pos and i < src.len) {
        if (src[i] == '\n') {
            line += 1;
            col = 1;
            i += 1;
        } else {
            const len = std.unicode.utf8ByteSequenceLength(src[i]) catch 1;
            i += @min(len, src.len - i);
            col += 1;
        }
    }
    return .{ .line = line, .col = col };
}
