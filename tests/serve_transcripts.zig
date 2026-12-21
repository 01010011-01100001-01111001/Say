//! Piped stdin/stdout golden transcript tests for the wire protocol
//! (Milestone 7, slice W3). Each transcript runs the real `say serve`
//! binary as a child process, feeds a fixture on stdin, closes stdin
//! (EOF), and compares the exact stdout line(s), empty stderr, and exit
//! code 0 against a golden `.out` file.
//!
//! Usage: `say-serve-transcripts <path-to-say-binary>` (the build wires
//! this into `zig build test` through the `wire-transcripts` step).

const std = @import("std");
const Allocator = std.mem.Allocator;

const max_line_bytes: usize = 4 * 1024 * 1024;

const Transcript = struct {
    name: []const u8,
    input: []const u8,
    expected: []const u8,
};

const transcripts = [_]Transcript{
    .{
        .name = "ok",
        .input = @embedFile("transcripts/serve/ok.in"),
        .expected = @embedFile("transcripts/serve/ok.out"),
    },
    .{
        .name = "diagnostics",
        .input = @embedFile("transcripts/serve/diagnostics.in"),
        .expected = @embedFile("transcripts/serve/diagnostics.out"),
    },
    .{
        .name = "trap",
        .input = @embedFile("transcripts/serve/trap.in"),
        .expected = @embedFile("transcripts/serve/trap.out"),
    },
    .{
        .name = "limit",
        .input = @embedFile("transcripts/serve/limit.in"),
        .expected = @embedFile("transcripts/serve/limit.out"),
    },
    .{
        .name = "malformed",
        .input = @embedFile("transcripts/serve/malformed.in"),
        .expected = @embedFile("transcripts/serve/malformed.out"),
    },
    .{
        .name = "eof",
        .input = @embedFile("transcripts/serve/eof.in"),
        .expected = @embedFile("transcripts/serve/eof.out"),
    },
};

const RunResult = struct {
    exit_code: ?u8,
    stdout: []u8,
    stderr: []u8,
};

fn runServe(alloc: Allocator, io: std.Io, exe_path: []const u8, input: []const u8) !RunResult {
    var child = try std.process.spawn(io, .{
        .argv = &.{ exe_path, "serve" },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);

    // Feed the whole transcript and close stdin so the server sees EOF.
    if (child.stdin) |stdin_file| {
        try stdin_file.writeStreamingAll(io, input);
        stdin_file.close(io);
        child.stdin = null;
    }

    var out_list: std.ArrayList(u8) = .empty;
    errdefer out_list.deinit(alloc);
    var err_list: std.ArrayList(u8) = .empty;
    errdefer err_list.deinit(alloc);

    var mr_buf: std.Io.File.MultiReader.Buffer(2) = undefined;
    var mr: std.Io.File.MultiReader = undefined;
    mr.init(alloc, io, mr_buf.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer mr.deinit();

    const timeout: std.Io.Timeout = .{ .duration = .{
        .raw = std.Io.Duration.fromMilliseconds(120_000),
        .clock = .awake,
    } };
    const deadline = timeout.toDeadline(io);
    while (true) {
        mr.fill(4096, deadline) catch |err| switch (err) {
            error.EndOfStream => break,
            else => return err,
        };
        try out_list.appendSlice(alloc, mr.reader(0).buffered());
        mr.reader(0).tossBuffered();
        try err_list.appendSlice(alloc, mr.reader(1).buffered());
        mr.reader(1).tossBuffered();
    }

    const term = try child.wait(io);
    const exit_code: ?u8 = switch (term) {
        .exited => |code| code,
        else => null,
    };
    return .{
        .exit_code = exit_code,
        .stdout = try out_list.toOwnedSlice(alloc),
        .stderr = try err_list.toOwnedSlice(alloc),
    };
}

fn checkTranscript(
    alloc: Allocator,
    io: std.Io,
    exe_path: []const u8,
    name: []const u8,
    input: []const u8,
    expected_stdout: []const u8,
) !bool {
    const result = runServe(alloc, io, exe_path, input) catch |err| {
        std.debug.print("FAIL {s}: could not run `{s} serve`: {s}\n", .{ name, exe_path, @errorName(err) });
        return false;
    };
    defer alloc.free(result.stdout);
    defer alloc.free(result.stderr);

    var ok = true;
    if (result.exit_code == null or result.exit_code.? != 0) {
        std.debug.print("FAIL {s}: exit code {?d}, expected 0\n", .{ name, result.exit_code });
        ok = false;
    }
    if (result.stderr.len != 0) {
        std.debug.print("FAIL {s}: stderr not empty ({d} bytes)\n{s}\n", .{ name, result.stderr.len, result.stderr });
        ok = false;
    }
    if (!std.mem.eql(u8, result.stdout, expected_stdout)) {
        std.debug.print(
            "FAIL {s}: stdout mismatch (got {d} bytes, expected {d} bytes)\n--- got ---\n{s}\n--- expected ---\n{s}\n",
            .{ name, result.stdout.len, expected_stdout.len, result.stdout, expected_stdout },
        );
        ok = false;
    }
    if (ok) std.debug.print("ok {s} ({d} bytes)\n", .{ name, result.stdout.len });
    return ok;
}

pub fn main(init: std.process.Init) !u8 {
    const alloc = init.gpa;
    const io = init.io;

    var args = try init.minimal.args.iterateAllocator(alloc);
    defer args.deinit();
    _ = args.next();
    const exe_path = args.next() orelse {
        std.debug.print("usage: say-serve-transcripts <path-to-say>\n", .{});
        return 2;
    };
    if (args.next() != null) {
        std.debug.print("usage: say-serve-transcripts <path-to-say>\n", .{});
        return 2;
    }

    var failures: usize = 0;

    for (transcripts) |transcript| {
        if (!try checkTranscript(alloc, io, exe_path, transcript.name, transcript.input, transcript.expected)) {
            failures += 1;
        }
    }

    // Oversized line (over the 4 MiB request cap) followed by a valid
    // request: the generated input avoids committing a 4 MiB fixture.
    var oversized: std.ArrayList(u8) = .empty;
    defer oversized.deinit(alloc);
    try oversized.appendNTimes(alloc, 'a', max_line_bytes + 16);
    try oversized.appendSlice(alloc, "\n{\"id\":\"after\",\"version\":\"0.1\",\"op\":\"compile\",\"params\":{}}\n");
    if (!try checkTranscript(
        alloc,
        io,
        exe_path,
        "oversized",
        oversized.items,
        @embedFile("transcripts/serve/oversized.out"),
    )) {
        failures += 1;
    }

    if (failures != 0) {
        std.debug.print("serve transcripts: {d} failure(s)\n", .{failures});
        return 1;
    }
    std.debug.print("serve transcripts: all {d} passed\n", .{transcripts.len + 1});
    return 0;
}
