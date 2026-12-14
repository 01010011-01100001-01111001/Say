const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const check = @import("check.zig");
const Span = source.Span;
const HirProgram = check.HirProgram;
const HirStmt = check.HirStmt;
const HirExpr = check.HirExpr;

pub const TrapCode = enum {
    R001, // Overflow
    R002, // Invalid input
    R003, // Negative repetition
    R004, // Failed I/O

    pub fn asStr(self: TrapCode) []const u8 {
        return @tagName(self);
    }
};

pub const Trap = struct {
    code: TrapCode,
    span: Span,
};

pub const Value = union(enum) {
    integer: i64,
    boolean: bool,
    text: []const u8,
};

pub const EvalOptions = struct {
    step_budget: ?u64 = null,
};

pub const EvalOutcome = struct {
    exit_code: u8,
    trap: ?Trap,
    stdout: []u8,
    stderr: []u8,
    steps: u64,
    budget_exceeded: bool = false,

    pub fn deinit(self: *EvalOutcome, allocator: Allocator) void {
        allocator.free(self.stdout);
        allocator.free(self.stderr);
    }
};

/// Parse one line from stdin according to SAY section 3.2:
/// - Strip LF and optional preceding CR.
/// - Accept final unterminated line.
/// - Accept optional '-' followed by ASCII decimal digits in i64 range.
/// - Reject whitespace, '+', EOF before any bytes, empty lines, malformed values.
pub fn parseInputLine(stdin: []const u8, cursor: *usize) ?i64 {
    if (cursor.* >= stdin.len) return null;
    const start = cursor.*;
    var end = start;
    while (end < stdin.len and stdin[end] != '\n') : (end += 1) {}
    const next_cursor = if (end < stdin.len) end + 1 else end;
    cursor.* = next_cursor;

    var line = stdin[start..end];
    if (line.len > 0 and line[line.len - 1] == '\r') {
        line = line[0 .. line.len - 1];
    }
    if (line.len == 0) return null;

    var idx: usize = 0;
    if (line[0] == '-') {
        idx = 1;
        if (line.len == 1) return null;
    }
    while (idx < line.len) : (idx += 1) {
        if (!std.ascii.isDigit(line[idx])) return null;
    }
    return std.fmt.parseInt(i64, line, 10) catch null;
}

pub fn eval(
    allocator: Allocator,
    prog: *const HirProgram,
    stdin: []const u8,
    options: EvalOptions,
) !EvalOutcome {
    var stdout_buf: std.ArrayList(u8) = .empty;
    errdefer stdout_buf.deinit(allocator);
    var stderr_buf: std.ArrayList(u8) = .empty;
    errdefer stderr_buf.deinit(allocator);

    const slots = try allocator.alloc(?Value, prog.vars.len);
    defer allocator.free(slots);
    @memset(slots, null);

    var vm = Evaluator{
        .allocator = allocator,
        .prog = prog,
        .slots = slots,
        .stdin = stdin,
        .stdin_cursor = 0,
        .stdout = &stdout_buf,
        .step_budget = options.step_budget,
    };

    const res = vm.execStmts(prog.statements) catch |err| switch (err) {
        error.Trap => {
            const t = vm.trap.?;
            try stderr_buf.print(allocator, "{s} at {d}:{d}\n", .{
                t.code.asStr(),
                t.span.line,
                t.span.col,
            });
            return EvalOutcome{
                .exit_code = 3,
                .trap = t,
                .stdout = try stdout_buf.toOwnedSlice(allocator),
                .stderr = try stderr_buf.toOwnedSlice(allocator),
                .steps = vm.steps,
                .budget_exceeded = false,
            };
        },
        error.BudgetExceeded => {
            try stderr_buf.appendSlice(allocator, "harness: step budget exceeded\n");
            return EvalOutcome{
                .exit_code = 4,
                .trap = null,
                .stdout = try stdout_buf.toOwnedSlice(allocator),
                .stderr = try stderr_buf.toOwnedSlice(allocator),
                .steps = vm.steps,
                .budget_exceeded = true,
            };
        },
        else => return err,
    };
    _ = res;

    return EvalOutcome{
        .exit_code = 0,
        .trap = null,
        .stdout = try stdout_buf.toOwnedSlice(allocator),
        .stderr = try stderr_buf.toOwnedSlice(allocator),
        .steps = vm.steps,
        .budget_exceeded = false,
    };
}

const EvalError = error{
    Trap,
    BudgetExceeded,
    OutOfMemory,
};

const Evaluator = struct {
    allocator: Allocator,
    prog: *const HirProgram,
    slots: []?Value,
    stdin: []const u8,
    stdin_cursor: usize,
    stdout: *std.ArrayList(u8),
    steps: u64 = 0,
    step_budget: ?u64 = null,
    trap: ?Trap = null,

    fn tick(self: *Evaluator) EvalError!void {
        self.steps += 1;
        if (self.step_budget) |budget| {
            if (self.steps > budget) return error.BudgetExceeded;
        }
    }

    fn raiseTrap(self: *Evaluator, code: TrapCode, span: Span) EvalError {
        self.trap = .{ .code = code, .span = span };
        return error.Trap;
    }

    fn execStmts(self: *Evaluator, stmts: []const HirStmt) EvalError!void {
        for (stmts) |s| {
            try self.execStmt(s);
        }
    }

    fn execStmt(self: *Evaluator, stmt: HirStmt) EvalError!void {
        try self.tick();
        switch (stmt) {
            .let_input => |s| {
                const v = parseInputLine(self.stdin, &self.stdin_cursor) orelse {
                    return self.raiseTrap(.R002, s.kw_span);
                };
                self.slots[s.var_id] = .{ .integer = v };
            },
            .let_expr => |s| {
                const v = try self.evalExpr(s.value, null);
                self.slots[s.var_id] = v;
            },
            .set => |s| {
                const v = try self.evalExpr(s.value, null);
                self.slots[s.var_id] = v;
            },
            .say => |s| {
                const v = try self.evalExpr(s.value, null);
                switch (v) {
                    .integer => |n| try self.stdout.print(self.allocator, "{d}\n", .{n}),
                    .boolean => |b| try self.stdout.appendSlice(self.allocator, if (b) "true\n" else "false\n"),
                    .text => |t| {
                        try self.stdout.appendSlice(self.allocator, t);
                        try self.stdout.append(self.allocator, '\n');
                    },
                }
            },
            .find => |s| {
                const lo = (try self.evalExpr(s.lower, null)).integer;
                const hi = (try self.evalExpr(s.upper, null)).integer;
                var acc: i64 = 0;
                if (lo <= hi) {
                    var cur: i64 = lo;
                    while (true) {
                        try self.tick();
                        const term: i64 = if (s.squares) blk: {
                            const mul_res = @mulWithOverflow(cur, cur);
                            if (mul_res[1] != 0) return self.raiseTrap(.R001, s.kw_span);
                            break :blk mul_res[0];
                        } else cur;
                        const add_res = @addWithOverflow(acc, term);
                        if (add_res[1] != 0) return self.raiseTrap(.R001, s.kw_span);
                        acc = add_res[0];
                        if (cur == hi) break;
                        cur += 1;
                    }
                }
                self.slots[s.var_id] = .{ .integer = acc };
            },
            .if_stmt => |s| {
                const cond = (try self.evalExpr(s.cond, null)).boolean;
                if (cond) {
                    try self.execStmts(s.then_body);
                } else if (s.else_body) |eb| {
                    try self.execStmts(eb);
                }
            },
            .repeat => |s| {
                const count = (try self.evalExpr(s.count, null)).integer;
                if (count < 0) return self.raiseTrap(.R003, s.kw_span);
                var iter: i64 = 0;
                while (iter < count) : (iter += 1) {
                    try self.tick();
                    try self.execStmts(s.body);
                }
            },
        }
    }

    fn evalExpr(self: *Evaluator, expr: *const HirExpr, param_val: ?i64) EvalError!Value {
        try self.tick();
        switch (expr.kind) {
            .integer => |v| return .{ .integer = v },
            .boolean => |v| return .{ .boolean = v },
            .string => |v| return .{ .text = v },
            .var_ref => |id| return self.slots[id].?,
            .param_ref => return .{ .integer = param_val.? },
            .call => |c| {
                const arg_val = (try self.evalExpr(c.arg, param_val)).integer;
                const func = self.prog.functions[c.func_id];
                return try self.evalExpr(func.body, arg_val);
            },
            .binary => |b| {
                const lv = try self.evalExpr(b.left, param_val);
                const rv = try self.evalExpr(b.right, param_val);
                switch (b.op) {
                    .add => {
                        const r = @addWithOverflow(lv.integer, rv.integer);
                        if (r[1] != 0) return self.raiseTrap(.R001, b.op_span);
                        return .{ .integer = r[0] };
                    },
                    .sub => {
                        const r = @subWithOverflow(lv.integer, rv.integer);
                        if (r[1] != 0) return self.raiseTrap(.R001, b.op_span);
                        return .{ .integer = r[0] };
                    },
                    .mul => {
                        const r = @mulWithOverflow(lv.integer, rv.integer);
                        if (r[1] != 0) return self.raiseTrap(.R001, b.op_span);
                        return .{ .integer = r[0] };
                    },
                    .lt => return .{ .boolean = lv.integer < rv.integer },
                    .gt => return .{ .boolean = lv.integer > rv.integer },
                    .eq => return switch (lv) {
                        .integer => |li| .{ .boolean = li == rv.integer },
                        .boolean => |lb| .{ .boolean = lb == rv.boolean },
                        .text => |lt| .{ .boolean = std.mem.eql(u8, lt, rv.text) },
                    },
                }
            },
        }
    }
};
