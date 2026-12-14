const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const check = @import("check.zig");
const graph = @import("graph.zig");
const plan = @import("plan.zig");
const Type = check.Type;
const GraphProgram = graph.GraphProgram;
const GraphFunc = graph.GraphFunc;
const ValueId = graph.ValueId;

pub const BuildOptions = struct {
    release: bool = false,
    keep_c_path: ?[]const u8 = null,
};

pub const BuildResult = struct {
    success: bool,
    stderr: []u8,

    pub fn deinit(self: *BuildResult, allocator: Allocator) void {
        allocator.free(self.stderr);
    }
};

const c_runtime_preamble =
    \\#include <stdint.h>
    \\#include <stdbool.h>
    \\#include <stdio.h>
    \\#include <stdlib.h>
    \\#include <string.h>
    \\#ifdef _WIN32
    \\#include <io.h>
    \\#include <fcntl.h>
    \\#endif
    \\
    \\typedef struct {
    \\    const char* ptr;
    \\    size_t len;
    \\} SayText;
    \\
    \\static void say_trap(const char* code, uint32_t line, uint32_t col) {
    \\    fflush(stdout);
    \\    fprintf(stderr, "%s at %u:%u\n", code, line, col);
    \\    fflush(stderr);
    \\    exit(3);
    \\}
    \\
    \\static int64_t say_read_integer(uint32_t line, uint32_t col) {
    \\    size_t cap = 64;
    \\    size_t len = 0;
    \\    char* buf = (char*)malloc(cap);
    \\    if (!buf) say_trap("R004", line, col);
    \\    int ch = fgetc(stdin);
    \\    if (ch == EOF) {
    \\        free(buf);
    \\        say_trap("R002", line, col);
    \\    }
    \\    while (ch != EOF && ch != '\n') {
    \\        if (len + 1 >= cap) {
    \\            cap *= 2;
    \\            char* nb = (char*)realloc(buf, cap);
    \\            if (!nb) { free(buf); say_trap("R004", line, col); }
    \\            buf = nb;
    \\        }
    \\        buf[len++] = (char)ch;
    \\        ch = fgetc(stdin);
    \\    }
    \\    if (len > 0 && buf[len - 1] == '\r') len--;
    \\    if (len == 0) { free(buf); say_trap("R002", line, col); }
    \\    size_t i = 0;
    \\    bool neg = false;
    \\    if (buf[0] == '-') {
    \\        neg = true;
    \\        i = 1;
    \\        if (len == 1) { free(buf); say_trap("R002", line, col); }
    \\    }
    \\    uint64_t acc = 0;
    \\    const uint64_t max_pos = 9223372036854775807ULL;
    \\    const uint64_t max_neg = 9223372036854775808ULL;
    \\    const uint64_t limit = neg ? max_neg : max_pos;
    \\    for (; i < len; i++) {
    \\        unsigned char c = (unsigned char)buf[i];
    \\        if (c < '0' || c > '9') { free(buf); say_trap("R002", line, col); }
    \\        uint64_t digit = (uint64_t)(c - '0');
    \\        if (acc > (limit - digit) / 10ULL) { free(buf); say_trap("R002", line, col); }
    \\        acc = acc * 10ULL + digit;
    \\    }
    \\    free(buf);
    \\    if (neg) {
    \\        if (acc == max_neg) return INT64_MIN;
    \\        return -(int64_t)acc;
    \\    }
    \\    return (int64_t)acc;
    \\}
    \\
    \\static void say_print_int(int64_t v, uint32_t line, uint32_t col) {
    \\    if (fprintf(stdout, "%lld\n", (long long)v) < 0 || fflush(stdout) != 0) {
    \\        say_trap("R004", line, col);
    \\    }
    \\}
    \\
    \\static void say_print_bool(bool v, uint32_t line, uint32_t col) {
    \\    const char* s = v ? "true\n" : "false\n";
    \\    size_t n = v ? 5 : 6;
    \\    if (fwrite(s, 1, n, stdout) != n || fflush(stdout) != 0) {
    \\        say_trap("R004", line, col);
    \\    }
    \\}
    \\
    \\static void say_print_text(SayText t, uint32_t line, uint32_t col) {
    \\    if ((t.len > 0 && fwrite(t.ptr, 1, t.len, stdout) != t.len) ||
    \\        fputc('\n', stdout) == EOF || fflush(stdout) != 0) {
    \\        say_trap("R004", line, col);
    \\    }
    \\}
    \\
    \\static bool say_text_eq(SayText a, SayText b) {
    \\    if (a.len != b.len) return false;
    \\    if (a.len == 0) return true;
    \\    return memcmp(a.ptr, b.ptr, a.len) == 0;
    \\}
    \\
    \\static int64_t say_checked_add(int64_t a, int64_t b, uint32_t line, uint32_t col) {
    \\    int64_t out;
    \\    if (__builtin_add_overflow(a, b, &out)) say_trap("R001", line, col);
    \\    return out;
    \\}
    \\
    \\static int64_t say_checked_sub(int64_t a, int64_t b, uint32_t line, uint32_t col) {
    \\    int64_t out;
    \\    if (__builtin_sub_overflow(a, b, &out)) say_trap("R001", line, col);
    \\    return out;
    \\}
    \\
    \\static int64_t say_checked_mul(int64_t a, int64_t b, uint32_t line, uint32_t col) {
    \\    int64_t out;
    \\    if (__builtin_mul_overflow(a, b, &out)) say_trap("R001", line, col);
    \\    return out;
    \\}
    \\
    \\static int64_t say_reduce_sum(int64_t lo, int64_t hi, uint32_t line, uint32_t col) {
    \\    int64_t acc = 0;
    \\    if (lo <= hi) {
    \\        int64_t cur = lo;
    \\        for (;;) {
    \\            acc = say_checked_add(acc, cur, line, col);
    \\            if (cur == hi) break;
    \\            cur += 1;
    \\        }
    \\    }
    \\    return acc;
    \\}
    \\
    \\static int64_t say_reduce_squares(int64_t lo, int64_t hi, uint32_t line, uint32_t col) {
    \\    int64_t acc = 0;
    \\    if (lo <= hi) {
    \\        int64_t cur = lo;
    \\        for (;;) {
    \\            int64_t sq = say_checked_mul(cur, cur, line, col);
    \\            acc = say_checked_add(acc, sq, line, col);
    \\            if (cur == hi) break;
    \\            cur += 1;
    \\        }
    \\    }
    \\    return acc;
    \\}
    \\
    \\static int64_t say_guarded_sum_1_to_n(int64_t n, uint32_t line, uint32_t col) {
    \\    if (n < 1) return 0;
    \\    if (n > 4294967295LL) say_trap("R001", line, col);
    \\    __int128 wn = (__int128)n;
    \\    __int128 res = (wn * (wn + 1)) / 2;
    \\    return (int64_t)res;
    \\}
    \\
    \\static int64_t say_guarded_squares_1_to_n(int64_t n, uint32_t line, uint32_t col) {
    \\    if (n < 1) return 0;
    \\    if (n > 3024616LL) say_trap("R001", line, col);
    \\    __int128 wn = (__int128)n;
    \\    __int128 res = (wn * (wn + 1) * (2 * wn + 1)) / 6;
    \\    return (int64_t)res;
    \\}
    \\
;

fn cTypeName(ty: Type) []const u8 {
    return switch (ty) {
        .integer => "int64_t",
        .boolean => "bool",
        .text => "SayText",
    };
}

pub fn emitC(allocator: Allocator, prog: *const GraphProgram) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);

    try out.appendSlice(allocator, c_runtime_preamble);
    try out.append(allocator, '\n');

    // Forward declarations for user functions
    for (prog.functions.items, 0..) |_, fi| {
        try out.print(allocator, "static int64_t say_fn_{d}(int64_t arg0);\n", .{fi});
    }
    try out.append(allocator, '\n');

    // Emit user functions
    for (prog.functions.items, 0..) |*f, fi| {
        try emitFunc(allocator, &out, f, fi, false);
    }

    // Emit main
    try emitFunc(allocator, &out, &prog.main_func, 0, true);

    return out.toOwnedSlice(allocator);
}

fn emitFunc(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    f: *const GraphFunc,
    func_idx: usize,
    is_main: bool,
) !void {
    if (is_main) {
        try out.appendSlice(allocator, "int main(void) {\n");
        try out.appendSlice(allocator, "#ifdef _WIN32\n");
        try out.appendSlice(allocator, "    _setmode(_fileno(stdout), _O_BINARY);\n");
        try out.appendSlice(allocator, "    _setmode(_fileno(stderr), _O_BINARY);\n");
        try out.appendSlice(allocator, "    _setmode(_fileno(stdin), _O_BINARY);\n");
        try out.appendSlice(allocator, "#endif\n");
    } else {
        try out.print(allocator, "static int64_t say_fn_{d}(int64_t arg0) {{\n", .{func_idx});
    }

    // Collect all value types so we can declare C locals at function top
    var val_types = std.AutoHashMap(ValueId, Type).init(allocator);
    defer val_types.deinit();

    for (f.blocks.items) |*b| {
        for (b.params.items) |p| {
            try val_types.put(p.val, p.ty);
            try out.print(allocator, "    {s} v{d} = {s};\n", .{
                cTypeName(p.ty),
                p.val,
                switch (p.ty) {
                    .integer => "0",
                    .boolean => "false",
                    .text => "{NULL, 0}",
                },
            });
        }
        for (b.nodes.items) |n| {
            if (n.id) |vid| {
                const ty = n.result_type.?;
                try val_types.put(vid, ty);
                try out.print(allocator, "    {s} v{d} = {s};\n", .{
                    cTypeName(ty),
                    vid,
                    switch (ty) {
                        .integer => "0",
                        .boolean => "false",
                        .text => "{NULL, 0}",
                    },
                });
            }
        }
    }

    if (!is_main and f.blocks.items.len > 0 and f.blocks.items[0].params.items.len > 0) {
        try out.print(allocator, "    v{d} = arg0;\n", .{f.blocks.items[0].params.items[0].val});
    }

    for (f.blocks.items) |*b| {
        try out.print(allocator, "bb_{d}:;\n", .{b.id});
        for (b.nodes.items) |n| {
            switch (n.op) {
                .const_int => |v| {
                    if (v == std.math.minInt(i64)) {
                        try out.print(allocator, "    v{d} = INT64_MIN;\n", .{n.id.?});
                    } else {
                        try out.print(allocator, "    v{d} = {d}LL;\n", .{ n.id.?, v });
                    }
                },
                .const_bool => |v| {
                    try out.print(allocator, "    v{d} = {s};\n", .{ n.id.?, if (v) "true" else "false" });
                },
                .const_text => |s| {
                    try out.print(allocator, "    v{d} = (SayText){{\"", .{n.id.?});
                    for (s) |byte| {
                        try out.print(allocator, "\\x{x:0>2}", .{byte});
                    }
                    try out.print(allocator, "\", {d}}};\n", .{s.len});
                },
                .read_integer => {
                    try out.print(allocator, "    v{d} = say_read_integer({d}, {d});\n", .{
                        n.id.?,
                        n.span.line,
                        n.span.col,
                    });
                },
                .print_line => |vid| {
                    const ty = val_types.get(vid).?;
                    switch (ty) {
                        .integer => try out.print(allocator, "    say_print_int(v{d}, {d}, {d});\n", .{ vid, n.span.line, n.span.col }),
                        .boolean => try out.print(allocator, "    say_print_bool(v{d}, {d}, {d});\n", .{ vid, n.span.line, n.span.col }),
                        .text => try out.print(allocator, "    say_print_text(v{d}, {d}, {d});\n", .{ vid, n.span.line, n.span.col }),
                    }
                },
                .checked_add => |x| {
                    try out.print(allocator, "    v{d} = say_checked_add(v{d}, v{d}, {d}, {d});\n", .{
                        n.id.?,
                        x.lhs,
                        x.rhs,
                        n.span.line,
                        n.span.col,
                    });
                },
                .checked_sub => |x| {
                    try out.print(allocator, "    v{d} = say_checked_sub(v{d}, v{d}, {d}, {d});\n", .{
                        n.id.?,
                        x.lhs,
                        x.rhs,
                        n.span.line,
                        n.span.col,
                    });
                },
                .checked_mul => |x| {
                    try out.print(allocator, "    v{d} = say_checked_mul(v{d}, v{d}, {d}, {d});\n", .{
                        n.id.?,
                        x.lhs,
                        x.rhs,
                        n.span.line,
                        n.span.col,
                    });
                },
                .cmp_eq => |x| {
                    const ty = val_types.get(x.lhs).?;
                    if (ty == .text) {
                        try out.print(allocator, "    v{d} = say_text_eq(v{d}, v{d});\n", .{ n.id.?, x.lhs, x.rhs });
                    } else {
                        try out.print(allocator, "    v{d} = (v{d} == v{d});\n", .{ n.id.?, x.lhs, x.rhs });
                    }
                },
                .cmp_lt => |x| {
                    try out.print(allocator, "    v{d} = (v{d} < v{d});\n", .{ n.id.?, x.lhs, x.rhs });
                },
                .cmp_gt => |x| {
                    try out.print(allocator, "    v{d} = (v{d} > v{d});\n", .{ n.id.?, x.lhs, x.rhs });
                },
                .call => |c| {
                    try out.print(allocator, "    v{d} = say_fn_{d}(v{d});\n", .{ n.id.?, c.func_id, c.arg });
                },
                .reduce_sum => |r| {
                    try out.print(allocator, "    v{d} = say_reduce_sum(v{d}, v{d}, {d}, {d});\n", .{
                        n.id.?,
                        r.lower,
                        r.upper,
                        n.span.line,
                        n.span.col,
                    });
                },
                .reduce_squares => |r| {
                    try out.print(allocator, "    v{d} = say_reduce_squares(v{d}, v{d}, {d}, {d});\n", .{
                        n.id.?,
                        r.lower,
                        r.upper,
                        n.span.line,
                        n.span.col,
                    });
                },
                .guarded_sum_1_to_n => |r| {
                    try out.print(allocator, "    v{d} = say_guarded_sum_1_to_n(v{d}, {d}, {d});\n", .{
                        n.id.?,
                        r.upper,
                        n.span.line,
                        n.span.col,
                    });
                },
                .guarded_squares_1_to_n => |r| {
                    try out.print(allocator, "    v{d} = say_guarded_squares_1_to_n(v{d}, {d}, {d});\n", .{
                        n.id.?,
                        r.upper,
                        n.span.line,
                        n.span.col,
                    });
                },
                .check_repeat_count => |vid| {
                    try out.print(allocator, "    if (v{d} < 0) say_trap(\"R003\", {d}, {d});\n", .{
                        vid,
                        n.span.line,
                        n.span.col,
                    });
                },
                .loop_inc => |vid| {
                    try out.print(allocator, "    v{d} = v{d} + 1;\n", .{ n.id.?, vid });
                },
            }
        }

        // Terminator
        switch (b.terminator) {
            .jump => |j| {
                try emitParallelJump(allocator, out, f, j.target);
            },
            .branch => |br| {
                try out.print(allocator, "    if (v{d}) {{\n", .{br.cond});
                try emitParallelJump(allocator, out, f, br.yes);
                try out.appendSlice(allocator, "    } else {\n");
                try emitParallelJump(allocator, out, f, br.no);
                try out.appendSlice(allocator, "    }\n");
            },
            .ret => |r| {
                try out.print(allocator, "    return v{d};\n", .{r.val});
            },
            .halt => {
                try out.appendSlice(allocator, "    return 0;\n");
            },
            .unset => unreachable,
        }
    }

    try out.appendSlice(allocator, "}\n\n");
}

fn emitParallelJump(
    allocator: Allocator,
    out: *std.ArrayList(u8),
    f: *const GraphFunc,
    target: graph.JumpTarget,
) !void {
    const tb = &f.blocks.items[target.block];
    if (target.args.len > 0) {
        try out.appendSlice(allocator, "    {\n");
        for (target.args, tb.params.items, 0..) |arg, param, idx| {
            try out.print(allocator, "        {s} _t{d} = v{d};\n", .{ cTypeName(param.ty), idx, arg });
        }
        for (tb.params.items, 0..) |param, idx| {
            try out.print(allocator, "        v{d} = _t{d};\n", .{ param.val, idx });
        }
        try out.appendSlice(allocator, "    }\n");
    }
    try out.print(allocator, "    goto bb_{d};\n", .{target.block});
}

/// Compile a verified GraphProgram to a native executable using `zig cc` via argument vector.
/// Writes to a temporary path and atomically renames only on success.
pub fn buildNative(
    allocator: Allocator,
    io: Io,
    prog: *const GraphProgram,
    output_exe_path: []const u8,
    options: BuildOptions,
) !BuildResult {
    const c_src = try emitC(allocator, prog);
    defer allocator.free(c_src);

    const cwd = Io.Dir.cwd();

    const c_path = if (options.keep_c_path) |p|
        try allocator.dupe(u8, p)
    else
        try std.fmt.allocPrint(allocator, "{s}.say_tmp.c", .{output_exe_path});
    defer allocator.free(c_path);

    const tmp_exe_path = try std.fmt.allocPrint(allocator, "{s}.tmp{s}", .{
        output_exe_path,
        if (builtin.os.tag == .windows) ".exe" else "",
    });
    defer allocator.free(tmp_exe_path);

    const tmp_pdb_path = try std.fmt.allocPrint(allocator, "{s}.tmp.pdb", .{output_exe_path});
    defer allocator.free(tmp_pdb_path);
    defer if (builtin.os.tag == .windows) {
        cwd.deleteFile(io, tmp_pdb_path) catch {};
    };

    try cwd.writeFile(io, .{ .sub_path = c_path, .data = c_src });
    defer if (options.keep_c_path == null) {
        cwd.deleteFile(io, c_path) catch {};
    };

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(allocator);
    try argv.appendSlice(allocator, &.{ "zig", "cc", "-std=c11" });
    if (options.release) {
        try argv.append(allocator, "-O2");
    } else {
        try argv.append(allocator, "-O0");
    }
    try argv.appendSlice(allocator, &.{ c_path, "-o", tmp_exe_path });

    const run_res = std.process.run(allocator, io, .{
        .argv = argv.items,
    }) catch |err| {
        const msg = try std.fmt.allocPrint(allocator, "failed to invoke 'zig cc': {s}\n", .{@errorName(err)});
        return BuildResult{ .success = false, .stderr = msg };
    };
    defer allocator.free(run_res.stdout);

    const ok = switch (run_res.term) {
        .exited => |code| code == 0,
        else => false,
    };

    if (!ok) {
        cwd.deleteFile(io, tmp_exe_path) catch {};
        return BuildResult{ .success = false, .stderr = run_res.stderr };
    }

    // Atomic rename on success
    cwd.rename(tmp_exe_path, cwd, output_exe_path, io) catch |err| {
        allocator.free(run_res.stderr);
        const msg = try std.fmt.allocPrint(allocator, "failed to finalize output binary '{s}': {s}\n", .{ output_exe_path, @errorName(err) });
        return BuildResult{ .success = false, .stderr = msg };
    };

    return BuildResult{ .success = true, .stderr = run_res.stderr };
}
