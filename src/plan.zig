const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const graph = @import("graph.zig");
const Span = source.Span;
const GraphProgram = graph.GraphProgram;
const ValueId = graph.ValueId;

pub const sum01_max_n: i64 = 4_294_967_295;
pub const sq01_max_n: i64 = 3_024_616;

pub const PlanOptions = struct {
    enable_sum01: bool = true,
    enable_sq01: bool = true,
};

pub const DecisionStatus = enum {
    applied,
    rejected,
};

pub const ExplainRecord = struct {
    operation: []const u8,
    rule: []const u8,
    status: DecisionStatus,
    precondition: []const u8,
    reason: []const u8,
    branches: []const []const u8,
    proof: ?[]const u8,
    fallback: []const u8,
    span: Span,
    estimated_cost: []const u8,
};

pub const PlanReport = struct {
    schema: u32 = 1,
    target_triple: []const u8,
    source_sha256: [64]u8,
    records: std.ArrayList(ExplainRecord) = .empty,

    pub fn deinit(self: *PlanReport, allocator: Allocator) void {
        self.records.deinit(allocator);
    }

    pub fn toJson(self: *const PlanReport, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        try out.print(allocator, "{{\n  \"schema\": {d},\n  \"target\": \"{s}\",\n  \"source_sha256\": \"{s}\",\n  \"decisions\": [", .{
            self.schema,
            self.target_triple,
            self.source_sha256,
        });
        for (self.records.items, 0..) |rec, idx| {
            if (idx > 0) try out.append(allocator, ',');
            try out.appendSlice(allocator, "\n    {\n");
            try out.print(allocator, "      \"schema\": 1,\n", .{});
            try out.print(allocator, "      \"operation\": \"{s}\",\n", .{rec.operation});
            try out.print(allocator, "      \"rule\": \"{s}\",\n", .{rec.rule});
            try out.print(allocator, "      \"status\": \"{s}\",\n", .{@tagName(rec.status)});
            try out.print(allocator, "      \"location\": \"{d}:{d}\",\n", .{ rec.span.line, rec.span.col });
            try out.print(allocator, "      \"precondition\": \"{s}\",\n", .{rec.precondition});
            try out.print(allocator, "      \"reason\": \"{s}\",\n", .{rec.reason});
            try out.appendSlice(allocator, "      \"branches\": [");
            for (rec.branches, 0..) |br, bi| {
                if (bi > 0) try out.appendSlice(allocator, ", ");
                try out.print(allocator, "\"{s}\"", .{br});
            }
            try out.appendSlice(allocator, "],\n");
            if (rec.proof) |p| {
                try out.print(allocator, "      \"proof\": \"{s}\",\n", .{p});
            } else {
                try out.appendSlice(allocator, "      \"proof\": null,\n");
            }
            try out.print(allocator, "      \"fallback\": \"{s}\",\n", .{rec.fallback});
            try out.print(allocator, "      \"estimated_cost\": \"{s}\",\n", .{rec.estimated_cost});
            try out.appendSlice(allocator, "      \"measured_speedup\": null\n");
            try out.appendSlice(allocator, "    }");
        }
        if (self.records.items.len > 0) try out.appendSlice(allocator, "\n  ");
        try out.appendSlice(allocator, "]\n}\n");
        return out.toOwnedSlice(allocator);
    }

    pub fn toText(self: *const PlanReport, allocator: Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(allocator);
        try out.print(allocator, "SAY Plan (schema v{d}, target {s})\n", .{ self.schema, self.target_triple });
        try out.print(allocator, "Source SHA-256: {s}\n", .{self.source_sha256});
        if (self.records.items.len == 0) {
            try out.appendSlice(allocator, "No reduction rules matched; using checked baseline execution.\n");
        } else {
            for (self.records.items) |rec| {
                try out.print(allocator, "- {s} at {d}:{d} -> rule {s} [{s}]\n", .{
                    rec.operation,
                    rec.span.line,
                    rec.span.col,
                    rec.rule,
                    @tagName(rec.status),
                });
                try out.print(allocator, "    precondition: {s}\n", .{rec.precondition});
                try out.print(allocator, "    reason:       {s}\n", .{rec.reason});
                if (rec.proof) |p| try out.print(allocator, "    proof:        {s}\n", .{p});
                try out.print(allocator, "    fallback:     {s}\n", .{rec.fallback});
                try out.print(allocator, "    cost:         {s}\n", .{rec.estimated_cost});
            }
        }
        return out.toOwnedSlice(allocator);
    }
};

fn computeSha256Hex(src: []const u8) [64]u8 {
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(src, &digest, .{});
    const hex_chars = "0123456789abcdef";
    var out: [64]u8 = undefined;
    for (digest, 0..) |b, i| {
        out[i * 2] = hex_chars[b >> 4];
        out[i * 2 + 1] = hex_chars[b & 0x0f];
    }
    return out;
}

pub fn hostTargetTriple() []const u8 {
    return @tagName(builtin.cpu.arch) ++ "-" ++ @tagName(builtin.os.tag);
}

/// Optimize the validated intent graph using verified rules (SUM-01, SQ-01)
/// and re-verify the resulting graph.
pub fn optimize(
    allocator: Allocator,
    prog: *GraphProgram,
    src_bytes: []const u8,
    options: PlanOptions,
) !PlanReport {
    var report = PlanReport{
        .target_triple = hostTargetTriple(),
        .source_sha256 = computeSha256Hex(src_bytes),
    };
    errdefer report.deinit(allocator);

    // Collect known constant integers in main_func (SSA values are immutable)
    var const_ints = std.AutoHashMap(ValueId, i64).init(allocator);
    defer const_ints.deinit();

    for (prog.main_func.blocks.items) |*b| {
        for (b.nodes.items) |*n| {
            switch (n.op) {
                .const_int => |v| {
                    if (n.id) |vid| try const_ints.put(vid, v);
                },
                else => {},
            }
        }
    }

    const sum_branches = [_][]const u8{ "empty", "guarded_i128_formula", "R001" };
    const loop_branches = [_][]const u8{"checked_reference_loop"};

    for (prog.main_func.blocks.items) |*b| {
        for (b.nodes.items) |*n| {
            switch (n.op) {
                .reduce_sum => |r| {
                    const lower_const = const_ints.get(r.lower);
                    if (!options.enable_sum01) {
                        try report.records.append(allocator, .{
                            .operation = "ReduceSum",
                            .rule = "SUM-01",
                            .status = .rejected,
                            .precondition = "lower == 1",
                            .reason = "rule SUM-01 disabled by flag",
                            .branches = &loop_branches,
                            .proof = null,
                            .fallback = "checked_reference_loop",
                            .span = n.span,
                            .estimated_cost = "O(n)",
                        });
                    } else if (lower_const != null and lower_const.? == 1) {
                        n.op = .{ .guarded_sum_1_to_n = .{ .upper = r.upper } };
                        try report.records.append(allocator, .{
                            .operation = "ReduceSum",
                            .rule = "SUM-01",
                            .status = .applied,
                            .precondition = "lower == 1",
                            .reason = "proven constant lower bound 1 with guard 1 <= n <= 4294967295",
                            .branches = &sum_branches,
                            .proof = "SUM-01-induction-v1",
                            .fallback = "R001_outside_guard",
                            .span = n.span,
                            .estimated_cost = "O(1)",
                        });
                    } else {
                        try report.records.append(allocator, .{
                            .operation = "ReduceSum",
                            .rule = "SUM-01",
                            .status = .rejected,
                            .precondition = "lower == 1",
                            .reason = "lower bound is not proven constant 1; retaining reference loop",
                            .branches = &loop_branches,
                            .proof = null,
                            .fallback = "checked_reference_loop",
                            .span = n.span,
                            .estimated_cost = "O(n)",
                        });
                    }
                },
                .reduce_squares => |r| {
                    const lower_const = const_ints.get(r.lower);
                    if (!options.enable_sq01) {
                        try report.records.append(allocator, .{
                            .operation = "ReduceSquares",
                            .rule = "SQ-01",
                            .status = .rejected,
                            .precondition = "lower == 1",
                            .reason = "rule SQ-01 disabled by flag",
                            .branches = &loop_branches,
                            .proof = null,
                            .fallback = "checked_reference_loop",
                            .span = n.span,
                            .estimated_cost = "O(n)",
                        });
                    } else if (lower_const != null and lower_const.? == 1) {
                        n.op = .{ .guarded_squares_1_to_n = .{ .upper = r.upper } };
                        try report.records.append(allocator, .{
                            .operation = "ReduceSquares",
                            .rule = "SQ-01",
                            .status = .applied,
                            .precondition = "lower == 1",
                            .reason = "proven constant lower bound 1 with guard 1 <= n <= 3024616",
                            .branches = &sum_branches,
                            .proof = "SQ-01-induction-v1",
                            .fallback = "R001_outside_guard",
                            .span = n.span,
                            .estimated_cost = "O(1)",
                        });
                    } else {
                        try report.records.append(allocator, .{
                            .operation = "ReduceSquares",
                            .rule = "SQ-01",
                            .status = .rejected,
                            .precondition = "lower == 1",
                            .reason = "lower bound is not proven constant 1; retaining reference loop",
                            .branches = &loop_branches,
                            .proof = null,
                            .fallback = "checked_reference_loop",
                            .span = n.span,
                            .estimated_cost = "O(n)",
                        });
                    }
                },
                else => {},
            }
        }
    }

    // Re-verify graph after transformation
    try graph.verify(allocator, prog);

    return report;
}
