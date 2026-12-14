pub const version = "0.1.0";

pub const source = @import("source.zig");
pub const syntax = @import("syntax.zig");
pub const check = @import("check.zig");
pub const eval = @import("eval.zig");
pub const graph = @import("graph.zig");
pub const plan = @import("plan.zig");
pub const native = @import("native.zig");

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const CompiledPipeline = struct {
    lex_res: source.LexResult,
    ast: syntax.Program,
    hir: check.HirProgram,
    graph_prog: graph.GraphProgram,
    report: plan.PlanReport,

    pub fn deinit(self: *CompiledPipeline, allocator: Allocator) void {
        self.report.deinit(allocator);
        self.graph_prog.deinit(allocator);
        self.hir.deinit();
        self.ast.deinit();
        self.lex_res.deinit(allocator);
    }
};

pub fn compile(
    allocator: Allocator,
    src_bytes: []const u8,
    diags: *source.DiagBag,
    plan_opts: plan.PlanOptions,
) !?CompiledPipeline {
    var lex_res = try source.lex(allocator, src_bytes, diags);
    errdefer lex_res.deinit(allocator);

    var ast = try syntax.parse(allocator, lex_res.tokens.items, diags);
    errdefer ast.deinit();

    if (diags.hasErrors()) {
        ast.deinit();
        lex_res.deinit(allocator);
        return null;
    }

    var hir = try check.check(allocator, &ast, diags);
    errdefer hir.deinit();

    if (diags.hasErrors()) {
        hir.deinit();
        ast.deinit();
        lex_res.deinit(allocator);
        return null;
    }

    var gp = try graph.lower(allocator, &hir);
    errdefer gp.deinit(allocator);

    try graph.verify(allocator, &gp);

    var report = try plan.optimize(allocator, &gp, src_bytes, plan_opts);
    errdefer report.deinit(allocator);

    return CompiledPipeline{
        .lex_res = lex_res,
        .ast = ast,
        .hir = hir,
        .graph_prog = gp,
        .report = report,
    };
}

test {
    _ = @import("tests.zig");
}
