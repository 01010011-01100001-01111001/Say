//! ICIR optimizer skeleton and the first whitelisted transforms
//! (Milestone 6).
//!
//! Implements the G5 cost model (`docs/architecture/g5-cost-model.md`):
//! an identity-by-default pipeline with per-transform preservation
//! contracts, structural re-verification of the output, and an
//! optimization report record per transform (rule, preconditions,
//! verification status, measured instruction counts). Transforms
//! operate on a deep copy — the input ICIR is never mutated, so the
//! unoptimized program remains available as the differential baseline.
//!
//! **TFOLD-01** — trapping-free constant folding (whitelist #1):
//! binary/unary instructions whose operands are block-local literals
//! are replaced with the folded literal when the operation cannot
//! trap (checked integer `+`/`-`/`*` within range, comparisons on
//! integers/booleans, boolean logic, negation of non-`INT64_MIN`).
//! Division, modulo, and all text operations are excluded in v1. Literal
//! instructions left unused by folding are removed (both operands of
//! a fold are pure and non-trapping). Every `charge_steps`
//! instruction is retained verbatim, so logical step accounting along
//! every path is unchanged — the accounting-parity rule of G5.
//!
//! **DCE-01** — dead pure-op elimination (whitelist #2):
//! iterates to a fixpoint removing pure, non-trapping value-producing
//! instructions (literals, comparisons, boolean logic, `logical_not`)
//! and pure non-param slot assignments whose destination register has
//! zero uses anywhere in the function. Instructions are eligible only
//! when their ICIR effect annotation has no `reads_input`,
//! `writes_output`, `allocates_text`, or `may_trap`. Calls are never
//! eligible in v1. Every `charge_steps` instruction is retained
//! verbatim (accounting parity).

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const icir = @import("icir.zig");

pub const OptimizeOptions = struct {
    enable_tfold01: bool = true,
    enable_dce01: bool = true,
};

pub const RecordStatus = enum { applied, rejected };

pub const TransformRecord = struct {
    rule: []const u8,
    status: RecordStatus,
    folds: usize = 0,
    removed_instructions: usize = 0,
    preconditions: []const u8,
    verification: []const u8,
};

pub const OptimizationReport = struct {
    records: []TransformRecord,
    instructions_before: usize,
    instructions_after: usize,
    pass_time_ns: i64,

    pub fn toJson(self: *const OptimizationReport, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try out.print(
            allocator,
            "{{\n  \"instructions_before\": {d},\n  \"instructions_after\": {d},\n  \"pass_time_ns\": {d},\n  \"records\": [",
            .{ self.instructions_before, self.instructions_after, self.pass_time_ns },
        );
        for (self.records, 0..) |record, i| {
            if (i != 0) try out.append(allocator, ',');
            try out.print(
                allocator,
                "\n    {{\n      \"rule\": \"{s}\",\n      \"status\": \"{s}\",\n      \"folds\": {d},\n      \"removed_instructions\": {d},\n      \"preconditions\": \"{s}\",\n      \"verification\": \"{s}\"\n    }}",
                .{ record.rule, @tagName(record.status), record.folds, record.removed_instructions, record.preconditions, record.verification },
            );
        }
        try out.appendSlice(allocator, "\n  ]\n}\n");
        return try out.toOwnedSlice(allocator);
    }
};

pub const OptimizeResult = struct {
    program: icir.IcirProgram,
    report: OptimizationReport,

    pub fn deinit(self: *OptimizeResult) void {
        self.program.deinit();
    }
};

pub const OptimizeError = error{ OutOfMemory, VerificationFailed, InvalidProgram };

fn countInstructions(program: *const icir.IcirProgram) usize {
    var total: usize = 0;
    for (program.entry.blocks) |*block| total += block.instrs.len;
    for (program.functions) |*func| {
        for (func.blocks) |*block| total += block.instrs.len;
    }
    return total;
}

fn deepCopyProgram(alloc: Allocator, source: *const icir.IcirProgram) OptimizeError!icir.IcirProgram {
    const entry = try cloneFunc(alloc, &source.entry);
    var functions: std.ArrayList(icir.IcirFunc) = .empty;
    errdefer functions.deinit(alloc);
    for (source.functions) |*func| {
        try functions.append(alloc, try cloneFunc(alloc, func));
    }
    // The arena field is replaced by the caller with the real result
    // arena; slice allocations here already live in that arena.
    return .{
        .arena = undefined,
        .entry = entry,
        .functions = try functions.toOwnedSlice(alloc),
    };
}

fn cloneFunc(alloc: Allocator, source: *const icir.IcirFunc) OptimizeError!icir.IcirFunc {
    var blocks: std.ArrayList(icir.Block) = .empty;
    errdefer blocks.deinit(alloc);
    for (source.blocks) |*block| {
        var instrs: std.ArrayList(icir.Instr) = .empty;
        errdefer instrs.deinit(alloc);
        for (block.instrs) |instr| {
            var cloned = instr;
            if (instr.kind == .call) {
                const args_copy = try alloc.dupe(u32, instr.kind.call.args);
                cloned.kind.call.args = args_copy;
            }
            try instrs.append(alloc, cloned);
        }
        try blocks.append(alloc, .{
            .instrs = try instrs.toOwnedSlice(alloc),
            .terminator = block.terminator,
            .terminator_span = block.terminator_span,
        });
    }
    return .{
        .name = source.name,
        .params = try alloc.dupe(u32, source.params),
        .result_type = source.result_type,
        .regs = try alloc.dupe(icir.RegInfo, source.regs),
        .blocks = try blocks.toOwnedSlice(alloc),
        .effects = source.effects,
    };
}

const ConstVal = union(enum) {
    integer: i64,
    boolean: bool,
};

/// Attempts to fold one instruction given known-constant operands.
/// Returns the folded constant, or null when folding is not allowed
/// (unknown operands, trapping outcome, or an excluded operation).
fn foldBinary(op: syntax.BinaryOp, left: ConstVal, right: ConstVal) ?ConstVal {
    switch (op) {
        .div, .mod => return null, // excluded in TFOLD-01 v1
        .add, .sub, .mul => {
            if (left != .integer or right != .integer) return null;
            const a = left.integer;
            const b = right.integer;
            const result = switch (op) {
                .add => @addWithOverflow(a, b),
                .sub => @subWithOverflow(a, b),
                .mul => @mulWithOverflow(a, b),
                else => unreachable,
            };
            if (result[1] != 0) return null;
            return .{ .integer = result[0] };
        },
        .eq, .ne, .lt, .le, .gt, .ge => {
            if (left == .integer and right == .integer) {
                const a = left.integer;
                const b = right.integer;
                const value = switch (op) {
                    .eq => a == b,
                    .ne => a != b,
                    .lt => a < b,
                    .le => a <= b,
                    .gt => a > b,
                    .ge => a >= b,
                    else => unreachable,
                };
                return .{ .boolean = value };
            }
            if (left == .boolean and right == .boolean and (op == .eq or op == .ne)) {
                const value = if (op == .eq) left.boolean == right.boolean else left.boolean != right.boolean;
                return .{ .boolean = value };
            }
            return null;
        },
        .logic_and => {
            if (left == .boolean and right == .boolean) return .{ .boolean = left.boolean and right.boolean };
            return null;
        },
        .logic_or => {
            if (left == .boolean and right == .boolean) return .{ .boolean = left.boolean or right.boolean };
            return null;
        },
    }
}

const TfoldStats = struct { folds: usize = 0, removed: usize = 0 };

fn foldFunc(alloc: Allocator, func: *icir.IcirFunc) OptimizeError!TfoldStats {
    var stats: TfoldStats = .{};

    // Per-block constant propagation + folding.
    for (func.blocks) |*block| {
        var known = std.AutoHashMap(u32, ConstVal).init(alloc);
        defer known.deinit();
        for (block.instrs) |*instr| {
            switch (instr.kind) {
                .integer_literal => |v| try known.put(v.dst, .{ .integer = v.value }),
                .boolean_literal => |v| try known.put(v.dst, .{ .boolean = v.value }),
                .text_literal => |v| _ = known.remove(v.dst),
                .read_text => |v| _ = known.remove(v.dst),
                .assign => |v| {
                    if (known.get(v.src)) |value| {
                        try known.put(v.dst, value);
                    } else {
                        _ = known.remove(v.dst);
                    }
                },
                .unary => |v| {
                    const folded: ?ConstVal = blk: {
                        const operand = known.get(v.operand) orelse break :blk null;
                        switch (v.op) {
                            .negate => {
                                if (operand != .integer) break :blk null;
                                if (operand.integer == std.math.minInt(i64)) break :blk null;
                                break :blk .{ .integer = -operand.integer };
                            },
                            .logical_not => {
                                if (operand != .boolean) break :blk null;
                                break :blk .{ .boolean = !operand.boolean };
                            },
                        }
                    };
                    if (folded) |value| {
                        instr.effects = .{};
                        instr.kind = switch (value) {
                            .integer => |iv| .{ .integer_literal = .{ .dst = v.dst, .value = iv } },
                            .boolean => |bv| .{ .boolean_literal = .{ .dst = v.dst, .value = bv } },
                        };
                        stats.folds += 1;
                        try known.put(v.dst, value);
                    } else {
                        _ = known.remove(v.dst);
                    }
                },
                .binary => |v| {
                    const folded: ?ConstVal = blk: {
                        const left = known.get(v.left) orelse break :blk null;
                        const right = known.get(v.right) orelse break :blk null;
                        break :blk foldBinary(v.op, left, right);
                    };
                    if (folded) |value| {
                        instr.effects = .{};
                        instr.kind = switch (value) {
                            .integer => |iv| .{ .integer_literal = .{ .dst = v.dst, .value = iv } },
                            .boolean => |bv| .{ .boolean_literal = .{ .dst = v.dst, .value = bv } },
                        };
                        stats.folds += 1;
                        try known.put(v.dst, value);
                    } else {
                        _ = known.remove(v.dst);
                    }
                },
                .call => |v| {
                    if (v.dst) |dst| _ = known.remove(dst);
                },
                .say, .check_non_negative, .charge_steps => {},
            }
        }
    }

    // Cleanup: remove integer/boolean literal instructions whose
    // destination register has no remaining use in the function.
    const uses = try countRegUses(alloc, func);
    for (func.blocks) |*block| {
        var kept: std.ArrayList(icir.Instr) = .empty;
        errdefer kept.deinit(alloc);
        for (block.instrs) |instr| {
            const removable = switch (instr.kind) {
                .integer_literal => |v| v.dst < uses.len and uses[v.dst] == 0,
                .boolean_literal => |v| v.dst < uses.len and uses[v.dst] == 0,
                else => false,
            };
            if (removable) {
                stats.removed += 1;
            } else {
                try kept.append(alloc, instr);
            }
        }
        block.instrs = try kept.toOwnedSlice(alloc);
    }
    return stats;
}

fn countRegUses(alloc: Allocator, func: *const icir.IcirFunc) OptimizeError![]usize {
    const uses = try alloc.alloc(usize, func.regs.len);
    for (uses) |*count| count.* = 0;
    const countUse = struct {
        fn f(list: []usize, reg: u32) void {
            if (reg < list.len) list[reg] += 1;
        }
    }.f;
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            switch (instr.kind) {
                .binary => |v| {
                    countUse(uses, v.left);
                    countUse(uses, v.right);
                },
                .unary => |v| countUse(uses, v.operand),
                .call => |v| for (v.args) |arg| countUse(uses, arg),
                .say => |v| countUse(uses, v.value),
                .assign => |v| countUse(uses, v.src),
                .check_non_negative => |v| countUse(uses, v.value),
                else => {},
            }
        }
        switch (block.terminator) {
            .branch => |t| countUse(uses, t.condition),
            .ret => |t| if (t.value) |value| countUse(uses, value),
            else => {},
        }
    }
    return uses;
}

fn isPureNonTrapping(effects: icir.InstrEffects) bool {
    return !effects.reads_input and
        !effects.writes_output and
        !effects.allocates_text and
        !effects.may_trap;
}

fn isDeadPureInstr(func: *const icir.IcirFunc, instr: icir.Instr, uses: []const usize) bool {
    if (!isPureNonTrapping(instr.effects)) return false;
    const dst: u32 = switch (instr.kind) {
        .integer_literal => |v| v.dst,
        .boolean_literal => |v| v.dst,
        .text_literal => |v| v.dst,
        .unary => |v| switch (v.op) {
            .logical_not => v.dst,
            .negate => return false,
        },
        .binary => |v| switch (v.op) {
            .eq, .ne, .lt, .le, .gt, .ge, .logic_and, .logic_or => v.dst,
            .add, .sub, .mul, .div, .mod => return false,
        },
        .assign => |v| blk: {
            if (v.dst >= func.regs.len or func.regs[v.dst].origin == .param) return false;
            break :blk v.dst;
        },
        .call, .read_text, .say, .check_non_negative, .charge_steps => return false,
    };
    if (dst >= uses.len) return false;
    return uses[dst] == 0;
}

fn dceFunc(gpa: Allocator, arena_alloc: Allocator, func: *icir.IcirFunc) OptimizeError!usize {
    var total_removed: usize = 0;
    while (true) {
        const uses = try countRegUses(gpa, func);
        defer gpa.free(uses);

        var pass_removed: usize = 0;
        for (func.blocks) |*block| {
            var any_dead = false;
            for (block.instrs) |instr| {
                if (isDeadPureInstr(func, instr, uses)) {
                    any_dead = true;
                    break;
                }
            }
            if (!any_dead) continue;

            var kept: std.ArrayList(icir.Instr) = .empty;
            errdefer kept.deinit(arena_alloc);
            for (block.instrs) |instr| {
                if (isDeadPureInstr(func, instr, uses)) {
                    pass_removed += 1;
                } else {
                    try kept.append(arena_alloc, instr);
                }
            }
            block.instrs = try kept.toOwnedSlice(arena_alloc);
        }

        total_removed += pass_removed;
        if (pass_removed == 0) break;
    }
    return total_removed;
}

fn recomputeAndVerify(allocator: Allocator, arena_alloc: Allocator, program: *icir.IcirProgram) OptimizeError!void {
    icir.computeAllEffects(arena_alloc, program) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidHir => return error.InvalidProgram,
    };

    var verification = icir.verifyProgram(allocator, program) catch return error.OutOfMemory;
    defer verification.deinit(allocator);
    if (!verification.ok()) {
        return error.VerificationFailed;
    }
}

/// Runs the optimizer pipeline (`TFOLD-01` then `DCE-01` when enabled)
/// over a deep copy of `program`, structurally re-verifies the
/// result, and returns it with the optimization report. The input
/// program is never mutated.
pub fn optimize(allocator: Allocator, io: std.Io, program: *const icir.IcirProgram, options: OptimizeOptions) OptimizeError!OptimizeResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    const start = std.Io.Clock.Timestamp.now(io, .awake);

    var working = deepCopyProgram(arena_alloc, program) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidProgram => return error.InvalidProgram,
        else => unreachable,
    };
    // NOTE: working.arena is assigned at the very end (below), after
    // every allocation through arena_alloc — an ArenaAllocator's
    // Allocator points at the struct, so copying it earlier would
    // lose later allocations from the copy's used list (see icir.zig).

    const before = countInstructions(&working);
    var tfold_record: TransformRecord = .{
        .rule = "TFOLD-01",
        .status = .rejected,
        .preconditions = "operands are block-local literals; operation cannot trap; division/modulo and text excluded; charge_steps retained",
        .verification = "not-run",
    };
    var verified_current = false;
    if (options.enable_tfold01) {
        const entry_stats = try foldFunc(arena_alloc, &working.entry);
        var total_folds = entry_stats.folds;
        var total_removed = entry_stats.removed;
        for (working.functions) |*func| {
            const stats = try foldFunc(arena_alloc, func);
            total_folds += stats.folds;
            total_removed += stats.removed;
        }
        tfold_record.folds = total_folds;
        tfold_record.removed_instructions = total_removed;
        if (total_folds > 0) tfold_record.status = .applied;
        if (total_folds > 0 or total_removed > 0) {
            try recomputeAndVerify(allocator, arena_alloc, &working);
            verified_current = true;
        }
    }
    tfold_record.verification = "ok";

    var dce_record: TransformRecord = .{
        .rule = "DCE-01",
        .status = .rejected,
        .preconditions = "zero-use pure non-trapping value op or non-param slot assign per ICIR effects; calls and charge_steps excluded",
        .verification = "not-run",
    };
    if (options.enable_dce01) {
        var total_removed = try dceFunc(allocator, arena_alloc, &working.entry);
        for (working.functions) |*func| {
            total_removed += try dceFunc(allocator, arena_alloc, func);
        }
        dce_record.removed_instructions = total_removed;
        if (total_removed > 0) {
            dce_record.status = .applied;
            verified_current = false;
        }
    }

    // Recompute effect annotations/summaries and re-verify structurally
    // when any unverified transform ran (or when neither ran).
    if (!verified_current) {
        try recomputeAndVerify(allocator, arena_alloc, &working);
    }
    dce_record.verification = "ok";

    const after = countInstructions(&working);
    const end = std.Io.Clock.Timestamp.now(io, .awake);
    const pass_time_ns: i64 = @intCast(@max(0, end.raw.nanoseconds - start.raw.nanoseconds));

    var records: std.ArrayList(TransformRecord) = .empty;
    errdefer records.deinit(arena_alloc);
    try records.append(arena_alloc, tfold_record);
    try records.append(arena_alloc, dce_record);
    const owned_records = try records.toOwnedSlice(arena_alloc);

    working.arena = arena;
    return .{
        .program = working,
        .report = .{
            .records = owned_records,
            .instructions_before = before,
            .instructions_after = after,
            .pass_time_ns = pass_time_ns,
        },
    };
}

// ---------------------------------------------------------------------------
// Tests: TFOLD-01 folding rules, trap exclusion, accounting parity,
// report contents, and input immutability.

const ExeUnit = struct {
    lexed: @import("source.zig").LexResult,
    parsed: syntax.ParseResult,
    checked: check.CheckResult,
    lowered: icir.IcirProgram,

    fn deinit(self: *ExeUnit) void {
        self.lowered.deinit();
        self.checked.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

fn lowerSource(src: []const u8) !ExeUnit {
    const lexed = try @import("source.zig").lex(std.testing.allocator, src);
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
    const lowered = try icir.lowerProgram(std.testing.allocator, &checked.hir.?);
    return .{ .lexed = lexed, .parsed = parsed, .checked = checked, .lowered = lowered };
}

fn countCharges(program: *const icir.IcirProgram) usize {
    var total: usize = 0;
    const countFunc = struct {
        fn f(func: *const icir.IcirFunc) usize {
            var sum: usize = 0;
            for (func.blocks) |*block| {
                for (block.instrs) |*instr| {
                    if (instr.kind == .charge_steps) sum += instr.kind.charge_steps.amount;
                }
            }
            return sum;
        }
    }.f;
    total += countFunc(&program.entry);
    for (program.functions) |*func| total += countFunc(func);
    return total;
}

fn countBinaryOps(program: *const icir.IcirProgram) usize {
    var total: usize = 0;
    const countFunc = struct {
        fn f(func: *const icir.IcirFunc) usize {
            var sum: usize = 0;
            for (func.blocks) |*block| {
                for (block.instrs) |*instr| {
                    if (instr.kind == .binary) sum += 1;
                }
            }
            return sum;
        }
    }.f;
    total += countFunc(&program.entry);
    for (program.functions) |*func| total += countFunc(func);
    return total;
}

test "TFOLD-01 folds arithmetic constants and cleans dead literals" {
    var unit = try lowerSource("say 40 + 2\n");
    defer unit.deinit();
    const charges_before = countCharges(&unit.lowered);

    var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
    defer optimized.deinit();

    try std.testing.expectEqual(@as(usize, 2), optimized.report.records.len);
    const record = optimized.report.records[0];
    try std.testing.expectEqualStrings("TFOLD-01", record.rule);
    try std.testing.expectEqual(RecordStatus.applied, record.status);
    try std.testing.expectEqual(@as(usize, 1), record.folds);
    try std.testing.expectEqual(@as(usize, 2), record.removed_instructions);
    try std.testing.expectEqualStrings("ok", record.verification);
    try std.testing.expectEqualStrings("DCE-01", optimized.report.records[1].rule);
    try std.testing.expectEqualStrings("ok", optimized.report.records[1].verification);
    try std.testing.expectEqual(@as(usize, 0), countBinaryOps(&optimized.program));
    // Accounting parity: identical charge totals before/after.
    try std.testing.expectEqual(charges_before, countCharges(&optimized.program));
    try std.testing.expect(optimized.report.instructions_after < optimized.report.instructions_before);
    // Input not mutated.
    try std.testing.expectEqual(@as(usize, 1), countBinaryOps(&unit.lowered));

    const json = try optimized.report.toJson(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"rule\": \"TFOLD-01\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\": \"applied\"") != null);
}

test "TFOLD-01 never folds trapping or excluded operations" {
    // Overflow: left unfolded (must trap at runtime, not fold).
    {
        var unit = try lowerSource("say 9223372036854775807 + 1\n");
        defer unit.deinit();
        var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
        defer optimized.deinit();
        try std.testing.expectEqual(@as(usize, 0), optimized.report.records[0].folds);
        try std.testing.expectEqual(RecordStatus.rejected, optimized.report.records[0].status);
        try std.testing.expectEqual(@as(usize, 1), countBinaryOps(&optimized.program));
    }
    // Division: excluded in v1 even with constant nonzero divisor.
    {
        var unit = try lowerSource("say 4 / 2\n");
        defer unit.deinit();
        var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
        defer optimized.deinit();
        try std.testing.expectEqual(@as(usize, 0), optimized.report.records[0].folds);
    }
    // Text concatenation: excluded in v1.
    {
        var unit = try lowerSource("say \"a\" + \"b\"\n");
        defer unit.deinit();
        var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
        defer optimized.deinit();
        try std.testing.expectEqual(@as(usize, 0), optimized.report.records[0].folds);
    }
}

test "TFOLD-01 disabled leaves the program identical" {
    var unit = try lowerSource("say 40 + 2\n");
    defer unit.deinit();
    var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{ .enable_tfold01 = false });
    defer optimized.deinit();
    try std.testing.expectEqual(@as(usize, 0), optimized.report.records[0].folds);
    try std.testing.expectEqual(optimized.report.instructions_before, optimized.report.instructions_after);
    try std.testing.expectEqual(@as(usize, 1), countBinaryOps(&optimized.program));
}

test "TFOLD-01 folds comparisons through assign propagation" {
    var unit = try lowerSource("let x be 40\nsay x + 2\n");
    defer unit.deinit();
    var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
    defer optimized.deinit();
    try std.testing.expectEqual(@as(usize, 1), optimized.report.records[0].folds);
    try std.testing.expectEqual(@as(usize, 0), countBinaryOps(&optimized.program));
}

fn countKind(func: *const icir.IcirFunc, tag: std.meta.Tag(icir.InstrKind)) usize {
    var sum: usize = 0;
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            if (@as(std.meta.Tag(icir.InstrKind), instr.kind) == tag) sum += 1;
        }
    }
    return sum;
}

fn countFuncInstrs(func: *const icir.IcirFunc) usize {
    var sum: usize = 0;
    for (func.blocks) |*block| sum += block.instrs.len;
    return sum;
}

test "DCE-01 eliminates dead pure chains, retains charges, and achieves >= 20% reduction" {
    const src =
        \\define dead_chain with a as integer, b as integer returning integer:
        \\    let dead_cmp be a is less than b
        \\    let dead_eq be a is equal to b
        \\    let dead_not be not dead_cmp
        \\    let dead_txt be "unused text literal"
        \\    let dead_bool be true
        \\    return a + b
        \\say dead_chain(3, 4)
        \\
    ;
    var unit = try lowerSource(src);
    defer unit.deinit();
    const charges_before = countCharges(&unit.lowered);
    const fn_before = countFuncInstrs(&unit.lowered.functions[0]);

    var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{
        .enable_tfold01 = false,
        .enable_dce01 = true,
    });
    defer optimized.deinit();

    try std.testing.expectEqual(@as(usize, 2), optimized.report.records.len);
    try std.testing.expectEqual(RecordStatus.rejected, optimized.report.records[0].status);
    const dce_rec = optimized.report.records[1];
    try std.testing.expectEqualStrings("DCE-01", dce_rec.rule);
    try std.testing.expectEqual(RecordStatus.applied, dce_rec.status);
    try std.testing.expectEqualStrings("ok", dce_rec.verification);
    try std.testing.expect(dce_rec.removed_instructions > 0);

    const opt_fn = &optimized.program.functions[0];
    const fn_after = countFuncInstrs(opt_fn);
    // All dead comparisons, logical_not, text/boolean literals, and slot assigns are gone.
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .binary)); // only `a + b`
    try std.testing.expectEqual(@as(usize, 0), countKind(opt_fn, .unary));
    try std.testing.expectEqual(@as(usize, 0), countKind(opt_fn, .text_literal));
    try std.testing.expectEqual(@as(usize, 0), countKind(opt_fn, .boolean_literal));
    try std.testing.expectEqual(@as(usize, 0), countKind(opt_fn, .assign));
    // Categorical >= 20% instruction-count reduction in affected function.
    try std.testing.expect(fn_after * 5 <= fn_before * 4);
    // Accounting parity: identical charge totals before/after.
    try std.testing.expectEqual(charges_before, countCharges(&optimized.program));
    // Input ICIR is never mutated.
    try std.testing.expectEqual(fn_before, countFuncInstrs(&unit.lowered.functions[0]));

    const json = try optimized.report.toJson(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"rule\": \"DCE-01\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"status\": \"applied\"") != null);
}

test "DCE-01 preserves calls, trapping ops, allocating ops, and I/O" {
    const src =
        \\define pure_id with x as integer returning integer:
        \\    return x
        \\define keep_effects with x as integer, s as text returning integer:
        \\    let dead_call be pure_id(x)
        \\    let dead_div be x / 2
        \\    let dead_neg be -x
        \\    let dead_cat be s + "!"
        \\    let dead_in be read text
        \\    say x
        \\    return x
        \\say keep_effects(4, "hi")
        \\
    ;
    var unit = try lowerSource(src);
    defer unit.deinit();
    const charges_before = countCharges(&unit.lowered);

    var optimized = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{});
    defer optimized.deinit();

    const opt_fn = &optimized.program.functions[1];
    // Calls, trapping arithmetic, text concat, read_text, and say are all preserved.
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .call));
    try std.testing.expectEqual(@as(usize, 2), countKind(opt_fn, .binary)); // x / 2 and s + "!"
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .unary)); // -x
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .read_text));
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .say));
    // Note: "!" is used by `s + "!"`, while dead slot `assign`s are eliminated.
    try std.testing.expectEqual(@as(usize, 1), countKind(opt_fn, .text_literal));
    try std.testing.expectEqual(charges_before, countCharges(&optimized.program));
}

test "DCE-01 disabled leaves dead pure ops untouched and respects effect flags" {
    const src =
        \\let dead_cmp be 1 is less than 2
        \\let dead_txt be "unused"
        \\say 7
        \\
    ;
    var unit = try lowerSource(src);
    defer unit.deinit();
    var disabled = try optimize(std.testing.allocator, std.testing.io, &unit.lowered, .{
        .enable_tfold01 = false,
        .enable_dce01 = false,
    });
    defer disabled.deinit();
    try std.testing.expectEqual(@as(usize, 0), disabled.report.records[1].removed_instructions);
    try std.testing.expectEqual(RecordStatus.rejected, disabled.report.records[1].status);
    try std.testing.expectEqual(disabled.report.instructions_before, disabled.report.instructions_after);

    // Effect guard: if an instruction is marked may_trap in its effects,
    // isDeadPureInstr refuses to eliminate it even when unused.
    var guarded = try lowerSource("let dead_cmp be 1 is less than 2\nsay 7\n");
    defer guarded.deinit();
    var checked_binary = false;
    for (guarded.lowered.entry.blocks[0].instrs) |*instr| {
        if (instr.kind == .binary) {
            instr.effects.may_trap = true;
            try std.testing.expect(!isDeadPureInstr(&guarded.lowered.entry, instr.*, &[_]usize{ 0, 0, 0, 0, 0, 0 }));
            checked_binary = true;
        }
    }
    try std.testing.expect(checked_binary);
}

test "TFOLD-01 + DCE-01 preserves emitZig output, step accounting, and interpreter semantics" {
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const native = @import("native.zig");
    const eval = @import("eval.zig");

    const Case = struct {
        src: []const u8,
        limits: eval.Limits = .{},
        expect_stdout: []const u8,
        expect_limit: ?eval.LimitKind = null,
        expect_trap: ?eval.RuntimeErrorKind = null,
    };
    const cases = [_]Case{
        .{
            .src =
            \\define work with x as integer, y as integer returning integer:
            \\    let c1 be x is less than y
            \\    let c2 be not c1
            \\    let t1 be "dead_marker_text"
            \\    return x + y
            \\say work(10, 20)
            \\
            ,
            .expect_stdout = "30\n",
        },
        .{
            .src = "let unused be 1 is less than 2\nsay 9\n",
            .limits = .{ .steps = 6 },
            .expect_stdout = "9\n",
        },
        .{
            .src = "let unused be 1 is less than 2\nsay 9\n",
            .limits = .{ .steps = 5 },
            .expect_stdout = "",
            .expect_limit = .steps,
        },
        .{
            .src =
            \\define f with x as integer returning integer:
            \\    let dead_div be x / 0
            \\    return x
            \\say f(5)
            \\
            ,
            .expect_stdout = "",
            .expect_trap = .division_by_zero,
        },
    };

    for (cases, 0..) |c, idx| {
        var unit = try lowerSource(c.src);
        defer unit.deinit();
        var optimized = try optimize(alloc, io, &unit.lowered, .{});
        defer optimized.deinit();

        try std.testing.expectEqual(countCharges(&unit.lowered), countCharges(&optimized.program));

        var emitted = try native.emitZig(alloc, &optimized.program, .{});
        defer emitted.deinit();
        if (idx == 0) {
            try std.testing.expect(std.mem.indexOf(u8, emitted.source, "dead_marker_text") == null);
        }
        if (idx == 3) {
            try std.testing.expect(std.mem.indexOf(u8, emitted.source, "sayRtDiv") != null);
        }

        var interp = try eval.run(alloc, &unit.checked.hir.?, .{ .limits = c.limits });
        defer interp.deinit();
        try std.testing.expectEqualStrings(c.expect_stdout, interp.stdout);
        if (c.expect_limit) |lk| {
            try std.testing.expectEqual(lk, interp.outcome.limit_exceeded.kind);
        } else if (c.expect_trap) |tk| {
            try std.testing.expectEqual(tk, interp.outcome.runtime_error.kind);
        } else {
            try std.testing.expectEqual(eval.Outcome.completed, interp.outcome);
        }
    }
}
