const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const Span = source.Span;
const DiagBag = source.DiagBag;
const BinOp = syntax.BinOp;

pub const Type = enum {
    integer,
    boolean,
    text,

    pub fn name(self: Type) []const u8 {
        return switch (self) {
            .integer => "Integer",
            .boolean => "Boolean",
            .text => "Text",
        };
    }
};

pub const VarId = u32;
pub const FuncId = u32;

pub const VarInfo = struct {
    id: VarId,
    name: []const u8,
    ty: Type,
    decl_span: Span,
};

pub const HirExpr = struct {
    ty: Type,
    span: Span,
    kind: union(enum) {
        integer: i64,
        boolean: bool,
        string: []const u8,
        var_ref: VarId,
        param_ref: void,
        call: struct { func_id: FuncId, arg: *HirExpr },
        binary: struct { op: BinOp, op_span: Span, left: *HirExpr, right: *HirExpr },
    },
};

pub const HirStmt = union(enum) {
    let_input: struct {
        kw_span: Span,
        var_id: VarId,
    },
    let_expr: struct {
        kw_span: Span,
        var_id: VarId,
        value: *HirExpr,
    },
    set: struct {
        kw_span: Span,
        var_id: VarId,
        value: *HirExpr,
    },
    say: struct {
        kw_span: Span,
        value: *HirExpr,
    },
    find: struct {
        kw_span: Span,
        squares: bool,
        lower: *HirExpr,
        upper: *HirExpr,
        var_id: VarId,
    },
    if_stmt: struct {
        kw_span: Span,
        cond: *HirExpr,
        then_body: []HirStmt,
        else_body: ?[]HirStmt,
    },
    repeat: struct {
        kw_span: Span,
        count: *HirExpr,
        body: []HirStmt,
    },
};

pub const HirFunc = struct {
    id: FuncId,
    name: []const u8,
    name_span: Span,
    param_name: []const u8,
    param_span: Span,
    return_span: Span,
    body: *HirExpr,
};

pub const HirProgram = struct {
    arena: std.heap.ArenaAllocator,
    functions: []HirFunc,
    vars: []VarInfo,
    statements: []HirStmt,

    pub fn deinit(self: *HirProgram) void {
        self.arena.deinit();
    }

    pub fn dump(self: *const HirProgram, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        for (self.functions) |f| {
            try out.print(allocator, "fn #{d} {s}({s}: Integer) -> Integer {{\n    return ", .{
                f.id,
                f.name,
                f.param_name,
            });
            try dumpExpr(self, allocator, &out, f.body, f.param_name);
            try out.appendSlice(allocator, "\n}\n");
        }
        try out.appendSlice(allocator, "main {\n");
        for (self.statements) |s| {
            try dumpStmt(self, allocator, &out, &s, 1);
        }
        try out.appendSlice(allocator, "}\n");
        return out.toOwnedSlice(allocator);
    }
};

fn dumpIndent(allocator: Allocator, out: *std.ArrayList(u8), level: usize) !void {
    for (0..level * 4) |_| try out.append(allocator, ' ');
}

fn dumpStmt(prog: *const HirProgram, allocator: Allocator, out: *std.ArrayList(u8), stmt: *const HirStmt, indent: usize) !void {
    try dumpIndent(allocator, out, indent);
    switch (stmt.*) {
        .let_input => |s| {
            const v = prog.vars[s.var_id];
            try out.print(allocator, "let v{d}({s}: Integer) = read_integer()\n", .{ v.id, v.name });
        },
        .let_expr => |s| {
            const v = prog.vars[s.var_id];
            try out.print(allocator, "let v{d}({s}: {s}) = ", .{ v.id, v.name, v.ty.name() });
            try dumpExpr(prog, allocator, out, s.value, null);
            try out.append(allocator, '\n');
        },
        .set => |s| {
            const v = prog.vars[s.var_id];
            try out.print(allocator, "set v{d}({s}) = ", .{ v.id, v.name });
            try dumpExpr(prog, allocator, out, s.value, null);
            try out.append(allocator, '\n');
        },
        .say => |s| {
            try out.appendSlice(allocator, "say ");
            try dumpExpr(prog, allocator, out, s.value, null);
            try out.append(allocator, '\n');
        },
        .find => |s| {
            const v = prog.vars[s.var_id];
            const kind = if (s.squares) "reduce_squares" else "reduce_sum";
            try out.print(allocator, "let v{d}({s}: Integer) = {s}(", .{ v.id, v.name, kind });
            try dumpExpr(prog, allocator, out, s.lower, null);
            try out.appendSlice(allocator, ", ");
            try dumpExpr(prog, allocator, out, s.upper, null);
            try out.appendSlice(allocator, ")\n");
        },
        .if_stmt => |s| {
            try out.appendSlice(allocator, "if ");
            try dumpExpr(prog, allocator, out, s.cond, null);
            try out.appendSlice(allocator, " {\n");
            for (s.then_body) |*child| try dumpStmt(prog, allocator, out, child, indent + 1);
            try dumpIndent(allocator, out, indent);
            if (s.else_body) |eb| {
                try out.appendSlice(allocator, "} else {\n");
                for (eb) |*child| try dumpStmt(prog, allocator, out, child, indent + 1);
                try dumpIndent(allocator, out, indent);
            }
            try out.appendSlice(allocator, "}\n");
        },
        .repeat => |s| {
            try out.appendSlice(allocator, "repeat ");
            try dumpExpr(prog, allocator, out, s.count, null);
            try out.appendSlice(allocator, " {\n");
            for (s.body) |*child| try dumpStmt(prog, allocator, out, child, indent + 1);
            try dumpIndent(allocator, out, indent);
            try out.appendSlice(allocator, "}\n");
        },
    }
}

fn dumpExpr(prog: *const HirProgram, allocator: Allocator, out: *std.ArrayList(u8), expr: *const HirExpr, param_name: ?[]const u8) !void {
    switch (expr.kind) {
        .integer => |v| try out.print(allocator, "{d}", .{v}),
        .boolean => |v| try out.appendSlice(allocator, if (v) "true" else "false"),
        .string => |v| try out.print(allocator, "\"{s}\"", .{v}),
        .var_ref => |id| try out.print(allocator, "v{d}({s})", .{ id, prog.vars[id].name }),
        .param_ref => try out.print(allocator, "param({s})", .{param_name orelse "arg"}),
        .call => |c| {
            try out.print(allocator, "{s}(", .{prog.functions[c.func_id].name});
            try dumpExpr(prog, allocator, out, c.arg, param_name);
            try out.append(allocator, ')');
        },
        .binary => |b| {
            try out.append(allocator, '(');
            try dumpExpr(prog, allocator, out, b.left, param_name);
            try out.print(allocator, " {s} ", .{b.op.keyword()});
            try dumpExpr(prog, allocator, out, b.right, param_name);
            try out.append(allocator, ')');
        },
    }
}

const FuncEntry = struct {
    id: FuncId,
    name: []const u8,
    span: Span,
};

const ScopeEntry = struct {
    name: []const u8,
    var_id: VarId,
    ty: Type,
    span: Span,
};

pub fn check(allocator: Allocator, ast: *const syntax.Program, diags: *DiagBag) !HirProgram {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    var checker = Checker{
        .gpa = allocator,
        .arena = arena.allocator(),
        .diags = diags,
    };
    defer checker.deinit();

    // 1. Register all function signatures first (forward calls allowed)
    for (ast.functions) |f| {
        if (checker.findFunc(f.name)) |existing| {
            const msg = try std.fmt.allocPrint(allocator, "duplicate function declaration '{s}'", .{f.name});
            defer allocator.free(msg);
            try diags.addWithHint(allocator, .E021, f.name_span, existing.span, msg, "rename one of the functions");
            continue;
        }
        const id: FuncId = @intCast(checker.funcs.items.len);
        try checker.funcs.append(allocator, .{ .id = id, .name = f.name, .span = f.name_span });
        try checker.call_edges.append(allocator, .empty);
    }

    // 2. Check function bodies in isolated scope
    var hir_funcs: std.ArrayList(HirFunc) = .empty;
    for (ast.functions) |f| {
        const f_entry = checker.findFunc(f.name) orelse continue;
        // Parameter cannot shadow a function name
        if (checker.findFunc(f.param)) |existing| {
            const msg = try std.fmt.allocPrint(allocator, "parameter '{s}' shadows function '{s}'", .{ f.param, existing.name });
            defer allocator.free(msg);
            try diags.addWithHint(allocator, .E021, f.param_span, existing.span, msg, "choose a different parameter name");
        }
        checker.current_func = f_entry.id;
        checker.current_param = .{ .name = f.param, .span = f.param_span };
        const body = try checker.checkExpr(f.body);
        checker.current_func = null;
        checker.current_param = null;

        if (body) |b| {
            if (b.ty != .integer) {
                try diags.add(
                    allocator,
                    .E030,
                    f.return_span,
                    "function '{s}' must return Integer, found {s}",
                    .{ f.name, b.ty.name() },
                );
            }
            try hir_funcs.append(checker.arena, .{
                .id = f_entry.id,
                .name = f.name,
                .name_span = f.name_span,
                .param_name = f.param,
                .param_span = f.param_span,
                .return_span = f.return_span,
                .body = b,
            });
        }
    }

    // 3. Detect direct and indirect recursion (E040)
    try checker.checkRecursion();

    // 4. Check top-level statements
    try checker.pushScope();
    const hir_stmts = try checker.checkStmts(ast.statements);
    checker.popScope();

    const vars_slice = try checker.arena.dupe(VarInfo, checker.vars.items);

    return HirProgram{
        .arena = arena,
        .functions = hir_funcs.items,
        .vars = vars_slice,
        .statements = hir_stmts,
    };
}

const Checker = struct {
    gpa: Allocator,
    arena: Allocator,
    diags: *DiagBag,
    funcs: std.ArrayList(FuncEntry) = .empty,
    call_edges: std.ArrayList(std.ArrayList(FuncId)) = .empty,
    vars: std.ArrayList(VarInfo) = .empty,
    scopes: std.ArrayList(std.ArrayList(ScopeEntry)) = .empty,
    current_func: ?FuncId = null,
    current_param: ?struct { name: []const u8, span: Span } = null,

    fn deinit(self: *Checker) void {
        self.funcs.deinit(self.gpa);
        for (self.call_edges.items) |*e| e.deinit(self.gpa);
        self.call_edges.deinit(self.gpa);
        self.vars.deinit(self.gpa);
        for (self.scopes.items) |*s| s.deinit(self.gpa);
        self.scopes.deinit(self.gpa);
    }

    fn pushScope(self: *Checker) !void {
        try self.scopes.append(self.gpa, .empty);
    }

    fn popScope(self: *Checker) void {
        if (self.scopes.pop()) |s_const| {
            var s = s_const;
            s.deinit(self.gpa);
        }
    }

    fn findFunc(self: *const Checker, name: []const u8) ?FuncEntry {
        for (self.funcs.items) |f| {
            if (std.ascii.eqlIgnoreCase(f.name, name)) return f;
        }
        return null;
    }

    fn findVar(self: *const Checker, name: []const u8) ?ScopeEntry {
        var i = self.scopes.items.len;
        while (i > 0) {
            i -= 1;
            for (self.scopes.items[i].items) |entry| {
                if (std.ascii.eqlIgnoreCase(entry.name, name)) return entry;
            }
        }
        return null;
    }

    fn visibleCandidates(self: *const Checker, include_funcs: bool) ![]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(self.gpa);
        var first = true;
        if (self.current_param) |p| {
            try buf.appendSlice(self.gpa, p.name);
            first = false;
        }
        for (self.scopes.items) |scope| {
            for (scope.items) |entry| {
                if (!first) try buf.appendSlice(self.gpa, ", ");
                try buf.appendSlice(self.gpa, entry.name);
                first = false;
            }
        }
        if (include_funcs) {
            for (self.funcs.items) |f| {
                if (!first) try buf.appendSlice(self.gpa, ", ");
                try buf.appendSlice(self.gpa, f.name);
                first = false;
            }
        }
        if (first) try buf.appendSlice(self.gpa, "(none)");
        return buf.toOwnedSlice(self.gpa);
    }

    fn declareVar(self: *Checker, name: []const u8, span: Span, ty: Type) !VarId {
        if (self.findFunc(name)) |f| {
            const msg = try std.fmt.allocPrint(self.gpa, "binding '{s}' shadows function '{s}'", .{ name, f.name });
            defer self.gpa.free(msg);
            try self.diags.addWithHint(self.gpa, .E021, span, f.span, msg, "shadowing visible names is not allowed");
        } else if (self.findVar(name)) |existing| {
            const msg = try std.fmt.allocPrint(self.gpa, "binding '{s}' shadows or duplicates existing binding '{s}'", .{ name, existing.name });
            defer self.gpa.free(msg);
            try self.diags.addWithHint(self.gpa, .E021, span, existing.span, msg, "use Set to update an existing binding or choose a new name");
        }

        const id: VarId = @intCast(self.vars.items.len);
        try self.vars.append(self.gpa, .{ .id = id, .name = name, .ty = ty, .decl_span = span });
        try self.scopes.items[self.scopes.items.len - 1].append(self.gpa, .{
            .name = name,
            .var_id = id,
            .ty = ty,
            .span = span,
        });
        return id;
    }

    fn checkStmts(self: *Checker, stmts: []const syntax.Stmt) error{OutOfMemory}![]HirStmt {
        var out: std.ArrayList(HirStmt) = .empty;
        for (stmts) |s| {
            if (try self.checkStmt(s)) |hs| {
                try out.append(self.arena, hs);
            }
        }
        return out.items;
    }

    fn checkStmt(self: *Checker, stmt: syntax.Stmt) error{OutOfMemory}!?HirStmt {
        switch (stmt) {
            .let_input => |s| {
                const var_id = try self.declareVar(s.name, s.name_span, .integer);
                return HirStmt{ .let_input = .{ .kw_span = s.kw_span, .var_id = var_id } };
            },
            .let_expr => |s| {
                // Evaluate RHS BEFORE declaring binding
                const val = (try self.checkExpr(s.value)) orelse return null;
                const var_id = try self.declareVar(s.name, s.name_span, val.ty);
                return HirStmt{ .let_expr = .{ .kw_span = s.kw_span, .var_id = var_id, .value = val } };
            },
            .set => |s| {
                const val = (try self.checkExpr(s.value)) orelse return null;
                const target = self.findVar(s.name) orelse {
                    const cands = try self.visibleCandidates(false);
                    defer self.gpa.free(cands);
                    try self.diags.add(
                        self.gpa,
                        .E020,
                        s.name_span,
                        "unknown variable '{s}'; visible bindings: {s}",
                        .{ s.name, cands },
                    );
                    return null;
                };
                if (target.ty != val.ty) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        val.span,
                        "cannot assign {s} to '{s}' of type {s}",
                        .{ val.ty.name(), target.name, target.ty.name() },
                    );
                    return null;
                }
                return HirStmt{ .set = .{ .kw_span = s.kw_span, .var_id = target.var_id, .value = val } };
            },
            .add => |s| {
                const rhs = (try self.checkExpr(s.value)) orelse return null;
                const target = self.findVar(s.name) orelse {
                    const cands = try self.visibleCandidates(false);
                    defer self.gpa.free(cands);
                    try self.diags.add(
                        self.gpa,
                        .E020,
                        s.name_span,
                        "unknown variable '{s}'; visible bindings: {s}",
                        .{ s.name, cands },
                    );
                    return null;
                };
                if (target.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        s.name_span,
                        "target '{s}' of Add/Increase must be Integer, found {s}",
                        .{ target.name, target.ty.name() },
                    );
                    return null;
                }
                if (rhs.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        rhs.span,
                        "increment value must be Integer, found {s}",
                        .{rhs.ty.name()},
                    );
                    return null;
                }
                // Lower Add/Increase to checked assignment: Set target to target plus rhs
                const lhs_ref = try self.arena.create(HirExpr);
                lhs_ref.* = .{
                    .ty = .integer,
                    .span = s.name_span,
                    .kind = .{ .var_ref = target.var_id },
                };
                const sum_expr = try self.arena.create(HirExpr);
                sum_expr.* = .{
                    .ty = .integer,
                    .span = s.kw_span,
                    .kind = .{ .binary = .{
                        .op = .add,
                        .op_span = s.kw_span,
                        .left = lhs_ref,
                        .right = rhs,
                    } },
                };
                return HirStmt{ .set = .{ .kw_span = s.kw_span, .var_id = target.var_id, .value = sum_expr } };
            },
            .say => |s| {
                const val = (try self.checkExpr(s.value)) orelse return null;
                return HirStmt{ .say = .{ .kw_span = s.kw_span, .value = val } };
            },
            .find => |s| {
                const lower = (try self.checkExpr(s.lower)) orelse return null;
                const upper = (try self.checkExpr(s.upper)) orelse return null;
                if (lower.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        lower.span,
                        "Find lower bound must be Integer, found {s}",
                        .{lower.ty.name()},
                    );
                    return null;
                }
                if (upper.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        upper.span,
                        "Find upper bound must be Integer, found {s}",
                        .{upper.ty.name()},
                    );
                    return null;
                }
                const var_id = try self.declareVar(s.name, s.name_span, .integer);
                return HirStmt{ .find = .{
                    .kw_span = s.kw_span,
                    .squares = s.squares,
                    .lower = lower,
                    .upper = upper,
                    .var_id = var_id,
                } };
            },
            .if_stmt => |s| {
                const cond = (try self.checkExpr(s.cond)) orelse return null;
                if (cond.ty != .boolean) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        cond.span,
                        "If condition must be Boolean, found {s}",
                        .{cond.ty.name()},
                    );
                }
                try self.pushScope();
                const then_body = try self.checkStmts(s.then_body);
                self.popScope();

                var else_body: ?[]HirStmt = null;
                if (s.else_body) |eb| {
                    try self.pushScope();
                    else_body = try self.checkStmts(eb);
                    self.popScope();
                }
                return HirStmt{ .if_stmt = .{
                    .kw_span = s.kw_span,
                    .cond = cond,
                    .then_body = then_body,
                    .else_body = else_body,
                } };
            },
            .repeat => |s| {
                const count = (try self.checkExpr(s.count)) orelse return null;
                if (count.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        count.span,
                        "Repeat count must be Integer, found {s}",
                        .{count.ty.name()},
                    );
                }
                try self.pushScope();
                const body = try self.checkStmts(s.body);
                self.popScope();
                return HirStmt{ .repeat = .{
                    .kw_span = s.kw_span,
                    .count = count,
                    .body = body,
                } };
            },
        }
    }

    fn checkExpr(self: *Checker, expr: *const syntax.Expr) error{OutOfMemory}!?*HirExpr {
        switch (expr.*) {
            .integer => |v| {
                const node = try self.arena.create(HirExpr);
                node.* = .{ .ty = .integer, .span = v.span, .kind = .{ .integer = v.value } };
                return node;
            },
            .boolean => |v| {
                const node = try self.arena.create(HirExpr);
                node.* = .{ .ty = .boolean, .span = v.span, .kind = .{ .boolean = v.value } };
                return node;
            },
            .string => |v| {
                const node = try self.arena.create(HirExpr);
                node.* = .{ .ty = .text, .span = v.span, .kind = .{ .string = v.value } };
                return node;
            },
            .grouped => |g| return try self.checkExpr(g.inner),
            .name => |n| {
                if (self.current_param) |p| {
                    if (std.ascii.eqlIgnoreCase(p.name, n.text)) {
                        const node = try self.arena.create(HirExpr);
                        node.* = .{ .ty = .integer, .span = n.span, .kind = .{ .param_ref = {} } };
                        return node;
                    }
                    const cands = try self.visibleCandidates(false);
                    defer self.gpa.free(cands);
                    try self.diags.add(
                        self.gpa,
                        .E020,
                        n.span,
                        "unknown name '{s}' inside function; visible names: {s}",
                        .{ n.text, cands },
                    );
                    return null;
                }
                if (self.findVar(n.text)) |v| {
                    const node = try self.arena.create(HirExpr);
                    node.* = .{ .ty = v.ty, .span = n.span, .kind = .{ .var_ref = v.var_id } };
                    return node;
                }
                const cands = try self.visibleCandidates(true);
                defer self.gpa.free(cands);
                try self.diags.add(
                    self.gpa,
                    .E020,
                    n.span,
                    "unknown name '{s}'; visible candidates: {s}",
                    .{ n.text, cands },
                );
                return null;
            },
            .call => |c| {
                const arg = (try self.checkExpr(c.arg)) orelse return null;
                const func = self.findFunc(c.callee) orelse {
                    const cands = try self.visibleCandidates(true);
                    defer self.gpa.free(cands);
                    try self.diags.add(
                        self.gpa,
                        .E020,
                        c.callee_span,
                        "unknown function '{s}'; visible candidates: {s}",
                        .{ c.callee, cands },
                    );
                    return null;
                };
                if (arg.ty != .integer) {
                    try self.diags.add(
                        self.gpa,
                        .E030,
                        arg.span,
                        "function '{s}' expects Integer argument, found {s}",
                        .{ func.name, arg.ty.name() },
                    );
                    return null;
                }
                if (self.current_func) |caller_id| {
                    try self.call_edges.items[caller_id].append(self.gpa, func.id);
                }
                const node = try self.arena.create(HirExpr);
                node.* = .{
                    .ty = .integer,
                    .span = c.span,
                    .kind = .{ .call = .{ .func_id = func.id, .arg = arg } },
                };
                return node;
            },
            .binary => |b| {
                const left = (try self.checkExpr(b.left)) orelse return null;
                const right = (try self.checkExpr(b.right)) orelse return null;
                const res_ty: Type = switch (b.op) {
                    .add, .sub, .mul => blk: {
                        if (left.ty != .integer or right.ty != .integer) {
                            try self.diags.add(
                                self.gpa,
                                .E030,
                                b.op_span,
                                "operator '{s}' requires Integer operands, found {s} and {s}",
                                .{ b.op.keyword(), left.ty.name(), right.ty.name() },
                            );
                            return null;
                        }
                        break :blk .integer;
                    },
                    .lt, .gt => blk: {
                        if (left.ty != .integer or right.ty != .integer) {
                            try self.diags.add(
                                self.gpa,
                                .E030,
                                b.op_span,
                                "comparison '{s}' requires Integer operands, found {s} and {s}",
                                .{ b.op.keyword(), left.ty.name(), right.ty.name() },
                            );
                            return null;
                        }
                        break :blk .boolean;
                    },
                    .eq => blk: {
                        if (left.ty != right.ty) {
                            try self.diags.add(
                                self.gpa,
                                .E030,
                                b.op_span,
                                "equality requires identical types, found {s} and {s}",
                                .{ left.ty.name(), right.ty.name() },
                            );
                            return null;
                        }
                        break :blk .boolean;
                    },
                };
                const node = try self.arena.create(HirExpr);
                node.* = .{
                    .ty = res_ty,
                    .span = b.span,
                    .kind = .{ .binary = .{
                        .op = b.op,
                        .op_span = b.op_span,
                        .left = left,
                        .right = right,
                    } },
                };
                return node;
            },
        }
    }

    fn checkRecursion(self: *Checker) !void {
        const n = self.funcs.items.len;
        if (n == 0) return;

        // Find shortest cycle starting from each function via BFS
        var reported = try self.gpa.alloc(bool, n);
        defer self.gpa.free(reported);
        @memset(reported, false);

        var parent = try self.gpa.alloc(?FuncId, n);
        defer self.gpa.free(parent);
        var visited = try self.gpa.alloc(bool, n);
        defer self.gpa.free(visited);
        var queue: std.ArrayList(FuncId) = .empty;
        defer queue.deinit(self.gpa);

        for (0..n) |start_usize| {
            const start: FuncId = @intCast(start_usize);
            if (reported[start]) continue;

            @memset(visited, false);
            @memset(parent, null);
            queue.clearRetainingCapacity();

            var found_cycle = false;
            var cycle_end: FuncId = start;

            for (self.call_edges.items[start].items) |next| {
                if (next == start) {
                    found_cycle = true;
                    cycle_end = start;
                    break;
                }
                if (!visited[next]) {
                    visited[next] = true;
                    parent[next] = start;
                    try queue.append(self.gpa, next);
                }
            }

            var head: usize = 0;
            while (!found_cycle and head < queue.items.len) : (head += 1) {
                const u = queue.items[head];
                for (self.call_edges.items[u].items) |v| {
                    if (v == start) {
                        found_cycle = true;
                        cycle_end = u;
                        break;
                    }
                    if (!visited[v]) {
                        visited[v] = true;
                        parent[v] = u;
                        try queue.append(self.gpa, v);
                    }
                }
            }

            if (found_cycle) {
                var cycle_nodes: std.ArrayList(FuncId) = .empty;
                defer cycle_nodes.deinit(self.gpa);
                try cycle_nodes.append(self.gpa, start);
                if (cycle_end != start) {
                    var rev: std.ArrayList(FuncId) = .empty;
                    defer rev.deinit(self.gpa);
                    var cur: ?FuncId = cycle_end;
                    while (cur) |c| {
                        if (c == start) break;
                        try rev.append(self.gpa, c);
                        cur = parent[c];
                    }
                    var j = rev.items.len;
                    while (j > 0) {
                        j -= 1;
                        try cycle_nodes.append(self.gpa, rev.items[j]);
                    }
                }
                try cycle_nodes.append(self.gpa, start);

                var cycle_str: std.ArrayList(u8) = .empty;
                defer cycle_str.deinit(self.gpa);
                for (cycle_nodes.items, 0..) |cid, idx| {
                    reported[cid] = true;
                    if (idx > 0) try cycle_str.appendSlice(self.gpa, " -> ");
                    try cycle_str.appendSlice(self.gpa, self.funcs.items[cid].name);
                }

                try self.diags.add(
                    self.gpa,
                    .E040,
                    self.funcs.items[start].span,
                    "recursive call cycle detected: {s}",
                    .{cycle_str.items},
                );
            }
        }
    }
};
