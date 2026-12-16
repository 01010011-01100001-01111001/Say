//! Native backend: ICIR → generated Zig source (Milestone 5).
//!
//! Implements the G4 decision (`docs/architecture/g4-backend-decision.md`)
//! for the emitter and runtime helpers:
//! - One self-contained `.zig` file per program (runtime helpers as
//!   private declarations in the same file).
//! - Position-based mangling only: user identifiers are never emitted
//!   (`sayFn<index>`, `r<id>`, `sayArg<index>`, `sayRt*` namespace).
//! - Each SAY function is a state-machine dispatch loop over its ICIR
//!   blocks; entry is `sayRtEntry`. Deterministic emission in ICIR
//!   order with no timestamps, paths, or hash iteration.
//! - Checked helpers use explicit overflow builtins valid in every
//!   optimization mode (`@addWithOverflow`, `@subWithOverflow`,
//!   `@mulWithOverflow`, explicit zero and `INT64_MIN / -1` guards,
//!   negation guard, `% -1 == 0` special case).
//! - Logical step charges come from the ICIR `charge_steps`
//!   instructions; call depth, input/text/output byte counters are
//!   checked at the same points as the interpreter (§8.3).
//! - Per-process arena freed via `defer` on every exit path; buffered
//!   stdout (4 KiB) flushed on every exit path, sized stdin reads.
//! - Interim exit contract: 0 completed/stop, 3 runtime trap (stderr =
//!   exact spec kind), 4 limit exceeded (stderr = exact limit kind).
//!
//! Sandboxed compiler invocation and the differential harness are the
//! following M5 slices; this module only emits and compiles nothing.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const icir = @import("icir.zig");

/// Logical limits embedded in the generated program. Defaults match
/// `eval.default_limits` (the confirmed §10 profile); hosts may lower,
/// raise, or pass all-null limits for an unbounded run.
pub const NativeLimits = struct {
    steps: ?u64 = 1_000_000,
    call_depth: ?u32 = 1024,
    input_bytes: ?u64 = 1024 * 1024,
    text_bytes: ?u64 = 16 * 1024 * 1024,
    output_bytes: ?u64 = 1024 * 1024,
};

pub const EmitOptions = struct {
    limits: NativeLimits = .{},
};

pub const EmitError = error{ OutOfMemory, InvalidProgram };

pub const EmitResult = struct {
    arena: std.heap.ArenaAllocator,
    source: []u8,

    pub fn deinit(self: *EmitResult) void {
        self.arena.deinit();
    }
};

fn typeName(ty: check.HirType) []const u8 {
    return switch (ty) {
        .integer => "i64",
        .boolean => "bool",
        .text => "[]const u8",
        .unit => "void",
    };
}

fn emitZigString(out: *std.ArrayList(u8), alloc: Allocator, text: []const u8) !void {
    try out.append(alloc, '"');
    const hex = "0123456789abcdef";
    for (text) |byte| {
        switch (byte) {
            '"' => try out.appendSlice(alloc, "\\\""),
            '\\' => try out.appendSlice(alloc, "\\\\"),
            '\n' => try out.appendSlice(alloc, "\\n"),
            '\r' => try out.appendSlice(alloc, "\\r"),
            '\t' => try out.appendSlice(alloc, "\\t"),
            else => {
                if (byte < 0x20 or byte == 0x7F) {
                    const escaped = [4]u8{ '\\', 'x', hex[byte >> 4], hex[byte & 0xF] };
                    try out.appendSlice(alloc, &escaped);
                } else {
                    try out.append(alloc, byte);
                }
            },
        }
    }
    try out.append(alloc, '"');
}

fn regType(func: *const icir.IcirFunc, reg: u32) EmitError!check.HirType {
    if (reg >= func.regs.len) return error.InvalidProgram;
    const ty = func.regs[reg].ty;
    if (ty == .unit) return error.InvalidProgram;
    return ty;
}

const error_set_decl =
    \\const SayErr = error{
    \\    IntegerOverflow,
    \\    DivisionByZero,
    \\    NegativeRepeatCount,
    \\    UnexpectedEndOfInput,
    \\    InvalidInputEncoding,
    \\    OutputFailure,
    \\    LimitSteps,
    \\    LimitCallDepth,
    \\    LimitInputBytes,
    \\    LimitTextBytes,
    \\    LimitOutputBytes,
    \\    Stop,
    \\    HostFailure,
    \\};
    \\
    \\
;

const runtime_helpers =
    \\var sayRtArena: std.mem.Allocator = undefined;
    \\var sayRtIo: std.Io = undefined;
    \\var sayRtOut: std.Io.File.Writer = undefined;
    \\var sayRtSteps: u64 = 0;
    \\var sayRtDepth: u32 = 0;
    \\var sayRtInputUsed: u128 = 0;
    \\var sayRtTextUsed: u128 = 0;
    \\var sayRtOutputUsed: u128 = 0;
    \\var sayRtInBuf: [4096]u8 = undefined;
    \\var sayRtInPos: usize = 0;
    \\var sayRtInLen: usize = 0;
    \\var sayRtInEof: bool = false;
    \\
    \\fn sayRtCharge(amount: u32) SayErr!void {
    \\    const next = std.math.add(u64, sayRtSteps, @as(u64, amount)) catch return error.LimitSteps;
    \\    if (sayRtLimits.steps) |limit| {
    \\        if (next > limit) return error.LimitSteps;
    \\    }
    \\    sayRtSteps = next;
    \\}
    \\
    \\fn sayRtDepthEnter() SayErr!void {
    \\    if (sayRtLimits.call_depth) |limit| {
    \\        if (sayRtDepth >= limit) return error.LimitCallDepth;
    \\    }
    \\    sayRtDepth += 1;
    \\}
    \\
    \\fn sayRtDepthLeave() void {
    \\    sayRtDepth -= 1;
    \\}
    \\
    \\fn sayRtAdd(a: i64, b: i64) SayErr!i64 {
    \\    const r = @addWithOverflow(a, b);
    \\    if (r[1] != 0) return error.IntegerOverflow;
    \\    return r[0];
    \\}
    \\
    \\fn sayRtSub(a: i64, b: i64) SayErr!i64 {
    \\    const r = @subWithOverflow(a, b);
    \\    if (r[1] != 0) return error.IntegerOverflow;
    \\    return r[0];
    \\}
    \\
    \\fn sayRtMul(a: i64, b: i64) SayErr!i64 {
    \\    const r = @mulWithOverflow(a, b);
    \\    if (r[1] != 0) return error.IntegerOverflow;
    \\    return r[0];
    \\}
    \\
    \\fn sayRtDiv(a: i64, b: i64) SayErr!i64 {
    \\    if (b == 0) return error.DivisionByZero;
    \\    if (a == std.math.minInt(i64) and b == -1) return error.IntegerOverflow;
    \\    return @divTrunc(a, b);
    \\}
    \\
    \\fn sayRtMod(a: i64, b: i64) SayErr!i64 {
    \\    if (b == 0) return error.DivisionByZero;
    \\    if (a == std.math.minInt(i64) and b == -1) return 0;
    \\    return @rem(a, b);
    \\}
    \\
    \\fn sayRtNeg(a: i64) SayErr!i64 {
    \\    if (a == std.math.minInt(i64)) return error.IntegerOverflow;
    \\    return -a;
    \\}
    \\
    \\fn sayRtTextCharge(len: usize) SayErr!void {
    \\    const next = std.math.add(u128, sayRtTextUsed, @as(u128, @intCast(len))) catch return error.LimitTextBytes;
    \\    if (sayRtLimits.text_bytes) |limit| {
    \\        if (next > limit) return error.LimitTextBytes;
    \\    }
    \\    sayRtTextUsed = next;
    \\}
    \\
    \\fn sayRtConcat(a: []const u8, b: []const u8) SayErr![]const u8 {
    \\    const len = std.math.add(usize, a.len, b.len) catch return error.LimitTextBytes;
    \\    try sayRtTextCharge(len);
    \\    const out = sayRtArena.alloc(u8, len) catch return error.LimitTextBytes;
    \\    @memcpy(out[0..a.len], a);
    \\    @memcpy(out[a.len..], b);
    \\    return out;
    \\}
    \\
    \\fn sayRtReadText() SayErr![]const u8 {
    \\    var line: std.ArrayList(u8) = .empty;
    \\    var physical: u128 = 0;
    \\    var saw_newline = false;
    \\    while (true) {
    \\        if (sayRtInPos >= sayRtInLen) {
    \\            if (sayRtInEof) break;
    \\            const n: usize = std.Io.File.stdin().readStreaming(sayRtIo, &.{&sayRtInBuf}) catch |err| switch (err) {
    \\                error.EndOfStream => 0,
    \\                else => return error.HostFailure,
    \\            };
    \\            if (n == 0) {
    \\                sayRtInEof = true;
    \\                break;
    \\            }
    \\            sayRtInPos = 0;
    \\            sayRtInLen = n;
    \\        }
    \\        const byte = sayRtInBuf[sayRtInPos];
    \\        sayRtInPos += 1;
    \\        physical += 1;
    \\        if (sayRtLimits.input_bytes) |limit| {
    \\            const projected = std.math.add(u128, sayRtInputUsed, physical) catch return error.LimitInputBytes;
    \\            if (projected > limit) return error.LimitInputBytes;
    \\        }
    \\        if (byte == '\n') {
    \\            saw_newline = true;
    \\            break;
    \\        }
    \\        line.append(sayRtArena, byte) catch return error.HostFailure;
    \\    }
    \\    if (physical == 0) return error.UnexpectedEndOfInput;
    \\    const next_used = std.math.add(u128, sayRtInputUsed, physical) catch return error.LimitInputBytes;
    \\    sayRtInputUsed = next_used;
    \\    if (saw_newline and line.items.len > 0 and line.items[line.items.len - 1] == '\r') {
    \\        line.items.len -= 1;
    \\    }
    \\    if (!std.unicode.utf8ValidateSlice(line.items)) return error.InvalidInputEncoding;
    \\    try sayRtTextCharge(line.items.len);
    \\    return line.items;
    \\}
    \\
    \\fn sayRtOutputCharge(len: usize) SayErr!void {
    \\    const next = std.math.add(u128, sayRtOutputUsed, @as(u128, @intCast(len))) catch return error.LimitOutputBytes;
    \\    if (sayRtLimits.output_bytes) |limit| {
    \\        if (next > limit) return error.LimitOutputBytes;
    \\    }
    \\    sayRtOutputUsed = next;
    \\}
    \\
    \\fn sayRtWrite(text: []const u8) SayErr!void {
    \\    sayRtOut.interface.writeAll(text) catch return error.OutputFailure;
    \\}
    \\
    \\fn sayRtSayInt(value: i64) SayErr!void {
    \\    var buf: [32]u8 = undefined;
    \\    const rendered = std.fmt.bufPrint(&buf, "{d}", .{value}) catch return error.OutputFailure;
    \\    const total = std.math.add(usize, rendered.len, 1) catch return error.LimitOutputBytes;
    \\    try sayRtOutputCharge(total);
    \\    try sayRtWrite(rendered);
    \\    try sayRtWrite("\n");
    \\}
    \\
    \\fn sayRtSayBool(value: bool) SayErr!void {
    \\    const rendered: []const u8 = if (value) "true" else "false";
    \\    const total = std.math.add(usize, rendered.len, 1) catch return error.LimitOutputBytes;
    \\    try sayRtOutputCharge(total);
    \\    try sayRtWrite(rendered);
    \\    try sayRtWrite("\n");
    \\}
    \\
    \\fn sayRtSayText(value: []const u8) SayErr!void {
    \\    const total = std.math.add(usize, value.len, 1) catch return error.LimitOutputBytes;
    \\    try sayRtOutputCharge(total);
    \\    try sayRtWrite(value);
    \\    try sayRtWrite("\n");
    \\}
    \\
    \\fn sayRtFlush() SayErr!void {
    \\    sayRtOut.flush() catch return error.OutputFailure;
    \\}
    \\
    \\fn sayRtStderr(text: []const u8) void {
    \\    std.Io.File.stderr().writeStreamingAll(sayRtIo, text) catch {};
    \\}
    \\
    \\fn sayRtExitCode(err: SayErr) u8 {
    \\    switch (err) {
    \\        error.Stop => return 0,
    \\        error.IntegerOverflow => { sayRtStderr("IntegerOverflow\n"); return 3; },
    \\        error.DivisionByZero => { sayRtStderr("DivisionByZero\n"); return 3; },
    \\        error.NegativeRepeatCount => { sayRtStderr("NegativeRepeatCount\n"); return 3; },
    \\        error.UnexpectedEndOfInput => { sayRtStderr("UnexpectedEndOfInput\n"); return 3; },
    \\        error.InvalidInputEncoding => { sayRtStderr("InvalidInputEncoding\n"); return 3; },
    \\        error.OutputFailure => { sayRtStderr("OutputFailure\n"); return 3; },
    \\        error.LimitSteps => { sayRtStderr("steps\n"); return 4; },
    \\        error.LimitCallDepth => { sayRtStderr("call_depth\n"); return 4; },
    \\        error.LimitInputBytes => { sayRtStderr("input_bytes\n"); return 4; },
    \\        error.LimitTextBytes => { sayRtStderr("text_bytes\n"); return 4; },
    \\        error.LimitOutputBytes => { sayRtStderr("output_bytes\n"); return 4; },
    \\        error.HostFailure => { sayRtStderr("host failure\n"); return 2; },
    \\    }
    \\}
    \\
    \\
;

const generated_main =
    \\pub fn main(init: std.process.Init) !u8 {
    \\    var arena_state = std.heap.ArenaAllocator.init(init.gpa);
    \\    defer arena_state.deinit();
    \\    sayRtArena = arena_state.allocator();
    \\    sayRtIo = init.io;
    \\    var out_buf: [4096]u8 = undefined;
    \\    sayRtOut = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), init.io, &out_buf);
    \\    sayRtEntry() catch |err| {
    \\        sayRtFlush() catch {};
    \\        return sayRtExitCode(err);
    \\    };
    \\    sayRtFlush() catch |err| return sayRtExitCode(err);
    \\    return 0;
    \\}
    \\
;

fn emitLimit(out: *std.ArrayList(u8), alloc: Allocator, name: []const u8, ty: []const u8, value: ?u64) !void {
    try out.print(alloc, "    const {s}: ?{s} = ", .{ name, ty });
    if (value) |v| {
        try out.print(alloc, "{d}", .{v});
    } else {
        try out.appendSlice(alloc, "null");
    }
    try out.appendSlice(alloc, ";\n");
}

fn emitInstruction(out: *std.ArrayList(u8), alloc: Allocator, program: *const icir.IcirProgram, func: *const icir.IcirFunc, instr: icir.Instr) EmitError!void {
    switch (instr.kind) {
        .integer_literal => |v| try out.print(alloc, "                r{d} = {d};\n", .{ v.dst, v.value }),
        .text_literal => |v| {
            _ = try regType(func, v.dst);
            try out.print(alloc, "                r{d} = ", .{v.dst});
            try emitZigString(out, alloc, v.value);
            try out.appendSlice(alloc, ";\n");
        },
        .boolean_literal => |v| {
            _ = try regType(func, v.dst);
            try out.print(alloc, "                r{d} = {s};\n", .{ v.dst, if (v.value) "true" else "false" });
        },
        .read_text => |v| {
            _ = try regType(func, v.dst);
            try out.print(alloc, "                r{d} = try sayRtReadText();\n", .{v.dst});
        },
        .unary => |v| {
            _ = try regType(func, v.dst);
            _ = try regType(func, v.operand);
            switch (v.op) {
                .negate => try out.print(alloc, "                r{d} = try sayRtNeg(r{d});\n", .{ v.dst, v.operand }),
                .logical_not => try out.print(alloc, "                r{d} = !r{d};\n", .{ v.dst, v.operand }),
            }
        },
        .binary => |v| {
            _ = try regType(func, v.dst);
            const left_ty = try regType(func, v.left);
            const right_ty = try regType(func, v.right);
            const l = v.left;
            const r = v.right;
            const d = v.dst;
            switch (v.op) {
                .add => {
                    if (left_ty == .text and right_ty == .text) {
                        try out.print(alloc, "                r{d} = try sayRtConcat(r{d}, r{d});\n", .{ d, l, r });
                    } else if (left_ty == .integer and right_ty == .integer) {
                        try out.print(alloc, "                r{d} = try sayRtAdd(r{d}, r{d});\n", .{ d, l, r });
                    } else return error.InvalidProgram;
                },
                .sub, .mul, .div, .mod => {
                    if (left_ty != .integer or right_ty != .integer) return error.InvalidProgram;
                    const helper: []const u8 = switch (v.op) {
                        .sub => "sayRtSub",
                        .mul => "sayRtMul",
                        .div => "sayRtDiv",
                        .mod => "sayRtMod",
                        else => unreachable,
                    };
                    try out.print(alloc, "                r{d} = try {s}(r{d}, r{d});\n", .{ d, helper, l, r });
                },
                .eq => {
                    if (left_ty == .text) {
                        try out.print(alloc, "                r{d} = std.mem.eql(u8, r{d}, r{d});\n", .{ d, l, r });
                    } else {
                        try out.print(alloc, "                r{d} = r{d} == r{d};\n", .{ d, l, r });
                    }
                },
                .ne => {
                    if (left_ty == .text) {
                        try out.print(alloc, "                r{d} = !std.mem.eql(u8, r{d}, r{d});\n", .{ d, l, r });
                    } else {
                        try out.print(alloc, "                r{d} = r{d} != r{d};\n", .{ d, l, r });
                    }
                },
                .lt, .le, .gt, .ge => {
                    if (left_ty == .text) {
                        const order_op: []const u8 = switch (v.op) {
                            .lt => "== .lt",
                            .le => "!= .gt",
                            .gt => "== .gt",
                            .ge => "!= .lt",
                            else => unreachable,
                        };
                        try out.print(alloc, "                r{d} = std.mem.order(u8, r{d}, r{d}) {s};\n", .{ d, l, r, order_op });
                    } else if (left_ty == .integer) {
                        const cmp: []const u8 = switch (v.op) {
                            .lt => "<",
                            .le => "<=",
                            .gt => ">",
                            .ge => ">=",
                            else => unreachable,
                        };
                        try out.print(alloc, "                r{d} = r{d} {s} r{d};\n", .{ d, l, cmp, r });
                    } else return error.InvalidProgram;
                },
                .logic_and => try out.print(alloc, "                r{d} = r{d} and r{d};\n", .{ d, l, r }),
                .logic_or => try out.print(alloc, "                r{d} = r{d} or r{d};\n", .{ d, l, r }),
            }
        },
        .call => |v| {
            if (v.function >= program.functions.len) return error.InvalidProgram;
            const callee = &program.functions[v.function];
            if (v.args.len != callee.params.len) return error.InvalidProgram;
            if (v.dst) |dst| {
                _ = try regType(func, dst);
                try out.print(alloc, "                r{d} = try sayFn{d}(", .{ dst, v.function });
            } else {
                try out.print(alloc, "                try sayFn{d}(", .{v.function});
            }
            for (v.args, 0..) |arg, i| {
                _ = try regType(func, arg);
                if (i != 0) try out.appendSlice(alloc, ", ");
                try out.print(alloc, "r{d}", .{arg});
            }
            try out.appendSlice(alloc, ");\n");
        },
        .say => |v| {
            const value_ty = try regType(func, v.value);
            const helper: []const u8 = switch (value_ty) {
                .integer => "sayRtSayInt",
                .boolean => "sayRtSayBool",
                .text => "sayRtSayText",
                .unit => return error.InvalidProgram,
            };
            try out.print(alloc, "                try {s}(r{d});\n", .{ helper, v.value });
        },
        .assign => |v| {
            _ = try regType(func, v.dst);
            _ = try regType(func, v.src);
            try out.print(alloc, "                r{d} = r{d};\n", .{ v.dst, v.src });
        },
        .check_non_negative => |v| {
            _ = try regType(func, v.value);
            try out.print(alloc, "                if (r{d} < 0) return error.NegativeRepeatCount;\n", .{v.value});
        },
        .charge_steps => |v| {
            try out.print(alloc, "                try sayRtCharge({d});\n", .{v.amount});
        },
    }
}

fn emitTerminator(out: *std.ArrayList(u8), alloc: Allocator, func: *const icir.IcirFunc, block_count: usize, terminator: icir.Terminator) EmitError!void {
    switch (terminator) {
        .jump => |t| {
            if (t.target >= block_count) return error.InvalidProgram;
            try out.print(alloc, "                sayRtState = {d};\n                continue;\n", .{t.target});
        },
        .branch => |t| {
            if (t.then_block >= block_count or t.else_block >= block_count) return error.InvalidProgram;
            const cond_ty = try regType(func, t.condition);
            if (cond_ty != .boolean) return error.InvalidProgram;
            try out.print(alloc, "                sayRtState = if (r{d}) {d} else {d};\n                continue;\n", .{ t.condition, t.then_block, t.else_block });
        },
        .ret => |t| {
            if (t.value) |value_reg| {
                _ = try regType(func, value_reg);
                try out.print(alloc, "                return r{d};\n", .{value_reg});
            } else {
                try out.appendSlice(alloc, "                return;\n");
            }
        },
        .stop => try out.appendSlice(alloc, "                return error.Stop;\n"),
    }
}

fn emitFunction(out: *std.ArrayList(u8), alloc: Allocator, program: *const icir.IcirProgram, name: []const u8, func: *const icir.IcirFunc, is_entry: bool) EmitError!void {
    if (func.blocks.len == 0) return error.InvalidProgram;
    for (func.regs) |reg| {
        if (reg.ty == .unit) return error.InvalidProgram;
    }
    try out.print(alloc, "fn {s}(", .{name});
    for (func.params, 0..) |param_reg, i| {
        if (param_reg >= func.regs.len) return error.InvalidProgram;
        if (i != 0) try out.appendSlice(alloc, ", ");
        try out.print(alloc, "sayArg{d}: {s}", .{ i, typeName(func.regs[param_reg].ty) });
    }
    try out.print(alloc, ") SayErr!{s} {{\n", .{if (func.result_type == .unit) "void" else typeName(func.result_type)});

    if (!is_entry) {
        try out.appendSlice(alloc,
            \\    try sayRtDepthEnter();
            \\    defer sayRtDepthLeave();
            \\
        );
    }

    // Declare only registers that some instruction (or the parameter
    // prologue) defines. Optimizer cleanup can remove the defining
    // instruction of a now-unused temporary; declaring it anyway
    // would be an unused-local compile error in Zig.
    const defined = try alloc.alloc(bool, func.regs.len);
    for (defined) |*flag| flag.* = false;
    for (func.params) |param_reg| defined[param_reg] = true;
    for (func.blocks) |*block| {
        for (block.instrs) |*instr| {
            const dst: ?u32 = switch (instr.kind) {
                .integer_literal => |v| v.dst,
                .text_literal => |v| v.dst,
                .boolean_literal => |v| v.dst,
                .binary => |v| v.dst,
                .unary => |v| v.dst,
                .call => |v| v.dst,
                .read_text => |v| v.dst,
                .assign => |v| v.dst,
                else => null,
            };
            if (dst) |d| {
                if (d < defined.len) defined[d] = true;
            }
        }
    }
    for (func.regs, 0..) |reg, i| {
        if (!defined[i]) continue;
        try out.print(alloc, "    var r{d}: {s} = undefined;\n", .{ i, typeName(reg.ty) });
    }
    for (func.params, 0..) |param_reg, i| {
        try out.print(alloc, "    r{d} = sayArg{d};\n", .{ param_reg, i });
    }

    try out.appendSlice(alloc,
        \\    var sayRtState: u32 = 0;
        \\    sayRtState = 0;
        \\    while (true) {
        \\        switch (sayRtState) {
        \\
    );
    for (func.blocks, 0..) |block, block_index| {
        try out.print(alloc, "            {d} => {{\n", .{block_index});
        for (block.instrs) |instr| {
            try emitInstruction(out, alloc, program, func, instr);
        }
        try emitTerminator(out, alloc, func, func.blocks.len, block.terminator);
        try out.appendSlice(alloc, "            },\n");
    }
    try out.appendSlice(alloc,
        \\            else => unreachable,
        \\        }
        \\    }
        \\}
        \\
        \\
    );
}

/// Emits a deterministic, self-contained Zig source file for a verified
/// ICIR program. The caller is expected to call `icir.verifyProgram`
/// first; invalid ICIR is reported as `error.InvalidProgram` rather
/// than generating broken code.
pub fn emitZig(allocator: Allocator, program: *const icir.IcirProgram, options: EmitOptions) EmitError!EmitResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(arena_alloc);

    try out.appendSlice(arena_alloc, "const std = @import(\"std\");\n\n");
    try out.appendSlice(arena_alloc, error_set_decl);

    try out.appendSlice(arena_alloc, "const sayRtLimits = struct {\n");
    try emitLimit(&out, arena_alloc, "steps", "u64", options.limits.steps);
    try emitLimit(&out, arena_alloc, "call_depth", "u32", if (options.limits.call_depth) |v| v else null);
    try emitLimit(&out, arena_alloc, "input_bytes", "u128", options.limits.input_bytes);
    try emitLimit(&out, arena_alloc, "text_bytes", "u128", options.limits.text_bytes);
    try emitLimit(&out, arena_alloc, "output_bytes", "u128", options.limits.output_bytes);
    try out.appendSlice(arena_alloc, "};\n\n");

    try out.appendSlice(arena_alloc, runtime_helpers);

    for (program.functions, 0..) |*func, index| {
        var name_buf: [32]u8 = undefined;
        const name = std.fmt.bufPrint(&name_buf, "sayFn{d}", .{index}) catch return error.InvalidProgram;
        try emitFunction(&out, arena_alloc, program, name, func, false);
    }
    try emitFunction(&out, arena_alloc, program, "sayRtEntry", &program.entry, true);
    try out.appendSlice(arena_alloc, generated_main);

    const bytes = try out.toOwnedSlice(arena_alloc);
    return .{ .arena = arena, .source = bytes };
}

// ---------------------------------------------------------------------------
// Sandboxed compiler invocation (G4).

pub const OptimizeMode = enum {
    debug,
    release_safe,
    release_fast,
    release_small,

    pub fn zigFlag(self: OptimizeMode) []const u8 {
        return switch (self) {
            .debug => "-ODebug",
            .release_safe => "-OReleaseSafe",
            .release_fast => "-OReleaseFast",
            .release_small => "-OReleaseSmall",
        };
    }
};

pub const BuildOptions = struct {
    limits: NativeLimits = .{},
    optimize: OptimizeMode = .debug,
    /// Parent directory for fresh per-build workspaces (created if
    /// missing). Relative to the caller's current working directory.
    workspace_root: []const u8 = ".zig-cache/say-native",
    /// Parent PATH to place in the child's allowlisted environment
    /// (needed if the compiler invokes external tools). When null the
    /// child environment contains only the workspace HOME/cache vars;
    /// `zig` itself is always resolved using the parent environment.
    path_env: ?[]const u8 = null,
    /// Keep the workspace directory (generated source, caches) after
    /// the build, e.g. for snapshot tests.
    keep_source: bool = false,
    timeout_ms: i64 = 120_000,
    max_capture_bytes: usize = 1024 * 1024,
};

pub const BuildResult = struct {
    arena: std.heap.ArenaAllocator,
    success: bool,
    timed_out: bool,
    exit_code: ?u8,
    stdout: []const u8,
    stderr: []const u8,
    stdout_truncated: bool,
    stderr_truncated: bool,
    /// Workspace path inside the caller's cwd (directory kept only
    /// when `keep_source` was set; the path string is always valid
    /// while the result is alive).
    workspace_path: []const u8,

    pub fn deinit(self: *BuildResult) void {
        self.arena.deinit();
    }
};

fn appendCapped(list: *std.ArrayList(u8), alloc: Allocator, bytes: []const u8, cap: usize, truncated: *bool) !void {
    if (list.items.len >= cap) {
        if (bytes.len > 0) truncated.* = true;
        return;
    }
    const room = cap - list.items.len;
    if (bytes.len > room) {
        try list.appendSlice(alloc, bytes[0..room]);
        truncated.* = true;
    } else {
        try list.appendSlice(alloc, bytes);
    }
}

fn killProcessGroup(child: *std.process.Child) void {
    switch (builtin.os.tag) {
        .windows, .wasi => {},
        else => {
            if (child.id) |pid| {
                std.posix.kill(-pid, std.posix.SIG.KILL) catch {};
            }
        },
    }
}

/// Runs an argv-only child process in `cwd`, with an allowlisted
/// environment, a wall-clock deadline (process-group kill on expiry),
/// and stdout/stderr captured up to `max_capture_bytes` (truncated).
/// Allocation is from `alloc`; returned slices live in `alloc` (an
/// arena owned by the caller).
pub const CapturedProcess = struct {
    timed_out: bool = false,
    exit_code: ?u8 = null,
    stdout: []const u8 = &.{},
    stderr: []const u8 = &.{},
    stdout_truncated: bool = false,
    stderr_truncated: bool = false,
};

const SpawnSpec = struct {
    argv: []const []const u8,
    cwd_path: []const u8,
    env_map: ?*const std.process.Environ.Map,
    stdin_file: ?std.Io.File = null,
    timeout_ms: i64,
    max_capture_bytes: usize,
};

pub const ProcessCaptureOptions = struct {
    cwd_path: []const u8 = ".",
    env_map: ?*const std.process.Environ.Map = null,
    stdin_file: ?std.Io.File = null,
    timeout_ms: i64 = 120_000,
    max_capture_bytes: usize = 1024 * 1024,
};

pub const StreamingOptions = struct {
    cwd_path: []const u8 = ".",
    env_map: ?*const std.process.Environ.Map = null,
    stdin_file: ?std.Io.File = null,
    stdout_file: ?std.Io.File = null,
    stderr_file: ?std.Io.File = null,
    /// Wall-clock deadline in milliseconds; 0 disables. On expiry the
    /// child's whole process group is killed (POSIX) and `timed_out`
    /// is reported. Enforcement polls the child at 10 ms intervals
    /// while it runs with inherited stdio.
    timeout_ms: i64 = 120_000,
};

pub const StreamingResult = struct {
    timed_out: bool = false,
    exit_code: ?u8 = null,
    signaled: bool = false,
};

const StreamingWaitCtx = struct {
    child: *std.process.Child,
    io: std.Io,
    term: ?std.process.Child.Term = null,
    err: ?std.process.Child.WaitError = null,
    done: std.atomic.Value(bool) = .init(false),

    fn worker(ctx: *StreamingWaitCtx) std.Io.Cancelable!void {
        ctx.term = ctx.child.wait(ctx.io) catch |err| {
            ctx.err = err;
            ctx.done.store(true, .release);
            return;
        };
        ctx.done.store(true, .release);
    }
};

/// Runs an argv-only child process with inherited (or explicitly
/// redirected) stdio — no capturing or truncation, so output streams
/// in real time and arbitrarily large outputs pass through. Used by
/// `say run --native`; generated programs still enforce their logical
/// limits internally, so the deadline here is a host backstop.
pub fn runProcessStreaming(io: std.Io, argv: []const []const u8, options: StreamingOptions) !StreamingResult {
    const spawn_pgid: ?std.posix.pid_t = switch (builtin.os.tag) {
        .windows, .wasi => null,
        else => 0,
    };
    var child = try std.process.spawn(io, .{
        .argv = argv,
        .cwd = .{ .path = options.cwd_path },
        .environ_map = options.env_map,
        .stdin = if (options.stdin_file) |f| .{ .file = f } else .inherit,
        .stdout = if (options.stdout_file) |f| .{ .file = f } else .inherit,
        .stderr = if (options.stderr_file) |f| .{ .file = f } else .inherit,
        .pgid = spawn_pgid,
    });
    defer child.kill(io);

    var result: StreamingResult = .{};
    if (options.timeout_ms <= 0) {
        const term = try child.wait(io);
        result.exit_code = switch (term) {
            .exited => |code| code,
            else => null,
        };
        result.signaled = term != .exited;
        return result;
    }

    var wait_ctx = StreamingWaitCtx{ .child = &child, .io = io };
    var group: std.Io.Group = .init;
    defer group.cancel(io);
    group.concurrent(io, StreamingWaitCtx.worker, .{&wait_ctx}) catch |err| switch (err) {
        error.ConcurrencyUnavailable => {
            // Single-threaded runtime: no worker available — fall back
            // to a plain blocking wait (deadline unsupported there).
            const term = try child.wait(io);
            result.exit_code = switch (term) {
                .exited => |code| code,
                else => null,
            };
            result.signaled = term != .exited;
            return result;
        },
        else => |e| return e,
    };

    const deadline_ts = std.Io.Clock.Timestamp.fromNow(io, .{
        .raw = std.Io.Duration.fromMilliseconds(options.timeout_ms),
        .clock = .awake,
    });
    while (!wait_ctx.done.load(.acquire)) {
        if (std.Io.Clock.Timestamp.now(io, .awake).raw.nanoseconds >= deadline_ts.raw.nanoseconds) {
            result.timed_out = true;
            killProcessGroup(&child);
            break;
        }
        std.Io.Clock.Duration.sleep(.{
            .raw = std.Io.Duration.fromMilliseconds(10),
            .clock = .awake,
        }, io) catch {};
    }
    try group.await(io);
    if (wait_ctx.err) |err| return err;
    if (wait_ctx.term) |term| {
        result.exit_code = switch (term) {
            .exited => |code| code,
            else => null,
        };
        result.signaled = term != .exited;
    }
    return result;
}

/// Runs an argv-only child process with captured, capped stdout/stderr
/// and a wall-clock deadline (process-group kill on POSIX). Shared by
/// the sandboxed compiler invocation and the differential harness.
pub fn runProcessCaptured(allocator: Allocator, io: std.Io, argv: []const []const u8, options: ProcessCaptureOptions) !CapturedProcess {
    return runCaptured(allocator, io, .{
        .argv = argv,
        .cwd_path = options.cwd_path,
        .env_map = options.env_map,
        .stdin_file = options.stdin_file,
        .timeout_ms = options.timeout_ms,
        .max_capture_bytes = options.max_capture_bytes,
    });
}

fn runCaptured(alloc: Allocator, io: std.Io, spec: SpawnSpec) !CapturedProcess {
    const spawn_pgid: ?std.posix.pid_t = switch (builtin.os.tag) {
        .windows, .wasi => null,
        else => 0,
    };
    var child = try std.process.spawn(io, .{
        .argv = spec.argv,
        .cwd = .{ .path = spec.cwd_path },
        .environ_map = spec.env_map,
        .stdin = if (spec.stdin_file) |f| .{ .file = f } else .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
        .pgid = spawn_pgid,
    });
    defer child.kill(io);

    var stdout_list: std.ArrayList(u8) = .empty;
    var stderr_list: std.ArrayList(u8) = .empty;
    var result: CapturedProcess = .{};

    var mr_buf: std.Io.File.MultiReader.Buffer(2) = undefined;
    var mr: std.Io.File.MultiReader = undefined;
    mr.init(alloc, io, mr_buf.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer mr.deinit();

    const base_timeout: std.Io.Timeout = .{ .duration = .{
        .raw = std.Io.Duration.fromMilliseconds(spec.timeout_ms),
        .clock = .awake,
    } };
    const deadline = base_timeout.toDeadline(io);
    while (true) {
        mr.fill(4096, deadline) catch |err| switch (err) {
            error.EndOfStream => break,
            error.Timeout => {
                result.timed_out = true;
                break;
            },
            else => break,
        };
        try appendCapped(&stdout_list, alloc, mr.reader(0).buffered(), spec.max_capture_bytes, &result.stdout_truncated);
        mr.reader(0).tossBuffered();
        try appendCapped(&stderr_list, alloc, mr.reader(1).buffered(), spec.max_capture_bytes, &result.stderr_truncated);
        mr.reader(1).tossBuffered();
    }

    if (result.timed_out) {
        killProcessGroup(&child);
        child.kill(io);
    } else {
        const term = try child.wait(io);
        result.exit_code = switch (term) {
            .exited => |code| code,
            else => null,
        };
    }

    result.stdout = try stdout_list.toOwnedSlice(alloc);
    result.stderr = try stderr_list.toOwnedSlice(alloc);
    return result;
}

/// Compiles a verified ICIR program to a native executable through a
/// fresh sandboxed workspace (G4):
/// - emits the Zig source inside a new `<workspace_root>/ws-<random>` dir;
/// - invokes `zig build-exe` with an argument vector only, cwd set to
///   the workspace, an allowlisted environment (PATH if provided,
///   HOME and both Zig cache dirs inside the workspace), a wall-clock
///   timeout (default 120 s) with process-group kill, and stdout/stderr
///   captured up to 1 MiB (truncated);
/// - on compiler success, atomically renames the produced artifact
///   inside the workspace to `output_path` (relative to the caller's
///   cwd);
/// - removes the workspace on success and failure unless
///   `keep_source` is set.
pub fn buildNative(allocator: Allocator, io: std.Io, program: *const icir.IcirProgram, output_path: []const u8, options: BuildOptions) !BuildResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const a = arena.allocator();

    const fail = struct {
        fn make(ar: std.heap.ArenaAllocator, al: Allocator, message: []const u8) BuildResult {
            const owned = al.dupe(u8, message) catch "";
            return .{
                .arena = ar,
                .success = false,
                .timed_out = false,
                .exit_code = null,
                .stdout = &.{},
                .stderr = owned,
                .stdout_truncated = false,
                .stderr_truncated = false,
                .workspace_path = "",
            };
        }
    }.make;

    var emitted = emitZig(a, program, .{ .limits = options.limits }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidProgram => return fail(arena, a, "invalid ICIR program"),
    };
    const source_bytes = try a.dupe(u8, emitted.source);
    emitted.deinit();

    const cwd = std.Io.Dir.cwd();
    cwd.createDirPath(io, options.workspace_root) catch |err|
        return fail(arena, a, try std.fmt.allocPrint(a, "workspace root setup failed: {s}", .{@errorName(err)}));

    var rand_bytes: [12]u8 = undefined;
    io.random(&rand_bytes);
    const hex_chars = "0123456789abcdef";
    var hex_buf: [24]u8 = undefined;
    for (rand_bytes, 0..) |byte, i| {
        hex_buf[i * 2] = hex_chars[byte >> 4];
        hex_buf[i * 2 + 1] = hex_chars[byte & 0xF];
    }
    const workspace_name = try std.fmt.allocPrint(a, "ws-{s}", .{hex_buf});
    const workspace_path = try std.fs.path.join(a, &.{ options.workspace_root, workspace_name });

    cwd.createDirPath(io, workspace_path) catch |err|
        return fail(arena, a, try std.fmt.allocPrint(a, "workspace creation failed: {s}", .{@errorName(err)}));
    var cleanup_workspace = true;
    defer if (cleanup_workspace and !options.keep_source) {
        cwd.deleteTree(io, workspace_path) catch {};
    };

    const main_path = try std.fs.path.join(a, &.{ workspace_path, "main.zig" });
    cwd.writeFile(io, .{ .sub_path = main_path, .data = source_bytes }) catch |err|
        return fail(arena, a, try std.fmt.allocPrint(a, "writing generated source failed: {s}", .{@errorName(err)}));

    const global_cache = try std.fs.path.join(a, &.{ workspace_path, "zig-global-cache" });
    const local_cache = try std.fs.path.join(a, &.{ workspace_path, "zig-local-cache" });
    cwd.createDirPath(io, global_cache) catch |err|
        return fail(arena, a, try std.fmt.allocPrint(a, "cache setup failed: {s}", .{@errorName(err)}));
    cwd.createDirPath(io, local_cache) catch |err|
        return fail(arena, a, try std.fmt.allocPrint(a, "cache setup failed: {s}", .{@errorName(err)}));

    var env_map = std.process.Environ.Map.init(a);
    if (options.path_env) |path| try env_map.put("PATH", path);
    try env_map.put("HOME", workspace_path);
    try env_map.put("ZIG_GLOBAL_CACHE_DIR", global_cache);
    try env_map.put("ZIG_LOCAL_CACHE_DIR", local_cache);

    const argv = [_][]const u8{
        "zig",
        "build-exe",
        "main.zig",
        "-femit-bin=say-program",
        "--cache-dir",
        local_cache,
        "--global-cache-dir",
        global_cache,
        options.optimize.zigFlag(),
    };

    const run_result = runCaptured(a, io, .{
        .argv = &argv,
        .cwd_path = workspace_path,
        .env_map = &env_map,
        .timeout_ms = options.timeout_ms,
        .max_capture_bytes = options.max_capture_bytes,
    }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(arena, a, try std.fmt.allocPrint(a, "compiler invocation failed: {s}", .{@errorName(err)})),
    };

    if (run_result.timed_out) {
        return .{
            .arena = arena,
            .success = false,
            .timed_out = true,
            .exit_code = null,
            .stdout = run_result.stdout,
            .stderr = run_result.stderr,
            .stdout_truncated = run_result.stdout_truncated,
            .stderr_truncated = run_result.stderr_truncated,
            .workspace_path = workspace_path,
        };
    }

    if (run_result.exit_code == null or run_result.exit_code.? != 0) {
        return .{
            .arena = arena,
            .success = false,
            .timed_out = false,
            .exit_code = run_result.exit_code,
            .stdout = run_result.stdout,
            .stderr = run_result.stderr,
            .stdout_truncated = run_result.stdout_truncated,
            .stderr_truncated = run_result.stderr_truncated,
            .workspace_path = workspace_path,
        };
    }

    const artifact_path = try std.fs.path.join(a, &.{ workspace_path, "say-program" });
    cwd.rename(artifact_path, cwd, output_path, io) catch |err| switch (err) {
        error.CrossDevice => {
            // Destination is on another device: copy to a temp file in
            // the destination directory, then rename within it (atomic
            // on that filesystem) so callers never see a partial file.
            const bytes = cwd.readFileAlloc(io, artifact_path, a, .limited(64 * 1024 * 1024)) catch {
                return fail(arena, a, try std.fmt.allocPrint(a, "finalizing artifact failed: CrossDevice copy read failed", .{}));
            };
            var rnd: [8]u8 = undefined;
            io.random(&rnd);
            const tmp_path = try std.fmt.allocPrint(a, "{s}.tmp-{x}", .{ output_path, rnd });
            {
                var tmp_file = cwd.createFile(io, tmp_path, .{ .permissions = .executable_file }) catch {
                    return fail(arena, a, try std.fmt.allocPrint(a, "finalizing artifact failed: CrossDevice copy write failed", .{}));
                };
                defer tmp_file.close(io);
                tmp_file.writeStreamingAll(io, bytes) catch {
                    cwd.deleteFile(io, tmp_path) catch {};
                    return fail(arena, a, try std.fmt.allocPrint(a, "finalizing artifact failed: CrossDevice copy write failed", .{}));
                };
            }
            cwd.rename(tmp_path, cwd, output_path, io) catch {
                cwd.deleteFile(io, tmp_path) catch {};
                return fail(arena, a, try std.fmt.allocPrint(a, "finalizing artifact failed: CrossDevice copy rename failed", .{}));
            };
        },
        else => return fail(arena, a, try std.fmt.allocPrint(a, "finalizing artifact failed: {s}", .{@errorName(err)})),
    };
    cleanup_workspace = false;
    if (!options.keep_source) {
        cwd.deleteTree(io, workspace_path) catch {};
    }

    return .{
        .arena = arena,
        .success = true,
        .timed_out = false,
        .exit_code = 0,
        .stdout = run_result.stdout,
        .stderr = run_result.stderr,
        .stdout_truncated = run_result.stdout_truncated,
        .stderr_truncated = run_result.stderr_truncated,
        .workspace_path = workspace_path,
    };
}

// ---------------------------------------------------------------------------
// Tests: deterministic emission, position-based mangling, escaping,
// limit embedding, and parity of default limits with the interpreter.

const NativeTestUnit = struct {
    lexed: source.LexResult,
    parsed: syntax.ParseResult,
    checked: check.CheckResult,
    lowered: icir.IcirProgram,

    fn deinit(self: *NativeTestUnit) void {
        self.lowered.deinit();
        self.checked.deinit(std.testing.allocator);
        self.parsed.deinit(std.testing.allocator);
        self.lexed.deinit(std.testing.allocator);
    }
};

fn lowerSource(src: []const u8) !NativeTestUnit {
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
    const lowered = try icir.lowerProgram(std.testing.allocator, &checked.hir.?);
    var verify = try icir.verifyProgram(std.testing.allocator, &lowered);
    defer verify.deinit(std.testing.allocator);
    try std.testing.expect(verify.ok());
    return .{
        .lexed = lexed,
        .parsed = parsed,
        .checked = checked,
        .lowered = lowered,
    };
}

fn emitSource(src: []const u8, options: EmitOptions) !struct { unit: NativeTestUnit, emitted: EmitResult } {
    var unit = try lowerSource(src);
    errdefer unit.deinit();
    const emitted = try emitZig(std.testing.allocator, &unit.lowered, options);
    return .{ .unit = unit, .emitted = emitted };
}

fn expectContains(haystack: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, haystack, needle) == null) {
        std.debug.print("emitted source missing expected substring: {s}\n", .{needle});
        return error.TestUnexpectedResult;
    }
}

test "native emitter: hello emits deterministic self-contained source" {
    var result = try emitSource("say \"Hello, World!\"\n", .{});
    defer result.unit.deinit();
    defer result.emitted.deinit();

    const src = result.emitted.source;
    try expectContains(src, "const std = @import(\"std\");");
    try expectContains(src, "fn sayRtSayText(");
    try expectContains(src, "sayRtCharge(1)");
    try expectContains(src, "fn sayRtEntry() SayErr!void");
    try expectContains(src, "pub fn main(init: std.process.Init) !u8");
    try expectContains(src, "sayRtState");
    try expectContains(src, "sayRtFlush() catch");
    try expectContains(src, "sayRtConcat(");
    try expectContains(src, "fn sayRtDiv(");

    // Determinism: emitting again yields identical bytes.
    var again = try emitZig(std.testing.allocator, &result.unit.lowered, .{});
    defer again.deinit();
    try std.testing.expectEqualStrings(src, again.source);
}

test "native emitter: fib function shape and checked helpers" {
    const fib_src =
        "define fib with n as integer returning integer:\n" ++
        "    if n is less than 2:\n" ++
        "        return n\n" ++
        "    return fib(n - 1) + fib(n - 2)\n" ++
        "\n" ++
        "say fib(10)\n";
    var result = try emitSource(fib_src, .{});
    defer result.unit.deinit();
    defer result.emitted.deinit();
    const src = result.emitted.source;

    try expectContains(src, "fn sayFn0(sayArg0: i64) SayErr!i64");
    try expectContains(src, "try sayFn0(");
    try expectContains(src, "sayRtDepthEnter()");
    try expectContains(src, "defer sayRtDepthLeave();");
    try expectContains(src, "try sayRtAdd(");
    try expectContains(src, "try sayRtSub(");
    // User identifier mangling: function and parameter names never appear.
    try std.testing.expect(std.mem.indexOf(u8, src, "fib") == null);
    try std.testing.expect(std.mem.indexOf(u8, src, "sayArg0") != null);
}

test "native emitter: user identifiers are never emitted (mangling)" {
    const src_text =
        "define zzUserFn with zzUserVar as integer returning integer:\n" ++
        "    return zzUserVar\n" ++
        "mutable zzUserMut be zzUserFn(4)\n" ++
        "set zzUserMut to zzUserMut - 1\n" ++
        "say zzUserMut\n";
    var result = try emitSource(src_text, .{});
    defer result.unit.deinit();
    defer result.emitted.deinit();
    try std.testing.expect(std.mem.indexOf(u8, result.emitted.source, "zzUserFn") == null);
    try std.testing.expect(std.mem.indexOf(u8, result.emitted.source, "zzUserVar") == null);
    try std.testing.expect(std.mem.indexOf(u8, result.emitted.source, "zzUserMut") == null);
    try expectContains(result.emitted.source, "fn sayFn0(sayArg0: i64) SayErr!i64");
}

test "native emitter: escapes text literals and keeps raw UTF-8" {
    const say_src = "say \"a\\\"b\\\\c\\n\\té\"\n";
    var result = try emitSource(say_src, .{});
    defer result.unit.deinit();
    defer result.emitted.deinit();
    const src = result.emitted.source;
    try expectContains(src, "\\\"");
    try expectContains(src, "\\\\");
    try expectContains(src, "\\n");
    try expectContains(src, "é");
    // The literal appears on a register assignment line.
    try expectContains(src, " = \"a\\\"b\\\\c\\n\\té\";");
}

test "native emitter: limits are embedded and null means unbounded" {
    var result = try emitSource("say 1\n", .{
        .limits = .{
            .steps = 5,
            .call_depth = null,
            .input_bytes = 10,
            .text_bytes = null,
            .output_bytes = 7,
        },
    });
    defer result.unit.deinit();
    defer result.emitted.deinit();
    const src = result.emitted.source;
    try expectContains(src, "const steps: ?u64 = 5;");
    try expectContains(src, "const call_depth: ?u32 = null;");
    try expectContains(src, "const input_bytes: ?u128 = 10;");
    try expectContains(src, "const text_bytes: ?u128 = null;");
    try expectContains(src, "const output_bytes: ?u128 = 7;");
}

test "native emitter: default limits match the interpreter profile" {
    const eval = @import("eval.zig");
    const defaults = NativeLimits{};
    try std.testing.expectEqual(eval.default_limits.steps, defaults.steps);
    try std.testing.expectEqual(eval.default_limits.call_depth, defaults.call_depth);
    try std.testing.expectEqual(eval.default_limits.input_bytes, defaults.input_bytes);
    try std.testing.expectEqual(eval.default_limits.text_bytes, defaults.text_bytes);
    try std.testing.expectEqual(eval.default_limits.output_bytes, defaults.output_bytes);
}

test "native emitter: text ops, comparisons, repeat check, and stop emit correctly" {
    const src_text =
        "mutable count be 0\n" ++
        "repeat 3 times:\n" ++
        "    set count to count + 1\n" ++
        "let name be read text\n" ++
        "if \"a\" is less than name:\n" ++
        "    say name + \"!\"\n" ++
        "else:\n" ++
        "    stop\n";
    var result = try emitSource(src_text, .{});
    defer result.unit.deinit();
    defer result.emitted.deinit();
    const src = result.emitted.source;
    try expectContains(src, "return error.NegativeRepeatCount;");
    try expectContains(src, "sayRtConcat(");
    try expectContains(src, "std.mem.order(u8,");
    try expectContains(src, "return error.Stop;");
    try expectContains(src, "sayRtReadText()");
    try expectContains(src, "try sayRtCharge(1);");
}
