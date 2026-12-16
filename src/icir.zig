//! Internal Compiler IR (ICIR) and its structural verifier (Milestone 4).
//!
//! Lowers Typed HIR to a flat basic-block CFG (ADR-0004): typed
//! operations over registers, explicit terminators, per-instruction
//! effect annotations, and spans on every operation. This is the
//! native path only — the reference interpreter keeps executing HIR
//! and remains the semantic oracle (ADR-0005).
//!
//! Design decisions recorded for M4 (ADR-0004 open questions):
//! - Mutable-slot discipline, not SSA: each binding owns one register
//!   slot for the activation; `assign` redefines it. Value-producing
//!   instructions define fresh temporary registers exactly once.
//!   Short-circuit results merge through a slot assigned on both
//!   branches, which the verifier's must-def analysis handles.
//! - Effect summaries are computed at ICIR level by a monotonic
//!   fixpoint over the call graph (including recursion), seeded from
//!   the instruction annotations and including a `may_not_terminate`
//!   bit for loops and recursive/diverging calls (overview §7).
//! - Spans are stored directly on instructions/terminators (the
//!   side-table equivalent) and survive lowering for every operation
//!   that can produce a diagnostic.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const Span = source.Span;

pub const InstrEffects = struct {
    reads_input: bool = false,
    writes_output: bool = false,
    allocates_text: bool = false,
    may_trap: bool = false,
};

pub const FuncEffects = struct {
    reads_input: bool = false,
    writes_output: bool = false,
    allocates_text: bool = false,
    may_trap: bool = false,
    may_not_terminate: bool = false,
};

pub const RegOrigin = enum { param, slot, temp };

pub const RegInfo = struct {
    ty: check.HirType,
    origin: RegOrigin,
};

pub const InstrKind = union(enum) {
    integer_literal: struct { dst: u32, value: i64 },
    text_literal: struct { dst: u32, value: []const u8 },
    boolean_literal: struct { dst: u32, value: bool },
    binary: struct {
        dst: u32,
        op: syntax.BinaryOp,
        left: u32,
        right: u32,
    },
    unary: struct { dst: u32, op: syntax.UnaryOp, operand: u32 },
    call: struct { dst: ?u32, function: usize, args: []u32 },
    read_text: struct { dst: u32 },
    say: struct { value: u32 },
    assign: struct { dst: u32, src: u32 },
    check_non_negative: struct { value: u32 },
    /// One logical step charge (§8.1), emitted by lowering at the
    /// exact charge point (statement entry, expression-node pre-order,
    /// loop iteration, function invocation). Amount is always 1 in
    /// lowering; the verifier rejects 0. Effects: none — accounting
    /// is a host concern, not an operation effect (§6.4).
    charge_steps: struct { amount: u32 },
};

pub const Instr = struct {
    kind: InstrKind,
    span: Span,
    effects: InstrEffects = .{},
};

pub const Terminator = union(enum) {
    jump: struct { target: u32 },
    branch: struct { condition: u32, then_block: u32, else_block: u32 },
    ret: struct { value: ?u32 },
    stop: struct {},
};

pub const Block = struct {
    instrs: []Instr,
    terminator: Terminator,
    terminator_span: Span,
};

pub const IcirFunc = struct {
    name: []const u8,
    params: []u32,
    result_type: check.HirType,
    regs: []RegInfo,
    blocks: []Block,
    effects: FuncEffects = .{},
};

pub const IcirProgram = struct {
    arena: std.heap.ArenaAllocator,
    entry: IcirFunc,
    functions: []IcirFunc,

    pub fn deinit(self: *IcirProgram) void {
        self.arena.deinit();
    }
};

// ---------------------------------------------------------------------------
// Lowering: Typed HIR → ICIR (total and deterministic).

pub const LowerError = error{ OutOfMemory, InvalidHir };

const BlockDraft = struct {
    instrs: std.ArrayList(Instr),
    terminator: ?Terminator = null,
    terminator_span: Span = undefined,
};

const LoopCtx = struct {
    break_target: u32,
    continue_target: u32,
};

const zero_span: Span = .{
    .start = 0,
    .end = 0,
    .line = 0,
    .column = 0,
    .end_line = 0,
    .end_column = 0,
};

const Builder = struct {
    arena: Allocator,
    blocks: std.ArrayList(BlockDraft),
    regs: std.ArrayList(RegInfo),
    bindings: std.AutoHashMap(u32, u32),
    loops: std.ArrayList(LoopCtx),
    current: u32 = 0,

    fn init(arena: Allocator) Builder {
        return .{
            .arena = arena,
            .blocks = .empty,
            .regs = .empty,
            .bindings = std.AutoHashMap(u32, u32).init(arena),
            .loops = .empty,
        };
    }

    fn newBlock(self: *Builder) LowerError!u32 {
        try self.blocks.append(self.arena, .{ .instrs = .empty });
        return @as(u32, @intCast(self.blocks.items.len - 1));
    }

    fn allocReg(self: *Builder, ty: check.HirType, origin: RegOrigin) LowerError!u32 {
        try self.regs.append(self.arena, .{ .ty = ty, .origin = origin });
        return @as(u32, @intCast(self.regs.items.len - 1));
    }

    fn emitCharge(self: *Builder, span: Span) LowerError!void {
        try self.emit(.{ .charge_steps = .{ .amount = 1 } }, span);
    }

    fn emit(self: *Builder, kind: InstrKind, span: Span) LowerError!void {
        try self.blocks.items[self.current].instrs.append(self.arena, .{
            .kind = kind,
            .span = span,
        });
    }

    fn setTerminator(self: *Builder, block: u32, term: Terminator, span: Span) void {
        std.debug.assert(self.blocks.items[block].terminator == null);
        self.blocks.items[block].terminator = term;
        self.blocks.items[block].terminator_span = span;
    }

    fn ensureFallthrough(self: *Builder, target: u32, span: Span) void {
        if (self.blocks.items[self.current].terminator == null) {
            self.setTerminator(self.current, .{ .jump = .{ .target = target } }, span);
        }
    }

    fn startUnreachableIfTerminated(self: *Builder) LowerError!void {
        if (self.blocks.items[self.current].terminator != null) {
            self.current = try self.newBlock();
        }
    }

    fn bindingReg(self: *Builder, symbol: u32) LowerError!u32 {
        return self.bindings.get(symbol) orelse return error.InvalidHir;
    }

    fn lowerBlockList(self: *Builder, stmts: []const check.HirStmt) LowerError!void {
        for (stmts) |*stmt| {
            try self.startUnreachableIfTerminated();
            try self.lowerStmt(stmt);
        }
    }

    fn lowerStmt(self: *Builder, stmt: *const check.HirStmt) LowerError!void {
        // Statement-entry step charge (§8.1), before any child node.
        try self.emitCharge(stmt.span());
        switch (stmt.*) {
            .let_binding => |*v| {
                const value_reg = try self.lowerExpr(v.value);
                const slot = try self.allocReg(v.ty, .slot);
                try self.emit(.{ .assign = .{ .dst = slot, .src = value_reg } }, v.span);
                try self.bindings.put(v.symbol, slot);
            },
            .set => |*v| {
                const value_reg = try self.lowerExpr(v.value);
                const slot = try self.bindingReg(v.symbol);
                try self.emit(.{ .assign = .{ .dst = slot, .src = value_reg } }, v.span);
            },
            .say => |*v| {
                const value_reg = try self.lowerExpr(v.value);
                try self.emit(.{ .say = .{ .value = value_reg } }, v.span);
            },
            .call_stmt => |*v| {
                _ = try self.lowerExpr(v.call);
            },
            .if_stmt => |*v| {
                const condition = try self.lowerExpr(v.condition);
                const then_block = try self.newBlock();
                const else_block = try self.newBlock();
                const merge_block = try self.newBlock();
                self.setTerminator(self.current, .{ .branch = .{
                    .condition = condition,
                    .then_block = then_block,
                    .else_block = else_block,
                } }, v.span);
                self.current = then_block;
                try self.lowerBlockList(v.then_body);
                self.ensureFallthrough(merge_block, v.span);
                self.current = else_block;
                if (v.else_body) |else_stmts| {
                    try self.lowerBlockList(else_stmts);
                }
                self.ensureFallthrough(merge_block, v.span);
                self.current = merge_block;
            },
            .while_stmt => |*v| {
                const header = try self.newBlock();
                const body = try self.newBlock();
                const merge_block = try self.newBlock();
                self.setTerminator(self.current, .{ .jump = .{ .target = header } }, v.span);
                self.current = header;
                const condition = try self.lowerExpr(v.condition);
                self.setTerminator(header, .{ .branch = .{
                    .condition = condition,
                    .then_block = body,
                    .else_block = merge_block,
                } }, v.span);
                self.current = body;
                // Iteration step: charged once per executed iteration,
                // before the body (§8.1).
                try self.emitCharge(v.span);
                try self.loops.append(self.arena, .{ .break_target = merge_block, .continue_target = header });
                try self.lowerBlockList(v.body);
                _ = self.loops.pop();
                self.ensureFallthrough(header, v.span);
                self.current = merge_block;
            },
            .repeat_stmt => |*v| {
                const count_reg = try self.lowerExpr(v.count);
                try self.emit(.{ .check_non_negative = .{ .value = count_reg } }, v.span);
                const counter = try self.allocReg(.integer, .slot);
                const zero_reg = try self.allocReg(.integer, .temp);
                try self.emit(.{ .integer_literal = .{ .dst = zero_reg, .value = 0 } }, v.span);
                try self.emit(.{ .assign = .{ .dst = counter, .src = zero_reg } }, v.span);

                const header = try self.newBlock();
                const body = try self.newBlock();
                const incr = try self.newBlock();
                const merge_block = try self.newBlock();
                self.setTerminator(self.current, .{ .jump = .{ .target = header } }, v.span);

                self.current = header;
                const one_reg = try self.allocReg(.integer, .temp);
                try self.emit(.{ .integer_literal = .{ .dst = one_reg, .value = 1 } }, v.span);
                const cond_reg = try self.allocReg(.boolean, .temp);
                try self.emit(.{ .binary = .{ .dst = cond_reg, .op = .lt, .left = counter, .right = count_reg } }, v.span);
                self.setTerminator(header, .{ .branch = .{
                    .condition = cond_reg,
                    .then_block = body,
                    .else_block = merge_block,
                } }, v.span);

                self.current = body;
                try self.emitCharge(v.span);
                try self.loops.append(self.arena, .{ .break_target = merge_block, .continue_target = incr });
                try self.lowerBlockList(v.body);
                _ = self.loops.pop();
                self.ensureFallthrough(incr, v.span);

                self.current = incr;
                const next_reg = try self.allocReg(.integer, .temp);
                try self.emit(.{ .binary = .{ .dst = next_reg, .op = .add, .left = counter, .right = one_reg } }, v.span);
                try self.emit(.{ .assign = .{ .dst = counter, .src = next_reg } }, v.span);
                self.setTerminator(incr, .{ .jump = .{ .target = header } }, v.span);
                self.current = merge_block;
            },
            .return_stmt => |*v| {
                const value_reg = try self.lowerExpr(v.value);
                self.setTerminator(self.current, .{ .ret = .{ .value = value_reg } }, v.span);
            },
            .stop_stmt => |*v| {
                self.setTerminator(self.current, .{ .stop = .{} }, v.span);
            },
            .break_stmt => |*v| {
                const ctx = self.loops.items[self.loops.items.len - 1];
                self.setTerminator(self.current, .{ .jump = .{ .target = ctx.break_target } }, v.span);
            },
            .continue_stmt => |*v| {
                const ctx = self.loops.items[self.loops.items.len - 1];
                self.setTerminator(self.current, .{ .jump = .{ .target = ctx.continue_target } }, v.span);
            },
        }
    }

    fn lowerExpr(self: *Builder, expr: *const check.HirExpr) LowerError!u32 {
        // Expression-node step charge in pre-order (§8.1): charged
        // before operands are lowered, so short-circuited subtrees
        // in blocks that never execute are never charged.
        try self.emitCharge(expr.span);
        switch (expr.kind) {
            .integer => |v| {
                const dst = try self.allocReg(.integer, .temp);
                try self.emit(.{ .integer_literal = .{ .dst = dst, .value = v.value } }, expr.span);
                return dst;
            },
            .text => |v| {
                const dst = try self.allocReg(.text, .temp);
                try self.emit(.{ .text_literal = .{ .dst = dst, .value = v.value } }, expr.span);
                return dst;
            },
            .boolean => |v| {
                const dst = try self.allocReg(.boolean, .temp);
                try self.emit(.{ .boolean_literal = .{ .dst = dst, .value = v.value } }, expr.span);
                return dst;
            },
            .name => |v| {
                return try self.bindingReg(v.symbol);
            },
            .read_text => {
                const dst = try self.allocReg(.text, .temp);
                try self.emit(.{ .read_text = .{ .dst = dst } }, expr.span);
                return dst;
            },
            .unary => |v| {
                const operand = try self.lowerExpr(v.operand);
                const dst = try self.allocReg(expr.ty, .temp);
                try self.emit(.{ .unary = .{ .dst = dst, .op = v.op, .operand = operand } }, expr.span);
                return dst;
            },
            .binary => |v| {
                if (v.op == .logic_and or v.op == .logic_or) {
                    const is_and = v.op == .logic_and;
                    const left_reg = try self.lowerExpr(v.left);
                    const result = try self.allocReg(.boolean, .slot);
                    const rhs_block = try self.newBlock();
                    const other_block = try self.newBlock();
                    const merge_block = try self.newBlock();
                    self.setTerminator(self.current, .{ .branch = .{
                        .condition = left_reg,
                        .then_block = if (is_and) rhs_block else other_block,
                        .else_block = if (is_and) other_block else rhs_block,
                    } }, expr.span);

                    self.current = rhs_block;
                    const right_reg = try self.lowerExpr(v.right);
                    try self.emit(.{ .assign = .{ .dst = result, .src = right_reg } }, expr.span);
                    self.ensureFallthrough(merge_block, expr.span);

                    self.current = other_block;
                    const short_value = !is_and;
                    const short_reg = try self.allocReg(.boolean, .temp);
                    try self.emit(.{ .boolean_literal = .{ .dst = short_reg, .value = short_value } }, expr.span);
                    try self.emit(.{ .assign = .{ .dst = result, .src = short_reg } }, expr.span);
                    self.ensureFallthrough(merge_block, expr.span);

                    self.current = merge_block;
                    return result;
                }
                const left = try self.lowerExpr(v.left);
                const right = try self.lowerExpr(v.right);
                const dst = try self.allocReg(expr.ty, .temp);
                try self.emit(.{ .binary = .{ .dst = dst, .op = v.op, .left = left, .right = right } }, expr.span);
                return dst;
            },
            .call => |v| {
                var arg_regs: std.ArrayList(u32) = .empty;
                errdefer arg_regs.deinit(self.arena);
                for (v.args) |arg| {
                    try arg_regs.append(self.arena, try self.lowerExpr(arg));
                }
                const owned_args = try arg_regs.toOwnedSlice(self.arena);
                // Invocation step, after the call node and its
                // arguments, before the callee body (§8.1/§8.3).
                try self.emitCharge(expr.span);
                if (expr.ty == .unit) {
                    try self.emit(.{ .call = .{ .dst = null, .function = v.function, .args = owned_args } }, expr.span);
                    return 0;
                }
                const dst = try self.allocReg(expr.ty, .temp);
                try self.emit(.{ .call = .{ .dst = dst, .function = v.function, .args = owned_args } }, expr.span);
                return dst;
            },
        }
    }

    fn finish(self: *Builder, name: []const u8, result_type: check.HirType) LowerError!IcirFunc {
        // Every block must end in an explicit terminator.
        for (self.blocks.items) |*block| {
            if (block.terminator == null) {
                block.terminator = .{ .ret = .{ .value = null } };
                block.terminator_span = zero_span;
            }
        }
        var blocks: std.ArrayList(Block) = .empty;
        errdefer blocks.deinit(self.arena);
        for (self.blocks.items) |*draft| {
            try blocks.append(self.arena, .{
                .instrs = try draft.instrs.toOwnedSlice(self.arena),
                .terminator = draft.terminator.?,
                .terminator_span = draft.terminator_span,
            });
        }
        var params: std.ArrayList(u32) = .empty;
        errdefer params.deinit(self.arena);
        for (self.regs.items, 0..) |reg, index| {
            if (reg.origin == .param) try params.append(self.arena, @as(u32, @intCast(index)));
        }
        return .{
            .name = name,
            .params = try params.toOwnedSlice(self.arena),
            .result_type = result_type,
            .regs = try self.regs.toOwnedSlice(self.arena),
            .blocks = try blocks.toOwnedSlice(self.arena),
        };
    }
};

fn lowerFunction(arena: Allocator, hir_func: *const check.HirFunc) LowerError!IcirFunc {
    var builder = Builder.init(arena);
    errdefer builder.blocks.deinit(arena);
    errdefer builder.regs.deinit(arena);
    _ = try builder.newBlock();
    for (hir_func.params) |param| {
        const reg = try builder.allocReg(param.ty, .param);
        try builder.bindings.put(param.symbol, reg);
    }
    try builder.lowerBlockList(hir_func.body);
    return try builder.finish(hir_func.name, hir_func.return_type);
}

fn lowerEntry(arena: Allocator, hir: *const check.HirProgram) LowerError!IcirFunc {
    var builder = Builder.init(arena);
    errdefer builder.blocks.deinit(arena);
    errdefer builder.regs.deinit(arena);
    _ = try builder.newBlock();
    var stmts: std.ArrayList(check.HirStmt) = .empty;
    errdefer stmts.deinit(arena);
    for (hir.items) |*item| {
        if (item.* == .statement) try stmts.append(arena, item.statement);
    }
    try builder.lowerBlockList(stmts.items);
    return try builder.finish("<entry>", .unit);
}

/// Lowers Typed HIR to ICIR. Total and deterministic on checked HIR;
/// `error.InvalidHir` signals an internal invariant violation.
pub fn lowerProgram(allocator: Allocator, hir: *const check.HirProgram) LowerError!IcirProgram {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    const entry = try lowerEntry(arena_alloc, hir);

    var functions: std.ArrayList(IcirFunc) = .empty;
    errdefer functions.deinit(arena_alloc);
    for (hir.functions) |func| {
        try functions.append(arena_alloc, try lowerFunction(arena_alloc, func));
    }
    const owned_functions = try functions.toOwnedSlice(arena_alloc);

    var program = IcirProgram{
        .arena = arena,
        .entry = entry,
        .functions = owned_functions,
    };
    // Derive the allocator from the field itself: an ArenaAllocator's
    // Allocator points at the struct, so allocations made through a
    // copied-out allocator would be missing from the copy's used list
    // when it is later deinitialized.
    try computeAllEffects(program.arena.allocator(), &program);
    return program;
}

// ---------------------------------------------------------------------------
// Effect summaries (shared by lowering annotation and the verifier).

fn funcHasBackEdge(func: *const IcirFunc, dominators: []const bool, block_count: usize) bool {
    _ = block_count;
    for (func.blocks, 0..) |block, src_idx| {
        var targets: [3]u32 = undefined;
        var count: usize = 0;
        switch (block.terminator) {
            .jump => |t| {
                targets[count] = t.target;
                count += 1;
            },
            .branch => |t| {
                targets[count] = t.then_block;
                count += 1;
                targets[count] = t.else_block;
                count += 1;
            },
            else => {},
        }
        for (targets[0..count]) |target| {
            if (target != src_idx and target < func.blocks.len and
                dominators[@as(usize, src_idx) * func.blocks.len + @as(usize, target)])
            {
                return true;
            }
        }
    }
    return false;
}

fn computeDominators(arena: Allocator, func: *const IcirFunc) Allocator.Error![]bool {
    const n = func.blocks.len;
    const dom = try arena.alloc(bool, n * n);
    for (0..n) |i| {
        for (0..n) |j| dom[i * n + j] = i == j or i != 0;
    }
    // Predecessors.
    var preds: std.ArrayList(std.ArrayList(u32)) = .empty;
    defer preds.deinit(arena);
    for (0..n) |_| try preds.append(arena, .empty);
    for (func.blocks, 0..) |block, src_idx| {
        var targets: [2]u32 = undefined;
        var count: usize = 0;
        switch (block.terminator) {
            .jump => |t| {
                targets[count] = t.target;
                count += 1;
            },
            .branch => |t| {
                targets[count] = t.then_block;
                count += 1;
                targets[count] = t.else_block;
                count += 1;
            },
            else => {},
        }
        for (targets[0..count]) |target| {
            if (target < n) try preds.items[target].append(arena, @as(u32, @intCast(src_idx)));
        }
    }
    var changed = true;
    while (changed) {
        changed = false;
        for (0..n) |block_index| {
            if (block_index == 0) continue;
            if (preds.items[block_index].items.len == 0) continue;
            // Dom(b) = {b} ∪ ⋂ Dom(p)
            var new_set: std.ArrayList(bool) = .empty;
            defer new_set.deinit(arena);
            for (0..n) |reg| {
                var in_all = true;
                for (preds.items[block_index].items) |pred| {
                    if (!dom[@as(usize, pred) * n + reg]) {
                        in_all = false;
                        break;
                    }
                }
                const value = in_all or reg == block_index;
                try new_set.append(arena, value);
                if (value != dom[block_index * n + reg]) changed = true;
            }
            @memcpy(dom[block_index * n .. block_index * n + n], new_set.items);
        }
    }
    return dom;
}

fn expectedInstrEffects(
    func: *const IcirFunc,
    instr: *const Instr,
    summaries: []const FuncEffects,
) InstrEffects {
    return switch (instr.kind) {
        .integer_literal, .text_literal, .boolean_literal, .assign, .charge_steps => .{},
        .read_text => .{ .reads_input = true, .allocates_text = true, .may_trap = true },
        .say => .{ .writes_output = true },
        .check_non_negative => .{ .may_trap = true },
        .unary => |v| switch (v.op) {
            .negate => .{ .may_trap = true },
            .logical_not => .{},
        },
        .binary => |v| blk: {
            var effects: InstrEffects = .{};
            switch (v.op) {
                .add, .sub, .mul, .div, .mod => effects.may_trap = true,
                else => {},
            }
            if (v.op == .add and v.left < func.regs.len and func.regs[v.left].ty == .text) {
                effects.allocates_text = true;
            }
            break :blk effects;
        },
        .call => |v| blk: {
            if (v.function >= summaries.len) break :blk .{};
            const callee = summaries[v.function];
            break :blk .{
                .reads_input = callee.reads_input,
                .writes_output = callee.writes_output,
                .allocates_text = callee.allocates_text,
                .may_trap = callee.may_trap,
            };
        },
    };
}

pub fn computeAllEffects(arena: Allocator, program: *IcirProgram) LowerError!void {
    const total = program.functions.len + 1;
    const summaries = try arena.alloc(FuncEffects, total);
    for (summaries) |*summary| summary.* = .{};

    // Index convention: 0..functions.len-1 = user functions, last = entry
    // (represented separately; summaries for entry computed last).
    var changed = true;
    var guard: usize = 0;
    while (changed and guard < 10000) : (guard += 1) {
        changed = false;
        for (program.functions, 0..) |*func, index| {
            const computed = computeFuncEffects(arena, func, summaries, program) catch return error.OutOfMemory;
            if (!effectsEqualFunc(computed, summaries[index])) {
                summaries[index] = computed;
                changed = true;
            }
        }
        const entry_computed = computeFuncEffects(arena, &program.entry, summaries, program) catch return error.OutOfMemory;
        if (!effectsEqualFunc(entry_computed, summaries[total - 1])) {
            summaries[total - 1] = entry_computed;
            changed = true;
        }
    }

    // Stamp instructions and function summaries.
    for (program.functions, 0..) |*func, index| {
        stampFuncEffects(func, summaries, program);
        func.effects = summaries[index];
    }
    stampFuncEffects(&program.entry, summaries, program);
    program.entry.effects = summaries[total - 1];
}

fn effectsEqualFunc(a: FuncEffects, b: FuncEffects) bool {
    return a.reads_input == b.reads_input and a.writes_output == b.writes_output and
        a.allocates_text == b.allocates_text and a.may_trap == b.may_trap and
        a.may_not_terminate == b.may_not_terminate;
}

fn stampFuncEffects(func: *IcirFunc, summaries: []const FuncEffects, program: *const IcirProgram) void {
    _ = program;
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            instr.effects = expectedInstrEffects(func, instr, summaries);
        }
    }
}

fn computeFuncEffects(
    arena: Allocator,
    func: *const IcirFunc,
    summaries: []const FuncEffects,
    program: *const IcirProgram,
) Allocator.Error!FuncEffects {
    var acc: FuncEffects = .{};
    const dominators = try computeDominators(arena, func);
    if (funcHasBackEdge(func, dominators, func.blocks.len)) {
        acc.may_not_terminate = true;
    }
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            const effects = expectedInstrEffects(func, instr, summaries);
            if (effects.reads_input) acc.reads_input = true;
            if (effects.writes_output) acc.writes_output = true;
            if (effects.allocates_text) acc.allocates_text = true;
            if (effects.may_trap) acc.may_trap = true;
            if (instr.kind == .call) {
                const callee_index = instr.kind.call.function;
                if (callee_index < program.functions.len and summaries[callee_index].may_not_terminate) {
                    acc.may_not_terminate = true;
                }
            }
        }
    }
    return acc;
}

// ---------------------------------------------------------------------------
// Structural verifier (overview §6). Failures are internal compiler
// errors, reported as SAY-ICE diagnostics — never user diagnostics.

pub const VerifyCode = enum {
    invalid_register,
    duplicate_definition,
    undefined_register,
    type_mismatch,
    invalid_block_target,
    loop_structure_invalid,
    effect_annotation_mismatch,
    summary_inconsistent,
    missing_span,

    pub fn asStr(self: VerifyCode) []const u8 {
        return switch (self) {
            .invalid_register => "SAY-ICE-001",
            .duplicate_definition => "SAY-ICE-002",
            .undefined_register => "SAY-ICE-003",
            .type_mismatch => "SAY-ICE-004",
            .invalid_block_target => "SAY-ICE-005",
            .loop_structure_invalid => "SAY-ICE-006",
            .effect_annotation_mismatch => "SAY-ICE-007",
            .summary_inconsistent => "SAY-ICE-008",
            .missing_span => "SAY-ICE-009",
        };
    }
};

pub const VerifyDiagnostic = struct {
    code: VerifyCode,
    function_name: []const u8,
    block: ?usize,
    instr: ?usize,
    message: []const u8,
};

pub const VerifyResult = struct {
    diagnostics: std.ArrayList(VerifyDiagnostic) = .empty,

    pub fn deinit(self: *VerifyResult, allocator: Allocator) void {
        self.diagnostics.deinit(allocator);
    }

    pub fn ok(self: *const VerifyResult) bool {
        return self.diagnostics.items.len == 0;
    }
};

const Verifier = struct {
    gpa: Allocator,
    arena: Allocator,
    diagnostics: *std.ArrayList(VerifyDiagnostic),
    program: *const IcirProgram,
    summaries: []FuncEffects,

    fn diag(self: *Verifier, code: VerifyCode, func_name: []const u8, block: ?usize, instr: ?usize, message: []const u8) Allocator.Error!void {
        try self.diagnostics.append(self.gpa, .{
            .code = code,
            .function_name = func_name,
            .block = block,
            .instr = instr,
            .message = message,
        });
    }

    fn regInfo(func: *const IcirFunc, reg: u32) ?RegInfo {
        if (reg >= func.regs.len) return null;
        return func.regs[reg];
    }

    fn expectedResultType(
        self: *Verifier,
        func: *const IcirFunc,
        kind: InstrKind,
    ) ?check.HirType {
        return switch (kind) {
            .integer_literal => .integer,
            .text_literal => .text,
            .boolean_literal => .boolean,
            .read_text => .text,
            .binary => |v| blk: {
                const left = Verifier.regInfo(func, v.left) orelse break :blk null;
                const right = Verifier.regInfo(func, v.right) orelse break :blk null;
                break :blk switch (v.op) {
                    .add => if (left.ty == .integer) .integer else if (left.ty == .text and right.ty == .text) .text else null,
                    .sub, .mul, .div, .mod => if (left.ty == .integer and right.ty == .integer) .integer else null,
                    .eq, .ne => if (left.ty == right.ty and left.ty != .unit) .boolean else null,
                    .lt, .gt, .le, .ge => blk2: {
                        const ok = (left.ty == .integer and right.ty == .integer) or
                            (left.ty == .text and right.ty == .text);
                        break :blk2 if (ok) .boolean else null;
                    },
                    .logic_and, .logic_or => if (left.ty == .boolean and right.ty == .boolean) .boolean else null,
                };
            },
            .unary => |v| blk: {
                const operand = Verifier.regInfo(func, v.operand) orelse break :blk null;
                break :blk switch (v.op) {
                    .negate => if (operand.ty == .integer) .integer else null,
                    .logical_not => if (operand.ty == .boolean) .boolean else null,
                };
            },
            .call => |v| blk: {
                if (v.function >= self.program.functions.len) break :blk null;
                break :blk self.program.functions[v.function].result_type;
            },
            .say, .assign, .check_non_negative, .charge_steps => .unit,
        };
    }

    fn dstReg(kind: InstrKind) ?u32 {
        return switch (kind) {
            .integer_literal => |v| v.dst,
            .text_literal => |v| v.dst,
            .boolean_literal => |v| v.dst,
            .binary => |v| v.dst,
            .unary => |v| v.dst,
            .call => |v| v.dst,
            .read_text => |v| v.dst,
            .say, .assign, .check_non_negative, .charge_steps => null,
        };
    }

    fn verifyFunc(self: *Verifier, func: *const IcirFunc, func_index: usize) Allocator.Error!void {
        const name = func.name;
        const block_count = func.blocks.len;
        if (block_count == 0) {
            try self.diag(.loop_structure_invalid, name, null, null, "function has no entry block");
            return;
        }

        // Predecessors and dominators.
        var preds: std.ArrayList(std.ArrayList(u32)) = .empty;
        defer preds.deinit(self.arena);
        for (0..block_count) |_| try preds.append(self.arena, .empty);
        for (func.blocks, 0..) |block, src_idx| {
            var targets: [3]u32 = undefined;
            var count: usize = 0;
            switch (block.terminator) {
                .jump => |t| {
                    targets[count] = t.target;
                    count += 1;
                },
                .branch => |t| {
                    targets[count] = t.then_block;
                    count += 1;
                    targets[count] = t.else_block;
                    count += 1;
                },
                else => {},
            }
            for (targets[0..count]) |target| {
                if (target >= block_count) {
                    try self.diag(.invalid_block_target, name, src_idx, null, "terminator targets a block that does not exist");
                } else {
                    try preds.items[target].append(self.arena, @as(u32, @intCast(src_idx)));
                }
            }
        }
        const dominators = try computeDominators(self.arena, func);

        // Loop structure: every back edge targets a branch header with
        // at least one other predecessor (the entry edge).
        for (func.blocks, 0..) |block, src_idx| {
            var targets: [3]u32 = undefined;
            var count: usize = 0;
            switch (block.terminator) {
                .jump => |t| {
                    targets[count] = t.target;
                    count += 1;
                },
                .branch => |t| {
                    targets[count] = t.then_block;
                    count += 1;
                    targets[count] = t.else_block;
                    count += 1;
                },
                else => {},
            }
            for (targets[0..count]) |target| {
                if (target >= block_count or target == src_idx) continue;
                if (dominators[@as(usize, src_idx) * block_count + @as(usize, target)]) {
                    if (func.blocks[target].terminator != .branch) {
                        try self.diag(.loop_structure_invalid, name, src_idx, null, "loop back edge targets a block that is not a conditional header");
                    } else if (preds.items[target].items.len < 2) {
                        try self.diag(.loop_structure_invalid, name, target, null, "loop header lacks an entry edge besides the back edge");
                    }
                }
            }
        }

        // Exactly-once for value-producing temporaries.
        const reg_count = func.regs.len;
        const def_counts = try self.arena.alloc(usize, reg_count);
        for (def_counts) |*count| count.* = 0;
        for (func.blocks) |*block| {
            for (block.instrs) |*instr| {
                if (dstReg(instr.kind)) |dst| {
                    if (dst < reg_count and func.regs[dst].origin == .temp) {
                        def_counts[dst] += 1;
                    }
                }
            }
        }
        for (def_counts, 0..) |count, reg| {
            if (count > 1) {
                try self.diag(.duplicate_definition, name, null, null, "temporary register is defined more than once");
                _ = reg;
            }
        }

        // Must-def dataflow: IN[b] = intersection of OUT[preds]; entry
        // starts with parameter registers defined.
        const defined_in = try self.arena.alloc(bool, block_count * reg_count);
        const defined_out = try self.arena.alloc(bool, block_count * reg_count);
        // Must-analysis: initialize every block to "all defined" (top)
        // and iterate downward; the entry block starts with only the
        // parameter registers defined.
        for (0..block_count * reg_count) |i| {
            defined_in[i] = true;
            defined_out[i] = true;
        }
        for (0..reg_count) |reg| {
            defined_in[reg] = false;
            defined_out[reg] = false;
        }
        for (func.params) |param| {
            if (param < reg_count) defined_in[param] = true; // entry block row 0
        }
        var changed = true;
        while (changed) {
            changed = false;
            for (0..block_count) |block_index| {
                if (block_index != 0) {
                    const pred_list = preds.items[block_index].items;
                    for (0..reg_count) |reg| {
                        var value = pred_list.len > 0;
                        for (pred_list) |pred| {
                            if (!defined_out[@as(usize, pred) * reg_count + reg]) {
                                value = false;
                                break;
                            }
                        }
                        const offset = block_index * reg_count + reg;
                        if (defined_in[offset] != value) {
                            defined_in[offset] = value;
                            changed = true;
                        }
                    }
                }
                for (0..reg_count) |reg| {
                    const offset = block_index * reg_count + reg;
                    var value = defined_in[offset];
                    for (func.blocks[block_index].instrs) |*instr| {
                        if (dstReg(instr.kind)) |dst| {
                            if (dst == reg) value = true;
                        }
                        if (instr.kind == .assign and instr.kind.assign.dst == reg) value = true;
                    }
                    if (defined_out[offset] != value) {
                        defined_out[offset] = value;
                        changed = true;
                    }
                }
            }
        }

        // Per-instruction checks with sequential definedness.
        const defined = try self.arena.alloc(bool, reg_count);
        for (func.blocks, 0..) |*block, block_index| {
            @memcpy(defined, defined_in[block_index * reg_count .. block_index * reg_count + reg_count]);
            const checkRegs = struct {
                fn f(verifier: *Verifier, fn_name: []const u8, blk: usize, ins: ?usize, regs: []const u32, defs: []const bool) Allocator.Error!void {
                    for (regs) |reg| {
                        if (reg >= defs.len) {
                            try verifier.diag(.invalid_register, fn_name, blk, ins, "operand register does not exist");
                        } else if (!defs[reg]) {
                            try verifier.diag(.undefined_register, fn_name, blk, ins, "register is used before it is defined on some path");
                        }
                    }
                }
            }.f;

            for (block.instrs, 0..) |*instr, instr_index| {
                switch (instr.kind) {
                    .integer_literal => |v| {
                        if (regInfo(func, v.dst) == null) try self.diag(.invalid_register, name, block_index, instr_index, "destination register does not exist");
                    },
                    .text_literal => |v| {
                        if (regInfo(func, v.dst) == null) try self.diag(.invalid_register, name, block_index, instr_index, "destination register does not exist");
                    },
                    .boolean_literal => |v| {
                        if (regInfo(func, v.dst) == null) try self.diag(.invalid_register, name, block_index, instr_index, "destination register does not exist");
                    },
                    .binary => |v| {
                        try checkRegs(self, name, block_index, instr_index, &.{ v.left, v.right }, defined);
                        try self.checkInstrTypes(func, name, block_index, instr_index, instr);
                    },
                    .unary => |v| {
                        try checkRegs(self, name, block_index, instr_index, &.{v.operand}, defined);
                        try self.checkInstrTypes(func, name, block_index, instr_index, instr);
                    },
                    .call => |v| {
                        try checkRegs(self, name, block_index, instr_index, v.args, defined);
                        try self.checkInstrTypes(func, name, block_index, instr_index, instr);
                    },
                    .read_text => |v| {
                        if (regInfo(func, v.dst) == null) try self.diag(.invalid_register, name, block_index, instr_index, "destination register does not exist");
                    },
                    .say => |v| {
                        try checkRegs(self, name, block_index, instr_index, &.{v.value}, defined);
                        if (regInfo(func, v.value)) |info| {
                            if (info.ty == .unit) {
                                try self.diag(.type_mismatch, name, block_index, instr_index, "'say' operand must not be unit");
                            }
                        }
                    },
                    .assign => |v| {
                        try checkRegs(self, name, block_index, instr_index, &.{v.src}, defined);
                        const dst_info = regInfo(func, v.dst);
                        const src_info = regInfo(func, v.src);
                        if (dst_info == null or src_info == null) {
                            try self.diag(.invalid_register, name, block_index, instr_index, "assign register does not exist");
                        } else if (dst_info.?.ty != src_info.?.ty) {
                            try self.diag(.type_mismatch, name, block_index, instr_index, "assign source and destination types differ");
                        }
                        if (v.dst < reg_count) defined[v.dst] = true;
                    },
                    .charge_steps => |v| {
                        if (v.amount == 0) {
                            try self.diag(.type_mismatch, name, block_index, instr_index, "charge amount must be positive");
                        }
                    },
                    .check_non_negative => |v| {
                        try checkRegs(self, name, block_index, instr_index, &.{v.value}, defined);
                        if (regInfo(func, v.value)) |info| {
                            if (info.ty != .integer) {
                                try self.diag(.type_mismatch, name, block_index, instr_index, "check_non_negative operand must be integer");
                            }
                        }
                    },
                }
                // Destination type agreement for value-producing instrs.
                if (dstReg(instr.kind)) |dst| {
                    if (regInfo(func, dst)) |dst_info| {
                        if (self.expectedResultType(func, instr.kind)) |expected| {
                            if (dst_info.ty != expected) {
                                try self.diag(.type_mismatch, name, block_index, instr_index, "instruction result type does not match its destination register");
                            }
                        }
                    }
                    if (dst < reg_count) defined[dst] = true;
                }
                // Effect annotation soundness (§6.4).
                const expected_effects = expectedInstrEffects(func, instr, self.summaries);
                if (!effectsEqual(expected_effects, instr.effects)) {
                    try self.diag(.effect_annotation_mismatch, name, block_index, instr_index, "instruction effect annotation does not match its kind");
                }
                // Spans required on operations that can trap (§6.6).
                if (expected_effects.may_trap and instr.span.line == 0) {
                    try self.diag(.missing_span, name, block_index, instr_index, "trapping operation has no source span");
                }
            }
            // Terminator operand checks.
            switch (block.terminator) {
                .branch => |t| {
                    try checkRegs(self, name, block_index, null, &.{t.condition}, defined);
                    if (regInfo(func, t.condition)) |info| {
                        if (info.ty != .boolean) {
                            try self.diag(.type_mismatch, name, block_index, null, "branch condition must be boolean");
                        }
                    }
                },
                .ret => |t| {
                    if (t.value) |value_reg| {
                        try checkRegs(self, name, block_index, null, &.{value_reg}, defined);
                        if (regInfo(func, value_reg)) |info| {
                            if (info.ty != func.result_type) {
                                try self.diag(.type_mismatch, name, block_index, null, "return value type does not match the function result type");
                            }
                        }
                    } else if (func.result_type != .unit) {
                        try self.diag(.type_mismatch, name, block_index, null, "function with a non-unit result type returns no value");
                    }
                },
                else => {},
            }
        }

        // Summary consistency (§6.5): stored vs recomputed fixpoint.
        const computed = try computeFuncEffects(self.arena, func, self.summaries, self.program);
        const stored = if (func_index < self.program.functions.len)
            self.program.functions[func_index].effects
        else
            self.program.entry.effects;
        if (!effectsEqualFunc(computed, stored)) {
            try self.diag(.summary_inconsistent, name, null, null, "stored effect summary does not match the recomputed fixpoint");
        }
    }

    fn checkInstrTypes(self: *Verifier, func: *const IcirFunc, name: []const u8, block_index: usize, instr_index: usize, instr: *const Instr) Allocator.Error!void {
        switch (instr.kind) {
            .binary, .unary => {
                if (self.expectedResultType(func, instr.kind) == null) {
                    try self.diag(.type_mismatch, name, block_index, instr_index, "operand types do not match the operator");
                }
            },
            .call => |v| {
                if (v.function >= self.program.functions.len) {
                    try self.diag(.invalid_register, name, block_index, instr_index, "call targets a function that does not exist");
                    return;
                }
                const callee = self.program.functions[v.function];
                if (v.args.len != callee.params.len) {
                    try self.diag(.type_mismatch, name, block_index, instr_index, "call argument count does not match the callee");
                    return;
                }
                for (v.args, callee.params) |arg, param_reg| {
                    const arg_info = regInfo(func, arg) orelse continue;
                    const param_info = regInfo(&callee, param_reg) orelse continue;
                    if (arg_info.ty != param_info.ty) {
                        try self.diag(.type_mismatch, name, block_index, instr_index, "call argument type does not match the parameter type");
                    }
                }
                if (callee.result_type == .unit and v.dst != null) {
                    try self.diag(.type_mismatch, name, block_index, instr_index, "unit call must not define a result register");
                }
                if (callee.result_type != .unit and v.dst == null) {
                    try self.diag(.type_mismatch, name, block_index, instr_index, "value call must define a result register");
                }
            },
            else => {},
        }
    }
};

fn effectsEqual(a: InstrEffects, b: InstrEffects) bool {
    return a.reads_input == b.reads_input and a.writes_output == b.writes_output and
        a.allocates_text == b.allocates_text and a.may_trap == b.may_trap;
}

/// Structurally verifies an ICIR program (overview §6). An empty
/// diagnostic list means the graph is well-formed; it is necessary
/// before optimization and never sufficient evidence of semantic
/// equivalence (that is the interpreter differential corpus).
pub fn verifyProgram(allocator: Allocator, program: *const IcirProgram) !VerifyResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var diagnostics: std.ArrayList(VerifyDiagnostic) = .empty;
    errdefer diagnostics.deinit(allocator);

    // Recompute summaries from the instructions themselves (call
    // effects follow the callee summaries), then compare every stored
    // annotation against them.
    var mutable_program = program.*;
    const summaries = try arena_alloc.alloc(FuncEffects, program.functions.len + 1);
    for (summaries) |*summary| summary.* = .{ .reads_input = false, .writes_output = false, .allocates_text = false, .may_trap = false, .may_not_terminate = false };
    var changed = true;
    var guard: usize = 0;
    while (changed and guard < 10000) : (guard += 1) {
        changed = false;
        for (program.functions, 0..) |*func, index| {
            const computed = try computeFuncEffects(arena_alloc, func, summaries, program);
            if (!effectsEqualFunc(computed, summaries[index])) {
                summaries[index] = computed;
                changed = true;
            }
        }
        const entry_computed = try computeFuncEffects(arena_alloc, &program.entry, summaries, program);
        if (!effectsEqualFunc(entry_computed, summaries[summaries.len - 1])) {
            summaries[summaries.len - 1] = entry_computed;
            changed = true;
        }
    }
    _ = &mutable_program;

    var verifier = Verifier{
        .gpa = allocator,
        .arena = arena_alloc,
        .diagnostics = &diagnostics,
        .program = program,
        .summaries = summaries,
    };

    for (program.functions, 0..) |*func, index| {
        try verifier.verifyFunc(func, index);
    }
    try verifier.verifyFunc(&program.entry, program.functions.len);

    arena.deinit();
    return .{ .diagnostics = diagnostics };
}

// ---------------------------------------------------------------------------
// Tests: lowering shape and determinism, verifier acceptance on the §13
// corpus, and one corruption per invariant.

const CheckedUnit = struct {
    lexed: source.LexResult,
    parsed: syntax.ParseResult,
    checked: check.CheckResult,

    fn deinit(self: *CheckedUnit) void {
        self.checked.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

const LoweredUnit = struct { unit: CheckedUnit, lowered: IcirProgram };

fn lowerSource(src: []const u8) !LoweredUnit {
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
    errdefer {
        var copy = checked;
        copy.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 0), checked.diagnostics.items.len);
    const lowered = try lowerProgram(std.testing.allocator, &checked.hir.?);
    return .{
        .unit = .{ .lexed = lexed, .parsed = parsed, .checked = checked },
        .lowered = lowered,
    };
}

fn expectVerifies(src: []const u8) !LoweredUnit {
    var outcome = try lowerSource(src);
    var result = try verifyProgram(std.testing.allocator, &outcome.lowered);
    defer result.deinit(std.testing.allocator);
    if (!result.ok()) {
        for (result.diagnostics.items) |diag| {
            std.debug.print("unexpected verify diagnostic {s} in {s}: {s}\n", .{ diag.code.asStr(), diag.function_name, diag.message });
        }
        outcome.unit.deinit();
        outcome.lowered.deinit();
        return error.TestUnexpectedResult;
    }
    return outcome;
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

fn lowerAndVerify(src: []const u8) !void {
    var outcome = try expectVerifies(src);
    outcome.unit.deinit();
    outcome.lowered.deinit();
}

test "§13.1 hello lowers and verifies" {
    try lowerAndVerify(hello_src);
}

test "§13.2 repeat loop lowers and verifies" {
    try lowerAndVerify(loop_src);
}

test "§13.3 conditionals lower and verify" {
    try lowerAndVerify(cond_src);
}

test "§13.4 fib lowers and verifies" {
    try lowerAndVerify(fib_src);
}

test "§13.5 while/break lowers and verifies" {
    try lowerAndVerify(while_src);
}

test "§13.6 input lowers and verifies" {
    try lowerAndVerify(input_src);
}

test "lowering shape: hello entry block, terminator, and effects" {
    var outcome = try expectVerifies(hello_src);
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    const entry = outcome.lowered.entry;
    try std.testing.expectEqual(@as(usize, 0), outcome.lowered.functions.len);
    try std.testing.expectEqual(@as(usize, 1), entry.blocks.len);
    try std.testing.expectEqual(@as(usize, 4), entry.blocks[0].instrs.len);
    try std.testing.expect(entry.blocks[0].instrs[0].kind == .charge_steps);
    try std.testing.expect(entry.blocks[0].instrs[1].kind == .charge_steps);
    try std.testing.expect(entry.blocks[0].instrs[2].kind == .text_literal);
    try std.testing.expect(entry.blocks[0].instrs[3].kind == .say);
    try std.testing.expect(entry.blocks[0].instrs[3].effects.writes_output);
    try std.testing.expect(entry.blocks[0].terminator == .ret);
    try std.testing.expect(entry.effects.writes_output);
    try std.testing.expect(!entry.effects.may_trap);
}

test "lowering: fib has a recursive call, spans survive, determinism holds" {
    var outcome = try expectVerifies(fib_src);
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    const program = &outcome.lowered;
    try std.testing.expectEqual(@as(usize, 1), program.functions.len);
    const fib = program.functions[0];
    try std.testing.expectEqual(@as(usize, 1), fib.params.len);
    var found_call = false;
    var found_trap_span_line4 = false;
    for (fib.blocks) |*block| {
        for (block.instrs) |*instr| {
            if (instr.kind == .call and instr.kind.call.function == 0) found_call = true;
            if (instr.kind == .binary and instr.span.line == 4) found_trap_span_line4 = true;
        }
    }
    try std.testing.expect(found_call);
    try std.testing.expect(found_trap_span_line4);

    // Determinism: lowering the same HIR twice yields identical shape.
    var again = try lowerProgram(std.testing.allocator, &outcome.unit.checked.hir.?);
    defer again.deinit();
    try std.testing.expectEqual(program.functions.len, again.functions.len);
    try std.testing.expectEqual(program.entry.blocks.len, again.entry.blocks.len);
    try std.testing.expectEqual(fib.blocks.len, again.functions[0].blocks.len);
    try std.testing.expectEqual(fib.regs.len, again.functions[0].regs.len);
    for (fib.blocks, again.functions[0].blocks) |*a, *b| {
        try std.testing.expectEqual(a.instrs.len, b.instrs.len);
        try std.testing.expectEqual(a.terminator, b.terminator);
    }
}

test "lowering: short-circuit and/or become branches with a merge slot" {
    var outcome = try expectVerifies(
        "define t returning boolean:\n    return true\n" ++
            "say t() and t()\n" ++
            "say t() or t()\n",
    );
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    var branch_blocks: usize = 0;
    for (outcome.lowered.entry.blocks) |*block| {
        if (block.terminator == .branch) branch_blocks += 1;
    }
    try std.testing.expect(branch_blocks >= 2);
}

fn expectVerifyCode(outcome: *IcirProgram, code: VerifyCode) !void {
    var result = try verifyProgram(std.testing.allocator, outcome);
    defer result.deinit(std.testing.allocator);
    for (result.diagnostics.items) |diag| {
        if (diag.code == code) return;
    }
    std.debug.print("expected verify diagnostic {s}, got {d}\n", .{ code.asStr(), result.diagnostics.items.len });
    return error.TestUnexpectedResult;
}

test "verifier rejects corrupted graphs, one per invariant" {
    // Undefined register: point the say operand at a nonexistent register.
    {
        var outcome = try lowerSource(hello_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        outcome.lowered.entry.blocks[0].instrs[3].kind.say.value = 9999;
        try expectVerifyCode(&outcome.lowered, .invalid_register);
    }
    // Duplicate temp definition: point the binary result at the first
    // literal's register so that temporary is defined twice.
    {
        var outcome = try lowerSource("say 1 + 2\n");
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        // instrs: charge(say), charge(binary), charge(lit1), lit1,
        // charge(lit2), lit2, binary, say — point binary dst at lit1 dst.
        const binary_dst = outcome.lowered.entry.blocks[0].instrs[6].kind.binary.dst;
        const lit_dst = outcome.lowered.entry.blocks[0].instrs[3].kind.integer_literal.dst;
        _ = binary_dst;
        outcome.lowered.entry.blocks[0].instrs[6].kind.binary.dst = lit_dst;
        try expectVerifyCode(&outcome.lowered, .duplicate_definition);
    }
    // Invalid block target:
    {
        var outcome = try lowerSource(hello_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        outcome.lowered.entry.blocks[0].terminator = .{ .jump = .{ .target = 9999 } };
        try expectVerifyCode(&outcome.lowered, .invalid_block_target);
    }
    // Effect annotation mismatch: clear the say write effect.
    {
        var outcome = try lowerSource(hello_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        outcome.lowered.entry.blocks[0].instrs[3].effects.writes_output = false;
        try expectVerifyCode(&outcome.lowered, .effect_annotation_mismatch);
    }
    // Summary inconsistency: flip the entry summary.
    {
        var outcome = try lowerSource(hello_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        outcome.lowered.entry.effects.writes_output = false;
        try expectVerifyCode(&outcome.lowered, .summary_inconsistent);
    }
    // Missing span on a trapping operation:
    {
        var outcome = try lowerSource("say 1 + 2\n");
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        outcome.lowered.entry.blocks[0].instrs[6].span = zero_span;
        try expectVerifyCode(&outcome.lowered, .missing_span);
    }
    // Type mismatch: corrupt a register's type.
    {
        var outcome = try lowerSource("say 1 + 2\n");
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        // regs: lit1 temp, lit2 temp, binary temp — flip lit1 to boolean.
        outcome.lowered.entry.regs[0].ty = .boolean;
        try expectVerifyCode(&outcome.lowered, .type_mismatch);
    }
    // Loop structure: turn the while header branch into a jump.
    {
        var outcome = try lowerSource(while_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        var corrupted = false;
        for (outcome.lowered.entry.blocks) |*block| {
            if (block.terminator == .branch) {
                const then_target = block.terminator.branch.then_block;
                block.terminator = .{ .jump = .{ .target = then_target } };
                corrupted = true;
                break;
            }
        }
        try std.testing.expect(corrupted);
        try expectVerifyCode(&outcome.lowered, .loop_structure_invalid);
    }
}

test "repeat lowering emits an explicit non-negative check" {
    var outcome = try expectVerifies(loop_src);
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    var found_check = false;
    for (outcome.lowered.entry.blocks) |*block| {
        for (block.instrs) |*instr| {
            if (instr.kind == .check_non_negative) found_check = true;
        }
    }
    try std.testing.expect(found_check);
}

fn totalCharges(func: *const IcirFunc) usize {
    var total: usize = 0;
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            if (instr.kind == .charge_steps) total += instr.kind.charge_steps.amount;
        }
    }
    return total;
}

test "charge instructions reproduce §8.4 worked-example step totals" {
    // Straight-line programs: every charge executes exactly once, so
    // the static total must equal the interpreter's step count.
    {
        var outcome = try expectVerifies(hello_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        try std.testing.expectEqual(@as(usize, 2), totalCharges(&outcome.lowered.entry));
    }
    {
        var outcome = try expectVerifies(
            "mutable count be 40\nset count to count + 2\nsay count\n",
        );
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        try std.testing.expectEqual(@as(usize, 8), totalCharges(&outcome.lowered.entry));
    }
    {
        var outcome = try expectVerifies(input_src);
        defer outcome.unit.deinit();
        defer outcome.lowered.deinit();
        try std.testing.expectEqual(@as(usize, 8), totalCharges(&outcome.lowered.entry));
    }
}

test "verifier rejects a zero charge amount" {
    var outcome = try lowerSource(hello_src);
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    outcome.lowered.entry.blocks[0].instrs[0].kind.charge_steps.amount = 0;
    try expectVerifyCode(&outcome.lowered, .type_mismatch);
}

test "verifier: self-referential operand is an undefined register" {
    var outcome = try lowerSource("say 1 + 2\n");
    defer outcome.unit.deinit();
    defer outcome.lowered.deinit();
    // instrs: charge(say), charge(binary), charge(lit1), lit1,
    // charge(lit2), lit2, binary, say — point binary's left operand
    // at the binary's own destination, so it is used before any
    // definition on every path.
    const binary = &outcome.lowered.entry.blocks[0].instrs[6].kind.binary;
    binary.left = binary.dst;
    try expectVerifyCode(&outcome.lowered, .undefined_register);
}
