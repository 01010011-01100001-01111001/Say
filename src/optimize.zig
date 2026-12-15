//! ICIR optimizer skeleton and the first whitelisted transform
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
//! integers, boolean logic, negation of non-`INT64_MIN`). Division,
//! modulo, and all text operations are excluded in v1. Literal
//! instructions left unused by folding are removed (both operands of
//! a fold are pure and non-trapping). Every `charge_steps`
//! instruction is retained verbatim, so logical step accounting along
//! every path is unchanged — the accounting-parity rule of G5.

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const icir = @import("icir.zig");

pub const OptimizeOptions = struct {
    enable_tfold01: bool = true,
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
    for (func.blocks) |*block| {
        var kept: std.ArrayList(icir.Instr) = .empty;
        errdefer kept.deinit(alloc);
        for (block.instrs) |instr| {
            const removable = switch (instr.kind) {
                .integer_literal => |v| uses[v.dst] == 0,
                .boolean_literal => |v| uses[v.dst] == 0,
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

/// Runs the optimizer pipeline (currently: TFOLD-01 when enabled)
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
    var record: TransformRecord = .{
        .rule = "TFOLD-01",
        .status = .rejected,
        .preconditions = "operands are block-local literals; operation cannot trap; division/modulo and text excluded; charge_steps retained",
        .verification = "not-run",
    };
    if (options.enable_tfold01) {
        const entry_stats = try foldFunc(arena_alloc, &working.entry);
        var total_folds = entry_stats.folds;
        var total_removed = entry_stats.removed;
        for (working.functions) |*func| {
            const stats = try foldFunc(arena_alloc, func);
            total_folds += stats.folds;
            total_removed += stats.removed;
        }
        record.folds = total_folds;
        record.removed_instructions = total_removed;
        if (total_folds > 0) record.status = .applied;
    }

    // Recompute effect annotations/summaries after folding so stored
    // effects match the transformed instructions.
    icir.computeAllEffects(arena_alloc, &working) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidHir => return error.InvalidProgram,
    };

    var verification = icir.verifyProgram(allocator, &working) catch return error.OutOfMemory;
    defer verification.deinit(allocator);
    if (!verification.ok()) {
        return error.VerificationFailed;
    }
    record.verification = "ok";

    const after = countInstructions(&working);
    const end = std.Io.Clock.Timestamp.now(io, .awake);
    const pass_time_ns: i64 = @intCast(@max(0, end.raw.nanoseconds - start.raw.nanoseconds));

    var records: std.ArrayList(TransformRecord) = .empty;
    errdefer records.deinit(arena_alloc);
    try records.append(arena_alloc, record);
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

    try std.testing.expectEqual(@as(usize, 1), optimized.report.records.len);
    const record = optimized.report.records[0];
    try std.testing.expectEqualStrings("TFOLD-01", record.rule);
    try std.testing.expectEqual(RecordStatus.applied, record.status);
    try std.testing.expectEqual(@as(usize, 1), record.folds);
    try std.testing.expectEqual(@as(usize, 2), record.removed_instructions);
    try std.testing.expectEqualStrings("ok", record.verification);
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
