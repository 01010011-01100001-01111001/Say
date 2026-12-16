//! Parser and AST for SAY (Milestone 1, parser slice).
//!
//! Implements the full core grammar (§4) over the token stream produced
//! by `source.zig`, including the normative deterministic parsing rules:
//! token-based call lookahead, longest-match comparison phrases,
//! rejection of chained comparisons, and the precedence of `not`
//! (§7.1). This slice is syntax only — no name resolution, type checking,
//! or execution (those are Milestone 2).
//!
//! `SAY-PARSE-###` codes below are the parser entries in the diagnostic
//! catalogue drafted at M1 (overview §9). Codes are stable and must
//! never be reused for a different meaning.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const Span = source.Span;
const Token = source.Token;
const TokenKind = source.TokenKind;

pub const ParseDiagCode = enum {
    unexpected_token,
    expected_indent,
    expected_dedent,
    chained_comparison,
    non_call_expression_statement,
    expected_identifier,
    expected_type,
    expected_newline_after_colon,
    expected_expression,
    expected_colon,
    expected_times,
    deep_nesting_exceeded,

    pub fn asStr(self: ParseDiagCode) []const u8 {
        return switch (self) {
            .unexpected_token => "SAY-PARSE-001",
            .expected_indent => "SAY-PARSE-002",
            .expected_dedent => "SAY-PARSE-003",
            .chained_comparison => "SAY-PARSE-004",
            .non_call_expression_statement => "SAY-PARSE-005",
            .expected_identifier => "SAY-PARSE-006",
            .expected_type => "SAY-PARSE-007",
            .expected_newline_after_colon => "SAY-PARSE-008",
            .expected_expression => "SAY-PARSE-009",
            .expected_colon => "SAY-PARSE-010",
            .expected_times => "SAY-PARSE-011",
            .deep_nesting_exceeded => "SAY-PARSE-012",
        };
    }
};

pub const ParseDiagnostic = struct {
    code: ParseDiagCode,
    span: Span,
    message: []const u8,
};

pub const TypeKind = enum { integer, boolean, text };

pub const TypeAnn = struct {
    kind: TypeKind,
    span: Span,
};

pub const BinaryOp = enum {
    add,
    sub,
    mul,
    div,
    mod,
    eq,
    ne,
    lt,
    gt,
    le,
    ge,
    logic_and,
    logic_or,
};

pub const UnaryOp = enum { negate, logical_not };

pub const Expr = union(enum) {
    integer: struct { value: i64, span: Span },
    text: struct { value: []const u8, span: Span },
    boolean: struct { value: bool, span: Span },
    name: struct { name: []const u8, span: Span },
    call: struct {
        callee: []const u8,
        callee_span: Span,
        args: []*Expr,
        span: Span,
    },
    read_text: struct { span: Span },
    unary: struct {
        op: UnaryOp,
        operand: *Expr,
        op_span: Span,
        span: Span,
    },
    binary: struct {
        op: BinaryOp,
        left: *Expr,
        right: *Expr,
        op_span: Span,
        span: Span,
    },
    grouped: struct { inner: *Expr, span: Span },

    pub fn span(self: *const Expr) Span {
        return switch (self.*) {
            .integer => |v| v.span,
            .text => |v| v.span,
            .boolean => |v| v.span,
            .name => |v| v.span,
            .call => |v| v.span,
            .read_text => |v| v.span,
            .unary => |v| v.span,
            .binary => |v| v.span,
            .grouped => |v| v.span,
        };
    }
};

pub const Stmt = union(enum) {
    let_binding: struct {
        mutable: bool,
        name: []const u8,
        name_span: Span,
        type_ann: ?TypeAnn,
        value: *Expr,
        span: Span,
    },
    set: struct {
        name: []const u8,
        name_span: Span,
        value: *Expr,
        span: Span,
    },
    say: struct { value: *Expr, span: Span },
    if_stmt: struct {
        condition: *Expr,
        then_body: []Stmt,
        else_body: ?[]Stmt,
        span: Span,
    },
    while_stmt: struct {
        condition: *Expr,
        body: []Stmt,
        span: Span,
    },
    repeat_stmt: struct {
        count: *Expr,
        body: []Stmt,
        span: Span,
    },
    return_stmt: struct { value: *Expr, span: Span },
    stop_stmt: struct { span: Span },
    break_stmt: struct { span: Span },
    continue_stmt: struct { span: Span },
    call_stmt: struct { call: *Expr, span: Span },

    pub fn span(self: *const Stmt) Span {
        return switch (self.*) {
            .let_binding => |v| v.span,
            .set => |v| v.span,
            .say => |v| v.span,
            .if_stmt => |v| v.span,
            .while_stmt => |v| v.span,
            .repeat_stmt => |v| v.span,
            .return_stmt => |v| v.span,
            .stop_stmt => |v| v.span,
            .break_stmt => |v| v.span,
            .continue_stmt => |v| v.span,
            .call_stmt => |v| v.span,
        };
    }
};

pub const Param = struct {
    name: []const u8,
    name_span: Span,
    type_ann: TypeAnn,
    span: Span,
};

pub const FuncDef = struct {
    name: []const u8,
    name_span: Span,
    params: []Param,
    return_type: ?TypeAnn,
    body: []Stmt,
    span: Span,
};

pub const ProgramItem = union(enum) {
    function: FuncDef,
    statement: Stmt,
};

pub const Program = struct {
    arena: std.heap.ArenaAllocator,
    items: []ProgramItem,

    pub fn deinit(self: *Program) void {
        self.arena.deinit();
    }
};

pub const ParseResult = struct {
    program: Program,
    diagnostics: std.ArrayList(ParseDiagnostic) = .empty,

    pub fn deinit(self: *ParseResult, allocator: Allocator) void {
        self.program.deinit();
        self.diagnostics.deinit(allocator);
    }

    pub fn hasErrors(self: *const ParseResult) bool {
        return self.diagnostics.items.len > 0;
    }
};

fn spanFrom(start: Span, end: Span) Span {
    return .{
        .start = start.start,
        .end = end.end,
        .line = start.line,
        .column = start.column,
        .end_line = end.end_line,
        .end_column = end.end_column,
    };
}

/// Maximum expression/block nesting accepted by the parser. The same
/// 256 bound as the Agent IR document nesting limit (§10): deeper
/// nesting is a diagnostic (`SAY-PARSE-012`), never a crash from
/// unbounded recursive descent on adversarial input.
pub const max_nesting_depth = 256;

const Parser = struct {
    gpa: Allocator,
    arena: Allocator,
    tokens: []const Token,
    pos: usize = 0,
    diagnostics: *std.ArrayList(ParseDiagnostic),
    expr_depth: usize = 0,
    block_depth: usize = 0,

    fn isAtEnd(self: *const Parser) bool {
        return self.pos >= self.tokens.len or self.peek().kind == .eof;
    }

    fn peek(self: *const Parser) Token {
        if (self.pos < self.tokens.len) return self.tokens[self.pos];
        // Synthetic EOF so truncated token slices (e.g. after a fatal
        // lexer error) parse to diagnostics instead of crashing.
        const at: Span = if (self.tokens.len > 0) blk: {
            const last = self.tokens[self.tokens.len - 1].span;
            break :blk .{
                .start = last.end,
                .end = last.end,
                .line = last.end_line,
                .column = last.end_column,
                .end_line = last.end_line,
                .end_column = last.end_column,
            };
        } else .{ .start = 0, .end = 0, .line = 1, .column = 1, .end_line = 1, .end_column = 1 };
        return .{ .kind = .eof, .span = at, .lexeme = "" };
    }

    fn peekAt(self: *const Parser, offset: usize) Token {
        const saved = self.pos;
        const parser_copy = Parser{
            .gpa = self.gpa,
            .arena = self.arena,
            .tokens = self.tokens,
            .pos = saved + offset,
            .diagnostics = self.diagnostics,
        };
        return parser_copy.peek();
    }

    fn previous(self: *const Parser) Token {
        if (self.pos == 0 or self.tokens.len == 0) return self.peek();
        return self.tokens[@min(self.pos, self.tokens.len) - 1];
    }

    fn advance(self: *Parser) Token {
        const tok = self.peek();
        if (self.pos < self.tokens.len) self.pos += 1;
        return tok;
    }

    fn atWord(self: *const Parser, word: []const u8) bool {
        return std.mem.eql(u8, self.peek().lexeme, word);
    }

    fn startsWithWords(self: *const Parser, words: []const []const u8) bool {
        if (self.pos + words.len > self.tokens.len) return false;
        for (words, 0..) |word, i| {
            if (!std.mem.eql(u8, self.tokens[self.pos + i].lexeme, word)) return false;
        }
        return true;
    }

    fn consumeWords(self: *Parser, count: usize) Span {
        const first = self.peek().span;
        var last = first;
        for (0..count) |_| last = self.advance().span;
        return spanFrom(first, last);
    }

    fn addDiag(self: *Parser, code: ParseDiagCode, span: Span, message: []const u8) !void {
        try self.diagnostics.append(self.gpa, .{ .code = code, .span = span, .message = message });
    }

    fn syncLine(self: *Parser) void {
        while (true) {
            switch (self.peek().kind) {
                .newline => {
                    _ = self.advance();
                    return;
                },
                .eof, .dedent, .indent => return,
                else => _ = self.advance(),
            }
        }
    }

    fn expectNewline(self: *Parser) !bool {
        if (self.peek().kind == .newline) {
            _ = self.advance();
            return true;
        }
        try self.addDiag(.unexpected_token, self.peek().span, "expected end of statement (newline)");
        return false;
    }

    fn expectColon(self: *Parser) !bool {
        if (self.peek().kind == .colon) {
            _ = self.advance();
            return true;
        }
        try self.addDiag(.expected_colon, self.peek().span, "expected ':' to start the block");
        return false;
    }

    fn expectIdentifier(self: *Parser) !?Token {
        if (self.peek().kind == .identifier) return self.advance();
        try self.addDiag(.expected_identifier, self.peek().span, "expected an identifier");
        return null;
    }

    fn parseType(self: *Parser) !?TypeAnn {
        const tok = self.peek();
        const kind: TypeKind = switch (tok.kind) {
            .integer => .integer,
            .boolean => .boolean,
            .text => .text,
            else => {
                try self.addDiag(.expected_type, tok.span, "expected a type (integer, boolean, or text)");
                return null;
            },
        };
        _ = self.advance();
        return .{ .kind = kind, .span = tok.span };
    }

    fn newExpr(self: *Parser) !*Expr {
        return try self.arena.create(Expr);
    }

    fn emptyStmts(self: *Parser) ![]Stmt {
        return try self.arena.alloc(Stmt, 0);
    }

    // --- program -------------------------------------------------------

    fn parseProgramItems(self: *Parser, items: *std.ArrayList(ProgramItem)) !void {
        while (!self.isAtEnd()) {
            const before = self.pos;
            const tok = self.peek();
            if (tok.kind == .newline) {
                _ = self.advance();
                continue;
            }
            if (tok.kind == .dedent) {
                try self.addDiag(.unexpected_token, tok.span, "unexpected dedent outside a block");
                _ = self.advance();
                continue;
            }
            if (tok.kind == .define) {
                if (try self.parseFunctionDef()) |func| {
                    try items.append(self.arena, .{ .function = func });
                } else if (self.pos == before) {
                    _ = self.advance();
                }
                continue;
            }
            if (try self.parseStatement()) |stmt| {
                try items.append(self.arena, .{ .statement = stmt });
            }
            if (self.pos == before) _ = self.advance();
        }
    }

    fn parseFunctionDef(self: *Parser) !?FuncDef {
        const kw = self.advance(); // `define`
        const name_tok = (try self.expectIdentifier()) orelse {
            self.syncLine();
            return null;
        };

        var params: std.ArrayList(Param) = .empty;
        errdefer params.deinit(self.arena);
        if (self.peek().kind == .with) {
            _ = self.advance();
            while (true) {
                const param_name = (try self.expectIdentifier()) orelse {
                    self.syncLine();
                    return null;
                };
                if (self.peek().kind != .as) {
                    try self.addDiag(.unexpected_token, self.peek().span, "expected 'as' in parameter declaration");
                    self.syncLine();
                    return null;
                }
                _ = self.advance();
                const type_ann = (try self.parseType()) orelse {
                    self.syncLine();
                    return null;
                };
                try params.append(self.arena, .{
                    .name = param_name.lexeme,
                    .name_span = param_name.span,
                    .type_ann = type_ann,
                    .span = spanFrom(param_name.span, type_ann.span),
                });
                if (self.peek().kind != .comma) break;
                _ = self.advance();
            }
        }

        var return_type: ?TypeAnn = null;
        if (self.peek().kind == .returning) {
            _ = self.advance();
            return_type = (try self.parseType()) orelse {
                self.syncLine();
                return null;
            };
        }

        if (!try self.expectColon()) {
            self.syncLine();
            return null;
        }
        const body = try self.parseBlock();
        const owned_params = try params.toOwnedSlice(self.arena);
        return .{
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .params = owned_params,
            .return_type = return_type,
            .body = body,
            .span = spanFrom(kw.span, self.previous().span),
        };
    }

    fn parseBlock(self: *Parser) ![]Stmt {
        if (self.block_depth >= max_nesting_depth) {
            try self.addDiag(.deep_nesting_exceeded, self.peek().span, "block nesting exceeds the maximum depth");
            return try self.emptyStmts();
        }
        self.block_depth += 1;
        defer self.block_depth -= 1;
        if (self.peek().kind != .newline) {
            try self.addDiag(.expected_newline_after_colon, self.peek().span, "expected newline and indent after ':' (blocks cannot start on the same line)");
            return try self.emptyStmts();
        }
        _ = self.advance();
        if (self.peek().kind != .indent) {
            try self.addDiag(.expected_indent, self.peek().span, "expected an indented block (empty block)");
            return try self.emptyStmts();
        }
        _ = self.advance();

        var stmts: std.ArrayList(Stmt) = .empty;
        errdefer stmts.deinit(self.arena);
        while (self.peek().kind != .dedent and self.peek().kind != .eof) {
            const before = self.pos;
            if (try self.parseStatement()) |stmt| {
                try stmts.append(self.arena, stmt);
            }
            if (self.pos == before) _ = self.advance();
        }
        if (self.peek().kind == .dedent) {
            _ = self.advance();
        } else {
            try self.addDiag(.expected_dedent, self.peek().span, "expected dedent at end of block");
        }
        return try stmts.toOwnedSlice(self.arena);
    }

    // --- statements ----------------------------------------------------

    fn parseStatement(self: *Parser) Allocator.Error!?Stmt {
        const before = self.pos;
        const result = try self.parseStatementInner();
        if (result == null) {
            if (self.pos == before) _ = self.advance();
            self.syncLine();
        }
        return result;
    }

    fn parseStatementInner(self: *Parser) !?Stmt {
        const tok = self.peek();
        switch (tok.kind) {
            .let => return try self.parseLet(false),
            .mutable => return try self.parseLet(true),
            .set => return try self.parseSet(),
            .say => {
                const kw = self.advance();
                const value = (try self.parseExpr()) orelse return null;
                if (!try self.expectNewline()) return null;
                return .{ .say = .{ .value = value, .span = spanFrom(kw.span, value.span()) } };
            },
            .@"if" => return try self.parseIf(),
            .@"while" => return try self.parseWhile(),
            .repeat => return try self.parseRepeat(),
            .stop => {
                const kw = self.advance();
                if (!try self.expectNewline()) return null;
                return .{ .stop_stmt = .{ .span = kw.span } };
            },
            .@"break" => {
                const kw = self.advance();
                if (!try self.expectNewline()) return null;
                return .{ .break_stmt = .{ .span = kw.span } };
            },
            .@"continue" => {
                const kw = self.advance();
                if (!try self.expectNewline()) return null;
                return .{ .continue_stmt = .{ .span = kw.span } };
            },
            .define => {
                try self.addDiag(.unexpected_token, tok.span, "function definitions are only allowed at the top level");
                return null;
            },
            .indent => {
                try self.addDiag(.unexpected_token, tok.span, "unexpected indent without a preceding block header");
                return null;
            },
            .identifier => {
                if (std.mem.eql(u8, tok.lexeme, "return")) {
                    const kw = self.advance();
                    const value = (try self.parseExpr()) orelse return null;
                    if (!try self.expectNewline()) return null;
                    return .{ .return_stmt = .{ .value = value, .span = spanFrom(kw.span, value.span()) } };
                }
                return try self.parseCallStatement();
            },
            else => {
                try self.addDiag(.unexpected_token, tok.span, "expected a statement");
                return null;
            },
        }
    }

    fn parseCallStatement(self: *Parser) !?Stmt {
        const name_tok = self.peek();
        if (self.peekAt(1).kind != .l_paren) {
            try self.addDiag(.non_call_expression_statement, name_tok.span, "expression statements must be calls");
            return null;
        }
        const expr = (try self.parsePrimary()) orelse return null;
        if (!try self.expectNewline()) return null;
        return .{ .call_stmt = .{ .call = expr, .span = expr.span() } };
    }

    fn parseLet(self: *Parser, mutable: bool) !?Stmt {
        const kw = self.advance();
        const name_tok = (try self.expectIdentifier()) orelse return null;
        var type_ann: ?TypeAnn = null;
        if (self.peek().kind == .as) {
            _ = self.advance();
            type_ann = (try self.parseType()) orelse return null;
        }
        if (self.peek().kind != .be) {
            try self.addDiag(.unexpected_token, self.peek().span, "expected 'be' in binding declaration");
            return null;
        }
        _ = self.advance();
        const value = (try self.parseExpr()) orelse return null;
        if (!try self.expectNewline()) return null;
        return .{ .let_binding = .{
            .mutable = mutable,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .type_ann = type_ann,
            .value = value,
            .span = spanFrom(kw.span, value.span()),
        } };
    }

    fn parseSet(self: *Parser) !?Stmt {
        const kw = self.advance();
        const name_tok = (try self.expectIdentifier()) orelse return null;
        if (self.peek().kind != .to) {
            try self.addDiag(.unexpected_token, self.peek().span, "expected 'to' in set statement");
            return null;
        }
        _ = self.advance();
        const value = (try self.parseExpr()) orelse return null;
        if (!try self.expectNewline()) return null;
        return .{ .set = .{
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .value = value,
            .span = spanFrom(kw.span, value.span()),
        } };
    }

    fn parseIf(self: *Parser) !?Stmt {
        const kw = self.advance();
        const condition = (try self.parseExpr()) orelse return null;
        if (!try self.expectColon()) return null;
        const then_body = try self.parseBlock();

        var else_body: ?[]Stmt = null;
        if (self.peek().kind == .@"else") {
            _ = self.advance();
            if (!try self.expectColon()) return null;
            else_body = try self.parseBlock();
        }
        return .{ .if_stmt = .{
            .condition = condition,
            .then_body = then_body,
            .else_body = else_body,
            .span = spanFrom(kw.span, self.previous().span),
        } };
    }

    fn parseWhile(self: *Parser) !?Stmt {
        const kw = self.advance();
        const condition = (try self.parseExpr()) orelse return null;
        if (!try self.expectColon()) return null;
        const body = try self.parseBlock();
        return .{ .while_stmt = .{
            .condition = condition,
            .body = body,
            .span = spanFrom(kw.span, self.previous().span),
        } };
    }

    fn parseRepeat(self: *Parser) !?Stmt {
        const kw = self.advance();
        const count = (try self.parseExpr()) orelse return null;
        if (self.peek().kind != .times) {
            try self.addDiag(.expected_times, self.peek().span, "expected 'times' after the repeat count");
            return null;
        }
        _ = self.advance();
        if (!try self.expectColon()) return null;
        const body = try self.parseBlock();
        return .{ .repeat_stmt = .{
            .count = count,
            .body = body,
            .span = spanFrom(kw.span, self.previous().span),
        } };
    }

    // --- expressions ---------------------------------------------------

    fn makeBinary(self: *Parser, op: BinaryOp, left: *Expr, right: *Expr, op_span: Span) !*Expr {
        const expr = try self.newExpr();
        expr.* = .{ .binary = .{
            .op = op,
            .left = left,
            .right = right,
            .op_span = op_span,
            .span = spanFrom(left.span(), right.span()),
        } };
        return expr;
    }

    // The explicit error set breaks the inferred-error-set cycle in
    // the recursive-descent call chain (parseExpr → … → parsePrimary).
    fn parseExpr(self: *Parser) Allocator.Error!?*Expr {
        if (self.expr_depth >= max_nesting_depth) {
            try self.addDiag(.deep_nesting_exceeded, self.peek().span, "expression nesting exceeds the maximum depth");
            return null;
        }
        self.expr_depth += 1;
        defer self.expr_depth -= 1;
        return try self.parseOr();
    }

    fn parseOr(self: *Parser) !?*Expr {
        var left = (try self.parseAnd()) orelse return null;
        while (self.peek().kind == .@"or") {
            const op = self.advance();
            const right = (try self.parseAnd()) orelse return null;
            left = try self.makeBinary(.logic_or, left, right, op.span);
        }
        return left;
    }

    fn parseAnd(self: *Parser) !?*Expr {
        var left = (try self.parseNot()) orelse return null;
        while (self.peek().kind == .@"and") {
            const op = self.advance();
            const right = (try self.parseNot()) orelse return null;
            left = try self.makeBinary(.logic_and, left, right, op.span);
        }
        return left;
    }

    fn parseNot(self: *Parser) !?*Expr {
        if (self.peek().kind == .not) {
            if (self.expr_depth >= max_nesting_depth) {
                try self.addDiag(.deep_nesting_exceeded, self.peek().span, "expression nesting exceeds the maximum depth");
                return null;
            }
            self.expr_depth += 1;
            defer self.expr_depth -= 1;
            const op = self.advance();
            const operand = (try self.parseNot()) orelse return null;
            const expr = try self.newExpr();
            expr.* = .{ .unary = .{
                .op = .logical_not,
                .operand = operand,
                .op_span = op.span,
                .span = spanFrom(op.span, operand.span()),
            } };
            return expr;
        }
        return try self.parseComparison();
    }

    const ComparisonHit = struct { op: BinaryOp, word_count: usize };

    fn matchComparisonPhrase(self: *const Parser) ?ComparisonHit {
        // Longest match first (§4 deterministic rules).
        if (self.startsWithWords(&.{ "is", "less", "than", "or", "equal", "to" })) return .{ .op = .le, .word_count = 6 };
        if (self.startsWithWords(&.{ "is", "greater", "than", "or", "equal", "to" })) return .{ .op = .ge, .word_count = 6 };
        if (self.startsWithWords(&.{ "is", "not", "equal", "to" })) return .{ .op = .ne, .word_count = 4 };
        if (self.startsWithWords(&.{ "is", "equal", "to" })) return .{ .op = .eq, .word_count = 3 };
        if (self.startsWithWords(&.{ "is", "less", "than" })) return .{ .op = .lt, .word_count = 3 };
        if (self.startsWithWords(&.{ "is", "greater", "than" })) return .{ .op = .gt, .word_count = 3 };
        return null;
    }

    fn parseComparison(self: *Parser) !?*Expr {
        const left = (try self.parseAdditive()) orelse return null;
        const hit = self.matchComparisonPhrase() orelse return left;
        const op_span = self.consumeWords(hit.word_count);
        const right = (try self.parseAdditive()) orelse return null;
        const combined = try self.makeBinary(hit.op, left, right, op_span);
        if (self.matchComparisonPhrase() != null) {
            try self.addDiag(.chained_comparison, self.peek().span, "chained comparisons are not allowed; use parentheses to group");
            return null;
        }
        return combined;
    }

    fn parseAdditive(self: *Parser) !?*Expr {
        var left = (try self.parseMultiplicative()) orelse return null;
        while (self.peek().kind == .plus or self.peek().kind == .minus) {
            const op_tok = self.advance();
            const right = (try self.parseMultiplicative()) orelse return null;
            left = try self.makeBinary(if (op_tok.kind == .plus) .add else .sub, left, right, op_tok.span);
        }
        return left;
    }

    fn parseMultiplicative(self: *Parser) !?*Expr {
        var left = (try self.parseUnary()) orelse return null;
        while (self.peek().kind == .star or self.peek().kind == .slash or self.peek().kind == .percent) {
            const op_tok = self.advance();
            const right = (try self.parseUnary()) orelse return null;
            const op: BinaryOp = switch (op_tok.kind) {
                .star => .mul,
                .slash => .div,
                else => .mod,
            };
            left = try self.makeBinary(op, left, right, op_tok.span);
        }
        return left;
    }

    fn parseUnary(self: *Parser) !?*Expr {
        if (self.peek().kind == .minus) {
            if (self.expr_depth >= max_nesting_depth) {
                try self.addDiag(.deep_nesting_exceeded, self.peek().span, "expression nesting exceeds the maximum depth");
                return null;
            }
            self.expr_depth += 1;
            defer self.expr_depth -= 1;
            const op = self.advance();
            const operand = (try self.parseUnary()) orelse return null;
            const expr = try self.newExpr();
            expr.* = .{ .unary = .{
                .op = .negate,
                .operand = operand,
                .op_span = op.span,
                .span = spanFrom(op.span, operand.span()),
            } };
            return expr;
        }
        return try self.parsePrimary();
    }

    fn parseIntegerLiteral(lexeme: []const u8) i64 {
        var value: u64 = 0;
        for (lexeme) |byte| {
            if (byte == '_') continue;
            const digit: u64 = byte - '0';
            if (value > (9223372036854775807 - digit) / 10) {
                value = 9223372036854775807;
            } else {
                value = value * 10 + digit;
            }
        }
        return @as(i64, @intCast(value));
    }

    fn parsePrimary(self: *Parser) !?*Expr {
        const tok = self.peek();
        switch (tok.kind) {
            .integer_literal => {
                _ = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .integer = .{ .value = parseIntegerLiteral(tok.lexeme), .span = tok.span } };
                return expr;
            },
            .text_literal => {
                _ = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .text = .{ .value = tok.text_value orelse "", .span = tok.span } };
                return expr;
            },
            .true => {
                _ = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .boolean = .{ .value = true, .span = tok.span } };
                return expr;
            },
            .false => {
                _ = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .boolean = .{ .value = false, .span = tok.span } };
                return expr;
            },
            .identifier => {
                const name_tok = self.advance();
                if (self.peek().kind != .l_paren) {
                    const expr = try self.newExpr();
                    expr.* = .{ .name = .{ .name = name_tok.lexeme, .span = name_tok.span } };
                    return expr;
                }
                _ = self.advance(); // '('
                var args: std.ArrayList(*Expr) = .empty;
                errdefer args.deinit(self.arena);
                if (self.peek().kind != .r_paren) {
                    const first = (try self.parseExpr()) orelse return null;
                    try args.append(self.arena, first);
                    while (self.peek().kind == .comma) {
                        _ = self.advance();
                        const arg = (try self.parseExpr()) orelse return null;
                        try args.append(self.arena, arg);
                    }
                }
                if (self.peek().kind != .r_paren) {
                    try self.addDiag(.unexpected_token, self.peek().span, "expected ')' after call arguments");
                    return null;
                }
                const r_paren = self.advance();
                const owned_args = try args.toOwnedSlice(self.arena);
                const expr = try self.newExpr();
                expr.* = .{ .call = .{
                    .callee = name_tok.lexeme,
                    .callee_span = name_tok.span,
                    .args = owned_args,
                    .span = spanFrom(name_tok.span, r_paren.span),
                } };
                return expr;
            },
            .read => {
                const read_tok = self.advance();
                if (self.peek().kind != .text) {
                    try self.addDiag(.unexpected_token, self.peek().span, "expected 'text' after 'read'");
                    return null;
                }
                const text_tok = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .read_text = .{ .span = spanFrom(read_tok.span, text_tok.span) } };
                return expr;
            },
            .l_paren => {
                const lp = self.advance();
                const inner = (try self.parseExpr()) orelse return null;
                if (self.peek().kind != .r_paren) {
                    try self.addDiag(.unexpected_token, self.peek().span, "expected ')' after grouped expression");
                    return null;
                }
                const rp = self.advance();
                const expr = try self.newExpr();
                expr.* = .{ .grouped = .{ .inner = inner, .span = spanFrom(lp.span, rp.span) } };
                return expr;
            },
            else => {
                try self.addDiag(.expected_expression, tok.span, "expected an expression");
                return null;
            },
        }
    }
};

/// Parses a complete token stream into a spanned AST plus diagnostics.
///
/// Parse errors are reported through `ParseResult.diagnostics`, not the
/// error union (reserved for `error.OutOfMemory`), and malformed input
/// must never crash the parser. Token lexemes and decoded text values
/// borrow from the caller's lexer result/source text.
pub fn parseProgram(allocator: Allocator, tokens: []const Token) !ParseResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    var diagnostics: std.ArrayList(ParseDiagnostic) = .empty;
    errdefer diagnostics.deinit(allocator);

    var parser = Parser{
        .gpa = allocator,
        .arena = arena.allocator(),
        .tokens = tokens,
        .diagnostics = &diagnostics,
    };

    var items: std.ArrayList(ProgramItem) = .empty;
    errdefer items.deinit(parser.arena);
    try parser.parseProgramItems(&items);

    const owned_items = try items.toOwnedSlice(parser.arena);
    return .{
        .program = .{ .arena = arena, .items = owned_items },
        .diagnostics = diagnostics,
    };
}

// ---------------------------------------------------------------------------
// Tests: GR fixtures and core §13 examples (parse-level expectations), plus
// parser error cases pinned by the LEX vectors. No semantic checking or
// execution is exercised here — that is Milestone 2.

const ParsedUnit = struct {
    lexed: source.LexResult,
    parsed: ParseResult,

    fn deinit(self: *ParsedUnit) void {
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

fn parseSource(src: []const u8) !ParsedUnit {
    const lexed = try source.lex(std.testing.allocator, src);
    errdefer {
        var copy = lexed;
        copy.deinit(std.testing.allocator);
    }
    const parsed = try parseProgram(std.testing.allocator, lexed.tokens.items);
    return .{ .lexed = lexed, .parsed = parsed };
}

fn expectCleanParse(src: []const u8) !ParsedUnit {
    var unit = try parseSource(src);
    try std.testing.expectEqual(@as(usize, 0), unit.lexed.diagnostics.items.len);
    if (unit.parsed.diagnostics.items.len != 0) {
        for (unit.parsed.diagnostics.items) |diag| {
            std.debug.print("unexpected parse diagnostic {s} at {d}:{d}: {s}\n", .{ diag.code.asStr(), diag.span.line, diag.span.column, diag.message });
        }
        unit.deinit();
        return error.TestUnexpectedResult;
    }
    return unit;
}

fn expectParseCode(src: []const u8, code: ParseDiagCode) !void {
    var unit = try parseSource(src);
    defer unit.deinit();
    for (unit.parsed.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected parse diagnostic {s} for input:\n{s}\n", .{ code.asStr(), src });
    return error.TestUnexpectedResult;
}

const hello_src = "say \"Hello, World!\"\n";
const loop_src =
    "mutable count be 0\n" ++
    "repeat 4 times:\n" ++
    "    set count to count + 1\n" ++
    "say count\n";
const cond_src =
    "let score be 82\n" ++
    "if score is greater than or equal to 90:\n" ++
    "    say \"excellent\"\n" ++
    "else:\n" ++
    "    if score is greater than or equal to 60:\n" ++
    "        say \"pass\"\n" ++
    "    else:\n" ++
    "        say \"fail\"\n";
const fib_src =
    "define fib with n as integer returning integer:\n" ++
    "    if n is less than 2:\n" ++
    "        return n\n" ++
    "    return fib(n - 1) + fib(n - 2)\n" ++
    "\n" ++
    "say fib(10)\n";
const while_src =
    "mutable count be 0\n" ++
    "while count is less than 10:\n" ++
    "    set count to count + 1\n" ++
    "    if count is equal to 3:\n" ++
    "        break\n" ++
    "say count\n";
const input_src =
    "let name be read text\n" ++
    "say \"Hello, \" + name + \"!\"\n";

test "core §13 examples all parse" {
    const cases = [_][]const u8{ hello_src, loop_src, cond_src, fib_src, while_src, input_src };
    for (cases) |src| {
        var unit = try expectCleanParse(src);
        defer unit.deinit();
    }
}

test "§13.1 hello world shape" {
    var unit = try expectCleanParse(hello_src);
    defer unit.deinit();
    try std.testing.expectEqual(@as(usize, 1), unit.parsed.program.items.len);
    const stmt = unit.parsed.program.items[0].statement;
    try std.testing.expectEqualStrings("Hello, World!", stmt.say.value.text.value);
}

test "§13.4 fib function shape: params, returning type, recursion" {
    var unit = try expectCleanParse(fib_src);
    defer unit.deinit();
    try std.testing.expectEqual(@as(usize, 2), unit.parsed.program.items.len);
    const func = unit.parsed.program.items[0].function;
    try std.testing.expectEqualStrings("fib", func.name);
    try std.testing.expectEqual(@as(usize, 1), func.params.len);
    try std.testing.expectEqualStrings("n", func.params[0].name);
    try std.testing.expectEqual(TypeKind.integer, func.params[0].type_ann.kind);
    try std.testing.expectEqual(TypeKind.integer, func.return_type.?.kind);
    try std.testing.expectEqual(@as(usize, 2), func.body.len);
    // Second body statement: return fib(n - 1) + fib(n - 2)
    const ret = func.body[1].return_stmt.value;
    try std.testing.expectEqual(BinaryOp.add, ret.binary.op);
    try std.testing.expectEqualStrings("fib", ret.binary.left.call.callee);
    try std.testing.expectEqual(@as(usize, 1), ret.binary.left.call.args.len);
}

test "GR-01 call with space-free paren and GR-13 call with space before paren" {
    var unit1 = try expectCleanParse("say greet(\"World\")\n");
    defer unit1.deinit();
    var unit2 = try expectCleanParse("say f (1)\n");
    defer unit2.deinit();
    const call2 = unit2.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqualStrings("f", call2.call.callee);
    try std.testing.expectEqual(@as(usize, 1), call2.call.args.len);
}

test "GR-02 bare name statement is rejected" {
    try expectParseCode("count\n", .non_call_expression_statement);
}

test "GR-03 longest phrase match for <=" {
    var unit = try expectCleanParse("say a is less than or equal to b\n");
    defer unit.deinit();
    const expr = unit.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqual(BinaryOp.le, expr.binary.op);
}

test "GR-04 chained comparisons are rejected" {
    try expectParseCode("say a is less than b is less than c\n", .chained_comparison);
}

test "GR-05 parenthesised comparison" {
    var unit = try expectCleanParse("say (a is less than b) is equal to true\n");
    defer unit.deinit();
    const expr = unit.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqual(BinaryOp.eq, expr.binary.op);
    try std.testing.expectEqual(BinaryOp.lt, expr.binary.left.grouped.inner.binary.op);
}

test "GR-06 not binds looser than comparisons" {
    var unit = try expectCleanParse("say not a is less than b\n");
    defer unit.deinit();
    const expr = unit.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqual(UnaryOp.logical_not, expr.unary.op);
    try std.testing.expectEqual(BinaryOp.lt, expr.unary.operand.binary.op);
}

test "GR-07 not binds tighter than and" {
    var unit = try expectCleanParse("say not a and b\n");
    defer unit.deinit();
    const expr = unit.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqual(BinaryOp.logic_and, expr.binary.op);
    try std.testing.expectEqual(UnaryOp.logical_not, expr.binary.left.unary.op);
}

test "GR-08 'is not equal to' is one != operator" {
    var unit = try expectCleanParse("say x is not equal to y\n");
    defer unit.deinit();
    const expr = unit.parsed.program.items[0].statement.say.value;
    try std.testing.expectEqual(BinaryOp.ne, expr.binary.op);
}

test "GR-09 repeat count is a call terminated by 'times'" {
    var unit = try expectCleanParse("repeat count() times:\n    say 1\n");
    defer unit.deinit();
    const stmt = unit.parsed.program.items[0].statement;
    try std.testing.expectEqualStrings("count", stmt.repeat_stmt.count.call.callee);
    try std.testing.expectEqual(@as(usize, 0), stmt.repeat_stmt.count.call.args.len);
}

test "GR-10 'isless' is one identifier" {
    var unit = try expectCleanParse("let isless be 1\n");
    defer unit.deinit();
    const stmt = unit.parsed.program.items[0].statement;
    try std.testing.expectEqualStrings("isless", stmt.let_binding.name);
}

test "GR-11 define with no params and a returning type" {
    var unit = try expectCleanParse("define answer returning integer:\n    return 40 + 2\n");
    defer unit.deinit();
    const func = unit.parsed.program.items[0].function;
    try std.testing.expectEqualStrings("answer", func.name);
    try std.testing.expectEqual(@as(usize, 0), func.params.len);
    try std.testing.expectEqual(TypeKind.integer, func.return_type.?.kind);
}

test "GR-12 else binds to the nearest if at the same indent" {
    var unit = try expectCleanParse(cond_src);
    defer unit.deinit();
    const if_stmt = unit.parsed.program.items[1].statement.if_stmt;
    try std.testing.expect(if_stmt.else_body != null);
    try std.testing.expectEqual(@as(usize, 1), if_stmt.else_body.?.len);
    const nested = if_stmt.else_body.?[0].if_stmt;
    try std.testing.expect(nested.else_body != null);
}

test "LEX-08/09 empty blocks and LEX-19 same-line body are parser errors" {
    try expectParseCode("if true:\n", .expected_indent);
    try expectParseCode("if true:\nsay \"x\"\n", .expected_indent);
    try expectParseCode("if true: say \"x\"\n", .expected_newline_after_colon);
}

test "LEX-14 misplaced indent is a parser error" {
    try expectParseCode("say \"a\"\n    say \"b\"\n", .unexpected_token);
}

test "seeded mutations of valid sources never crash the parser" {
    const seeds = [_][]const u8{ hello_src, loop_src, cond_src, fib_src, while_src, input_src };
    const alphabet = "abcxyz01_ \t\n\r\"#:\\u{}+-(),";
    var state: u64 = 0xA076_1D64_78BD_642F;
    const nextRand = struct {
        fn f(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.f;
    for (0..500) |iter| {
        const seed = seeds[iter % seeds.len];
        var buf: [1024]u8 = undefined;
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
        var lexed = try source.lex(std.testing.allocator, buf[0..len]);
        defer lexed.deinit(std.testing.allocator);
        var parsed = try parseProgram(std.testing.allocator, lexed.tokens.items);
        defer parsed.deinit(std.testing.allocator);
        const bound: usize = if (lexed.tokens.items.len > 0)
            lexed.tokens.items[lexed.tokens.items.len - 1].span.end
        else
            0;
        for (parsed.diagnostics.items) |diag| {
            try std.testing.expect(diag.span.start <= diag.span.end);
            try std.testing.expect(diag.span.end <= bound);
        }
    }
}

test "fuzz parser never crashes on arbitrary input" {
    return std.testing.fuzz({}, testOneParserInput, .{});
}

fn testOneParserInput(_: void, smith: *std.testing.Smith) !void {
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
        .value(u8, '(', 1),
        .value(u8, ')', 1),
    });
    const input = buf[0..len];
    var lexed = try source.lex(std.testing.allocator, input);
    defer lexed.deinit(std.testing.allocator);
    var parsed = try parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
}

test "deep nesting is a diagnostic, never a crash (review probe regression)" {
    const alloc = std.testing.allocator;

    // 100k nested parentheses (the original stack-overflow probe).
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);
        try buf.appendSlice(alloc, "say ");
        try buf.appendNTimes(alloc, '(', 100_000);
        try buf.appendSlice(alloc, "1");
        try buf.appendNTimes(alloc, ')', 100_000);
        try buf.append(alloc, '\n');
        try expectParseCode(buf.items, .deep_nesting_exceeded);
    }
    // Long unary-minus chain.
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);
        try buf.appendSlice(alloc, "say ");
        try buf.appendNTimes(alloc, '-', 5_000);
        try buf.appendSlice(alloc, "1\n");
        try expectParseCode(buf.items, .deep_nesting_exceeded);
    }
    // Long `not` chain.
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);
        try buf.appendSlice(alloc, "say ");
        for (0..5_000) |_| try buf.appendSlice(alloc, "not ");
        try buf.appendSlice(alloc, "true\n");
        try expectParseCode(buf.items, .deep_nesting_exceeded);
    }
    // Deeply nested blocks (300 nested ifs).
    {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(alloc);
        for (0..300) |level| {
            try buf.appendNTimes(alloc, ' ', level * 4);
            try buf.appendSlice(alloc, "if true:\n");
        }
        try buf.appendNTimes(alloc, ' ', 300 * 4);
        try buf.appendSlice(alloc, "say 1\n");
        try expectParseCode(buf.items, .deep_nesting_exceeded);
    }
}

test "PARSE catalogue: remaining codes are emitted by their triggers" {
    try expectParseCode("if true\n    say \"x\"\n", .expected_colon);
    try expectParseCode("let be 5\n", .expected_identifier);
    try expectParseCode("define f with a as be returning integer:\n    return 1\nsay f(1)\n", .expected_type);
    try expectParseCode("say\n", .expected_expression);
    try expectParseCode("repeat 3:\n    say 1\n", .expected_times);

    // expected_dedent: a block that runs into EOF without a dedent
    // token. The lexer normally synthesizes dedents at EOF, so this
    // path is exercised with a hand-built token stream.
    const span = source.Span{ .start = 0, .end = 0, .line = 1, .column = 1, .end_line = 1, .end_column = 1 };
    const tokens = [_]source.Token{
        .{ .kind = .@"if", .span = span, .lexeme = "if" },
        .{ .kind = .true, .span = span, .lexeme = "true" },
        .{ .kind = .colon, .span = span, .lexeme = ":" },
        .{ .kind = .newline, .span = span, .lexeme = "\n" },
        .{ .kind = .indent, .span = span, .lexeme = "    " },
        .{ .kind = .say, .span = span, .lexeme = "say" },
        .{ .kind = .integer_literal, .span = span, .lexeme = "1" },
        .{ .kind = .eof, .span = span, .lexeme = "" },
    };
    var parsed = try parseProgram(std.testing.allocator, &tokens);
    defer parsed.deinit(std.testing.allocator);
    var found = false;
    for (parsed.diagnostics.items) |diag| {
        if (diag.code == .expected_dedent) found = true;
    }
    try std.testing.expect(found);
}
