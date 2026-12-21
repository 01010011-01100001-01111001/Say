//! Semantic checker producing Typed HIR (Milestone 2, checker slice).
//!
//! Implements core spec §5 (names, scope, sequential visibility), §6/§7
//! (exact typing), §8 (functions, return rules), §9 (statement typing),
//! and the static checks of §11. Every symbol is resolved to a unique
//! binding id, every expression is annotated with its type, operators
//! are normalized (comparison phrases become `eq`/`ne`/`lt`/... and
//! grouping disappears), procedure calls are distinguished from value
//! calls, and effect summaries are attached to functions (overview §5).
//!
//! Per overview §5: on any error diagnostic there is **no HIR** —
//! `CheckResult.hir` is `null` whenever diagnostics are present.
//! This slice performs no execution and no resource accounting; the
//! reference interpreter over this HIR is the next M2 slice.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const Span = source.Span;

pub const HirType = enum { integer, boolean, text, unit };

fn hirTypeOf(kind: syntax.TypeKind) HirType {
    return switch (kind) {
        .integer => .integer,
        .boolean => .boolean,
        .text => .text,
    };
}

/// Semantic diagnostic codes (`SAY-SEM-###` catalogue, drafted at M1/M2
/// under overview §9). Codes are stable and never reused.
pub const SemDiagCode = enum {
    duplicate_function_definition,
    duplicate_parameter,
    redeclaration_in_same_scope,
    binding_name_matches_function,
    undeclared_variable,
    undeclared_function,
    assignment_to_immutable,
    type_mismatch,
    operand_type_mismatch,
    argument_count_mismatch,
    argument_type_mismatch,
    return_outside_function,
    return_in_procedure,
    return_type_mismatch,
    function_may_fall_off_end,
    break_outside_loop,
    continue_outside_loop,
    unreachable_statement,
    procedure_used_as_value,
    function_used_as_value,

    pub fn asStr(self: SemDiagCode) []const u8 {
        return switch (self) {
            .duplicate_function_definition => "SAY-SEM-001",
            .duplicate_parameter => "SAY-SEM-002",
            .redeclaration_in_same_scope => "SAY-SEM-003",
            .binding_name_matches_function => "SAY-SEM-004",
            .undeclared_variable => "SAY-SEM-005",
            .undeclared_function => "SAY-SEM-006",
            .assignment_to_immutable => "SAY-SEM-007",
            .type_mismatch => "SAY-SEM-008",
            .operand_type_mismatch => "SAY-SEM-009",
            .argument_count_mismatch => "SAY-SEM-010",
            .argument_type_mismatch => "SAY-SEM-011",
            .return_outside_function => "SAY-SEM-012",
            .return_in_procedure => "SAY-SEM-013",
            .return_type_mismatch => "SAY-SEM-014",
            .function_may_fall_off_end => "SAY-SEM-015",
            .break_outside_loop => "SAY-SEM-016",
            .continue_outside_loop => "SAY-SEM-017",
            .unreachable_statement => "SAY-SEM-018",
            .procedure_used_as_value => "SAY-SEM-019",
            .function_used_as_value => "SAY-SEM-020",
        };
    }
};

pub const SemDiagnostic = struct {
    code: SemDiagCode,
    span: Span,
    message: []const u8,
};

/// Direct/transitive IO effects of a function (overview §5 summaries).
pub const EffectSummary = struct {
    reads_input: bool = false,
    writes_output: bool = false,
};

pub const HirExpr = struct {
    ty: HirType,
    span: Span,
    kind: Kind,

    pub const Kind = union(enum) {
        integer: struct { value: i64 },
        text: struct { value: []const u8 },
        boolean: struct { value: bool },
        name: struct { symbol: u32, name: []const u8 },
        call: struct {
            function: usize,
            callee: []const u8,
            args: []*HirExpr,
        },
        read_text: struct {},
        unary: struct { op: syntax.UnaryOp, operand: *HirExpr },
        binary: struct {
            op: syntax.BinaryOp,
            left: *HirExpr,
            right: *HirExpr,
            op_span: Span,
        },
    };
};

pub const HirStmt = union(enum) {
    let_binding: struct {
        symbol: u32,
        mutable: bool,
        name: []const u8,
        ty: HirType,
        value: *HirExpr,
        span: Span,
    },
    set: struct {
        symbol: u32,
        name: []const u8,
        value: *HirExpr,
        span: Span,
    },
    say: struct { value: *HirExpr, span: Span },
    if_stmt: struct {
        condition: *HirExpr,
        then_body: []HirStmt,
        else_body: ?[]HirStmt,
        span: Span,
    },
    while_stmt: struct { condition: *HirExpr, body: []HirStmt, span: Span },
    repeat_stmt: struct { count: *HirExpr, body: []HirStmt, span: Span },
    return_stmt: struct { value: *HirExpr, span: Span },
    stop_stmt: struct { span: Span },
    break_stmt: struct { span: Span },
    continue_stmt: struct { span: Span },
    call_stmt: struct { call: *HirExpr, span: Span },

    pub fn span(self: *const HirStmt) Span {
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

pub const HirParam = struct {
    symbol: u32,
    name: []const u8,
    ty: HirType,
    span: Span,
};

pub const HirFunc = struct {
    name: []const u8,
    name_span: Span,
    params: []HirParam,
    return_type: HirType,
    body: []HirStmt,
    effects: EffectSummary = .{},
    span: Span,
};

pub const HirItem = union(enum) {
    function: HirFunc,
    statement: HirStmt,
};

pub const HirProgram = struct {
    arena: std.heap.ArenaAllocator,
    items: []HirItem,
    /// Pointers into `items` for every function definition, in source
    /// order. Call `function` indices in `HirExpr` refer to this slice.
    functions: []*HirFunc,

    pub fn deinit(self: *HirProgram) void {
        self.arena.deinit();
    }
};

pub const CheckResult = struct {
    hir: ?HirProgram,
    diagnostics: std.ArrayList(SemDiagnostic) = .empty,

    pub fn deinit(self: *CheckResult, allocator: Allocator) void {
        if (self.hir) |*program| program.deinit();
        self.diagnostics.deinit(allocator);
    }

    pub fn hasErrors(self: *const CheckResult) bool {
        return self.diagnostics.items.len > 0;
    }
};

const SymbolInfo = struct {
    id: u32,
    ty: HirType,
    mutable: bool,
};

const Scope = struct {
    bindings: std.StringHashMap(SymbolInfo),
    is_function_boundary: bool,
};

const FuncSig = struct {
    return_type: HirType,
    param_types: []HirType,
};

const FuncContext = struct {
    return_type: HirType,
};

const Checker = struct {
    gpa: Allocator,
    arena: Allocator,
    diagnostics: *std.ArrayList(SemDiagnostic),
    functions_by_name: std.StringHashMap(usize),
    sigs: std.ArrayList(FuncSig),
    scopes: std.ArrayList(Scope),
    next_symbol: u32 = 0,
    current_function: ?FuncContext = null,
    loop_depth: usize = 0,

    fn addDiag(self: *Checker, code: SemDiagCode, span: Span, message: []const u8) !void {
        try self.diagnostics.append(self.gpa, .{ .code = code, .span = span, .message = message });
    }

    fn allocSymbol(self: *Checker) u32 {
        const id = self.next_symbol;
        self.next_symbol += 1;
        return id;
    }

    fn pushScope(self: *Checker, is_function_boundary: bool) !void {
        try self.scopes.append(self.arena, .{
            .bindings = std.StringHashMap(SymbolInfo).init(self.arena),
            .is_function_boundary = is_function_boundary,
        });
    }

    fn popScope(self: *Checker) void {
        self.scopes.shrinkRetainingCapacity(self.scopes.items.len - 1);
    }

    fn currentScope(self: *Checker) *Scope {
        return &self.scopes.items[self.scopes.items.len - 1];
    }

    fn lookupVariable(self: *const Checker, name: []const u8) ?SymbolInfo {
        var index = self.scopes.items.len;
        while (index > 0) {
            index -= 1;
            const scope = self.scopes.items[index];
            if (scope.bindings.get(name)) |info| return info;
            if (scope.is_function_boundary) break;
        }
        return null;
    }

    fn newExpr(self: *Checker, ty: HirType, span: Span, kind: HirExpr.Kind) !*HirExpr {
        const expr = try self.arena.create(HirExpr);
        expr.* = .{ .ty = ty, .span = span, .kind = kind };
        return expr;
    }

    fn collectSignatures(self: *Checker, program: *const syntax.Program) !void {
        for (program.items) |item| {
            if (item != .function) continue;
            const func = item.function;
            var param_types: std.ArrayList(HirType) = .empty;
            for (func.params) |param| {
                try param_types.append(self.arena, hirTypeOf(param.type_ann.kind));
            }
            const owned_params = try param_types.toOwnedSlice(self.arena);
            const return_type: HirType = if (func.return_type) |rt| hirTypeOf(rt.kind) else .unit;
            const index = self.sigs.items.len;
            try self.sigs.append(self.arena, .{ .return_type = return_type, .param_types = owned_params });
            if (self.functions_by_name.contains(func.name)) {
                try self.addDiag(.duplicate_function_definition, func.name_span, "duplicate function definition");
            } else {
                try self.functions_by_name.put(func.name, index);
            }
        }
    }

    fn definitelyExitsBlock(stmts: []const syntax.Stmt) bool {
        for (stmts) |stmt| {
            if (definitelyExitsStmt(stmt)) return true;
        }
        return false;
    }

    fn definitelyExitsStmt(stmt: syntax.Stmt) bool {
        return switch (stmt) {
            .return_stmt, .stop_stmt => true,
            .if_stmt => |v| v.else_body != null and
                definitelyExitsBlock(v.then_body) and
                definitelyExitsBlock(v.else_body.?),
            else => false,
        };
    }

    fn checkBlock(self: *Checker, stmts: []const syntax.Stmt) Allocator.Error![]HirStmt {
        var out: std.ArrayList(HirStmt) = .empty;
        errdefer out.deinit(self.arena);
        var exited = false;
        for (stmts) |stmt| {
            if (exited) {
                try self.addDiag(.unreachable_statement, stmt.span(), "unreachable statement after a definitely-exiting statement");
            }
            if (try self.checkStmt(stmt)) |hir_stmt| {
                try out.append(self.arena, hir_stmt);
            }
            if (!exited and definitelyExitsStmt(stmt)) exited = true;
        }
        return try out.toOwnedSlice(self.arena);
    }

    fn checkFunction(self: *Checker, def: syntax.FuncDef) Allocator.Error!HirFunc {
        const saved_function = self.current_function;
        const saved_loop_depth = self.loop_depth;
        defer self.current_function = saved_function;
        defer self.loop_depth = saved_loop_depth;

        const return_type: HirType = if (def.return_type) |rt| hirTypeOf(rt.kind) else .unit;
        self.current_function = .{ .return_type = return_type };
        self.loop_depth = 0;

        try self.pushScope(true);
        defer self.popScope();

        var params: std.ArrayList(HirParam) = .empty;
        errdefer params.deinit(self.arena);
        for (def.params) |param| {
            const symbol = self.allocSymbol();
            const ty = hirTypeOf(param.type_ann.kind);
            if (self.currentScope().bindings.contains(param.name)) {
                try self.addDiag(.duplicate_parameter, param.name_span, "duplicate parameter name");
            } else {
                try self.currentScope().bindings.put(param.name, .{
                    .id = symbol,
                    .ty = ty,
                    .mutable = false,
                });
            }
            try params.append(self.arena, .{
                .symbol = symbol,
                .name = param.name,
                .ty = ty,
                .span = param.span,
            });
        }

        const body = try self.checkBlock(def.body);
        if (return_type != .unit and !definitelyExitsBlock(def.body)) {
            try self.addDiag(.function_may_fall_off_end, def.span, "function with a returning clause may fall off the end of its body");
        }

        return .{
            .name = def.name,
            .name_span = def.name_span,
            .params = try params.toOwnedSlice(self.arena),
            .return_type = return_type,
            .body = body,
            .span = def.span,
        };
    }

    fn checkCall(
        self: *Checker,
        callee: []const u8,
        callee_span: Span,
        args: []*syntax.Expr,
        whole_span: Span,
        allow_unit: bool,
    ) Allocator.Error!?*HirExpr {
        const func_index = self.functions_by_name.get(callee) orelse {
            // Still check arguments so their own errors surface.
            for (args) |arg| _ = try self.checkExpr(arg);
            try self.addDiag(.undeclared_function, callee_span, "call to undeclared function");
            return null;
        };
        const sig = self.sigs.items[func_index];

        var hir_args: std.ArrayList(*HirExpr) = .empty;
        errdefer hir_args.deinit(self.arena);
        var any_bad = false;
        for (args) |arg| {
            if (try self.checkExpr(arg)) |hir_arg| {
                try hir_args.append(self.arena, hir_arg);
            } else {
                any_bad = true;
            }
        }
        if (any_bad) return null;

        if (sig.return_type == .unit and !allow_unit) {
            try self.addDiag(.procedure_used_as_value, whole_span, "procedure (unit) call used as a value");
            return null;
        }
        if (args.len != sig.param_types.len) {
            try self.addDiag(.argument_count_mismatch, whole_span, "argument count does not match the function definition");
            return null;
        }
        const owned_args = try hir_args.toOwnedSlice(self.arena);
        for (owned_args, sig.param_types) |hir_arg, expected| {
            if (hir_arg.ty != expected) {
                try self.addDiag(.argument_type_mismatch, hir_arg.span, "argument type does not match the parameter type");
                return null;
            }
        }
        return try self.newExpr(sig.return_type, whole_span, .{
            .call = .{ .function = func_index, .callee = callee, .args = owned_args },
        });
    }

    fn checkExpr(self: *Checker, expr: *syntax.Expr) Allocator.Error!?*HirExpr {
        return try self.checkExprCtx(expr, false);
    }

    fn checkExprCtx(self: *Checker, expr: *syntax.Expr, allow_unit: bool) Allocator.Error!?*HirExpr {
        switch (expr.*) {
            .integer => |v| return try self.newExpr(.integer, v.span, .{ .integer = .{ .value = v.value } }),
            .text => |v| return try self.newExpr(.text, v.span, .{ .text = .{ .value = v.value } }),
            .boolean => |v| return try self.newExpr(.boolean, v.span, .{ .boolean = .{ .value = v.value } }),
            .read_text => |v| return try self.newExpr(.text, v.span, .{ .read_text = .{} }),
            .name => |v| {
                const info = self.lookupVariable(v.name) orelse {
                    if (self.functions_by_name.contains(v.name)) {
                        try self.addDiag(.function_used_as_value, v.span, "function used as a value");
                    } else {
                        try self.addDiag(.undeclared_variable, v.span, "use of undeclared variable");
                    }
                    return null;
                };
                return try self.newExpr(info.ty, v.span, .{ .name = .{ .symbol = info.id, .name = v.name } });
            },
            .call => |v| return try self.checkCall(v.callee, v.callee_span, v.args, v.span, allow_unit),
            .grouped => |v| return try self.checkExprCtx(v.inner, allow_unit),
            .unary => |v| {
                const operand = (try self.checkExpr(v.operand)) orelse return null;
                switch (v.op) {
                    .negate => {
                        if (operand.ty != .integer) {
                            try self.addDiag(.operand_type_mismatch, operand.span, "unary '-' requires an integer operand");
                            return null;
                        }
                        return try self.newExpr(.integer, v.span, .{ .unary = .{ .op = v.op, .operand = operand } });
                    },
                    .logical_not => {
                        if (operand.ty != .boolean) {
                            try self.addDiag(.operand_type_mismatch, operand.span, "'not' requires a boolean operand");
                            return null;
                        }
                        return try self.newExpr(.boolean, v.span, .{ .unary = .{ .op = v.op, .operand = operand } });
                    },
                }
            },
            .binary => |v| {
                const left = (try self.checkExpr(v.left)) orelse return null;
                const right = (try self.checkExpr(v.right)) orelse return null;
                const result_ty: HirType = switch (v.op) {
                    .add => blk: {
                        if (left.ty == .integer and right.ty == .integer) break :blk .integer;
                        if (left.ty == .text and right.ty == .text) break :blk .text;
                        try self.addDiag(.operand_type_mismatch, v.op_span, "'+' requires two integers or two texts");
                        return null;
                    },
                    .sub, .mul, .div, .mod => blk: {
                        if (left.ty == .integer and right.ty == .integer) break :blk .integer;
                        try self.addDiag(.operand_type_mismatch, v.op_span, "arithmetic requires integer operands");
                        return null;
                    },
                    .eq, .ne => blk: {
                        if (left.ty == right.ty and left.ty != .unit) break :blk .boolean;
                        try self.addDiag(.operand_type_mismatch, v.op_span, "equality requires operands of the same type");
                        return null;
                    },
                    .lt, .gt, .le, .ge => blk: {
                        const ok = (left.ty == .integer and right.ty == .integer) or
                            (left.ty == .text and right.ty == .text);
                        if (ok) break :blk .boolean;
                        try self.addDiag(.operand_type_mismatch, v.op_span, "ordering comparisons require two integers or two texts");
                        return null;
                    },
                    .logic_and, .logic_or => blk: {
                        if (left.ty == .boolean and right.ty == .boolean) break :blk .boolean;
                        try self.addDiag(.operand_type_mismatch, v.op_span, "'and'/'or' require boolean operands");
                        return null;
                    },
                };
                return try self.newExpr(result_ty, v.span, .{ .binary = .{
                    .op = v.op,
                    .left = left,
                    .right = right,
                    .op_span = v.op_span,
                } });
            },
        }
    }

    fn checkStmt(self: *Checker, stmt: syntax.Stmt) Allocator.Error!?HirStmt {
        switch (stmt) {
            .let_binding => |v| {
                const value = (try self.checkExpr(v.value)) orelse return null;
                var resolved_ty = value.ty;
                if (v.type_ann) |ann| {
                    resolved_ty = hirTypeOf(ann.kind);
                    if (value.ty != resolved_ty) {
                        try self.addDiag(.type_mismatch, value.span, "initializer type does not match the declared type");
                        return null;
                    }
                }
                if (self.functions_by_name.contains(v.name)) {
                    try self.addDiag(.binding_name_matches_function, v.name_span, "variable name matches a defined function");
                    return null;
                }
                if (self.currentScope().bindings.contains(v.name)) {
                    try self.addDiag(.redeclaration_in_same_scope, v.name_span, "redeclaration of a name in the same scope");
                    return null;
                }
                const symbol = self.allocSymbol();
                try self.currentScope().bindings.put(v.name, .{
                    .id = symbol,
                    .ty = resolved_ty,
                    .mutable = v.mutable,
                });
                return .{ .let_binding = .{
                    .symbol = symbol,
                    .mutable = v.mutable,
                    .name = v.name,
                    .ty = resolved_ty,
                    .value = value,
                    .span = v.span,
                } };
            },
            .set => |v| {
                const info = self.lookupVariable(v.name) orelse {
                    try self.addDiag(.undeclared_variable, v.name_span, "assignment to an undeclared name");
                    return null;
                };
                if (!info.mutable) {
                    try self.addDiag(.assignment_to_immutable, v.name_span, "assignment to an immutable binding");
                    return null;
                }
                const value = (try self.checkExpr(v.value)) orelse return null;
                if (value.ty != info.ty) {
                    try self.addDiag(.type_mismatch, value.span, "assigned value type does not match the binding type");
                    return null;
                }
                return .{ .set = .{
                    .symbol = info.id,
                    .name = v.name,
                    .value = value,
                    .span = v.span,
                } };
            },
            .say => |v| {
                const value = (try self.checkExpr(v.value)) orelse return null;
                if (value.ty == .unit) {
                    try self.addDiag(.type_mismatch, value.span, "'say' cannot print a unit value");
                    return null;
                }
                return .{ .say = .{ .value = value, .span = v.span } };
            },
            .if_stmt => |v| {
                const condition = (try self.checkExpr(v.condition)) orelse return null;
                if (condition.ty != .boolean) {
                    try self.addDiag(.type_mismatch, condition.span, "'if' condition must be boolean");
                    return null;
                }
                try self.pushScope(false);
                const then_body = try self.checkBlock(v.then_body);
                self.popScope();
                var else_body: ?[]HirStmt = null;
                if (v.else_body) |else_stmts| {
                    try self.pushScope(false);
                    else_body = try self.checkBlock(else_stmts);
                    self.popScope();
                }
                return .{ .if_stmt = .{
                    .condition = condition,
                    .then_body = then_body,
                    .else_body = else_body,
                    .span = v.span,
                } };
            },
            .while_stmt => |v| {
                const condition = (try self.checkExpr(v.condition)) orelse return null;
                if (condition.ty != .boolean) {
                    try self.addDiag(.type_mismatch, condition.span, "'while' condition must be boolean");
                    return null;
                }
                self.loop_depth += 1;
                defer self.loop_depth -= 1;
                try self.pushScope(false);
                const body = try self.checkBlock(v.body);
                self.popScope();
                return .{ .while_stmt = .{ .condition = condition, .body = body, .span = v.span } };
            },
            .repeat_stmt => |v| {
                const count = (try self.checkExpr(v.count)) orelse return null;
                if (count.ty != .integer) {
                    try self.addDiag(.type_mismatch, count.span, "'repeat' count must be integer");
                    return null;
                }
                self.loop_depth += 1;
                defer self.loop_depth -= 1;
                try self.pushScope(false);
                const body = try self.checkBlock(v.body);
                self.popScope();
                return .{ .repeat_stmt = .{ .count = count, .body = body, .span = v.span } };
            },
            .return_stmt => |v| {
                const value = (try self.checkExpr(v.value)) orelse return null;
                const context = self.current_function orelse {
                    try self.addDiag(.return_outside_function, v.span, "'return' outside a function");
                    return null;
                };
                if (context.return_type == .unit) {
                    try self.addDiag(.return_in_procedure, v.span, "'return' in a procedure with no returning clause");
                    return null;
                }
                if (value.ty != context.return_type) {
                    try self.addDiag(.return_type_mismatch, value.span, "return value type does not match the returning clause");
                    return null;
                }
                return .{ .return_stmt = .{ .value = value, .span = v.span } };
            },
            .stop_stmt => |v| return .{ .stop_stmt = .{ .span = v.span } },
            .break_stmt => |v| {
                if (self.loop_depth == 0) {
                    try self.addDiag(.break_outside_loop, v.span, "'break' outside a loop");
                    return null;
                }
                return .{ .break_stmt = .{ .span = v.span } };
            },
            .continue_stmt => |v| {
                if (self.loop_depth == 0) {
                    try self.addDiag(.continue_outside_loop, v.span, "'continue' outside a loop");
                    return null;
                }
                return .{ .continue_stmt = .{ .span = v.span } };
            },
            .call_stmt => |v| {
                const call = v.call.call;
                const hir_call = (try self.checkCall(call.callee, call.callee_span, call.args, call.span, true)) orelse return null;
                return .{ .call_stmt = .{ .call = hir_call, .span = v.span } };
            },
        }
    }
};

fn walkExprEffects(func: *HirFunc, functions: []*HirFunc, expr: *HirExpr) void {
    switch (expr.kind) {
        .read_text => func.effects.reads_input = true,
        .call => |call| {
            const callee_effects = functions[call.function].effects;
            if (callee_effects.reads_input) func.effects.reads_input = true;
            if (callee_effects.writes_output) func.effects.writes_output = true;
            for (call.args) |arg| walkExprEffects(func, functions, arg);
        },
        .unary => |v| walkExprEffects(func, functions, v.operand),
        .binary => |v| {
            walkExprEffects(func, functions, v.left);
            walkExprEffects(func, functions, v.right);
        },
        else => {},
    }
}

fn walkStmtEffects(func: *HirFunc, functions: []*HirFunc, stmt: *const HirStmt) void {
    switch (stmt.*) {
        .let_binding => |*v| walkExprEffects(func, functions, v.value),
        .set => |*v| walkExprEffects(func, functions, v.value),
        .say => |*v| {
            func.effects.writes_output = true;
            walkExprEffects(func, functions, v.value);
        },
        .if_stmt => |*v| {
            walkExprEffects(func, functions, v.condition);
            for (v.then_body) |*s| walkStmtEffects(func, functions, s);
            if (v.else_body) |else_stmts| for (else_stmts) |*s| walkStmtEffects(func, functions, s);
        },
        .while_stmt => |*v| {
            walkExprEffects(func, functions, v.condition);
            for (v.body) |*s| walkStmtEffects(func, functions, s);
        },
        .repeat_stmt => |*v| {
            walkExprEffects(func, functions, v.count);
            for (v.body) |*s| walkStmtEffects(func, functions, s);
        },
        .return_stmt => |*v| walkExprEffects(func, functions, v.value),
        .call_stmt => |*v| walkExprEffects(func, functions, v.call),
        else => {},
    }
}

pub fn computeEffects(functions: []*HirFunc) void {
    // Monotonic fixpoint: effects only ever flip false → true, bounded
    // by two bits per function, so this terminates even with recursion.
    var changed = true;
    var guard: usize = 0;
    while (changed and guard < 10000) : (guard += 1) {
        changed = false;
        for (functions) |func| {
            const before = func.effects;
            for (func.body) |*stmt| walkStmtEffects(func, functions, stmt);
            if (func.effects.reads_input != before.reads_input or
                func.effects.writes_output != before.writes_output)
            {
                changed = true;
            }
        }
    }
}

/// Returns true when top-level execution can read standard input, either
/// directly or through a called function. Used by the CLI to avoid
/// blocking on stdin for programs that never read input.
pub fn programReadsInput(program: *const HirProgram) bool {
    const zero_span = Span{ .start = 0, .end = 0, .line = 0, .column = 0, .end_line = 0, .end_column = 0 };
    var entry: HirFunc = .{
        .name = "",
        .name_span = zero_span,
        .params = &.{},
        .return_type = .unit,
        .body = &.{},
        .effects = .{},
        .span = zero_span,
    };
    for (program.items) |*item| {
        switch (item.*) {
            .statement => |*stmt| walkStmtEffects(&entry, program.functions, stmt),
            .function => {},
        }
    }
    return entry.effects.reads_input;
}

/// Semantically checks a parsed program and produces Typed HIR.
///
/// Returns `hir = null` when any diagnostic was emitted (overview §5).
/// HIR text values borrow from the caller's lexer result, which must
/// outlive the HIR.
pub fn checkProgram(allocator: Allocator, program: *const syntax.Program) !CheckResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var diagnostics: std.ArrayList(SemDiagnostic) = .empty;
    errdefer diagnostics.deinit(allocator);

    var checker = Checker{
        .gpa = allocator,
        .arena = arena_alloc,
        .diagnostics = &diagnostics,
        .functions_by_name = std.StringHashMap(usize).init(arena_alloc),
        .sigs = .empty,
        .scopes = .empty,
    };
    errdefer checker.sigs.deinit(arena_alloc);
    errdefer checker.scopes.deinit(arena_alloc);

    try checker.collectSignatures(program);

    var items: std.ArrayList(HirItem) = .empty;
    errdefer items.deinit(arena_alloc);

    try checker.pushScope(false);
    var top_exited = false;
    for (program.items) |item| {
        switch (item) {
            .function => |func| {
                const hir_func = try checker.checkFunction(func);
                try items.append(arena_alloc, .{ .function = hir_func });
            },
            .statement => |stmt| {
                if (top_exited) {
                    try checker.addDiag(.unreachable_statement, stmt.span(), "unreachable statement after a definitely-exiting statement");
                }
                if (try checker.checkStmt(stmt)) |hir_stmt| {
                    try items.append(arena_alloc, .{ .statement = hir_stmt });
                }
                if (Checker.definitelyExitsStmt(stmt)) top_exited = true;
            },
        }
    }
    checker.popScope();

    if (diagnostics.items.len > 0) {
        arena.deinit();
        return .{ .hir = null, .diagnostics = diagnostics };
    }

    const owned_items = try items.toOwnedSlice(arena_alloc);

    var functions: std.ArrayList(*HirFunc) = .empty;
    errdefer functions.deinit(arena_alloc);
    for (owned_items, 0..) |*item, i| {
        if (item.* == .function) {
            try functions.append(arena_alloc, &owned_items[i].function);
        }
    }
    const owned_functions = try functions.toOwnedSlice(arena_alloc);
    computeEffects(owned_functions);

    return .{
        .hir = .{
            .arena = arena,
            .items = owned_items,
            .functions = owned_functions,
        },
        .diagnostics = diagnostics,
    };
}

// ---------------------------------------------------------------------------
// Tests: core §11 static checks, §5 scope/visibility rules, §8 return
// rules, exact typing, resolved symbols, and effect summaries. Execution
// is not exercised here (next M2 slice).

const CheckedUnit = struct {
    lexed: source.LexResult,
    parsed: syntax.ParseResult,
    checked: CheckResult,

    fn deinit(self: *CheckedUnit) void {
        self.checked.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

fn checkSource(src: []const u8) !CheckedUnit {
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
    const checked = try checkProgram(std.testing.allocator, &parsed.program);
    return .{ .lexed = lexed, .parsed = parsed, .checked = checked };
}

fn expectCleanCheck(src: []const u8) !CheckedUnit {
    var unit = try checkSource(src);
    try std.testing.expectEqual(@as(usize, 0), unit.lexed.diagnostics.items.len);
    try std.testing.expectEqual(@as(usize, 0), unit.parsed.diagnostics.items.len);
    if (unit.checked.diagnostics.items.len != 0) {
        for (unit.checked.diagnostics.items) |diag| {
            std.debug.print("unexpected semantic diagnostic {s} at {d}:{d}: {s}\n", .{ diag.code.asStr(), diag.span.line, diag.span.column, diag.message });
        }
        unit.deinit();
        return error.TestUnexpectedResult;
    }
    try std.testing.expect(unit.checked.hir != null);
    return unit;
}

fn expectSemCode(src: []const u8, code: SemDiagCode) !void {
    var unit = try checkSource(src);
    defer unit.deinit();
    try std.testing.expect(unit.checked.hir == null);
    for (unit.checked.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected semantic diagnostic {s} for input:\n{s}\n", .{ code.asStr(), src });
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

test "core §13 examples all check clean and produce HIR" {
    const cases = [_][]const u8{ hello_src, loop_src, cond_src, fib_src, while_src, input_src };
    for (cases) |src| {
        var unit = try expectCleanCheck(src);
        defer unit.deinit();
    }
}

test "symbols are resolved: fib parameter and recursive call indices" {
    var unit = try expectCleanCheck(fib_src);
    defer unit.deinit();
    const hir = unit.checked.hir.?;
    const func = hir.items[0].function;
    try std.testing.expectEqual(@as(usize, 1), hir.functions.len);
    // `return n` inside the if resolves to the parameter symbol.
    const cond = func.body[0].if_stmt.condition;
    try std.testing.expectEqual(HirType.boolean, cond.ty);
    const ret_name = func.body[0].if_stmt.then_body[0].return_stmt.value;
    try std.testing.expectEqual(func.params[0].symbol, ret_name.kind.name.symbol);
    // Recursive calls resolve to function index 0 and return integer.
    const ret = func.body[1].return_stmt.value;
    try std.testing.expectEqual(HirType.integer, ret.ty);
    try std.testing.expectEqual(@as(usize, 0), ret.kind.binary.left.kind.call.function);
}

test "§5.3 sequential visibility and shadowing" {
    // Inner say x (before inner let) uses outer x; after inner let, inner x.
    var unit = try expectCleanCheck(
        "let x be 1\n" ++
            "if true:\n" ++
            "    say x\n" ++
            "    let x be 2\n" ++
            "    say x\n" ++
            "say x\n",
    );
    defer unit.deinit();
    // Initializer referring to the outer binding it shadows is clean.
    var unit2 = try expectCleanCheck(
        "let x be 10\n" ++
            "if true:\n" ++
            "    let x be x + 1\n" ++
            "    say x\n",
    );
    defer unit2.deinit();
}

test "scope errors: redeclaration, undeclared, own-initializer at top level" {
    try expectSemCode("let x be 1\nlet x be 2\n", .redeclaration_in_same_scope);
    try expectSemCode("say y\n", .undeclared_variable);
    try expectSemCode("let x be x + 1\n", .undeclared_variable);
    try expectSemCode("set z to 1\n", .undeclared_variable);
}

test "functions cannot see program-scope variables" {
    try expectSemCode(
        "let x be 1\n" ++
            "define f returning integer:\n" ++
            "    return x\n",
        .undeclared_variable,
    );
}

test "mutability: immutable and parameter assignment rejected, mutable ok" {
    try expectSemCode("let x be 1\nset x to 2\n", .assignment_to_immutable);
    try expectSemCode(
        "define f with n as integer returning integer:\n" ++
            "    set n to 2\n" ++
            "    return n\n",
        .assignment_to_immutable,
    );
    var unit = try expectCleanCheck("mutable x be 1\nset x to 2\nsay x\n");
    defer unit.deinit();
}

test "duplicate function, duplicate parameter, variable named like function" {
    try expectSemCode(
        "define f returning integer:\n    return 1\n" ++
            "define f returning integer:\n    return 2\n",
        .duplicate_function_definition,
    );
    try expectSemCode(
        "define f with x as integer, x as integer returning integer:\n    return x\n",
        .duplicate_parameter,
    );
    try expectSemCode(
        "define f returning integer:\n    return 1\n" ++
            "let f be 2\n",
        .binding_name_matches_function,
    );
}

test "exact typing: annotations, set, conditions, operands, repeat count" {
    try expectSemCode("let x as integer be \"hi\"\n", .type_mismatch);
    try expectSemCode("mutable x be 1\nset x to \"hi\"\n", .type_mismatch);
    try expectSemCode("if 1:\n    say 1\n", .type_mismatch);
    try expectSemCode("while \"x\":\n    say 1\n", .type_mismatch);
    try expectSemCode("repeat true times:\n    say 1\n", .type_mismatch);
    try expectSemCode("say 1 + true\n", .operand_type_mismatch);
    try expectSemCode("say \"a\" - \"b\"\n", .operand_type_mismatch);
    try expectSemCode("say 1 is less than true\n", .operand_type_mismatch);
    try expectSemCode("say not 1\n", .operand_type_mismatch);
    try expectSemCode("say -true\n", .operand_type_mismatch);
    // Text concatenation and comparisons that should pass:
    var unit = try expectCleanCheck("say \"a\" + \"b\"\nsay \"a\" is less than \"b\"\nsay 1 is equal to 2\n");
    defer unit.deinit();
}

test "calls: undeclared, count, argument types, procedure rules" {
    try expectSemCode("say nope(1)\n", .undeclared_function);
    try expectSemCode(
        "define f with x as integer returning integer:\n    return x\nsay f(1, 2)\n",
        .argument_count_mismatch,
    );
    try expectSemCode(
        "define f with x as integer returning integer:\n    return x\nsay f(\"hi\")\n",
        .argument_type_mismatch,
    );
    try expectSemCode(
        "define greet with name as text:\n    say name\n" ++
            "say greet(\"Ada\")\n",
        .procedure_used_as_value,
    );
    // Procedure as a statement and value-function result discarded are fine.
    var unit = try expectCleanCheck(
        "define greet with name as text:\n    say name\n" ++
            "define answer returning integer:\n    return 42\n" ++
            "greet(\"Ada\")\n" ++
            "answer()\n",
    );
    defer unit.deinit();
    // Function name used as a value:
    try expectSemCode(
        "define f returning integer:\n    return 1\nsay f\n",
        .function_used_as_value,
    );
}

test "return rules: outside, in procedure, wrong type, fall-off, unreachable" {
    try expectSemCode("return 1\n", .return_outside_function);
    try expectSemCode("define p:\n    return 1\n", .return_in_procedure);
    try expectSemCode(
        "define f returning integer:\n    return \"hi\"\n",
        .return_type_mismatch,
    );
    try expectSemCode(
        "define f returning integer:\n    say 1\n",
        .function_may_fall_off_end,
    );
    // Both branches returning completes the function.
    var unit = try expectCleanCheck(
        "define f with n as integer returning integer:\n" ++
            "    if n is less than 2:\n        return n\n" ++
            "    else:\n        return n + 1\n",
    );
    defer unit.deinit();
    try expectSemCode(
        "define f returning integer:\n    return 1\n    return 2\n",
        .unreachable_statement,
    );
}

test "loop context: break/continue outside loops, function resets loop depth" {
    try expectSemCode("break\n", .break_outside_loop);
    try expectSemCode("continue\n", .continue_outside_loop);
    // A function defined at top level cannot break a loop enclosing a call.
    try expectSemCode(
        "define f:\n    break\n" ++
            "while true:\n    f()\n",
        .break_outside_loop,
    );
    var unit = try expectCleanCheck("while true:\n    break\nrepeat 3 times:\n    continue\n");
    defer unit.deinit();
}

test "effect summaries: pure, printing, input-reading, transitive caller" {
    var unit = try expectCleanCheck(
        "define pure returning integer:\n    return 1\n" ++
            "define printer:\n    say 1\n" ++
            "define reader returning text:\n    return read text\n" ++
            "define caller:\n    printer()\n" ++
            "define pure_caller returning integer:\n    return pure()\n",
    );
    defer unit.deinit();
    const hir = unit.checked.hir.?;
    const by_name = struct {
        fn find(h: HirProgram, name: []const u8) HirFunc {
            for (h.functions) |f| {
                if (std.mem.eql(u8, f.name, name)) return f.*;
            }
            unreachable;
        }
    }.find;
    try std.testing.expect(!by_name(hir, "pure").effects.reads_input);
    try std.testing.expect(!by_name(hir, "pure").effects.writes_output);
    try std.testing.expect(by_name(hir, "printer").effects.writes_output);
    try std.testing.expect(by_name(hir, "reader").effects.reads_input);
    try std.testing.expect(by_name(hir, "caller").effects.writes_output);
    try std.testing.expect(!by_name(hir, "pure_caller").effects.writes_output);
    try std.testing.expect(!by_name(hir, "pure_caller").effects.reads_input);
}

test "programReadsInput detects top-level and transitive input reads" {
    {
        var unit = try expectCleanCheck(hello_src);
        defer unit.deinit();
        try std.testing.expect(!programReadsInput(&unit.checked.hir.?));
    }
    {
        var unit = try expectCleanCheck(fib_src);
        defer unit.deinit();
        try std.testing.expect(!programReadsInput(&unit.checked.hir.?));
    }
    {
        var unit = try expectCleanCheck(input_src);
        defer unit.deinit();
        try std.testing.expect(programReadsInput(&unit.checked.hir.?));
    }
    {
        // Defined but never called: top-level execution does not read input.
        var unit = try expectCleanCheck(
            "define reader returning text:\n    return read text\nsay \"ok\"\n",
        );
        defer unit.deinit();
        try std.testing.expect(!programReadsInput(&unit.checked.hir.?));
    }
    {
        // Top-level call into a transitive reader.
        var unit = try expectCleanCheck(
            "define read2 returning text:\n    return read text\n" ++
                "define relay returning text:\n    return read2()\n" ++
                "let value be relay()\nsay value\n",
        );
        defer unit.deinit();
        try std.testing.expect(programReadsInput(&unit.checked.hir.?));
    }
}

test "forward and mutual references between functions are allowed" {
    var unit = try expectCleanCheck(
        "say a()\n" ++
            "define a returning integer:\n    return b()\n" ++
            "define b returning integer:\n    return 1\n",
    );
    defer unit.deinit();
}

test "fuzz checker never crashes on arbitrary or mutated input" {
    return std.testing.fuzz({}, testOneCheckInput, .{});
}

fn testOneCheckInput(_: void, smith: *std.testing.Smith) !void {
    @disableInstrumentation();
    var buf: [256]u8 = undefined;
    const len = smith.sliceWeightedBytes(&buf, &.{
        .rangeAtMost(u8, 0x00, 0xff, 1),
        .rangeAtMost(u8, 'a', 'z', 3),
        .value(u8, '\n', 4),
        .value(u8, '\t', 2),
        .value(u8, ' ', 3),
        .value(u8, '"', 2),
        .value(u8, ':', 2),
        .value(u8, '.', 1),
        .value(u8, '+', 1),
        .value(u8, '-', 1),
        .value(u8, '=', 1),
        .value(u8, '(', 1),
        .value(u8, ')', 1),
    });
    const input = buf[0..len];
    var lexed = try source.lex(std.testing.allocator, input);
    defer lexed.deinit(std.testing.allocator);
    var parsed = try syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
    defer parsed.deinit(std.testing.allocator);
    var checked = try checkProgram(std.testing.allocator, &parsed.program);
    defer checked.deinit(std.testing.allocator);
    // Invariant (overview §5): diagnostics => no Typed HIR.
    if (checked.diagnostics.items.len > 0) {
        try std.testing.expect(checked.hir == null);
    }
}

test "seeded mutations of §13 sources never crash the checker" {
    const seeds = [_][]const u8{ hello_src, loop_src, cond_src, fib_src, while_src, input_src };
    const alphabet = "abcxyz01_ \t\n\r\"#:\\u{}+-(),";
    var state: u64 = 0x243F_6A88_85A3_08D3;
    const nextRand = struct {
        fn f(s: *u64) u64 {
            s.* = s.* *% 6364136223846793005 +% 1442695040888963407;
            return s.* >> 33;
        }
    }.f;
    for (0..300) |iter| {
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
        var parsed = try syntax.parseProgram(std.testing.allocator, lexed.tokens.items);
        defer parsed.deinit(std.testing.allocator);
        var checked = try checkProgram(std.testing.allocator, &parsed.program);
        defer checked.deinit(std.testing.allocator);
        // Invariant (overview §5): diagnostics ⇒ no HIR.
        if (checked.diagnostics.items.len > 0) {
            try std.testing.expect(checked.hir == null);
        }
    }
}
