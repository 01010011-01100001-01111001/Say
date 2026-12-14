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
//! Logical resource accounting (steps/bytes/depth charging) is the
//! following M2 slice. Until it lands, `RunOptions.max_call_depth`
//! (default 1024) is a host safety guard so runaway recursion reports
//! `limit_exceeded` (`call_depth`) instead of crashing the host process;
//! an unbounded host may pass `null`.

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

pub const LimitKind = enum { call_depth };

pub const Outcome = union(enum) {
    completed,
    stopped,
    runtime_error: struct { kind: RuntimeErrorKind, span: Span },
    limit_exceeded: struct { kind: LimitKind, span: Span },
};

pub const RunOptions = struct {
    stdin: []const u8 = "",
    /// Interim host safety guard (see module docs); `null` = unbounded.
    max_call_depth: ?u32 = 1024,
};

pub const RunResult = struct {
    arena: std.heap.ArenaAllocator,
    stdout: []u8,
    outcome: Outcome,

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
    max_call_depth: ?u32,
    depth: u32 = 0,
    return_value: Value = .unit,
    trap_kind: RuntimeErrorKind = .integer_overflow,
    trap_span: Span = undefined,
    limit_span: Span = undefined,

    fn trap(self: *Interpreter, kind: RuntimeErrorKind, span: Span) ExecError {
        self.trap_kind = kind;
        self.trap_span = span;
        return error.Trap;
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
        if (self.stdin_pos >= self.stdin.len) {
            return self.trap(.unexpected_end_of_input, span);
        }
        const start = self.stdin_pos;
        var end = start;
        while (end < self.stdin.len and self.stdin[end] != '\n') end += 1;
        const has_newline = end < self.stdin.len;
        var content_end = end;
        if (has_newline) self.stdin_pos = end + 1 else self.stdin_pos = end;
        // CRLF: a CR immediately before LF is part of the terminator.
        if (has_newline and content_end > start and self.stdin[content_end - 1] == '\r') {
            content_end -= 1;
        }
        const line = self.stdin[start..content_end];
        if (!std.unicode.utf8ValidateSlice(line)) {
            return self.trap(.invalid_input_encoding, span);
        }
        return .{ .text = line };
    }

    fn callFunction(
        self: *Interpreter,
        function_index: usize,
        args: []Value,
        span: Span,
    ) ExecError!Value {
        if (self.max_call_depth) |max_depth| {
            if (self.depth >= max_depth) {
                self.limit_span = span;
                return error.LimitExceeded;
            }
        }
        const func = self.program.functions[function_index];
        self.depth += 1;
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
                return try self.applyBinary(v.op, v.op_span, left, right);
            },
            .call => |v| {
                var values: std.ArrayList(Value) = .empty;
                errdefer values.deinit(self.arena);
                for (v.args) |arg| {
                    try values.append(self.arena, try self.evalExpr(frame, arg));
                }
                const owned = try values.toOwnedSlice(self.arena);
                return try self.callFunction(v.function, owned, expr.span);
            },
        }
    }

    fn applyBinary(self: *Interpreter, op: syntax.BinaryOp, op_span: Span, left: Value, right: Value) ExecError!Value {
        switch (op) {
            .add => {
                if (left == .integer and right == .integer) {
                    const result = std.math.add(i64, left.integer, right.integer) catch
                        return self.trap(.integer_overflow, op_span);
                    return .{ .integer = result };
                }
                // Text concatenation (§7.4); checker guarantees the types.
                const joined = try self.arena.alloc(u8, left.text.len + right.text.len);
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
                try self.writeSay(value);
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

    fn writeSay(self: *Interpreter, value: Value) ExecError!void {
        switch (value) {
            .integer => |x| {
                const rendered = std.fmt.allocPrint(self.arena, "{d}\n", .{x}) catch
                    return self.trap(.output_failure, .{
                        .start = 0,
                        .end = 0,
                        .line = 0,
                        .column = 0,
                        .end_line = 0,
                        .end_column = 0,
                    });
                try self.stdout.appendSlice(self.arena, rendered);
            },
            .boolean => |b| try self.stdout.appendSlice(self.arena, if (b) "true\n" else "false\n"),
            .text => |t| {
                try self.stdout.appendSlice(self.arena, t);
                try self.stdout.append(self.arena, '\n');
            },
            .unit => {},
        }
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
        .max_call_depth = options.max_call_depth,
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
            .kind = .call_depth,
            .span = interp.limit_span,
        } },
        error.OutOfMemory => return error.OutOfMemory,
    };

    const stdout = try interp.stdout.toOwnedSlice(arena_alloc);
    return .{ .arena = arena, .stdout = stdout, .outcome = outcome };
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

fn runSource(src: []const u8, stdin: []const u8) !struct { unit: CheckedUnit, run: RunResult } {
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
    const run_result = try run(std.testing.allocator, &checked.hir.?, .{ .stdin = stdin });
    return .{ .unit = .{ .lexed = lexed, .parsed = parsed, .checked = checked }, .run = run_result };
}

fn expectOutput(src: []const u8, stdin: []const u8, expected_stdout: []const u8) !void {
    var outcome = try runSource(src, stdin);
    defer outcome.unit.deinit();
    defer outcome.run.deinit();
    try std.testing.expectEqual(Outcome.completed, outcome.run.outcome);
    try std.testing.expectEqualStrings(expected_stdout, outcome.run.stdout);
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
