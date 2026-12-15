//! Continuous mutation fuzz runner (issue #20 workaround).
//!
//! Zig 0.17.1's builtin fuzzer (`zig build --fuzz`) currently fails
//! inside the harness itself before running tests (corrupted coverage
//! file; reproduced on a minimal single-file project). Until that is
//! fixed upstream, this executable provides the CI fuzz coverage the
//! roadmap requires: seeded random mutations of valid SAY sources and
//! Agent IR documents are pushed through the full pipeline (lex →
//! parse → check → interpret, and JSON parse → structural decode →
//! validator import → interpret) in a fresh arena per iteration.
//! Any panic/crash exits non-zero and fails CI.
//!
//! Usage: `zig build fuzz -- <iterations> <seed>` (seed optional,
//! decimal or `0x…` hex). Deterministic for a given seed.

const std = @import("std");
const say = @import("say");

const source_seeds = [_][]const u8{
    "say \"Hello, World!\"\n",
    "mutable count be 0\nrepeat 4 times:\n    set count to count + 1\nsay count\n",
    "define fib with n as integer returning integer:\n" ++
        "    if n is less than 2:\n        return n\n" ++
        "    return fib(n - 1) + fib(n - 2)\n\nsay fib(10)\n",
    "let name be read text\nsay \"Hello, \" + name + \"!\"\n",
    "mutable count be 0\nwhile count is less than 10:\n    set count to count + 1\n    if count is equal to 3:\n        break\nsay count\n",
};

const document_seeds = [_][]const u8{
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"hello-world\"," ++
        "\"functions\":[],\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
        "\"value\":{\"kind\":\"text_literal\",\"id\":\"op-000002\",\"value\":\"Hello, World!\",\"result_type\":\"text\"}}]}",
    "{\"format\":\"say-agent-ir\",\"version\":\"0.1\",\"program_id\":\"greet\",\"functions\":[" ++
        "{\"id\":\"fn-greet\",\"name\":\"greet\",\"params\":[{\"symbol\":\"p-name\",\"name\":\"name\",\"type\":\"text\"}]," ++
        "\"result_type\":\"text\",\"body\":[{\"kind\":\"return\",\"id\":\"op-000010\"," ++
        "\"value\":{\"kind\":\"binary\",\"id\":\"op-000011\",\"operator\":\"+\"," ++
        "\"left\":{\"kind\":\"text_literal\",\"id\":\"op-000012\",\"value\":\"Hello, \",\"result_type\":\"text\"}," ++
        "\"right\":{\"kind\":\"variable\",\"id\":\"op-000013\",\"symbol\":\"p-name\",\"result_type\":\"text\"}," ++
        "\"result_type\":\"text\"}}]}]," ++
        "\"entry\":[{\"kind\":\"say\",\"id\":\"op-000001\"," ++
        "\"value\":{\"kind\":\"call\",\"id\":\"op-000002\",\"function\":\"fn-greet\"," ++
        "\"args\":[{\"kind\":\"text_literal\",\"id\":\"op-000003\",\"value\":\"Ada\",\"result_type\":\"text\"}],\"result_type\":\"text\"}}]}",
};

const alphabet = "abcxyz01_ \t\n\r\"#:\\u{}+-(),:;.[]";

fn mutate(rng: *std.Random, seed_text: []const u8, buf: []u8) []const u8 {
    var len = @min(seed_text.len, buf.len);
    @memcpy(buf[0..len], seed_text[0..len]);
    const mutations = rng.intRangeLessThan(usize, 0, 6);
    for (0..mutations) |_| {
        if (len == 0) break;
        switch (rng.intRangeLessThan(u8, 0, 4)) {
            0 => { // replace
                const pos = rng.intRangeLessThan(usize, 0, len);
                buf[pos] = alphabet[rng.intRangeLessThan(usize, 0, alphabet.len)];
            },
            1 => { // truncate
                len = rng.intRangeLessThan(usize, 0, len + 1);
            },
            2 => { // insert
                if (len < buf.len) {
                    const pos = rng.intRangeLessThan(usize, 0, len + 1);
                    std.mem.copyBackwards(u8, buf[pos + 1 .. len + 1], buf[pos..len]);
                    buf[pos] = alphabet[rng.intRangeLessThan(usize, 0, alphabet.len)];
                    len += 1;
                }
            },
            else => { // delete
                const pos = rng.intRangeLessThan(usize, 0, len);
                std.mem.copyForwards(u8, buf[pos .. len - 1], buf[pos + 1 .. len]);
                len -= 1;
            },
        }
    }
    return buf[0..len];
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    var args = init.minimal.args.iterate();
    _ = args.next(); // program name
    const iterations: u64 = if (args.next()) |arg|
        std.fmt.parseInt(u64, arg, 10) catch 20_000
    else
        20_000;
    const seed: u64 = if (args.next()) |arg|
        std.fmt.parseInt(u64, arg, 0) catch 0x5A17_2026_1215
    else
        0x5A17_2026_1215;

    var prng = std.Random.DefaultPrng.init(seed);
    var rng = prng.random();

    var checked_ok: u64 = 0;
    var imported_ok: u64 = 0;
    var executed: u64 = 0;

    std.debug.print("say-fuzz: {d} iterations, seed {d}\n", .{ iterations, seed });
    var iteration: u64 = 0;
    while (iteration < iterations) : (iteration += 1) {
        var iter_arena = std.heap.ArenaAllocator.init(gpa);
        defer iter_arena.deinit();
        const alloc = iter_arena.allocator();

        if (rng.intRangeLessThan(u8, 0, 2) == 0) {
            const seed_text = source_seeds[rng.intRangeLessThan(usize, 0, source_seeds.len)];
            var buf: [2048]u8 = undefined;
            const input = mutate(&rng, seed_text, &buf);
            var lexed = try say.source.lex(alloc, input);
            var parsed = try say.syntax.parseProgram(alloc, lexed.tokens.items);
            if (parsed.diagnostics.items.len == 0 and !lexed.hasErrors()) {
                var checked = try say.check.checkProgram(alloc, &parsed.program);
                if (checked.hir) |*hir| {
                    checked_ok += 1;
                    var result = try say.eval.run(alloc, hir, .{ .stdin = "Ada\n4\n" });
                    defer result.deinit();
                    executed += 1;
                }
            }
        } else {
            const seed_text = document_seeds[rng.intRangeLessThan(usize, 0, document_seeds.len)];
            var buf: [4096]u8 = undefined;
            const input = mutate(&rng, seed_text, &buf);
            var parsed_doc = try say.agent_ir.parseDocument(alloc, input);
            if (parsed_doc.document) |*doc| {
                var imported = try say.agent_ir.importDocument(alloc, doc);
                if (imported.hir) |*hir| {
                    imported_ok += 1;
                    var result = try say.eval.run(alloc, hir, .{ .stdin = "Ada\n4\n" });
                    defer result.deinit();
                    executed += 1;
                }
            }
        }
        if (iteration > 0 and iteration % 5_000 == 0) {
            std.debug.print("say-fuzz: {d}/{d} iterations (checked {d}, imported {d}, executed {d})\n", .{
                iteration, iterations, checked_ok, imported_ok, executed,
            });
        }
    }
    std.debug.print("say-fuzz: PASS {d} iterations (checked {d}, imported {d}, executed {d})\n", .{
        iterations, checked_ok, imported_ok, executed,
    });
}
