//! Command-line interface (Milestone 7, first slice).
//!
//! Thin shell over the library surfaces (lexer, parser, checker,
//! interpreter, Agent IR, ICIR, optimizer, native backend):
//!
//!   say run <file> [--native] [--optimized] [--mode <mode>]
//!   say check <file>
//!   say build <file> [-o <output>] [--optimized] [--mode <mode>]
//!   say export <file> [-o <output>]
//!   say validate <file>
//!   say explain <file> [--json]
//!   say serve          (wire protocol over stdio; see wire.zig)
//!   say --help | --version
//!
//! Exit codes: 0 success (including `stop`), 1 source/document
//! diagnostics, 2 usage / IO / build failure, 3 runtime trap
//! (stderr carries the exact spec kind), 4 limit exceeded (stderr
//! carries the exact limit kind) — mirroring the generated-program
//! exit contract from G4. `--optimized` applies the ICIR optimizer
//! (TFOLD-01, and DCE-01 when present in the pipeline) on the native
//! build path; interpreted runs always execute the checked HIR.

const std = @import("std");
const Allocator = std.mem.Allocator;
const source = @import("source.zig");
const syntax = @import("syntax.zig");
const check = @import("check.zig");
const eval = @import("eval.zig");
const agent_ir = @import("agent_ir.zig");
const icir = @import("icir.zig");
const optimize_mod = @import("optimize.zig");
const native = @import("native.zig");
const host = @import("host.zig");
const wire = @import("wire.zig");

const cli_version = @import("root.zig").version;

pub const usage_text =
    \\Usage:
    \\  say run <file> [--native] [--optimized] [--mode <mode>]
    \\  say check <file>
    \\  say build <file> [-o <output>] [--optimized] [--mode <mode>]
    \\  say export <file> [-o <output>]
    \\  say validate <file>
    \\  say explain <file> [--json]
    \\  say serve
    \\  say --help
    \\  say --version
    \\
    \\Modes: debug (default), release-safe, release-fast, release-small.
    \\Exit codes: 0 ok, 1 diagnostics, 2 usage/IO/build failure,
    \\3 runtime trap, 4 limit exceeded.
    \\
;

pub const CliContext = struct {
    /// Supplied stdin bytes for interpreted runs (tests). When null,
    /// the real stdin file is read.
    stdin_bytes: ?[]const u8 = null,
    /// File used as the native child's stdin (real CLI: process stdin).
    stdin_file: ?std.Io.File = null,
    /// Parent PATH placed in the sandboxed compiler environment.
    path_env: ?[]const u8 = null,
};

fn printDiagLine(err_w: *std.Io.Writer, path: []const u8, code: []const u8, span: ?source.Span, message: []const u8) !void {
    if (span) |s| {
        if (s.line > 0) {
            try err_w.print("{s}:{d}:{d}: error[{s}]: {s}\n", .{ path, s.line, s.column, code, message });
            return;
        }
    }
    try err_w.print("{s}: error[{s}]: {s}\n", .{ path, code, message });
}

const Loaded = struct {
    lexed: source.LexResult,
    parsed: syntax.ParseResult,
    checked: check.CheckResult,

    fn deinit(self: *Loaded, alloc: Allocator) void {
        self.checked.deinit(alloc);
        self.parsed.deinit(alloc);
        self.lexed.deinit(alloc);
    }
};

fn readSourceFile(alloc: Allocator, io: std.Io, path: []const u8) ![]u8 {
    return std.Io.Dir.cwd().readFileAlloc(io, path, alloc, .limited(16 * 1024 * 1024));
}

/// Lexes, parses, and checks `src_text`, rendering every diagnostic to
/// `err_w` in phase order. Returns the loaded pipeline or null when
/// any phase reported errors (exit 1). All phases allocate from the
/// caller's stable `alloc` directly (each creates its own arena
/// parented on it), so the returned results stay valid after return.
fn loadAndCheck(
    alloc: Allocator,
    io: std.Io,
    path: []const u8,
    src_text: []const u8,
    err_w: *std.Io.Writer,
) !?Loaded {
    _ = io;
    var lexed = try source.lex(alloc, src_text);
    errdefer lexed.deinit(alloc);
    var any_error = false;
    for (lexed.diagnostics.items) |diag| {
        try printDiagLine(err_w, path, diag.code.asStr(), diag.span, diag.message);
        any_error = true;
    }

    var parsed = try syntax.parseProgram(alloc, lexed.tokens.items);
    errdefer parsed.deinit(alloc);
    for (parsed.diagnostics.items) |diag| {
        try printDiagLine(err_w, path, diag.code.asStr(), diag.span, diag.message);
        any_error = true;
    }
    if (any_error) {
        parsed.deinit(alloc);
        lexed.deinit(alloc);
        return null;
    }

    var checked = try check.checkProgram(alloc, &parsed.program);
    for (checked.diagnostics.items) |diag| {
        try printDiagLine(err_w, path, diag.code.asStr(), diag.span, diag.message);
        any_error = true;
    }
    if (any_error) {
        checked.deinit(alloc);
        parsed.deinit(alloc);
        lexed.deinit(alloc);
        return null;
    }

    return .{ .lexed = lexed, .parsed = parsed, .checked = checked };
}

fn parseMode(text: []const u8) ?native.OptimizeMode {
    if (std.mem.eql(u8, text, "debug")) return .debug;
    if (std.mem.eql(u8, text, "release-safe")) return .release_safe;
    if (std.mem.eql(u8, text, "release-fast")) return .release_fast;
    if (std.mem.eql(u8, text, "release-small")) return .release_small;
    return null;
}

const ParsedArgs = struct {
    positional: ?[]const u8 = null,
    output: ?[]const u8 = null,
    mode: native.OptimizeMode = .debug,
    optimized: bool = false,
    native_run: bool = false,
    json: bool = false,
};

fn parseCommandArgs(args: []const []const u8, err_w: *std.Io.Writer, allow_native: bool) !?ParsedArgs {
    var parsed: ParsedArgs = .{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "-o")) {
            i += 1;
            if (i >= args.len) {
                try err_w.print("error: -o requires a value\n", .{});
                return null;
            }
            parsed.output = args[i];
        } else if (std.mem.eql(u8, arg, "--mode")) {
            i += 1;
            if (i >= args.len) {
                try err_w.print("error: --mode requires a value\n", .{});
                return null;
            }
            parsed.mode = parseMode(args[i]) orelse {
                try err_w.print("error: unknown mode: {s} (expected debug, release-safe, release-fast, or release-small)\n", .{args[i]});
                return null;
            };
        } else if (std.mem.eql(u8, arg, "--optimized")) {
            parsed.optimized = true;
        } else if (std.mem.eql(u8, arg, "--json")) {
            parsed.json = true;
        } else if (std.mem.eql(u8, arg, "--native")) {
            if (!allow_native) {
                try err_w.print("error: --native is only valid for `say run`\n", .{});
                return null;
            }
            parsed.native_run = true;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            try err_w.print("error: unknown option: {s}\n", .{arg});
            return null;
        } else {
            if (parsed.positional != null) {
                try err_w.print("error: unexpected extra argument: {s}\n", .{arg});
                return null;
            }
            parsed.positional = arg;
        }
    }
    return parsed;
}

fn usageError(err_w: *std.Io.Writer) !u8 {
    try err_w.writeAll(usage_text);
    return 2;
}

fn readAllStdin(alloc: Allocator, io: std.Io, file: std.Io.File) ![]u8 {
    var list: std.ArrayList(u8) = .empty;
    var buf: [4096]u8 = undefined;
    while (true) {
        const n = file.readStreaming(io, &.{&buf}) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return error.OutOfMemory,
        };
        if (n == 0) break;
        try list.appendSlice(alloc, buf[0..n]);
        if (list.items.len > 16 * 1024 * 1024) return error.OutOfMemory;
    }
    return try list.toOwnedSlice(alloc);
}

fn stemOf(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    if (std.mem.indexOf(u8, base, ".")) |dot| {
        if (dot > 0) return base[0..dot];
    }
    return base;
}

fn programIdOf(path: []const u8, alloc: Allocator) ![]const u8 {
    const stem = stemOf(path);
    var valid = stem.len > 0;
    if (valid and !std.ascii.isAlphabetic(stem[0])) valid = false;
    if (valid) {
        for (stem) |byte| {
            if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '-') {
                valid = false;
                break;
            }
        }
    }
    if (valid and stem.len <= 64) return stem;
    var cleaned: std.ArrayList(u8) = .empty;
    try cleaned.append(alloc, 'p');
    for (stem) |byte| {
        if (cleaned.items.len >= 64) break;
        const mapped: u8 = if (std.ascii.isAlphanumeric(byte) or byte == '_' or byte == '-') byte else '-';
        try cleaned.append(alloc, mapped);
    }
    return try cleaned.toOwnedSlice(alloc);
}

const InternalFailure = enum { lowering, verification };

fn printInternalFailure(err_w: *std.Io.Writer, path: []const u8, failure: InternalFailure) !void {
    const stage = switch (failure) {
        .lowering => "lowering",
        .verification => "verification",
    };
    try err_w.print("{s}: error[SAY-ICE-000]: internal {s} failure\n", .{ path, stage });
}

fn lowerAndVerify(alloc: Allocator, io: std.Io, loaded: *Loaded, path: []const u8, err_w: *std.Io.Writer) !?icir.IcirProgram {
    _ = io;
    var lowered = icir.lowerProgram(alloc, &loaded.checked.hir.?) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidHir => {
            try printInternalFailure(err_w, path, .lowering);
            return null;
        },
    };
    var verification = icir.verifyProgram(alloc, &lowered) catch return error.OutOfMemory;
    defer verification.deinit(alloc);
    if (!verification.ok()) {
        try printInternalFailure(err_w, path, .verification);
        lowered.deinit();
        return null;
    }
    return lowered;
}

fn cmdCheck(alloc: Allocator, io: std.Io, path: []const u8, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);
    try out_w.print("{s}: ok\n", .{path});
    return 0;
}

fn cmdRunInterpreted(alloc: Allocator, io: std.Io, path: []const u8, ctx: CliContext, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);

    var owned_stdin: ?[]u8 = null;
    const stdin_bytes = ctx.stdin_bytes orelse blk: {
        if (!check.programReadsInput(&loaded.checked.hir.?)) break :blk "";
        const file = ctx.stdin_file orelse std.Io.File.stdin();
        if (file.isTty(io) catch false) {
            try err_w.writeAll("note: this program reads standard input; type input, then press Ctrl+D to end.\n");
            try err_w.flush();
        }
        owned_stdin = try readAllStdin(alloc, io, file);
        break :blk owned_stdin.?;
    };
    defer if (owned_stdin) |owned| alloc.free(owned);
    var result = try eval.run(alloc, &loaded.checked.hir.?, .{ .stdin = stdin_bytes });
    defer result.deinit();

    if (parsed_args.json) {
        var env_arena = std.heap.ArenaAllocator.init(alloc);
        defer env_arena.deinit();
        const ea = env_arena.allocator();
        var envelope: host.RunEnvelope = .{
            .arena = env_arena,
            .status = .ok,
            .stdout = result.stdout,
            .usage = result.usage,
        };
        const code: u8 = switch (result.outcome) {
            .completed, .stopped => blk: {
                envelope.status = .ok;
                break :blk @as(u8, 0);
            },
            .runtime_error => |re| blk: {
                envelope.status = .runtime_error;
                envelope.error_kind = re.kind;
                envelope.error_span = re.span;
                break :blk @as(u8, 3);
            },
            .limit_exceeded => |le| blk: {
                envelope.status = .limit_exceeded;
                envelope.limit_kind = le.kind;
                envelope.error_span = le.span;
                break :blk @as(u8, 4);
            },
        };
        const json = try envelope.toJson(ea);
        try out_w.writeAll(json);
        return code;
    }

    try out_w.writeAll(result.stdout);
    return switch (result.outcome) {
        .completed, .stopped => 0,
        .runtime_error => |re| blk: {
            try printDiagLine(err_w, path, re.kind.asStr(), re.span, "runtime error");
            break :blk @as(u8, 3);
        },
        .limit_exceeded => |le| blk: {
            try printDiagLine(err_w, path, le.kind.asStr(), le.span, "limit exceeded");
            break :blk @as(u8, 4);
        },
    };
}

fn cmdRunNative(alloc: Allocator, io: std.Io, path: []const u8, ctx: CliContext, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    _ = out_w; // streaming: the child inherits the real stdio directly
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);
    var lowered = (try lowerAndVerify(alloc, io, &loaded, path, err_w)) orelse return 2;
    defer lowered.deinit();

    var optimized: ?optimize_mod.OptimizeResult = null;
    defer if (optimized) |*o| o.deinit();
    const build_program: *const icir.IcirProgram = if (parsed_args.optimized) blk: {
        optimized = try optimize_mod.optimize(alloc, io, &lowered, .{});
        break :blk &optimized.?.program;
    } else &lowered;

    var rnd: [8]u8 = undefined;
    io.random(&rnd);
    const exe_path = try std.fmt.allocPrint(alloc, ".zig-cache/say-cli/run-{x}", .{rnd});
    defer alloc.free(exe_path);
    std.Io.Dir.cwd().createDirPath(io, ".zig-cache/say-cli") catch {};
    defer std.Io.Dir.cwd().deleteFile(io, exe_path) catch {};

    var built = try native.buildNative(alloc, io, build_program, exe_path, .{
        .optimize = parsed_args.mode,
        .path_env = ctx.path_env,
    });
    defer built.deinit();
    if (!built.success) {
        try err_w.print("{s}: error: native build failed", .{path});
        if (built.timed_out) try err_w.print(" (timeout)", .{});
        try err_w.print("\n", .{});
        try err_w.writeAll(built.stderr);
        return 2;
    }

    var empty_env = std.process.Environ.Map.init(alloc);
    defer empty_env.deinit();
    // Streaming run: the child inherits (or is redirected to) the real
    // stdio, so output appears in real time at any size. Logical limits
    // are enforced by the generated program itself.
    const streamed = try native.runProcessStreaming(io, &.{exe_path}, .{
        .env_map = &empty_env,
        .stdin_file = ctx.stdin_file orelse std.Io.File.stdin(),
    });
    if (streamed.timed_out) {
        try err_w.print("{s}: error: native run timed out\n", .{path});
        return 2;
    }
    if (streamed.signaled) {
        try err_w.print("{s}: error: native program terminated by signal\n", .{path});
        return 2;
    }
    return streamed.exit_code orelse 2;
}

fn cmdBuild(alloc: Allocator, io: std.Io, path: []const u8, ctx: CliContext, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);
    var lowered = (try lowerAndVerify(alloc, io, &loaded, path, err_w)) orelse return 2;
    defer lowered.deinit();

    var optimized: ?optimize_mod.OptimizeResult = null;
    defer if (optimized) |*o| o.deinit();
    const build_program: *const icir.IcirProgram = if (parsed_args.optimized) blk: {
        optimized = try optimize_mod.optimize(alloc, io, &lowered, .{});
        break :blk &optimized.?.program;
    } else &lowered;

    const output_path = parsed_args.output orelse try alloc.dupe(u8, stemOf(path));
    var built = try native.buildNative(alloc, io, build_program, output_path, .{
        .optimize = parsed_args.mode,
        .path_env = ctx.path_env,
    });
    defer built.deinit();
    if (!built.success) {
        try err_w.print("{s}: error: native build failed", .{path});
        if (built.timed_out) try err_w.print(" (timeout)", .{});
        try err_w.print("\n", .{});
        try err_w.writeAll(built.stderr);
        return 2;
    }
    try out_w.print("built {s}\n", .{output_path});
    return 0;
}

fn cmdExport(alloc: Allocator, io: std.Io, path: []const u8, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);
    var exported = try agent_ir.exportDocument(alloc, &loaded.checked.hir.?, .{
        .program_id = try programIdOf(path, alloc),
        .source_id = path,
    });
    defer exported.deinit();
    if (parsed_args.output) |output| {
        std.Io.Dir.cwd().writeFile(io, .{ .sub_path = output, .data = exported.bytes }) catch {
            try err_w.print("{s}: error: could not write output file\n", .{output});
            return 2;
        };
        try out_w.print("exported {s}\n", .{output});
    } else {
        try out_w.writeAll(exported.bytes);
    }
    return 0;
}

fn cmdServe(alloc: Allocator, io: std.Io, ctx: CliContext, out_w: *std.Io.Writer) !u8 {
    if (ctx.stdin_bytes) |bytes| {
        var reader = std.Io.Reader.fixed(bytes);
        return wire.serve(alloc, io, &reader, out_w);
    }
    const file = ctx.stdin_file orelse std.Io.File.stdin();
    var buf: [8192]u8 = undefined;
    var reader = file.reader(io, &buf);
    return wire.serve(alloc, io, &reader.interface, out_w);
}

fn cmdExplain(alloc: Allocator, io: std.Io, path: []const u8, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const src_text = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(src_text);
    var loaded = (try loadAndCheck(alloc, io, path, src_text, err_w)) orelse return 1;
    defer loaded.deinit(alloc);
    var lowered = (try lowerAndVerify(alloc, io, &loaded, path, err_w)) orelse return 2;
    defer lowered.deinit();

    var explained = try host.explain(alloc, io, &lowered, .{});
    defer explained.deinit();
    const report = &explained.result.report;
    if (parsed_args.json) {
        const json = try report.toJson(alloc);
        defer alloc.free(json);
        try out_w.writeAll(json);
        return 0;
    }
    for (report.records) |record| {
        try out_w.print("{s}: {s} folds={d} removed={d} verification={s}\n", .{
            record.rule, @tagName(record.status), record.folds, record.removed_instructions, record.verification,
        });
        try out_w.print("  preconditions: {s}\n", .{record.preconditions});
    }
    try out_w.print("instructions: {d} -> {d}\n", .{ report.instructions_before, report.instructions_after });
    try out_w.print("pass_time_ns: {d}\n", .{report.pass_time_ns});
    return 0;
}

fn cmdValidate(alloc: Allocator, io: std.Io, path: []const u8, parsed_args: ParsedArgs, err_w: *std.Io.Writer, out_w: *std.Io.Writer) !u8 {
    const bytes = readSourceFile(alloc, io, path) catch {
        try err_w.print("{s}: error: could not read file\n", .{path});
        return 2;
    };
    defer alloc.free(bytes);
    var parsed_doc = try agent_ir.parseDocument(alloc, bytes);
    defer parsed_doc.deinit(alloc);
    var any_error = false;
    for (parsed_doc.diagnostics.items) |diag| {
        if (!parsed_args.json) try printDiagLine(err_w, path, diag.code.asStr(), diag.span, diag.message);
        any_error = true;
    }
    var imported_opt: ?agent_ir.ImportOutcome = null;
    defer if (imported_opt) |*imp| imp.deinit(alloc);
    if (parsed_doc.document) |*doc| {
        imported_opt = try agent_ir.importDocument(alloc, doc);
        for (imported_opt.?.diagnostics.items) |diag| {
            if (!parsed_args.json) try printDiagLine(err_w, path, diag.code.asStr(), diag.span, diag.message);
            any_error = true;
        }
    }
    if (parsed_args.json) {
        var env_arena = std.heap.ArenaAllocator.init(alloc);
        defer env_arena.deinit();
        const ea = env_arena.allocator();
        var diags: std.ArrayList(agent_ir.ValDiagnostic) = .empty;
        errdefer diags.deinit(ea);
        for (parsed_doc.diagnostics.items) |diag| try diags.append(ea, diag);
        if (imported_opt) |*imp| {
            for (imp.diagnostics.items) |diag| try diags.append(ea, diag);
        }
        const owned_diags = try diags.toOwnedSlice(ea);
        const envelope: host.RunEnvelope = .{
            .arena = env_arena,
            .status = if (any_error) .diagnostics else .ok,
            .diagnostics = owned_diags,
        };
        const json = try envelope.toJson(ea);
        try out_w.writeAll(json);
        return if (any_error) 1 else 0;
    }
    if (any_error) return 1;
    try out_w.print("{s}: ok\n", .{path});
    return 0;
}

/// Runs the CLI. `args` includes the program name at index 0.
/// Returns the process exit code.
pub fn runCli(allocator: Allocator, io: std.Io, args: []const []const u8, ctx: CliContext, out_w: *std.Io.Writer, err_w: *std.Io.Writer) !u8 {
    if (args.len < 2) return usageError(err_w);
    const command = args[1];
    if (std.mem.eql(u8, command, "--help") or std.mem.eql(u8, command, "-h") or std.mem.eql(u8, command, "help")) {
        try out_w.writeAll(usage_text);
        return 0;
    }
    if (std.mem.eql(u8, command, "--version") or std.mem.eql(u8, command, "version")) {
        try out_w.print("say {s}\n", .{cli_version});
        return 0;
    }

    const known = std.mem.eql(u8, command, "run") or std.mem.eql(u8, command, "check") or
        std.mem.eql(u8, command, "build") or std.mem.eql(u8, command, "export") or
        std.mem.eql(u8, command, "validate") or std.mem.eql(u8, command, "explain") or
        std.mem.eql(u8, command, "serve");
    if (!known) {
        try err_w.print("error: unknown command: {s}\n", .{command});
        return usageError(err_w);
    }

    if (std.mem.eql(u8, command, "serve")) {
        if (args.len != 2) {
            try err_w.print("error: `say serve` takes no arguments\n", .{});
            return 2;
        }
        return cmdServe(allocator, io, ctx, out_w);
    }

    const parsed_args = (try parseCommandArgs(args[2..], err_w, std.mem.eql(u8, command, "run"))) orelse return 2;
    if (parsed_args.json and !std.mem.eql(u8, command, "explain") and !std.mem.eql(u8, command, "run") and !std.mem.eql(u8, command, "validate")) {
        try err_w.print("error: --json is only valid for `say run`, `say validate`, and `say explain`\n", .{});
        return 2;
    }
    const path = parsed_args.positional orelse {
        try err_w.print("error: missing file argument for `{s}`\n", .{command});
        return usageError(err_w);
    };

    if (std.mem.eql(u8, command, "check")) {
        if (parsed_args.optimized or parsed_args.output != null) {
            try err_w.print("error: --optimized/-o are not valid for `say check`\n", .{});
            return 2;
        }
        return cmdCheck(allocator, io, path, err_w, out_w);
    }
    if (std.mem.eql(u8, command, "validate")) {
        if (parsed_args.optimized or parsed_args.output != null) {
            try err_w.print("error: --optimized/-o are not valid for `say validate`\n", .{});
            return 2;
        }
        return cmdValidate(allocator, io, path, parsed_args, err_w, out_w);
    }
    if (std.mem.eql(u8, command, "run")) {
        if (parsed_args.output != null) {
            try err_w.print("error: -o is not valid for `say run`\n", .{});
            return 2;
        }
        if (parsed_args.native_run) {
            return cmdRunNative(allocator, io, path, ctx, parsed_args, err_w, out_w);
        }
        if (parsed_args.optimized) {
            try err_w.print("error: --optimized requires --native\n", .{});
            return 2;
        }
        return cmdRunInterpreted(allocator, io, path, ctx, parsed_args, err_w, out_w);
    }
    if (std.mem.eql(u8, command, "build")) {
        return cmdBuild(allocator, io, path, ctx, parsed_args, err_w, out_w);
    }
    if (std.mem.eql(u8, command, "explain")) {
        if (parsed_args.optimized or parsed_args.output != null) {
            try err_w.print("error: --optimized/-o are not valid for `say explain`\n", .{});
            return 2;
        }
        return cmdExplain(allocator, io, path, parsed_args, err_w, out_w);
    }
    // export
    if (parsed_args.optimized) {
        try err_w.print("error: --optimized is not valid for `say export`\n", .{});
        return 2;
    }
    return cmdExport(allocator, io, path, parsed_args, err_w, out_w);
}

/// Process entry point used by `src/main.zig`.
pub fn main(init: std.process.Init) !u8 {
    const alloc = init.gpa;
    const io = init.io;

    var argv: std.ArrayList([]const u8) = .empty;
    defer argv.deinit(alloc);
    var args_iter = try init.minimal.args.iterateAllocator(alloc);
    defer args_iter.deinit();
    while (args_iter.next()) |arg| try argv.append(alloc, arg);

    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out_writer = std.Io.File.Writer.initStreaming(std.Io.File.stdout(), io, &out_buf);
    var err_writer = std.Io.File.Writer.initStreaming(std.Io.File.stderr(), io, &err_buf);

    const code = try runCli(alloc, io, argv.items, .{
        .stdin_file = std.Io.File.stdin(),
        .path_env = init.environ_map.get("PATH"),
    }, &out_writer.interface, &err_writer.interface);
    out_writer.flush() catch {};
    err_writer.flush() catch {};
    return code;
}

// ---------------------------------------------------------------------------
// Tests: help/version, check/run diagnostics and exit codes, export and
// validate round-trips through temp files, and a built-artifact run.

const Capture = struct {
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,
    code: u8,

    fn deinit(self: *Capture) void {
        self.out.deinit();
        self.err.deinit();
    }
};

fn runCapture(args: []const []const u8, ctx: CliContext) !Capture {
    var cap: Capture = .{
        .out = .init(std.testing.allocator),
        .err = .init(std.testing.allocator),
        .code = 0,
    };
    cap.code = try runCli(std.testing.allocator, std.testing.io, args, ctx, &cap.out.writer, &cap.err.writer);
    return cap;
}

fn writeTempFile(tmp: *const std.testing.TmpDir, alloc: Allocator, name: []const u8, contents: []const u8) ![]u8 {
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = name, .data = contents });
    return try std.fs.path.join(alloc, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..], name });
}

test "cli help, version, and usage errors" {
    {
        var cap = try runCapture(&.{ "say", "--help" }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 0), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "say run <file>") != null);
    }
    {
        var cap = try runCapture(&.{ "say", "--version" }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 0), cap.code);
        try std.testing.expectEqualStrings("say 0.1.0\n", cap.out.writer.buffered());
    }
    {
        var cap = try runCapture(&.{"say"}, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 2), cap.code);
    }
    {
        var cap = try runCapture(&.{ "say", "bogus" }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 2), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.err.writer.buffered(), "unknown command") != null);
    }
}

test "cli check and interpreted run with diagnostics and trap exit codes" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const alloc = std.testing.allocator;

    const ok_path = try writeTempFile(&tmp, alloc, "hello.say", "say \"hi\"\n");
    defer alloc.free(ok_path);
    {
        var cap = try runCapture(&.{ "say", "check", ok_path }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 0), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), ": ok") != null);
    }
    {
        var cap = try runCapture(&.{ "say", "run", ok_path }, .{ .stdin_bytes = "" });
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 0), cap.code);
        try std.testing.expectEqualStrings("hi\n", cap.out.writer.buffered());
    }

    const bad_path = try writeTempFile(&tmp, alloc, "bad.say", "say missing_name\n");
    defer alloc.free(bad_path);
    {
        var cap = try runCapture(&.{ "say", "check", bad_path }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 1), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.err.writer.buffered(), "SAY-SEM-005") != null);
    }

    const trap_path = try writeTempFile(&tmp, alloc, "trap.say", "say 5 / 0\n");
    defer alloc.free(trap_path);
    {
        var cap = try runCapture(&.{ "say", "run", trap_path }, .{ .stdin_bytes = "" });
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 3), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.err.writer.buffered(), "DivisionByZero") != null);
    }
}

test "cli export then validate round-trips through temp files" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const alloc = std.testing.allocator;
    const src_path = try writeTempFile(&tmp, alloc, "hello.say", "say \"hi\"\n");
    defer alloc.free(src_path);

    var cap = try runCapture(&.{ "say", "export", src_path }, .{});
    defer cap.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap.code);
    const exported = try alloc.dupe(u8, cap.out.writer.buffered());
    defer alloc.free(exported);
    try std.testing.expect(std.mem.indexOf(u8, exported, "\"format\": \"say-agent-ir\"") != null);

    const doc_path = try writeTempFile(&tmp, alloc, "hello.ir.json", exported);
    defer alloc.free(doc_path);
    var cap2 = try runCapture(&.{ "say", "validate", doc_path }, .{});
    defer cap2.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap2.code);

    const bad_doc_path = try writeTempFile(&tmp, alloc, "bad.ir.json", "{}");
    defer alloc.free(bad_doc_path);
    var cap3 = try runCapture(&.{ "say", "validate", bad_doc_path }, .{});
    defer cap3.deinit();
    try std.testing.expectEqual(@as(u8, 1), cap3.code);
    try std.testing.expect(std.mem.indexOf(u8, cap3.err.writer.buffered(), "SAY-VAL-") != null);
}

test "cli build produces a runnable artifact" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const alloc = std.testing.allocator;
    const io = std.testing.io;
    const src_path = try writeTempFile(&tmp, alloc, "hello.say", "say \"built hi\"\n");
    defer alloc.free(src_path);
    const out_path = try std.fs.path.join(alloc, &.{ std.testing.TmpDir.parent_dir_path, tmp.sub_path[0..], "prog" });
    defer alloc.free(out_path);

    var cap = try runCapture(&.{ "say", "build", src_path, "-o", out_path }, .{});
    defer cap.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap.code);

    var empty_env = std.process.Environ.Map.init(alloc);
    defer empty_env.deinit();
    const ran = try native.runProcessCaptured(alloc, io, &.{out_path}, .{ .env_map = &empty_env });
    defer alloc.free(ran.stdout);
    defer alloc.free(ran.stderr);
    try std.testing.expectEqual(@as(?u8, 0), ran.exit_code);
    try std.testing.expectEqualStrings("built hi\n", ran.stdout);
}

test "cli explain prints text and JSON optimization reports" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const alloc = std.testing.allocator;
    const src_path = try writeTempFile(&tmp, alloc, "arith.say", "say 40 + 2\n");
    defer alloc.free(src_path);

    var cap = try runCapture(&.{ "say", "explain", src_path }, .{});
    defer cap.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap.code);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "TFOLD-01: applied") != null);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "DCE-01:") != null);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "verification=ok") != null);

    var cap_json = try runCapture(&.{ "say", "explain", "--json", src_path }, .{});
    defer cap_json.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap_json.code);
    try std.testing.expect(std.mem.indexOf(u8, cap_json.out.writer.buffered(), "\"rule\": \"TFOLD-01\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cap_json.out.writer.buffered(), "\"status\": \"applied\"") != null);
}

test "cli run --json and validate --json emit envelopes" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const alloc = std.testing.allocator;

    const src_path = try writeTempFile(&tmp, alloc, "hello.say", "say \"hi\"\n");
    defer alloc.free(src_path);
    {
        var cap = try runCapture(&.{ "say", "run", "--json", src_path }, .{ .stdin_bytes = "" });
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 0), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"status\": \"ok\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"output\": \"hi\\n\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"steps\": 2") != null);
    }
    const trap_path = try writeTempFile(&tmp, alloc, "trap.say", "say 5 / 0\n");
    defer alloc.free(trap_path);
    {
        var cap = try runCapture(&.{ "say", "run", "--json", trap_path }, .{ .stdin_bytes = "" });
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 3), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"status\": \"runtime_error\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "DivisionByZero") != null);
    }
    const doc_path = try writeTempFile(&tmp, alloc, "bad.ir.json", "{}");
    defer alloc.free(doc_path);
    {
        var cap = try runCapture(&.{ "say", "validate", "--json", doc_path }, .{});
        defer cap.deinit();
        try std.testing.expectEqual(@as(u8, 1), cap.code);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"status\": \"diagnostics\"") != null);
        try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "SAY-VAL-") != null);
        try std.testing.expectEqual(@as(usize, 0), cap.err.writer.buffered().len);
    }
}

test "cli internal failure diagnostics use SAY-ICE-000" {
    var buf: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer buf.deinit();
    try printInternalFailure(&buf.writer, "x.say", .lowering);
    try printInternalFailure(&buf.writer, "x.say", .verification);
    try std.testing.expectEqualStrings(
        "x.say: error[SAY-ICE-000]: internal lowering failure\n" ++
            "x.say: error[SAY-ICE-000]: internal verification failure\n",
        buf.writer.buffered(),
    );
}

test "cli serve answers wire requests until EOF" {
    var cap = try runCapture(&.{ "say", "serve" }, .{
        .stdin_bytes = "{\"id\":\"r1\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\n" ++
            "{\"id\":\"r2\",\"version\":\"0.1\",\"op\":\"run_source\",\"params\":{\"source\":\"say 1\\n\"}}\n",
    });
    defer cap.deinit();
    try std.testing.expectEqual(@as(u8, 0), cap.code);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"id\":\"r1\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "SAY-WIRE-003") != null);
    try std.testing.expect(std.mem.indexOf(u8, cap.out.writer.buffered(), "\"output\":\"1\\n\"") != null);
    try std.testing.expectEqual(@as(usize, 0), cap.err.writer.buffered().len);

    var bad = try runCapture(&.{ "say", "serve", "extra" }, .{ .stdin_bytes = "" });
    defer bad.deinit();
    try std.testing.expectEqual(@as(u8, 2), bad.code);
}
