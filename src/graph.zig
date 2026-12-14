const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const check = @import("check.zig");
const Span = source.Span;
const Type = check.Type;
const VarId = check.VarId;
const FuncId = check.FuncId;
const HirProgram = check.HirProgram;
const HirStmt = check.HirStmt;
const HirExpr = check.HirExpr;

pub const ValueId = u32;
pub const EffectId = u32;
pub const BlockId = u32;

pub const BlockParam = struct {
    val: ValueId,
    ty: Type,
};

pub const BinVals = struct { lhs: ValueId, rhs: ValueId };
pub const RangeVals = struct { lower: ValueId, upper: ValueId };
pub const GuardedRange = struct { upper: ValueId };

pub const Op = union(enum) {
    const_int: i64,
    const_bool: bool,
    const_text: []const u8,
    read_integer: void,
    print_line: ValueId,
    checked_add: BinVals,
    checked_sub: BinVals,
    checked_mul: BinVals,
    cmp_eq: BinVals,
    cmp_lt: BinVals,
    cmp_gt: BinVals,
    call: struct { func_id: FuncId, arg: ValueId },
    reduce_sum: RangeVals,
    reduce_squares: RangeVals,
    // Guarded closed-form operations emitted by planner (SUM-01 / SQ-01)
    guarded_sum_1_to_n: GuardedRange,
    guarded_squares_1_to_n: GuardedRange,
    check_repeat_count: ValueId,
    loop_inc: ValueId, // internal monotonic counter increment (0..count, guaranteed < count)
};

pub const Node = struct {
    id: ?ValueId, // null for void-producing nodes like print_line or check_repeat_count
    result_type: ?Type,
    op: Op,
    effect_in: ?EffectId,
    effect_out: ?EffectId,
    span: Span,
};

pub const JumpTarget = struct {
    block: BlockId,
    args: []ValueId,
};

pub const Terminator = union(enum) {
    jump: struct { target: JumpTarget, effect_in: EffectId },
    branch: struct {
        cond: ValueId,
        yes: JumpTarget,
        no: JumpTarget,
        effect_in: EffectId,
    },
    ret: struct { val: ValueId, effect_in: EffectId },
    halt: struct { effect_in: EffectId },
    unset: void,
};

pub const Block = struct {
    id: BlockId,
    entry_effect: EffectId,
    params: std.ArrayList(BlockParam) = .empty,
    nodes: std.ArrayList(Node) = .empty,
    terminator: Terminator = .unset,

    pub fn deinit(self: *Block, allocator: Allocator) void {
        self.params.deinit(allocator);
        self.nodes.deinit(allocator);
    }
};

pub const GraphFunc = struct {
    name: []const u8,
    is_main: bool,
    blocks: std.ArrayList(Block) = .empty,
    next_val: ValueId = 0,
    next_eff: EffectId = 0,

    pub fn deinit(self: *GraphFunc, allocator: Allocator) void {
        for (self.blocks.items) |*b| b.deinit(allocator);
        self.blocks.deinit(allocator);
    }

    pub fn freshVal(self: *GraphFunc) ValueId {
        const v = self.next_val;
        self.next_val += 1;
        return v;
    }

    pub fn freshEff(self: *GraphFunc) EffectId {
        const e = self.next_eff;
        self.next_eff += 1;
        return e;
    }

    pub fn addBlock(self: *GraphFunc, allocator: Allocator) !BlockId {
        const id: BlockId = @intCast(self.blocks.items.len);
        const eff = self.freshEff();
        try self.blocks.append(allocator, .{
            .id = id,
            .entry_effect = eff,
        });
        return id;
    }
};

pub const GraphProgram = struct {
    arena: std.heap.ArenaAllocator,
    functions: std.ArrayList(GraphFunc) = .empty,
    main_func: GraphFunc,

    pub fn deinit(self: *GraphProgram, allocator: Allocator) void {
        for (self.functions.items) |*f| f.deinit(allocator);
        self.functions.deinit(allocator);
        self.main_func.deinit(allocator);
        self.arena.deinit();
    }

    pub fn dump(self: *const GraphProgram, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        for (self.functions.items) |*f| {
            try dumpGraphFunc(allocator, &out, f);
        }
        try dumpGraphFunc(allocator, &out, &self.main_func);
        return out.toOwnedSlice(allocator);
    }
};

fn dumpGraphFunc(allocator: Allocator, out: *std.ArrayList(u8), f: *const GraphFunc) !void {
    try out.print(allocator, "graph {s}:\n", .{f.name});
    for (f.blocks.items) |*b| {
        try out.print(allocator, "  bb{d}(e{d}", .{ b.id, b.entry_effect });
        for (b.params.items) |p| {
            try out.print(allocator, ", v{d}: {s}", .{ p.val, p.ty.name() });
        }
        try out.appendSlice(allocator, "):\n");
        for (b.nodes.items) |n| {
            try out.appendSlice(allocator, "    ");
            if (n.id) |vid| {
                try out.print(allocator, "v{d}", .{vid});
                if (n.effect_out) |eo| try out.print(allocator, ", e{d}", .{eo});
                try out.appendSlice(allocator, " = ");
            } else if (n.effect_out) |eo| {
                try out.print(allocator, "e{d} = ", .{eo});
            }
            switch (n.op) {
                .const_int => |v| try out.print(allocator, "ConstInt({d})", .{v}),
                .const_bool => |v| try out.print(allocator, "ConstBool({s})", .{if (v) "true" else "false"}),
                .const_text => |v| try out.print(allocator, "ConstText(\"{s}\")", .{v}),
                .read_integer => try out.print(allocator, "ReadInteger(e{d})", .{n.effect_in.?}),
                .print_line => |v| try out.print(allocator, "PrintLine(v{d}, e{d})", .{ v, n.effect_in.? }),
                .checked_add => |x| try out.print(allocator, "CheckedAdd(v{d}, v{d}, e{d})", .{ x.lhs, x.rhs, n.effect_in.? }),
                .checked_sub => |x| try out.print(allocator, "CheckedSub(v{d}, v{d}, e{d})", .{ x.lhs, x.rhs, n.effect_in.? }),
                .checked_mul => |x| try out.print(allocator, "CheckedMul(v{d}, v{d}, e{d})", .{ x.lhs, x.rhs, n.effect_in.? }),
                .cmp_eq => |x| try out.print(allocator, "CmpEq(v{d}, v{d})", .{ x.lhs, x.rhs }),
                .cmp_lt => |x| try out.print(allocator, "CmpLt(v{d}, v{d})", .{ x.lhs, x.rhs }),
                .cmp_gt => |x| try out.print(allocator, "CmpGt(v{d}, v{d})", .{ x.lhs, x.rhs }),
                .call => |c| try out.print(allocator, "Call(fn#{d}, v{d}, e{d})", .{ c.func_id, c.arg, n.effect_in.? }),
                .reduce_sum => |r| try out.print(allocator, "ReduceSum(v{d}, v{d}, e{d})", .{ r.lower, r.upper, n.effect_in.? }),
                .reduce_squares => |r| try out.print(allocator, "ReduceSquares(v{d}, v{d}, e{d})", .{ r.lower, r.upper, n.effect_in.? }),
                .guarded_sum_1_to_n => |r| try out.print(allocator, "GuardedSum1ToN(v{d}, e{d})", .{ r.upper, n.effect_in.? }),
                .guarded_squares_1_to_n => |r| try out.print(allocator, "GuardedSquares1ToN(v{d}, e{d})", .{ r.upper, n.effect_in.? }),
                .check_repeat_count => |v| try out.print(allocator, "CheckRepeatCount(v{d}, e{d})", .{ v, n.effect_in.? }),
                .loop_inc => |v| try out.print(allocator, "LoopInc(v{d})", .{v}),
            }
            try out.print(allocator, "  # {d}:{d}\n", .{ n.span.line, n.span.col });
        }
        try out.appendSlice(allocator, "    ");
        switch (b.terminator) {
            .jump => |j| {
                try out.print(allocator, "Jump(bb{d}, [", .{j.target.block});
                for (j.target.args, 0..) |a, idx| {
                    if (idx > 0) try out.appendSlice(allocator, ", ");
                    try out.print(allocator, "v{d}", .{a});
                }
                try out.print(allocator, "], e{d})\n", .{j.effect_in});
            },
            .branch => |br| {
                try out.print(allocator, "Branch(v{d}, bb{d}, bb{d}, e{d})\n", .{ br.cond, br.yes.block, br.no.block, br.effect_in });
            },
            .ret => |r| try out.print(allocator, "Return(v{d}, e{d})\n", .{ r.val, r.effect_in }),
            .halt => |h| try out.print(allocator, "Halt(e{d})\n", .{h.effect_in}),
            .unset => try out.appendSlice(allocator, "<UNSET TERMINATOR>\n"),
        }
    }
}

pub fn lower(allocator: Allocator, hir: *const HirProgram) !GraphProgram {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();

    var funcs: std.ArrayList(GraphFunc) = .empty;
    errdefer {
        for (funcs.items) |*f| f.deinit(allocator);
        funcs.deinit(allocator);
    }

    // Lower each user function
    for (hir.functions) |hf| {
        var gf = GraphFunc{ .name = hf.name, .is_main = false };
        errdefer gf.deinit(allocator);
        const entry = try gf.addBlock(allocator);
        const param_val = gf.freshVal();
        try gf.blocks.items[entry].params.append(allocator, .{ .val = param_val, .ty = .integer });

        var builder = Builder{
            .gpa = allocator,
            .arena = arena.allocator(),
            .hir = hir,
            .gf = &gf,
            .cur_block = entry,
            .cur_eff = gf.blocks.items[entry].entry_effect,
            .param_val = param_val,
            .var_env = &.{},
        };
        const res = try builder.lowerExpr(hf.body);
        gf.blocks.items[builder.cur_block].terminator = .{ .ret = .{ .val = res, .effect_in = builder.cur_eff } };
        try funcs.append(allocator, gf);
    }

    // Lower main
    var main_gf = GraphFunc{ .name = "main", .is_main = true };
    errdefer main_gf.deinit(allocator);
    const entry = try main_gf.addBlock(allocator);

    const var_env = try allocator.alloc(?ValueId, hir.vars.len);
    defer allocator.free(var_env);
    @memset(var_env, null);

    var builder = Builder{
        .gpa = allocator,
        .arena = arena.allocator(),
        .hir = hir,
        .gf = &main_gf,
        .cur_block = entry,
        .cur_eff = main_gf.blocks.items[entry].entry_effect,
        .param_val = null,
        .var_env = var_env,
    };
    try builder.lowerStmts(hir.statements);
    main_gf.blocks.items[builder.cur_block].terminator = .{ .halt = .{ .effect_in = builder.cur_eff } };

    return GraphProgram{
        .arena = arena,
        .functions = funcs,
        .main_func = main_gf,
    };
}

const Builder = struct {
    gpa: Allocator,
    arena: Allocator,
    hir: *const HirProgram,
    gf: *GraphFunc,
    cur_block: BlockId,
    cur_eff: EffectId,
    param_val: ?ValueId,
    var_env: []?ValueId,

    fn emitPure(self: *Builder, ty: Type, op: Op, span: Span) !ValueId {
        const v = self.gf.freshVal();
        try self.gf.blocks.items[self.cur_block].nodes.append(self.gpa, .{
            .id = v,
            .result_type = ty,
            .op = op,
            .effect_in = null,
            .effect_out = null,
            .span = span,
        });
        return v;
    }

    fn emitEffect(self: *Builder, ty: ?Type, op: Op, span: Span) !?ValueId {
        const v: ?ValueId = if (ty != null) self.gf.freshVal() else null;
        const ein = self.cur_eff;
        const eout = self.gf.freshEff();
        self.cur_eff = eout;
        try self.gf.blocks.items[self.cur_block].nodes.append(self.gpa, .{
            .id = v,
            .result_type = ty,
            .op = op,
            .effect_in = ein,
            .effect_out = eout,
            .span = span,
        });
        return v;
    }

    fn collectAssignedVars(stmts: []const HirStmt, var_env: []const ?ValueId, out: *std.ArrayList(VarId), gpa: Allocator) !void {
        for (stmts) |s| {
            switch (s) {
                .set => |st| {
                    if (var_env[st.var_id] != null) {
                        var exists = false;
                        for (out.items) |id| {
                            if (id == st.var_id) {
                                exists = true;
                                break;
                            }
                        }
                        if (!exists) try out.append(gpa, st.var_id);
                    }
                },
                .if_stmt => |ist| {
                    try collectAssignedVars(ist.then_body, var_env, out, gpa);
                    if (ist.else_body) |eb| try collectAssignedVars(eb, var_env, out, gpa);
                },
                .repeat => |rst| {
                    try collectAssignedVars(rst.body, var_env, out, gpa);
                },
                else => {},
            }
        }
    }

    fn lowerStmts(self: *Builder, stmts: []const HirStmt) error{OutOfMemory}!void {
        for (stmts) |s| {
            try self.lowerStmt(s);
        }
    }

    fn lowerStmt(self: *Builder, stmt: HirStmt) error{OutOfMemory}!void {
        switch (stmt) {
            .let_input => |s| {
                const v = (try self.emitEffect(.integer, .read_integer, s.kw_span)).?;
                self.var_env[s.var_id] = v;
            },
            .let_expr => |s| {
                const v = try self.lowerExpr(s.value);
                self.var_env[s.var_id] = v;
            },
            .set => |s| {
                const v = try self.lowerExpr(s.value);
                self.var_env[s.var_id] = v;
            },
            .say => |s| {
                const v = try self.lowerExpr(s.value);
                _ = try self.emitEffect(null, .{ .print_line = v }, s.kw_span);
            },
            .find => |s| {
                const lo = try self.lowerExpr(s.lower);
                const hi = try self.lowerExpr(s.upper);
                const op: Op = if (s.squares)
                    .{ .reduce_squares = .{ .lower = lo, .upper = hi } }
                else
                    .{ .reduce_sum = .{ .lower = lo, .upper = hi } };
                const v = (try self.emitEffect(.integer, op, s.kw_span)).?;
                self.var_env[s.var_id] = v;
            },
            .if_stmt => |s| {
                const cond = try self.lowerExpr(s.cond);

                var mutated: std.ArrayList(VarId) = .empty;
                defer mutated.deinit(self.gpa);
                try collectAssignedVars(s.then_body, self.var_env, &mutated, self.gpa);
                if (s.else_body) |eb| try collectAssignedVars(eb, self.var_env, &mutated, self.gpa);

                const saved_env = try self.gpa.dupe(?ValueId, self.var_env);
                defer self.gpa.free(saved_env);

                const then_bb = try self.gf.addBlock(self.gpa);
                const else_bb = try self.gf.addBlock(self.gpa);
                const join_bb = try self.gf.addBlock(self.gpa);

                self.gf.blocks.items[self.cur_block].terminator = .{
                    .branch = .{
                        .cond = cond,
                        .yes = .{ .block = then_bb, .args = &.{} },
                        .no = .{ .block = else_bb, .args = &.{} },
                        .effect_in = self.cur_eff,
                    },
                };

                // Lower then branch
                self.cur_block = then_bb;
                self.cur_eff = self.gf.blocks.items[then_bb].entry_effect;
                try self.lowerStmts(s.then_body);
                const then_args = try self.arena.alloc(ValueId, mutated.items.len);
                for (mutated.items, 0..) |vid, idx| then_args[idx] = self.var_env[vid].?;
                self.gf.blocks.items[self.cur_block].terminator = .{
                    .jump = .{ .target = .{ .block = join_bb, .args = then_args }, .effect_in = self.cur_eff },
                };

                // Restore env and lower else branch
                @memcpy(self.var_env, saved_env);
                self.cur_block = else_bb;
                self.cur_eff = self.gf.blocks.items[else_bb].entry_effect;
                if (s.else_body) |eb| try self.lowerStmts(eb);
                const else_args = try self.arena.alloc(ValueId, mutated.items.len);
                for (mutated.items, 0..) |vid, idx| else_args[idx] = self.var_env[vid].?;
                self.gf.blocks.items[self.cur_block].terminator = .{
                    .jump = .{ .target = .{ .block = join_bb, .args = else_args }, .effect_in = self.cur_eff },
                };

                // Restore env and bind join parameters
                @memcpy(self.var_env, saved_env);
                for (mutated.items) |vid| {
                    const pval = self.gf.freshVal();
                    try self.gf.blocks.items[join_bb].params.append(self.gpa, .{
                        .val = pval,
                        .ty = self.hir.vars[vid].ty,
                    });
                    self.var_env[vid] = pval;
                }
                self.cur_block = join_bb;
                self.cur_eff = self.gf.blocks.items[join_bb].entry_effect;
            },
            .repeat => |s| {
                const count = try self.lowerExpr(s.count);
                _ = try self.emitEffect(null, .{ .check_repeat_count = count }, s.kw_span);
                const zero = try self.emitPure(.integer, .{ .const_int = 0 }, s.kw_span);

                var mutated: std.ArrayList(VarId) = .empty;
                defer mutated.deinit(self.gpa);
                try collectAssignedVars(s.body, self.var_env, &mutated, self.gpa);

                const header_bb = try self.gf.addBlock(self.gpa);
                const body_bb = try self.gf.addBlock(self.gpa);
                const exit_bb = try self.gf.addBlock(self.gpa);

                // Initial args to header: [iter = 0, mutated vars...]
                const init_args = try self.arena.alloc(ValueId, 1 + mutated.items.len);
                init_args[0] = zero;
                for (mutated.items, 0..) |vid, idx| init_args[1 + idx] = self.var_env[vid].?;
                self.gf.blocks.items[self.cur_block].terminator = .{
                    .jump = .{ .target = .{ .block = header_bb, .args = init_args }, .effect_in = self.cur_eff },
                };

                // Header params: [iter_val, mutated_vals...]
                const iter_val = self.gf.freshVal();
                try self.gf.blocks.items[header_bb].params.append(self.gpa, .{ .val = iter_val, .ty = .integer });
                const header_var_vals = try self.gpa.alloc(ValueId, mutated.items.len);
                defer self.gpa.free(header_var_vals);
                for (mutated.items, 0..) |vid, idx| {
                    const pval = self.gf.freshVal();
                    try self.gf.blocks.items[header_bb].params.append(self.gpa, .{
                        .val = pval,
                        .ty = self.hir.vars[vid].ty,
                    });
                    header_var_vals[idx] = pval;
                    self.var_env[vid] = pval;
                }

                self.cur_block = header_bb;
                self.cur_eff = self.gf.blocks.items[header_bb].entry_effect;
                const cond = try self.emitPure(.boolean, .{ .cmp_lt = .{ .lhs = iter_val, .rhs = count } }, s.kw_span);
                self.gf.blocks.items[header_bb].terminator = .{
                    .branch = .{
                        .cond = cond,
                        .yes = .{ .block = body_bb, .args = &.{} },
                        .no = .{ .block = exit_bb, .args = &.{} },
                        .effect_in = self.cur_eff,
                    },
                };

                // Body
                const saved_env = try self.gpa.dupe(?ValueId, self.var_env);
                defer self.gpa.free(saved_env);
                self.cur_block = body_bb;
                self.cur_eff = self.gf.blocks.items[body_bb].entry_effect;
                try self.lowerStmts(s.body);
                const next_iter = try self.emitPure(.integer, .{ .loop_inc = iter_val }, s.kw_span);

                const back_args = try self.arena.alloc(ValueId, 1 + mutated.items.len);
                back_args[0] = next_iter;
                for (mutated.items, 0..) |vid, idx| back_args[1 + idx] = self.var_env[vid].?;
                self.gf.blocks.items[self.cur_block].terminator = .{
                    .jump = .{ .target = .{ .block = header_bb, .args = back_args }, .effect_in = self.cur_eff },
                };

                // Exit sees header_var_vals (since header dominates exit!)
                @memcpy(self.var_env, saved_env);
                for (mutated.items, 0..) |vid, idx| self.var_env[vid] = header_var_vals[idx];
                self.cur_block = exit_bb;
                self.cur_eff = self.gf.blocks.items[exit_bb].entry_effect;
            },
        }
    }

    fn lowerExpr(self: *Builder, expr: *const HirExpr) error{OutOfMemory}!ValueId {
        switch (expr.kind) {
            .integer => |v| return try self.emitPure(.integer, .{ .const_int = v }, expr.span),
            .boolean => |v| return try self.emitPure(.boolean, .{ .const_bool = v }, expr.span),
            .string => |v| return try self.emitPure(.text, .{ .const_text = v }, expr.span),
            .var_ref => |id| return self.var_env[id].?,
            .param_ref => return self.param_val.?,
            .call => |c| {
                const arg = try self.lowerExpr(c.arg);
                return (try self.emitEffect(.integer, .{ .call = .{ .func_id = c.func_id, .arg = arg } }, expr.span)).?;
            },
            .binary => |b| {
                const lv = try self.lowerExpr(b.left);
                const rv = try self.lowerExpr(b.right);
                return switch (b.op) {
                    .add => (try self.emitEffect(.integer, .{ .checked_add = .{ .lhs = lv, .rhs = rv } }, b.op_span)).?,
                    .sub => (try self.emitEffect(.integer, .{ .checked_sub = .{ .lhs = lv, .rhs = rv } }, b.op_span)).?,
                    .mul => (try self.emitEffect(.integer, .{ .checked_mul = .{ .lhs = lv, .rhs = rv } }, b.op_span)).?,
                    .eq => try self.emitPure(.boolean, .{ .cmp_eq = .{ .lhs = lv, .rhs = rv } }, b.op_span),
                    .lt => try self.emitPure(.boolean, .{ .cmp_lt = .{ .lhs = lv, .rhs = rv } }, b.op_span),
                    .gt => try self.emitPure(.boolean, .{ .cmp_gt = .{ .lhs = lv, .rhs = rv } }, b.op_span),
                };
            },
        }
    }
};

pub const VerifyError = error{
    MissingTerminator,
    InvalidTargetBlock,
    DuplicateValueDef,
    UndefinedValue,
    NonDominatingUse,
    TypeMismatch,
    EdgeArityMismatch,
    DisconnectedEffect,
    InvalidSpan,
    InvalidFunctionRef,
    OutOfMemory,
};

pub fn verify(allocator: Allocator, prog: *const GraphProgram) VerifyError!void {
    const num_funcs: u32 = @intCast(prog.functions.items.len);
    for (prog.functions.items) |*f| {
        try verifyFunc(allocator, f, num_funcs);
    }
    try verifyFunc(allocator, &prog.main_func, num_funcs);
}

fn verifyFunc(allocator: Allocator, f: *const GraphFunc, num_funcs: u32) VerifyError!void {
    const num_blocks = f.blocks.items.len;
    if (num_blocks == 0) return error.MissingTerminator;

    // 1. Collect value definitions (block + type) and check duplicates/spans/terminators
    const DefInfo = struct { block: BlockId, ty: Type, order: usize };
    var defs = std.AutoHashMap(ValueId, DefInfo).init(allocator);
    defer defs.deinit();

    for (f.blocks.items, 0..) |*b, bi| {
        const bid: BlockId = @intCast(bi);
        for (b.params.items) |p| {
            if (defs.contains(p.val)) return error.DuplicateValueDef;
            try defs.put(p.val, .{ .block = bid, .ty = p.ty, .order = 0 });
        }
        var cur_eff = b.entry_effect;
        for (b.nodes.items, 0..) |n, ni| {
            if (n.span.line == 0 or n.span.col == 0) return error.InvalidSpan;
            if (n.effect_in != null or n.effect_out != null) {
                if (n.effect_in == null or n.effect_out == null) return error.DisconnectedEffect;
                if (n.effect_in.? != cur_eff) return error.DisconnectedEffect;
                cur_eff = n.effect_out.?;
            }
            if (n.id) |vid| {
                const ty = n.result_type orelse return error.TypeMismatch;
                if (defs.contains(vid)) return error.DuplicateValueDef;
                try defs.put(vid, .{ .block = bid, .ty = ty, .order = ni + 1 });
            }
        }
        switch (b.terminator) {
            .unset => return error.MissingTerminator,
            .jump => |j| {
                if (j.effect_in != cur_eff) return error.DisconnectedEffect;
                if (j.target.block >= num_blocks) return error.InvalidTargetBlock;
            },
            .branch => |br| {
                if (br.effect_in != cur_eff) return error.DisconnectedEffect;
                if (br.yes.block >= num_blocks or br.no.block >= num_blocks) return error.InvalidTargetBlock;
            },
            .ret => |r| {
                if (r.effect_in != cur_eff) return error.DisconnectedEffect;
            },
            .halt => |h| {
                if (h.effect_in != cur_eff) return error.DisconnectedEffect;
            },
        }
    }

    // 2. Compute dominator bitsets: dom[b][d] == true iff d dominates b
    var preds = try allocator.alloc(std.ArrayList(BlockId), num_blocks);
    defer {
        for (preds) |*p| p.deinit(allocator);
        allocator.free(preds);
    }
    for (0..num_blocks) |i| preds[i] = .empty;
    for (f.blocks.items, 0..) |*b, bi| {
        const bid: BlockId = @intCast(bi);
        switch (b.terminator) {
            .jump => |j| try preds[j.target.block].append(allocator, bid),
            .branch => |br| {
                try preds[br.yes.block].append(allocator, bid);
                try preds[br.no.block].append(allocator, bid);
            },
            else => {},
        }
    }

    const dom = try allocator.alloc([]bool, num_blocks);
    defer {
        for (dom) |row| allocator.free(row);
        allocator.free(dom);
    }
    for (0..num_blocks) |i| {
        dom[i] = try allocator.alloc(bool, num_blocks);
        if (i == 0) {
            @memset(dom[i], false);
            dom[i][0] = true;
        } else {
            @memset(dom[i], true);
        }
    }

    var changed = true;
    while (changed) {
        changed = false;
        for (1..num_blocks) |b| {
            if (preds[b].items.len == 0) continue;
            for (0..num_blocks) |d| {
                const new_val = if (d == b) true else blk: {
                    var all = true;
                    for (preds[b].items) |p| {
                        if (!dom[p][d]) {
                            all = false;
                            break;
                        }
                    }
                    break :blk all;
                };
                if (dom[b][d] != new_val) {
                    dom[b][d] = new_val;
                    changed = true;
                }
            }
        }
    }

    // 3. Check every use for definition, dominance, and type; check edge arities and types
    const checkUse = struct {
        fn call(
            defs_map: *const std.AutoHashMap(ValueId, DefInfo),
            dom_mat: []const []bool,
            use_block: BlockId,
            use_order: usize,
            val: ValueId,
            expected_ty: ?Type,
        ) VerifyError!Type {
            const info = defs_map.get(val) orelse return error.UndefinedValue;
            if (info.block == use_block) {
                if (info.order >= use_order) return error.NonDominatingUse;
            } else {
                if (!dom_mat[use_block][info.block]) return error.NonDominatingUse;
            }
            if (expected_ty) |et| {
                if (info.ty != et) return error.TypeMismatch;
            }
            return info.ty;
        }
    }.call;

    for (f.blocks.items, 0..) |*b, bi| {
        const bid: BlockId = @intCast(bi);
        for (b.nodes.items, 0..) |n, ni| {
            const order = ni + 1;
            switch (n.op) {
                .const_int, .const_bool, .const_text, .read_integer => {},
                .print_line => |v| _ = try checkUse(&defs, dom, bid, order, v, null),
                .checked_add, .checked_sub, .checked_mul => |x| {
                    _ = try checkUse(&defs, dom, bid, order, x.lhs, .integer);
                    _ = try checkUse(&defs, dom, bid, order, x.rhs, .integer);
                },
                .cmp_lt, .cmp_gt => |x| {
                    _ = try checkUse(&defs, dom, bid, order, x.lhs, .integer);
                    _ = try checkUse(&defs, dom, bid, order, x.rhs, .integer);
                },
                .cmp_eq => |x| {
                    const lt = try checkUse(&defs, dom, bid, order, x.lhs, null);
                    _ = try checkUse(&defs, dom, bid, order, x.rhs, lt);
                },
                .call => |c| {
                    if (c.func_id >= num_funcs) return error.InvalidFunctionRef;
                    _ = try checkUse(&defs, dom, bid, order, c.arg, .integer);
                },
                .reduce_sum, .reduce_squares => |r| {
                    _ = try checkUse(&defs, dom, bid, order, r.lower, .integer);
                    _ = try checkUse(&defs, dom, bid, order, r.upper, .integer);
                },
                .guarded_sum_1_to_n, .guarded_squares_1_to_n => |r| {
                    _ = try checkUse(&defs, dom, bid, order, r.upper, .integer);
                },
                .check_repeat_count, .loop_inc => |v| {
                    _ = try checkUse(&defs, dom, bid, order, v, .integer);
                },
            }
        }
        const term_order = b.nodes.items.len + 1;
        switch (b.terminator) {
            .jump => |j| {
                const target_b = &f.blocks.items[j.target.block];
                if (j.target.args.len != target_b.params.items.len) return error.EdgeArityMismatch;
                for (j.target.args, target_b.params.items) |arg, param| {
                    _ = try checkUse(&defs, dom, bid, term_order, arg, param.ty);
                }
            },
            .branch => |br| {
                _ = try checkUse(&defs, dom, bid, term_order, br.cond, .boolean);
                const yes_b = &f.blocks.items[br.yes.block];
                if (br.yes.args.len != yes_b.params.items.len) return error.EdgeArityMismatch;
                for (br.yes.args, yes_b.params.items) |arg, param| {
                    _ = try checkUse(&defs, dom, bid, term_order, arg, param.ty);
                }
                const no_b = &f.blocks.items[br.no.block];
                if (br.no.args.len != no_b.params.items.len) return error.EdgeArityMismatch;
                for (br.no.args, no_b.params.items) |arg, param| {
                    _ = try checkUse(&defs, dom, bid, term_order, arg, param.ty);
                }
            },
            .ret => |r| {
                _ = try checkUse(&defs, dom, bid, term_order, r.val, .integer);
            },
            .halt => {},
            .unset => return error.MissingTerminator,
        }
    }
}
