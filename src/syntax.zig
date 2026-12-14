const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const Token = source.Token;
const TokenKind = source.TokenKind;
const Span = source.Span;
const DiagBag = source.DiagBag;
const Comment = source.Comment;

pub const max_nesting: usize = 128;

pub const BinOp = enum {
    add,
    sub,
    mul,
    eq,
    lt,
    gt,

    pub fn keyword(self: BinOp) []const u8 {
        return switch (self) {
            .add => "plus",
            .sub => "minus",
            .mul => "times",
            .eq => "is equal to",
            .lt => "is less than",
            .gt => "is greater than",
        };
    }
};

pub const Expr = union(enum) {
    integer: struct { value: i64, span: Span },
    string: struct { value: []const u8, span: Span },
    boolean: struct { value: bool, span: Span },
    name: struct { text: []const u8, span: Span },
    call: struct { callee: []const u8, callee_span: Span, arg: *Expr, span: Span },
    binary: struct { op: BinOp, op_span: Span, left: *Expr, right: *Expr, span: Span },
    grouped: struct { inner: *Expr, span: Span },

    pub fn span(self: *const Expr) Span {
        return switch (self.*) {
            .integer => |v| v.span,
            .string => |v| v.span,
            .boolean => |v| v.span,
            .name => |v| v.span,
            .call => |v| v.span,
            .binary => |v| v.span,
            .grouped => |v| v.span,
        };
    }
};

pub const Stmt = union(enum) {
    let_input: struct {
        kw_span: Span,
        name: []const u8,
        name_span: Span,
    },
    let_expr: struct {
        kw_span: Span,
        name: []const u8,
        name_span: Span,
        value: *Expr,
    },
    set: struct {
        kw_span: Span,
        name: []const u8,
        name_span: Span,
        value: *Expr,
    },
    add: struct {
        kw_span: Span,
        name: []const u8,
        name_span: Span,
        value: *Expr,
        was_increase: bool,
    },
    say: struct {
        kw_span: Span,
        value: *Expr,
    },
    find: struct {
        kw_span: Span,
        squares: bool,
        lower: *Expr,
        upper: *Expr,
        name: []const u8,
        name_span: Span,
    },
    if_stmt: struct {
        kw_span: Span,
        cond: *Expr,
        then_body: []Stmt,
        else_body: ?[]Stmt,
    },
    repeat: struct {
        kw_span: Span,
        count: *Expr,
        body: []Stmt,
    },

    pub fn kwSpan(self: *const Stmt) Span {
        return switch (self.*) {
            .let_input => |s| s.kw_span,
            .let_expr => |s| s.kw_span,
            .set => |s| s.kw_span,
            .add => |s| s.kw_span,
            .say => |s| s.kw_span,
            .find => |s| s.kw_span,
            .if_stmt => |s| s.kw_span,
            .repeat => |s| s.kw_span,
        };
    }
};

pub const FuncDecl = struct {
    kw_span: Span,
    name: []const u8,
    name_span: Span,
    param: []const u8,
    param_span: Span,
    return_span: Span,
    body: *Expr,
};

pub const Program = struct {
    arena: std.heap.ArenaAllocator,
    functions: []FuncDecl,
    statements: []Stmt,

    pub fn deinit(self: *Program) void {
        self.arena.deinit();
    }
};

pub fn parse(allocator: Allocator, tokens: []const Token, diags: *DiagBag) !Program {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    var parser = Parser{
        .gpa = allocator,
        .arena = arena.allocator(),
        .tokens = tokens,
        .pos = 0,
        .diags = diags,
        .nesting = 0,
    };

    var funcs: std.ArrayList(FuncDecl) = .empty;
    var stmts: std.ArrayList(Stmt) = .empty;

    while (!parser.isAtEnd() and !diags.isFull()) {
        if (parser.peek().kind == .newline) {
            _ = parser.advance();
            continue;
        }
        if (parser.peek().kind == .dedent) {
            _ = parser.advance();
            continue;
        }
        if (parser.matchPhrase(&.{ "to", "compute" })) {
            if (stmts.items.len > 0) {
                try diags.add(
                    allocator,
                    .E010,
                    parser.peek().span,
                    "function declarations must appear before top-level statements",
                    .{},
                );
                parser.syncLine();
                continue;
            }
            if (try parser.parseFunction()) |fn_decl| {
                try funcs.append(parser.arena, fn_decl);
            }
        } else {
            if (try parser.parseStmt()) |stmt| {
                try stmts.append(parser.arena, stmt);
            }
        }
    }

    return .{
        .arena = arena,
        .functions = funcs.items,
        .statements = stmts.items,
    };
}

const Parser = struct {
    gpa: Allocator,
    arena: Allocator,
    tokens: []const Token,
    pos: usize,
    diags: *DiagBag,
    nesting: usize,
    stop_before_times_comma: bool = false,
    paren_depth: usize = 0,

    fn isAtEnd(self: *const Parser) bool {
        return self.pos >= self.tokens.len or self.tokens[self.pos].kind == .eof;
    }

    fn peek(self: *const Parser) Token {
        if (self.pos >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[self.pos];
    }

    fn peekAt(self: *const Parser, offset: usize) Token {
        const idx = self.pos + offset;
        if (idx >= self.tokens.len) return self.tokens[self.tokens.len - 1];
        return self.tokens[idx];
    }

    fn advance(self: *Parser) Token {
        const tok = self.peek();
        if (!self.isAtEnd()) self.pos += 1;
        return tok;
    }

    fn atWord(self: *const Parser, word: []const u8) bool {
        const tok = self.peek();
        return tok.kind == .word and std.ascii.eqlIgnoreCase(tok.lexeme, word);
    }

    fn atWordOffset(self: *const Parser, offset: usize, word: []const u8) bool {
        const tok = self.peekAt(offset);
        return tok.kind == .word and std.ascii.eqlIgnoreCase(tok.lexeme, word);
    }

    fn matchPhrase(self: *const Parser, words: []const []const u8) bool {
        for (words, 0..) |w, idx| {
            if (!self.atWordOffset(idx, w)) return false;
        }
        return true;
    }

    fn consumePhrase(self: *Parser, words: []const []const u8) bool {
        if (!self.matchPhrase(words)) return false;
        self.pos += words.len;
        return true;
    }

    fn syncLine(self: *Parser) void {
        while (!self.isAtEnd()) {
            const k = self.peek().kind;
            if (k == .newline) {
                _ = self.advance();
                return;
            }
            if (k == .dedent) {
                return;
            }
            _ = self.advance();
        }
    }

    fn skipBlock(self: *Parser) void {
        if (self.peek().kind == .newline) _ = self.advance();
        if (self.peek().kind == .indent) {
            _ = self.advance();
            var depth: usize = 1;
            while (!self.isAtEnd() and depth > 0) {
                const k = self.advance().kind;
                if (k == .indent) depth += 1 else if (k == .dedent) depth -= 1;
            }
        }
    }

    fn expectName(self: *Parser, context: []const u8) !?Token {
        const tok = self.peek();
        if (tok.kind != .word) {
            try self.diags.add(
                self.gpa,
                .E010,
                tok.span,
                "expected identifier {s}, found '{s}'",
                .{ context, tok.lexeme },
            );
            return null;
        }
        if (source.isReservedWord(tok.lexeme)) {
            try self.diags.add(
                self.gpa,
                .E010,
                tok.span,
                "reserved word '{s}' cannot be used as a name {s}",
                .{ tok.lexeme, context },
            );
            return null;
        }
        return self.advance();
    }

    fn expectPeriodNewline(self: *Parser) !bool {
        if (self.peek().kind != .period) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected '.' to end statement, found '{s}'",
                .{self.peek().lexeme},
            );
            self.syncLine();
            return false;
        }
        _ = self.advance();
        if (self.peek().kind != .newline and self.peek().kind != .eof) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "unexpected trailing tokens after '.'; one statement per line is allowed",
                .{},
            );
            self.syncLine();
            return false;
        }
        if (self.peek().kind == .newline) _ = self.advance();
        return true;
    }

    fn parseFunction(self: *Parser) !?FuncDecl {
        const kw_span = self.peek().span;
        _ = self.consumePhrase(&.{ "to", "compute" });

        const fn_name = (try self.expectName("for function name")) orelse {
            self.syncLine();
            self.skipBlock();
            return null;
        };

        if (!self.consumePhrase(&.{"using"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'using' in function declaration: To compute <name> using <param>,",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }

        const param_name = (try self.expectName("for parameter name")) orelse {
            self.syncLine();
            self.skipBlock();
            return null;
        };

        if (self.peek().kind != .comma) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected ',' after function header",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        _ = self.advance();

        if (self.peek().kind != .newline) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected newline after ',' in function header",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        _ = self.advance();

        if (self.peek().kind != .indent) {
            try self.diags.add(
                self.gpa,
                .E001,
                self.peek().span,
                "expected indented function body with a Return statement",
                .{},
            );
            return null;
        }
        _ = self.advance();

        if (!self.atWord("return")) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "function body must consist of a single 'Return <expr>.' statement",
                .{},
            );
            self.syncLine();
            while (!self.isAtEnd() and self.peek().kind != .dedent) {
                _ = self.advance();
            }
            if (self.peek().kind == .dedent) _ = self.advance();
            return null;
        }
        const return_span = self.advance().span;

        const expr = (try self.parseExpr()) orelse {
            self.syncLine();
            while (!self.isAtEnd() and self.peek().kind != .dedent) _ = self.advance();
            if (self.peek().kind == .dedent) _ = self.advance();
            return null;
        };

        if (!try self.expectPeriodNewline()) {
            while (!self.isAtEnd() and self.peek().kind != .dedent) _ = self.advance();
            if (self.peek().kind == .dedent) _ = self.advance();
            return null;
        }

        if (self.peek().kind != .dedent) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "function body may contain only one Return statement",
                .{},
            );
            while (!self.isAtEnd() and self.peek().kind != .dedent) _ = self.advance();
        }
        if (self.peek().kind == .dedent) _ = self.advance();

        return FuncDecl{
            .kw_span = kw_span,
            .name = fn_name.lexeme,
            .name_span = fn_name.span,
            .param = param_name.lexeme,
            .param_span = param_name.span,
            .return_span = return_span,
            .body = expr,
        };
    }

    fn parseBlock(self: *Parser, construct: []const u8) error{OutOfMemory}!?[]Stmt {
        if (self.nesting >= max_nesting) {
            try self.diags.add(
                self.gpa,
                .E060,
                self.peek().span,
                "nesting exceeds maximum of {d} levels inside {s}",
                .{ max_nesting, construct },
            );
            self.skipBlock();
            return null;
        }

        if (self.peek().kind != .newline) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected newline after ',' opening {s} block",
                .{construct},
            );
            self.syncLine();
            return null;
        }
        _ = self.advance();

        if (self.peek().kind != .indent) {
            try self.diags.add(
                self.gpa,
                .E001,
                self.peek().span,
                "expected indented block after {s}; empty blocks are not allowed",
                .{construct},
            );
            return null;
        }
        _ = self.advance();

        self.nesting += 1;
        defer self.nesting -= 1;

        var stmts: std.ArrayList(Stmt) = .empty;
        while (!self.isAtEnd() and self.peek().kind != .dedent and !self.diags.isFull()) {
            if (self.peek().kind == .newline) {
                _ = self.advance();
                continue;
            }
            if (try self.parseStmt()) |s| {
                try stmts.append(self.arena, s);
            }
        }

        if (self.peek().kind == .dedent) {
            _ = self.advance();
        }

        if (stmts.items.len == 0) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "block for {s} cannot be empty",
                .{construct},
            );
            return null;
        }

        return stmts.items;
    }

    fn parseStmt(self: *Parser) error{OutOfMemory}!?Stmt {
        const tok = self.peek();
        if (tok.kind == .indent) {
            try self.diags.add(
                self.gpa,
                .E001,
                tok.span,
                "unexpected indentation without a preceding ',' header",
                .{},
            );
            _ = self.advance();
            return null;
        }

        if (self.atWord("if")) return try self.parseIf();
        if (self.atWord("repeat")) return try self.parseRepeat();
        if (self.atWord("otherwise")) {
            try self.diags.add(
                self.gpa,
                .E010,
                tok.span,
                "'Otherwise' must immediately follow an 'If' block at the same indentation",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        if (self.atWord("let")) return try self.parseLet();
        if (self.atWord("set")) return try self.parseSet();
        if (self.atWord("add")) return try self.parseAdd();
        if (self.atWord("increase")) return try self.parseIncrease();
        if (self.atWord("say")) return try self.parseSay();
        if (self.atWord("find")) return try self.parseFind();

        try self.diags.add(
            self.gpa,
            .E010,
            tok.span,
            "unrecognized statement starting with '{s}'; expected Let, Set, Add, Increase, Say, Find, If, or Repeat",
            .{tok.lexeme},
        );
        self.syncLine();
        return null;
    }

    fn parseIf(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const cond = (try self.parseExpr()) orelse {
            self.syncLine();
            self.skipBlock();
            return null;
        };
        if (self.peek().kind != .comma) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected ',' after If condition",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        _ = self.advance();

        const then_body = (try self.parseBlock("If")) orelse return null;

        var else_body: ?[]Stmt = null;
        if (self.atWord("otherwise")) {
            _ = self.advance();
            if (self.peek().kind != .comma) {
                try self.diags.add(
                    self.gpa,
                    .E010,
                    self.peek().span,
                    "expected ',' after 'Otherwise'",
                    .{},
                );
                self.syncLine();
                self.skipBlock();
                return null;
            }
            _ = self.advance();
            else_body = (try self.parseBlock("Otherwise")) orelse return null;
        }

        return Stmt{ .if_stmt = .{
            .kw_span = kw_span,
            .cond = cond,
            .then_body = then_body,
            .else_body = else_body,
        } };
    }

    fn parseRepeat(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const prev_stop = self.stop_before_times_comma;
        self.stop_before_times_comma = true;
        const count = try self.parseExpr();
        self.stop_before_times_comma = prev_stop;

        const count_expr = count orelse {
            self.syncLine();
            self.skipBlock();
            return null;
        };

        if (!self.consumePhrase(&.{"times"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'times,' in Repeat statement: Repeat <expr> times,",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        if (self.peek().kind != .comma) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected ',' after 'times' in Repeat statement",
                .{},
            );
            self.syncLine();
            self.skipBlock();
            return null;
        }
        _ = self.advance();

        const body = (try self.parseBlock("Repeat")) orelse return null;
        return Stmt{ .repeat = .{
            .kw_span = kw_span,
            .count = count_expr,
            .body = body,
        } };
    }

    fn parseLet(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const name_tok = (try self.expectName("after 'Let'")) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"be"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'be' in Let statement: Let <name> be <expr>.",
                .{},
            );
            self.syncLine();
            return null;
        }
        if (self.consumePhrase(&.{ "an", "integer", "from", "input" })) {
            if (!try self.expectPeriodNewline()) return null;
            return Stmt{ .let_input = .{
                .kw_span = kw_span,
                .name = name_tok.lexeme,
                .name_span = name_tok.span,
            } };
        }
        const value = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .let_expr = .{
            .kw_span = kw_span,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .value = value,
        } };
    }

    fn parseSet(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const name_tok = (try self.expectName("after 'Set'")) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"to"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'to' in Set statement: Set <name> to <expr>.",
                .{},
            );
            self.syncLine();
            return null;
        }
        const value = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .set = .{
            .kw_span = kw_span,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .value = value,
        } };
    }

    fn parseAdd(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const value = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"to"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'to' in Add statement: Add <expr> to <name>.",
                .{},
            );
            self.syncLine();
            return null;
        }
        const name_tok = (try self.expectName("after 'to' in Add statement")) orelse {
            self.syncLine();
            return null;
        };
        // E011: Detect ambiguous compound Add before generic parsing failure
        if (self.peek().kind == .word and std.ascii.eqlIgnoreCase(self.peek().lexeme, "and")) {
            const err_span = self.peek().span;
            const hint = try std.fmt.allocPrint(
                self.gpa,
                "use separate statements or parentheses, e.g. Set {s} to ({s} plus 5) times 2. or Add (5 times 2) to {s}.",
                .{ name_tok.lexeme, name_tok.lexeme, name_tok.lexeme },
            );
            defer self.gpa.free(hint);
            try self.diags.addWithHint(
                self.gpa,
                .E011,
                err_span,
                null,
                "ambiguous compound Add statement",
                hint,
            );
            self.syncLine();
            return null;
        }
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .add = .{
            .kw_span = kw_span,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .value = value,
            .was_increase = false,
        } };
    }

    fn parseIncrease(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const name_tok = (try self.expectName("after 'Increase'")) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"by"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'by' in Increase statement: Increase <name> by <expr>.",
                .{},
            );
            self.syncLine();
            return null;
        }
        const value = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .add = .{
            .kw_span = kw_span,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
            .value = value,
            .was_increase = true,
        } };
    }

    fn parseSay(self: *Parser) !?Stmt {
        const kw_span = self.advance().span;
        const value = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .say = .{
            .kw_span = kw_span,
            .value = value,
        } };
    }

    fn parseFind(self: *Parser) !?Stmt {
        const kw_span = self.peek().span;
        if (!self.consumePhrase(&.{ "find", "the", "sum", "of" })) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'Find the sum of [the squares of] all numbers from <expr> to <expr> as <name>.'",
                .{},
            );
            self.syncLine();
            return null;
        }
        const squares = self.consumePhrase(&.{ "the", "squares", "of" });
        if (!self.consumePhrase(&.{ "all", "numbers", "from" })) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'all numbers from' in Find statement",
                .{},
            );
            self.syncLine();
            return null;
        }
        const lower = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"to"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'to' after lower bound in Find statement",
                .{},
            );
            self.syncLine();
            return null;
        }
        const upper = (try self.parseExpr()) orelse {
            self.syncLine();
            return null;
        };
        if (!self.consumePhrase(&.{"as"})) {
            try self.diags.add(
                self.gpa,
                .E010,
                self.peek().span,
                "expected 'as <name>' in Find statement",
                .{},
            );
            self.syncLine();
            return null;
        }
        const name_tok = (try self.expectName("after 'as' in Find statement")) orelse {
            self.syncLine();
            return null;
        };
        if (!try self.expectPeriodNewline()) return null;
        return Stmt{ .find = .{
            .kw_span = kw_span,
            .squares = squares,
            .lower = lower,
            .upper = upper,
            .name = name_tok.lexeme,
            .name_span = name_tok.span,
        } };
    }

    fn parseExpr(self: *Parser) error{OutOfMemory}!?*Expr {
        const left = (try self.parseSum()) orelse return null;
        if (self.matchRelation()) |rel| {
            const right = (try self.parseSum()) orelse return null;
            if (self.peekRelation()) {
                try self.diags.add(
                    self.gpa,
                    .E010,
                    self.peek().span,
                    "chained comparisons are not allowed; use parentheses or separate expressions",
                    .{},
                );
                return null;
            }
            const node = try self.arena.create(Expr);
            node.* = .{ .binary = .{
                .op = rel.op,
                .op_span = rel.span,
                .left = left,
                .right = right,
                .span = .{
                    .start = left.span().start,
                    .end = right.span().end,
                    .line = left.span().line,
                    .col = left.span().col,
                },
            } };
            return node;
        }
        return left;
    }

    fn peekRelation(self: *const Parser) bool {
        return self.matchPhrase(&.{ "is", "equal", "to" }) or
            self.matchPhrase(&.{ "is", "less", "than" }) or
            self.matchPhrase(&.{ "is", "greater", "than" });
    }

    fn matchRelation(self: *Parser) ?struct { op: BinOp, span: Span } {
        const start_span = self.peek().span;
        if (self.consumePhrase(&.{ "is", "equal", "to" })) return .{ .op = .eq, .span = start_span };
        if (self.consumePhrase(&.{ "is", "less", "than" })) return .{ .op = .lt, .span = start_span };
        if (self.consumePhrase(&.{ "is", "greater", "than" })) return .{ .op = .gt, .span = start_span };
        return null;
    }

    fn parseSum(self: *Parser) error{OutOfMemory}!?*Expr {
        var left = (try self.parseProduct()) orelse return null;
        while (true) {
            const op: BinOp = if (self.atWord("plus"))
                .add
            else if (self.atWord("minus"))
                .sub
            else
                break;
            const op_tok = self.advance();
            const right = (try self.parseProduct()) orelse return null;
            const node = try self.arena.create(Expr);
            node.* = .{ .binary = .{
                .op = op,
                .op_span = op_tok.span,
                .left = left,
                .right = right,
                .span = .{
                    .start = left.span().start,
                    .end = right.span().end,
                    .line = left.span().line,
                    .col = left.span().col,
                },
            } };
            left = node;
        }
        return left;
    }

    fn parseProduct(self: *Parser) error{OutOfMemory}!?*Expr {
        var left = (try self.parseAtom()) orelse return null;
        while (self.atWord("times")) {
            // For Repeat, the final 'times' immediately before ',' is a delimiter
            if (self.stop_before_times_comma and self.paren_depth == 0 and self.peekAt(1).kind == .comma) {
                break;
            }
            const op_tok = self.advance();
            const right = (try self.parseAtom()) orelse return null;
            const node = try self.arena.create(Expr);
            node.* = .{ .binary = .{
                .op = .mul,
                .op_span = op_tok.span,
                .left = left,
                .right = right,
                .span = .{
                    .start = left.span().start,
                    .end = right.span().end,
                    .line = left.span().line,
                    .col = left.span().col,
                },
            } };
            left = node;
        }
        return left;
    }

    fn parseAtom(self: *Parser) error{OutOfMemory}!?*Expr {
        const tok = self.peek();
        switch (tok.kind) {
            .integer => {
                _ = self.advance();
                const node = try self.arena.create(Expr);
                node.* = .{ .integer = .{ .value = tok.int_value, .span = tok.span } };
                return node;
            },
            .string => {
                _ = self.advance();
                const node = try self.arena.create(Expr);
                node.* = .{ .string = .{ .value = tok.str_value, .span = tok.span } };
                return node;
            },
            .lparen => {
                if (self.nesting >= max_nesting) {
                    try self.diags.add(
                        self.gpa,
                        .E060,
                        tok.span,
                        "nesting exceeds maximum of {d} levels inside parenthesized expression",
                        .{max_nesting},
                    );
                    return null;
                }
                _ = self.advance();
                self.nesting += 1;
                self.paren_depth += 1;
                const inner = try self.parseExpr();
                self.paren_depth -= 1;
                self.nesting -= 1;
                const inner_expr = inner orelse return null;
                if (self.peek().kind != .rparen) {
                    try self.diags.add(
                        self.gpa,
                        .E010,
                        self.peek().span,
                        "expected ')' to close parenthesized expression",
                        .{},
                    );
                    return null;
                }
                const close_tok = self.advance();
                const node = try self.arena.create(Expr);
                node.* = .{ .grouped = .{
                    .inner = inner_expr,
                    .span = .{
                        .start = tok.span.start,
                        .end = close_tok.span.end,
                        .line = tok.span.line,
                        .col = tok.span.col,
                    },
                } };
                return node;
            },
            .word => {
                if (std.ascii.eqlIgnoreCase(tok.lexeme, "true")) {
                    _ = self.advance();
                    const node = try self.arena.create(Expr);
                    node.* = .{ .boolean = .{ .value = true, .span = tok.span } };
                    return node;
                }
                if (std.ascii.eqlIgnoreCase(tok.lexeme, "false")) {
                    _ = self.advance();
                    const node = try self.arena.create(Expr);
                    node.* = .{ .boolean = .{ .value = false, .span = tok.span } };
                    return node;
                }
                if (source.isReservedWord(tok.lexeme)) {
                    try self.diags.add(
                        self.gpa,
                        .E010,
                        tok.span,
                        "expected expression, found reserved word '{s}'",
                        .{tok.lexeme},
                    );
                    return null;
                }
                _ = self.advance();
                if (self.peek().kind == .lparen) {
                    if (self.nesting >= max_nesting) {
                        try self.diags.add(
                            self.gpa,
                            .E060,
                            tok.span,
                            "nesting exceeds maximum of {d} levels inside call to '{s}'",
                            .{ max_nesting, tok.lexeme },
                        );
                        return null;
                    }
                    _ = self.advance();
                    self.nesting += 1;
                    self.paren_depth += 1;
                    const arg = try self.parseExpr();
                    self.paren_depth -= 1;
                    self.nesting -= 1;
                    const arg_expr = arg orelse return null;
                    if (self.peek().kind != .rparen) {
                        try self.diags.add(
                            self.gpa,
                            .E010,
                            self.peek().span,
                            "expected ')' after function call argument",
                            .{},
                        );
                        return null;
                    }
                    const close_tok = self.advance();
                    const node = try self.arena.create(Expr);
                    node.* = .{ .call = .{
                        .callee = tok.lexeme,
                        .callee_span = tok.span,
                        .arg = arg_expr,
                        .span = .{
                            .start = tok.span.start,
                            .end = close_tok.span.end,
                            .line = tok.span.line,
                            .col = tok.span.col,
                        },
                    } };
                    return node;
                }
                const node = try self.arena.create(Expr);
                node.* = .{ .name = .{ .text = tok.lexeme, .span = tok.span } };
                return node;
            },
            else => {
                try self.diags.add(
                    self.gpa,
                    .E010,
                    tok.span,
                    "expected expression, found '{s}'",
                    .{tok.lexeme},
                );
                return null;
            },
        }
    }
};

/// Canonical SAY formatter (normalizes Increase -> Add, 4-space indentation, LF newlines).
pub fn formatProgram(
    allocator: Allocator,
    prog: *const Program,
    comments: []const Comment,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    var comment_idx: usize = 0;

    for (prog.functions) |f| {
        try emitCommentsBefore(allocator, &out, comments, &comment_idx, f.kw_span.line, 0);
        try out.print(allocator, "To compute {s} using {s},\n", .{ f.name, f.param });
        try out.appendSlice(allocator, "    Return ");
        try formatExpr(allocator, &out, f.body);
        try out.appendSlice(allocator, ".\n");
    }

    for (prog.statements) |s| {
        try formatStmt(allocator, &out, &s, 0, comments, &comment_idx);
    }

    while (comment_idx < comments.len) : (comment_idx += 1) {
        if (!comments[comment_idx].inline_after_code) {
            try out.appendSlice(allocator, comments[comment_idx].text);
            try out.append(allocator, '\n');
        }
    }

    return out.toOwnedSlice(allocator);
}

fn emitCommentsBefore(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    comments: []const Comment,
    idx: *usize,
    line: u32,
    indent: usize,
) !void {
    while (idx.* < comments.len and comments[idx.*].line < line) : (idx.* += 1) {
        if (!comments[idx.*].inline_after_code) {
            for (0..indent) |_| try out.append(allocator, ' ');
            try out.appendSlice(allocator, comments[idx.*].text);
            try out.append(allocator, '\n');
        }
    }
}

fn writeIndent(allocator: Allocator, out: *std.ArrayList(u8), indent: usize) !void {
    for (0..indent) |_| try out.append(allocator, ' ');
}

fn formatStmt(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    stmt: *const Stmt,
    indent: usize,
    comments: []const Comment,
    comment_idx: *usize,
) !void {
    try emitCommentsBefore(allocator, out, comments, comment_idx, stmt.kwSpan().line, indent);
    try writeIndent(allocator, out, indent);
    switch (stmt.*) {
        .let_input => |s| {
            try out.print(allocator, "Let {s} be an integer from input.\n", .{s.name});
        },
        .let_expr => |s| {
            try out.print(allocator, "Let {s} be ", .{s.name});
            try formatExpr(allocator, out, s.value);
            try out.appendSlice(allocator, ".\n");
        },
        .set => |s| {
            try out.print(allocator, "Set {s} to ", .{s.name});
            try formatExpr(allocator, out, s.value);
            try out.appendSlice(allocator, ".\n");
        },
        .add => |s| {
            // Canonical formatter spelling is Add
            try out.appendSlice(allocator, "Add ");
            try formatExpr(allocator, out, s.value);
            try out.print(allocator, " to {s}.\n", .{s.name});
        },
        .say => |s| {
            try out.appendSlice(allocator, "Say ");
            try formatExpr(allocator, out, s.value);
            try out.appendSlice(allocator, ".\n");
        },
        .find => |s| {
            if (s.squares) {
                try out.appendSlice(allocator, "Find the sum of the squares of all numbers from ");
            } else {
                try out.appendSlice(allocator, "Find the sum of all numbers from ");
            }
            try formatExpr(allocator, out, s.lower);
            try out.appendSlice(allocator, " to ");
            try formatExpr(allocator, out, s.upper);
            try out.print(allocator, " as {s}.\n", .{s.name});
        },
        .if_stmt => |s| {
            try out.appendSlice(allocator, "If ");
            try formatExpr(allocator, out, s.cond);
            try out.appendSlice(allocator, ",\n");
            for (s.then_body) |*child| {
                try formatStmt(allocator, out, child, indent + 4, comments, comment_idx);
            }
            if (s.else_body) |eb| {
                try writeIndent(allocator, out, indent);
                try out.appendSlice(allocator, "Otherwise,\n");
                for (eb) |*child| {
                    try formatStmt(allocator, out, child, indent + 4, comments, comment_idx);
                }
            }
        },
        .repeat => |s| {
            try out.appendSlice(allocator, "Repeat ");
            try formatExpr(allocator, out, s.count);
            try out.appendSlice(allocator, " times,\n");
            for (s.body) |*child| {
                try formatStmt(allocator, out, child, indent + 4, comments, comment_idx);
            }
        },
    }
}

fn formatExpr(allocator: Allocator, out: *std.ArrayList(u8), expr: *const Expr) !void {
    switch (expr.*) {
        .integer => |v| try out.print(allocator, "{d}", .{v.value}),
        .boolean => |v| try out.appendSlice(allocator, if (v.value) "true" else "false"),
        .name => |v| try out.appendSlice(allocator, v.text),
        .string => |v| {
            try out.append(allocator, '"');
            for (v.value) |ch| {
                switch (ch) {
                    '"' => try out.appendSlice(allocator, "\\\""),
                    '\\' => try out.appendSlice(allocator, "\\\\"),
                    '\n' => try out.appendSlice(allocator, "\\n"),
                    '\t' => try out.appendSlice(allocator, "\\t"),
                    else => try out.append(allocator, ch),
                }
            }
            try out.append(allocator, '"');
        },
        .call => |v| {
            try out.print(allocator, "{s}(", .{v.callee});
            try formatExpr(allocator, out, v.arg);
            try out.append(allocator, ')');
        },
        .grouped => |v| {
            try out.append(allocator, '(');
            try formatExpr(allocator, out, v.inner);
            try out.append(allocator, ')');
        },
        .binary => |v| {
            try formatExpr(allocator, out, v.left);
            try out.print(allocator, " {s} ", .{v.op.keyword()});
            try formatExpr(allocator, out, v.right);
        },
    }
}
