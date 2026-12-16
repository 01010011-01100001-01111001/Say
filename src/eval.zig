//! Reference interpreter over Typed HIR (Milestone 2, interpreter slice).
//!
//! Executes HIR directly (ADR-0005: the interpreter is the semantic
//! oracle and does not migrate to ICIR). Evaluation order is the
//! deterministic order of core §7.6: operands and call arguments are
//! evaluated left to right, `and`/`or` short-circuit, `set` evaluates
//! its value against the old binding before assigning, and a `repeat`
//! count is evaluated exactly once. Arithmetic is checked (§7.2),
//! including the `INT64_MIN % -1 == 0` special case.
//!
//! Logical resource accounting follows type-system §8 exactly: every
//! charge is checked before the event it pays for takes observable
//! effect, and a limit is exceeded only when a charge would push a
//! counter *past* its limit (reaching it exactly is allowed). The
//! bounded reference interpreter runs under `default_limits` (the
//! proposed profile values of Agent IR design §10, confirmed at M2);
//! a host may lower them, raise them, or pass all-`null` limits for an
//! unbounded run.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const Span = source.Span;

pub const Value = union(enum) {
    integer: i64,
    boolean: bool,
    text: []const u8,
    unit,
};

pub const RuntimeErrorKind = enum {
    integer_overflow,
    division_by_zero,
    negative_repeat_count,
    unexpected_end_of_input,
    invalid_input_encoding,
    output_failure,

    pub fn asStr(self: RuntimeErrorKind) []const u8 {
        return switch (self) {
            .integer_overflow => "IntegerOverflow",
            .division_by_zero => "DivisionByZero",
            .negative_repeat_count => "NegativeRepeatCount",
            .unexpected_end_of_input => "UnexpectedEndOfInput",
            .invalid_input_encoding => "InvalidInputEncoding",
            .output_failure => "OutputFailure",
        };
    }
};

pub const LimitKind = enum {
    steps,
    call_depth,
    input_bytes,
    text_bytes,
    output_bytes,

    pub fn asStr(self: LimitKind) []const u8 {
        return switch (self) {
            .steps => "steps",
            .call_depth => "call_depth",
            .input_bytes => "input_bytes",
            .text_bytes => "text_bytes",
            .output_bytes => "output_bytes",
        };
    }
};

/// Logical resource limits (type-system §8). A `null` field means that
/// counter is unbounded for this run.
pub const Limits = struct {
    steps: ?u64 = null,
    call_depth: ?u32 = null,
    input_bytes: ?u64 = null,
    text_bytes: ?u64 = null,
    output_bytes: ?u64 = null,
};

/// Bounded-host default profile: the proposed values from Agent IR
/// design §10, confirmed at M2. Hosts may lower them; raising them or
/// passing all-`null` limits is an unbounded host choice.
pub const default_limits: Limits = .{
    .steps = 1_000_000,
    .call_depth = 1024,
    .input_bytes = 1024 * 1024,
    .text_bytes = 16 * 1024 * 1024,
    .output_bytes = 1024 * 1024,
};

pub const Outcome = union(enum) {
    completed,
    stopped,
    runtime_error: struct { kind: RuntimeErrorKind, span: Span },
    limit_exceeded: struct { kind: LimitKind, span: Span },
};

pub const RunOptions = struct {
    stdin: []const u8 = "",
    limits: Limits = default_limits,
};

/// Logical resource usage counters at termination (type-system §8).
pub const Usage = struct {
    steps: u64 = 0,
    input_bytes: u128 = 0,
    text_bytes: u128 = 0,
    output_bytes: u128 = 0,
    max_call_depth: u32 = 0,
};

pub const RunResult = struct {
    arena: std.heap.ArenaAllocator,
    stdout: []u8,
    outcome: Outcome,
    usage: Usage = .{},

    pub fn deinit(self: *RunResult) void {
        self.arena.deinit();
    }
};

const ExecError = error{ OutOfMemory, Stopped, Trap, LimitExceeded };

const Flow = enum { normal, returned, break_loop, continue_loop };

const Scope = struct {
    values: std.AutoHashMap(u32, Value),
};

const Frame = struct {
    scopes: std.ArrayList(Scope),
};

const Interpreter = struct {
    program: *const check.HirProgram,
    arena: Allocator,
    stdout: std.ArrayList(u8),
    stdin: []const u8,
    stdin_pos: usize = 0,
    limits: Limits,
    depth: u32 = 0,
    max_depth_seen: u32 = 0,
    steps: u64 = 0,
    input_used: u128 = 0,
    text_used: u128 = 0,
    output_used: u128 = 0,
    return_value: Value = .unit,
    trap_kind: RuntimeErrorKind = .integer_overflow,
    trap_span: Span = undefined,
    limit_kind: LimitKind = .steps,
    limit_span: Span = undefined,

    fn trap(self: *Interpreter, kind: RuntimeErrorKind, span: Span) ExecError {
        self.trap_kind = kind;
        self.trap_span = span;
        return error.Trap;
    }

    fn limitExceeded(self: *Interpreter, kind: LimitKind, span: Span) ExecError {
        self.limit_kind = kind;
        self.limit_span = span;
        return error.LimitExceeded;
    }

    /// Charges one logical step (type-system §8.1), checked before the
    /// event it pays for. Reaching the limit exactly is allowed.
    fn chargeStep(self: *Interpreter, span: Span) ExecError!void {
        if (self.steps < std.math.maxInt(u64)) self.steps += 1;
        if (self.limits.steps) |limit| {
            if (self.steps > limit) {
                return self.limitExceeded(.steps, span);
            }
        }
    }

    fn chargeText(self: *Interpreter, byte_len: usize, span: Span) ExecError!void {
        self.text_used += byte_len;
        if (self.limits.text_bytes) |limit| {
            if (self.text_used > limit) {
                return self.limitExceeded(.text_bytes, span);
            }
        }
    }

    fn pushScope(self: *Interpreter, frame: *Frame) ExecError!void {
        try frame.scopes.append(self.arena, .{
            .values = std.AutoHashMap(u32, Value).init(self.arena),
        });
    }

    fn popScope(_: *Interpreter, frame: *Frame) void {
        frame.scopes.shrinkRetainingCapacity(frame.scopes.items.len - 1);
    }

    fn declare(_: *Interpreter, frame: *Frame, symbol: u32, value: Value) ExecError!void {
        const scope = &frame.scopes.items[frame.scopes.items.len - 1];
        try scope.values.put(symbol, value);
    }

    fn lookup(_: *Interpreter, frame: *Frame, symbol: u32) ?Value {
        var index = frame.scopes.items.len;
        while (index > 0) {
            index -= 1;
            if (frame.scopes.items[index].values.get(symbol)) |value| return value;
        }
        return null;
    }

    fn assign(_: *Interpreter, frame: *Frame, symbol: u32, value: Value) bool {
        var index = frame.scopes.items.len;
        while (index > 0) {
            index -= 1;
            if (frame.scopes.items[index].values.contains(symbol)) {
                frame.scopes.items[index].values.put(symbol, value) catch return false;
                return true;
            }
        }
        return false;
    }

    fn readLine(self: *Interpreter, span: Span) ExecError!Value {
        // Precedence (§8.3): step charge (done by evalExpr) → input
        // budget check on the whole next line → consumption → UTF-8
        // validation → text budget charge on the stripped result.
        if (self.stdin_pos >= self.stdin.len) {
            return self.trap(.unexpected_end_of_input, span);
        }
        const start = self.stdin_pos;
        var end = start;
        while (end < self.stdin.len and self.stdin[end] != '\n') end += 1;
        const has_newline = end < self.stdin.len;
        const physical_end = if (has_newline) end + 1 else end;
        const physical_bytes: u128 = physical_end - start;
        if (self.limits.input_bytes) |limit| {
            if (self.input_used + physical_bytes > limit) {
                return self.limitExceeded(.input_bytes, span);
            }
        }
        self.input_used += physical_bytes;
        self.stdin_pos = physical_end;

        var content_end = end;
        // CRLF: a CR immediately before LF is part of the terminator.
        if (has_newline and content_end > start and self.stdin[content_end - 1] == '\r') {
            content_end -= 1;
        }
        const line = self.stdin[start..content_end];
        if (!std.unicode.utf8ValidateSlice(line)) {
            return self.trap(.invalid_input_encoding, span);
        }
        try self.chargeText(line.len, span);
        return .{ .text = line };
    }

    fn callFunction(
        self: *Interpreter,
        function_index: usize,
        args: []Value,
        span: Span,
    ) ExecError!Value {
        // The invocation step was already charged by the caller
        // (§8.3: invocation-step charge, then call-depth check).
        if (self.limits.call_depth) |max_depth| {
            if (self.depth + 1 > max_depth) {
                return self.limitExceeded(.call_depth, span);
            }
        }
        const func = self.program.functions[function_index];
        self.depth += 1;
        if (self.depth > self.max_depth_seen) self.max_depth_seen = self.depth;
        defer self.depth -= 1;

        const frame = try self.arena.create(Frame);
        frame.* = .{ .scopes = .empty };
        try self.pushScope(frame);
        for (func.params, args) |param, arg| {
            try self.declare(frame, param.symbol, arg);
        }
        const flow = try self.execBlock(func.body, frame);
        if (flow == .returned) return self.return_value;
        return .unit;
    }

    fn evalExpr(self: *Interpreter, frame: *Frame, expr: *check.HirExpr) ExecError!Value {
        // Pre-order step charge (§8.1): an operator node is charged
        // before its operands; short-circuited operands are never
        // evaluated and never charged.
        try self.chargeStep(expr.span);
        switch (expr.kind) {
            .integer => |v| return .{ .integer = v.value },
            .text => |v| return .{ .text = v.value },
            .boolean => |v| return .{ .boolean = v.value },
            .name => |v| {
                // The checker guarantees the binding exists in this frame.
                return self.lookup(frame, v.symbol) orelse .unit;
            },
            .read_text => return try self.readLine(expr.span),
            .unary => |v| {
                const operand = try self.evalExpr(frame, v.operand);
                return switch (v.op) {
                    .negate => blk: {
                        const x = operand.integer;
                        if (x == std.math.minInt(i64)) {
                            return self.trap(.integer_overflow, expr.span);
                        }
                        break :blk .{ .integer = -x };
                    },
                    .logical_not => .{ .boolean = !operand.boolean },
                };
            },
            .binary => |v| {
                // Short-circuiting logic (§7.6): the right operand is
                // evaluated only when the left does not decide.
                if (v.op == .logic_and) {
                    const left = (try self.evalExpr(frame, v.left)).boolean;
                    if (!left) return .{ .boolean = false };
                    return try self.evalExpr(frame, v.right);
                }
                if (v.op == .logic_or) {
                    const left = (try self.evalExpr(frame, v.left)).boolean;
                    if (left) return .{ .boolean = true };
                    return try self.evalExpr(frame, v.right);
                }
                const left = try self.evalExpr(frame, v.left);
                const right = try self.evalExpr(frame, v.right);
                return try self.applyBinary(v.op, v.op_span, expr.span, left, right);
            },
            .call => |v| {
                var values: std.ArrayList(Value) = .empty;
                errdefer values.deinit(self.arena);
                for (v.args) |arg| {
                    try values.append(self.arena, try self.evalExpr(frame, arg));
                }
                const owned = try values.toOwnedSlice(self.arena);
                // Invocation step, charged after the call node and its
                // arguments, before the callee body (§8.1/§8.3).
                try self.chargeStep(expr.span);
                return try self.callFunction(v.function, owned, expr.span);
            },
        }
    }

    fn applyBinary(self: *Interpreter, op: syntax.BinaryOp, op_span: Span, node_span: Span, left: Value, right: Value) ExecError!Value {
        switch (op) {
            .add => {
                if (left == .integer and right == .integer) {
                    const result = std.math.add(i64, left.integer, right.integer) catch
                        return self.trap(.integer_overflow, op_span);
                    return .{ .integer = result };
                }
                // Text concatenation (§7.4); checker guarantees the types.
                // The logical allocation is charged (overflow-checked
                // length first) before any allocation is attempted (§8.2).
                const total_len = std.math.add(usize, left.text.len, right.text.len) catch
                    return self.limitExceeded(.text_bytes, node_span);
                try self.chargeText(total_len, node_span);
                const joined = try self.arena.alloc(u8, total_len);
                @memcpy(joined[0..left.text.len], left.text);
                @memcpy(joined[left.text.len..], right.text);
                return .{ .text = joined };
            },
            .sub => {
                const result = std.math.sub(i64, left.integer, right.integer) catch
                    return self.trap(.integer_overflow, op_span);
                return .{ .integer = result };
            },
            .mul => {
                const result = std.math.mul(i64, left.integer, right.integer) catch
                    return self.trap(.integer_overflow, op_span);
                return .{ .integer = result };
            },
            .div => {
                if (right.integer == 0) return self.trap(.division_by_zero, op_span);
                if (left.integer == std.math.minInt(i64) and right.integer == -1) {
                    return self.trap(.integer_overflow, op_span);
                }
                return .{ .integer = @divTrunc(left.integer, right.integer) };
            },
            .mod => {
                if (right.integer == 0) return self.trap(.division_by_zero, op_span);
                // AUD-04 special case: INT64_MIN % -1 == 0, no trap.
                if (left.integer == std.math.minInt(i64) and right.integer == -1) {
                    return .{ .integer = 0 };
                }
                return .{ .integer = @rem(left.integer, right.integer) };
            },
            .eq => return .{ .boolean = valuesEqual(left, right) },
            .ne => return .{ .boolean = !valuesEqual(left, right) },
            .lt => return .{ .boolean = compareValues(left, right) == .lt },
            .gt => return .{ .boolean = compareValues(left, right) == .gt },
            .le => return .{ .boolean = compareValues(left, right) != .gt },
            .ge => return .{ .boolean = compareValues(left, right) != .lt },
            .logic_and, .logic_or => unreachable,
        }
    }

    fn valuesEqual(left: Value, right: Value) bool {
        return switch (left) {
            .integer => left.integer == right.integer,
            .boolean => left.boolean == right.boolean,
            .text => std.mem.eql(u8, left.text, right.text),
            .unit => right == .unit,
        };
    }

    fn compareValues(left: Value, right: Value) std.math.Order {
        // Checker guarantees both-integer or both-text; UTF-8 byte order
        // equals scalar order (§7.3).
        return switch (left) {
            .integer => std.math.order(left.integer, right.integer),
            .text => std.mem.order(u8, left.text, right.text),
            else => .eq,
        };
    }

    fn execBlock(self: *Interpreter, stmts: []check.HirStmt, frame: *Frame) ExecError!Flow {
        for (stmts) |*stmt| {
            const flow = try self.execStmt(frame, stmt);
            if (flow != .normal) return flow;
        }
        return .normal;
    }

    fn execStmt(self: *Interpreter, frame: *Frame, stmt: *check.HirStmt) ExecError!Flow {
        // One step per statement execution, charged when it begins
        // (§8.1); control statements charge once on entry.
        try self.chargeStep(stmt.span());
        switch (stmt.*) {
            .let_binding => |*v| {
                const value = try self.evalExpr(frame, v.value);
                try self.declare(frame, v.symbol, value);
                return .normal;
            },
            .set => |*v| {
                const value = try self.evalExpr(frame, v.value);
                _ = self.assign(frame, v.symbol, value);
                return .normal;
            },
            .say => |*v| {
                const value = try self.evalExpr(frame, v.value);
                try self.writeSay(value, v.span);
                return .normal;
            },
            .if_stmt => |*v| {
                const condition = (try self.evalExpr(frame, v.condition)).boolean;
                try self.pushScope(frame);
                const flow = if (condition)
                    self.execBlock(v.then_body, frame)
                else if (v.else_body) |else_body|
                    self.execBlock(else_body, frame)
                else
                    .normal;
                const result = flow catch |err| {
                    self.popScope(frame);
                    return err;
                };
                self.popScope(frame);
                return result;
            },
            .while_stmt => |*v| {
                while (true) {
                    const condition = (try self.evalExpr(frame, v.condition)).boolean;
                    if (!condition) break;
                    // One iteration step after a true condition check,
                    // before the body (§8.1). The final false check
                    // charges only its condition nodes.
                    try self.chargeStep(v.span);
                    try self.pushScope(frame);
                    const flow = self.execBlock(v.body, frame) catch |err| {
                        self.popScope(frame);
                        return err;
                    };
                    self.popScope(frame);
                    switch (flow) {
                        .normal, .continue_loop => {},
                        .break_loop => break,
                        .returned => return .returned,
                    }
                }
                return .normal;
            },
            .repeat_stmt => |*v| {
                const count = (try self.evalExpr(frame, v.count)).integer;
                if (count < 0) {
                    return self.trap(.negative_repeat_count, v.span);
                }
                var i: i64 = 0;
                while (i < count) : (i += 1) {
                    // One step per executed iteration (§8.1); the
                    // negative-count check already happened above.
                    try self.chargeStep(v.span);
                    try self.pushScope(frame);
                    const flow = self.execBlock(v.body, frame) catch |err| {
                        self.popScope(frame);
                        return err;
                    };
                    self.popScope(frame);
                    switch (flow) {
                        .normal, .continue_loop => {},
                        .break_loop => break,
                        .returned => return .returned,
                    }
                }
                return .normal;
            },
            .return_stmt => |*v| {
                self.return_value = try self.evalExpr(frame, v.value);
                return .returned;
            },
            .stop_stmt => return error.Stopped,
            .break_stmt => return .break_loop,
            .continue_stmt => return .continue_loop,
            .call_stmt => |*v| {
                _ = try self.evalExpr(frame, v.call);
                return .normal;
            },
        }
    }

    fn execTopLevel(self: *Interpreter, frame: *Frame) ExecError!void {
        for (self.program.items) |*item| {
            if (item.* == .statement) {
                _ = try self.execStmt(frame, &item.statement);
            }
        }
    }

    fn writeSay(self: *Interpreter, value: Value, span: Span) ExecError!void {
        // Render the whole `say` (value + newline) first, check the
        // output budget against it, and only then write (§8.2/§8.3):
        // an exhausted budget writes nothing for this `say`.
        const rendered: []const u8 = switch (value) {
            .integer => |x| std.fmt.allocPrint(self.arena, "{d}\n", .{x}) catch
                return self.trap(.output_failure, span),
            .boolean => |b| if (b) "true\n" else "false\n",
            .text => |t| blk: {
                const buf = try self.arena.alloc(u8, t.len + 1);
                @memcpy(buf[0..t.len], t);
                buf[t.len] = '\n';
                break :blk buf;
            },
            .unit => "",
        };
        if (self.limits.output_bytes) |limit| {
            if (self.output_used + rendered.len > limit) {
                return self.limitExceeded(.output_bytes, span);
            }
        }
        self.output_used += rendered.len;
        try self.stdout.appendSlice(self.arena, rendered);
    }
};

/// Runs a checked HIR program to completion (or to a trap/stop/limit).
///
/// Output already produced before a trap remains in `stdout` (§12.1).
/// The caller owns the result and must call `deinit`.
pub fn run(allocator: Allocator, program: *const check.HirProgram, options: RunOptions) !RunResult {
    var arena = std.heap.ArenaAllocator.init(allocator);
    errdefer arena.deinit();
    const arena_alloc = arena.allocator();

    var interp = Interpreter{
        .program = program,
        .arena = arena_alloc,
        .stdout = .empty,
        .stdin = options.stdin,
        .limits = options.limits,
    };
    errdefer interp.stdout.deinit(arena_alloc);

    const frame = try arena_alloc.create(Frame);
    frame.* = .{ .scopes = .empty };
    try interp.pushScope(frame);

    var outcome: Outcome = .completed;
    interp.execTopLevel(frame) catch |err| switch (err) {
        error.Stopped => outcome = .stopped,
        error.Trap => outcome = .{ .runtime_error = .{
            .kind = interp.trap_kind,
            .span = interp.trap_span,
        } },
        error.LimitExceeded => outcome = .{ .limit_exceeded = .{
            .kind = interp.limit_kind,
            .span = interp.limit_span,
        } },
        error.OutOfMemory => return error.OutOfMemory,
    };

    const stdout = try interp.stdout.toOwnedSlice(arena_alloc);
    return .{
        .arena = arena,
        .stdout = stdout,
        .outcome = outcome,
        .usage = .{
            .steps = interp.steps,
            .input_bytes = interp.input_used,
            .text_bytes = interp.text_used,
            .output_bytes = interp.output_used,
            .max_call_depth = interp.max_depth_seen,
        },
    };
}

// ---------------------------------------------------------------------------
// Tests: exact §13 outputs, INT edge fixtures, evaluation order and
// short-circuiting, control flow, input handling, and error kinds.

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

const RunOutcome = struct { unit: CheckedUnit, run: RunResult };

fn runSource(src: []const u8, stdin: []const u8) !RunOutcome {
    return try runSourceOpts(src, .{ .stdin = stdin });
}

fn runSourceOpts(src: []const u8, options: RunOptions) !RunOutcome {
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
    var checked = try check.checkProgram(std.testing.allocator, &parsed.program);
    errdefer {
        var copy = checked;
        copy.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 0), lexed.diagnostics.items.len);
    try std.testing.expectEqual(@as(usize, 0), parsed.diagnostics.items.len);
    try std.testing.expectEqual(@as(usize, 0), checked.diagnostics.items.len);
    const run_result = try run(std.testing.allocator, &checked.hir.?, options);
    return .{ .unit = .{ .lexed = lexed, .parsed = parsed, .checked = checked }, .run = run_result };
}

fn expectOutput(src: []const u8, stdin: []const u8, expected_stdout: []const u8) !void {
    var outcome = try runSource(src, stdin);
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqual(Outcome.completed, outcome.run.outcome);
    try std.testing.expectEqualStrings(expected_stdout, outcome.run.stdout);
}

fn expectPassWithLimits(src: []const u8, stdin: []const u8, limits: Limits, expected_stdout: []const u8) !void {
    var outcome = try runSourceOpts(src, .{ .stdin = stdin, .limits = limits });
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqual(Outcome.completed, outcome.run.outcome);
    try std.testing.expectEqualStrings(expected_stdout, outcome.run.stdout);
}

fn expectLimitWith(src: []const u8, stdin: []const u8, limits: Limits, kind: LimitKind, expected_stdout: []const u8) !void {
    var outcome = try runSourceOpts(src, .{ .stdin = stdin, .limits = limits });
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqualStrings(expected_stdout, outcome.run.stdout);
    try std.testing.expect(outcome.run.outcome == .limit_exceeded);
    try std.testing.expectEqual(kind, outcome.run.outcome.limit_exceeded.kind);
}

fn expectTrap(src: []const u8, stdin: []const u8, kind: RuntimeErrorKind, expected_stdout: []const u8) !void {
    var outcome = try runSource(src, stdin);
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqualStrings(expected_stdout, outcome.run.stdout);
    try std.testing.expect(outcome.run.outcome == .runtime_error);
    try std.testing.expectEqual(kind, outcome.run.outcome.runtime_error.kind);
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

test "core §13 examples produce exact outputs" {
    try expectOutput(hello_src, "", "Hello, World!\n");
    try expectOutput(loop_src, "", "4\n");
    try expectOutput(cond_src, "", "pass\n");
    try expectOutput(fib_src, "", "55\n");
    try expectOutput(while_src, "", "3\n");
    try expectOutput(input_src, "Ada\n", "Hello, Ada!\n");
}

test "INT fixtures: boundaries and overflow traps" {
    const m_src =
        "let m be -9223372036854775807 - 1\n" ++
        "say m % -1\n";
    try expectOutput(m_src, "", "0\n"); // INT-01 special case, no trap
    try expectTrap("let m be -9223372036854775807 - 1\nsay m / -1\n", "", .integer_overflow, ""); // INT-02
    try expectTrap("let m be -9223372036854775807 - 1\nsay -m\n", "", .integer_overflow, ""); // INT-03
    try expectTrap("say \"before\"\nsay 9223372036854775807 + 1\n", "", .integer_overflow, "before\n"); // INT-04, prior output kept
    try expectTrap("say 9223372036854775807 - -1\n", "", .integer_overflow, ""); // INT-05
    try expectTrap("let m be -9223372036854775807 - 1\nsay m * -1\n", "", .integer_overflow, ""); // INT-06a
    try expectTrap("say 3037000500 * 3037000500\n", "", .integer_overflow, ""); // INT-06b
    try expectOutput("say 9223372036854775807\nlet m be -9223372036854775807 - 1\nsay m\n", "", "9223372036854775807\n-9223372036854775808\n"); // INT-07
    try expectTrap("say 5 % 0\n", "", .division_by_zero, ""); // INT-08a
    try expectTrap("say 5 / 0\n", "", .division_by_zero, ""); // INT-08b
}

test "division truncates toward zero and modulo follows the dividend" {
    try expectOutput("say -7 / 2\nsay -7 % 2\nsay 7 % -2\nsay 7 / 2\n", "", "-3\n-1\n1\n3\n");
}

test "negative repeat count traps; count evaluates exactly once" {
    try expectTrap("repeat -1 times:\n    say 1\n", "", .negative_repeat_count, "");
    // Count snapshot: zeroing n inside the body does not stop the loop.
    try expectOutput(
        "mutable n be 3\n" ++
            "repeat n times:\n" ++
            "    set n to 0\n" ++
            "    say \"x\"\n",
        "",
        "x\nx\nx\n",
    );
}

test "input: EOF, CRLF stripping, unterminated final line, invalid UTF-8" {
    try expectTrap(input_src, "", .unexpected_end_of_input, "");
    try expectOutput(input_src, "Ada\r\n", "Hello, Ada!\n");
    try expectOutput(input_src, "Ada", "Hello, Ada!\n");
    try expectTrap("let line be read text\nsay line\n", "\xFF\n", .invalid_input_encoding, "");
}

test "short-circuiting and left-to-right evaluation order are observable" {
    try expectOutput(
        "define t returning boolean:\n    say \"t\"\n    return true\n" ++
            "define f returning boolean:\n    say \"f\"\n    return false\n" ++
            "say f() and t()\n" ++
            "say t() or f()\n" ++
            "say t() and f()\n",
        "",
        "f\nfalse\nt\ntrue\nt\nf\nfalse\n",
    );
    try expectOutput(
        "define a returning text:\n    say \"a\"\n    return \"A\"\n" ++
            "define b returning text:\n    say \"b\"\n    return \"B\"\n" ++
            "say a() + b()\n",
        "",
        "a\nb\nAB\n",
    );
}

test "loop bodies get fresh bindings each iteration" {
    try expectOutput(
        "repeat 2 times:\n" ++
            "    let y be read text\n" ++
            "    say y\n",
        "one\ntwo\n",
        "one\ntwo\n",
    );
}

test "continue skips to the next iteration; stop ends from inside a function" {
    try expectOutput(
        "mutable count be 0\n" ++
            "while count is less than 5:\n" ++
            "    set count to count + 1\n" ++
            "    if count is equal to 3:\n" ++
            "        continue\n" ++
            "    say count\n",
        "",
        "1\n2\n4\n5\n",
    );
    var outcome = try runSource(
        "define p:\n    say \"in\"\n    stop\n" ++
            "p()\n" ++
            "say \"after\"\n",
        "",
    );
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqual(Outcome.stopped, outcome.run.outcome);
    try std.testing.expectEqualStrings("in\n", outcome.run.stdout);
}

test "runaway recursion reports limit_exceeded instead of crashing the host" {
    var outcome = try runSource(
        "define f returning integer:\n    return f() + 1\nsay f()\n",
        "",
    );
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expect(outcome.run.outcome == .limit_exceeded);
    try std.testing.expectEqual(LimitKind.call_depth, outcome.run.outcome.limit_exceeded.kind);
}

test "RES fixtures: exact logical accounting at the boundaries" {
    // RES-01: say + literal = 2 steps; limit 1 stops at the literal
    // charge with no output, limit 2 passes.
    try expectLimitWith(hello_src, "", .{ .steps = 1 }, .steps, "");
    try expectPassWithLimits(hello_src, "", .{ .steps = 2 }, "Hello, World!\n");

    // RES-02: arithmetic example = 8 steps exactly.
    const arith_src =
        "mutable count be 40\n" ++
        "set count to count + 2\n" ++
        "say count\n";
    try expectPassWithLimits(arith_src, "", .{ .steps = 8 }, "42\n");
    try expectLimitWith(arith_src, "", .{ .steps = 7 }, .steps, "");

    // RES-03: repeat x3 example = 21 steps exactly.
    const repeat3_src =
        "mutable count be 0\n" ++
        "repeat 3 times:\n" ++
        "    set count to count + 1\n" ++
        "say count\n";
    try expectPassWithLimits(repeat3_src, "", .{ .steps = 21 }, "3\n");
    try expectLimitWith(repeat3_src, "", .{ .steps = 20 }, .steps, "");

    // §8.4 input example = 8 steps, 4 input bytes, 24 text bytes.
    try expectPassWithLimits(input_src, "Ada\n", .{ .steps = 8 }, "Hello, Ada!\n");
    try expectLimitWith(input_src, "Ada\n", .{ .steps = 7 }, .steps, "");

    // RES-04: text_bytes 24 passes; 23 stops at the outer concat.
    try expectPassWithLimits(input_src, "Ada\n", .{ .text_bytes = 24 }, "Hello, Ada!\n");
    try expectLimitWith(input_src, "Ada\n", .{ .text_bytes = 23 }, .text_bytes, "");

    // RES-05: the whole line (4 bytes incl. LF) is measured before
    // consumption; 3 stops, 4 passes.
    try expectLimitWith(input_src, "Ada\n", .{ .input_bytes = 3 }, .input_bytes, "");
    try expectPassWithLimits(input_src, "Ada\n", .{ .input_bytes = 4 }, "Hello, Ada!\n");

    // RES-06: countdown(2) reaches depth 3; limit 2 stops there.
    const countdown_src =
        "define countdown with n as integer returning integer:\n" ++
        "    if n is equal to 0:\n" ++
        "        return 0\n" ++
        "    return countdown(n - 1)\n" ++
        "say countdown(2)\n";
    try expectLimitWith(countdown_src, "", .{ .call_depth = 2 }, .call_depth, "");
    try expectPassWithLimits(countdown_src, "", .{ .call_depth = 3 }, "0\n");

    // RES-07: whole-say output check (13 chars + newline = 14).
    try expectLimitWith(hello_src, "", .{ .output_bytes = 13 }, .output_bytes, "");
    try expectPassWithLimits(hello_src, "", .{ .output_bytes = 14 }, "Hello, World!\n");

    // RES-08: while/break example = 42 steps exactly.
    try expectPassWithLimits(while_src, "", .{ .steps = 42 }, "3\n");
    try expectLimitWith(while_src, "", .{ .steps = 41 }, .steps, "");
}

test "accounting accumulates and literals charge no text bytes" {
    // Output bytes accumulate across says; the failing say writes nothing.
    try expectPassWithLimits("say \"ab\"\nsay \"cd\"\n", "", .{ .output_bytes = 6 }, "ab\ncd\n");
    try expectLimitWith("say \"ab\"\nsay \"cd\"\n", "", .{ .output_bytes = 5 }, .output_bytes, "ab\n");
    // Input bytes accumulate across lines, measured before consumption.
    try expectLimitWith(
        "let a be read text\nlet b be read text\nsay a + b\n",
        "ab\ncd\n",
        .{ .input_bytes = 5 },
        .input_bytes,
        "",
    );
    // A discarded read result still charges its text bytes at production.
    try expectLimitWith("let x be read text\nsay \"done\"\n", "Ada\n", .{ .text_bytes = 2 }, .text_bytes, "");
    // Text literals charge 0 text bytes (§8.2).
    try expectPassWithLimits("say \"hi\"\n", "", .{ .text_bytes = 0 }, "hi\n");
}

test "procedures, text rendering, and boolean rendering" {
    try expectOutput(
        "define greet with name as text:\n    say \"Hello, \" + name\n" ++
            "greet(\"Ada\")\n" ++
            "say true\n" ++
            "say 1 is less than 2 and 3 is greater than 2\n",
        "",
        "Hello, Ada\ntrue\ntrue\n",
    );
}
