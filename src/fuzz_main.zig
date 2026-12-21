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
    // Boolean logic (and/or/not, parentheses).
    "let a be true\nlet b be false\nif a and not b:\n    say \"yes\"\nelse:\n    say \"no\"\n",
    // while + continue.
    "mutable i be 0\nwhile i is less than 6:\n    set i to i + 1\n    if i is equal to 3:\n        continue\n    say i\n",
    // Mutable text + text equality.
    "mutable s be \"a\"\nset s to s + \"b\"\nif s is equal to \"ab\":\n    say \"ok\"\n",
    // Integer arithmetic edges (remainder, truncating division, negatives).
    "say 10 % 3\nsay 17 / 5\nlet neg be 0 - 5\nsay neg\n",
    // Procedure (no returning type) called as a statement.
    "define greet with name as text:\n    say \"Hello, \" + name\n\ngreet(\"Ada\")\n",
    // Nested loops: repeat containing while with inner mutable.
    "mutable total be 0\nrepeat 3 times:\n    mutable j be 0\n    while j is less than 3:\n        set j to j + 1\n        set total to total + 1\nsay total\n",
    // Else-if chains via nesting.
    "let score be 82\nif score is greater than or equal to 90:\n    say \"excellent\"\nelse:\n    if score is greater than or equal to 60:\n        say \"pass\"\n    else:\n        say \"fail\"\n",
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
    // Exporter-produced fib document (canonical compact form).
    "{\"entry\":[{\"id\":\"op-000017\",\"kind\":\"say\",\"span\":{\"byte_end\":136,\"byte_offset\":125,\"column\":1,\"end_column\":12,\"end_line\":5,\"line\":5,\"source_id\":\"/tmp/o" ++
        "pencode/seeds/fib.say\"},\"value\":{\"args\":[{\"id\":\"op-000019\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":135,\"byte_offset\":133,\"" ++
        "column\":9,\"end_column\":11,\"end_line\":5,\"line\":5,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"value\":\"10\"}],\"function\":\"fn-000001\",\"id\":\"op-000018\",\"kin" ++
        "d\":\"call\",\"result_type\":\"integer\",\"span\":{\"byte_end\":136,\"byte_offset\":129,\"column\":5,\"end_column\":12,\"end_line\":5,\"line\":5,\"source_id\":\"/tmp/opencode" ++
        "/seeds/fib.say\"}}}],\"format\":\"say-agent-ir\",\"functions\":[{\"body\":[{\"condition\":{\"id\":\"op-000002\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000003\",\"kind\":\"vari" ++
        "able\",\"result_type\":\"integer\",\"span\":{\"byte_end\":56,\"byte_offset\":55,\"column\":8,\"end_column\":9,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/" ++
        "fib.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"<\",\"result_type\":\"boolean\",\"right\":{\"id\":\"op-000004\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"sp" ++
        "an\":{\"byte_end\":71,\"byte_offset\":70,\"column\":23,\"end_column\":24,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"value\":\"2\"},\"span\":{" ++
        "\"byte_end\":71,\"byte_offset\":55,\"column\":8,\"end_column\":24,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/fib.say\"}},\"else\":[],\"id\":\"op-000001\"" ++
        ",\"kind\":\"if\",\"span\":{\"byte_end\":94,\"byte_offset\":52,\"column\":5,\"end_column\":5,\"end_line\":4,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"then\":" ++
        "[{\"id\":\"op-000005\",\"kind\":\"return\",\"span\":{\"byte_end\":89,\"byte_offset\":81,\"column\":9,\"end_column\":17,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/" ++
        "seeds/fib.say\"},\"value\":{\"id\":\"op-000006\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":89,\"byte_offset\":88,\"column\":16,\"end_column\":17" ++
        ",\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"symbol\":\"sym-000001\"}}]},{\"id\":\"op-000007\",\"kind\":\"return\",\"span\":{\"byte_end\":124,\"" ++
        "byte_offset\":94,\"column\":5,\"end_column\":35,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"value\":{\"id\":\"op-000008\",\"kind\":\"binary\"," ++
        "\"left\":{\"args\":[{\"id\":\"op-000010\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000011\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":106,\"byte_offs" ++
        "et\":105,\"column\":16,\"end_column\":17,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"-\",\"result_typ" ++
        "e\":\"integer\",\"right\":{\"id\":\"op-000012\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":110,\"byte_offset\":109,\"column\":20,\"end_colu" ++
        "mn\":21,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"value\":\"1\"},\"span\":{\"byte_end\":110,\"byte_offset\":105,\"column\":16,\"end_column\"" ++
        ":21,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"}}],\"function\":\"fn-000001\",\"id\":\"op-000009\",\"kind\":\"call\",\"result_type\":\"integer\",\"" ++
        "span\":{\"byte_end\":111,\"byte_offset\":101,\"column\":12,\"end_column\":22,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"}},\"operator\":\"+\",\"" ++
        "result_type\":\"integer\",\"right\":{\"args\":[{\"id\":\"op-000014\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000015\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"" ++
        "byte_end\":119,\"byte_offset\":118,\"column\":29,\"end_column\":30,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"symbol\":\"sym-000001\"},\"o" ++
        "perator\":\"-\",\"result_type\":\"integer\",\"right\":{\"id\":\"op-000016\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":123,\"byte_offset\":1" ++
        "22,\"column\":33,\"end_column\":34,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"},\"value\":\"2\"},\"span\":{\"byte_end\":123,\"byte_offset\":118," ++
        "\"column\":29,\"end_column\":34,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"}}],\"function\":\"fn-000001\",\"id\":\"op-000013\",\"kind\":\"call\",\"" ++
        "result_type\":\"integer\",\"span\":{\"byte_end\":124,\"byte_offset\":114,\"column\":25,\"end_column\":35,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib" ++
        ".say\"}},\"span\":{\"byte_end\":124,\"byte_offset\":101,\"column\":12,\"end_column\":35,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/fib.say\"}}}],\"id\":" ++
        "\"fn-000001\",\"name\":\"fib\",\"params\":[{\"name\":\"n\",\"symbol\":\"sym-000001\",\"type\":\"integer\"}],\"result_type\":\"integer\"}],\"program_id\":\"fib\",\"source_id\":\"/tmp" ++
        "/opencode/seeds/fib.say\",\"version\":\"0.1\"}",
    // Exporter-produced repeat document (canonical compact form).
    "{\"entry\":[{\"declared_type\":\"integer\",\"id\":\"op-000001\",\"kind\":\"let\",\"mutable\":true,\"name\":\"count\",\"span\":{\"byte_end\":18,\"byte_offset\":0,\"column\":1,\"end" ++
        "_column\":19,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"symbol\":\"sym-000001\",\"value\":{\"id\":\"op-000002\",\"kind\":\"integer_litera" ++
        "l\",\"result_type\":\"integer\",\"span\":{\"byte_end\":18,\"byte_offset\":17,\"column\":18,\"end_column\":19,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/r" ++
        "epeat.say\"},\"value\":\"0\"}},{\"body\":[{\"id\":\"op-000004\",\"kind\":\"set\",\"span\":{\"byte_end\":61,\"byte_offset\":39,\"column\":5,\"end_column\":27,\"end_line\":3,\"line" ++
        "\":3,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"symbol\":\"sym-000001\",\"value\":{\"id\":\"op-000005\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000006\",\"kind\":\"var" ++
        "iable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":57,\"byte_offset\":52,\"column\":18,\"end_column\":23,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/see" ++
        "ds/repeat.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"+\",\"result_type\":\"integer\",\"right\":{\"id\":\"op-000007\",\"kind\":\"integer_literal\",\"result_type\":\"intege" ++
        "r\",\"span\":{\"byte_end\":61,\"byte_offset\":60,\"column\":26,\"end_column\":27,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"value\":\"1\"}" ++
        ",\"span\":{\"byte_end\":61,\"byte_offset\":52,\"column\":18,\"end_column\":27,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"}}}],\"count\":{\"i" ++
        "d\":\"op-000008\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":27,\"byte_offset\":26,\"column\":8,\"end_column\":9,\"end_line\":2,\"line\":2" ++
        ",\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"value\":\"4\"},\"id\":\"op-000003\",\"kind\":\"repeat\",\"span\":{\"byte_end\":62,\"byte_offset\":19,\"column\":1,\"end_co" ++
        "lumn\":1,\"end_line\":4,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"}},{\"id\":\"op-000009\",\"kind\":\"say\",\"span\":{\"byte_end\":71,\"byte_offset\":62,\"co" ++
        "lumn\":1,\"end_column\":10,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"value\":{\"id\":\"op-000010\",\"kind\":\"variable\",\"result_type\":" ++
        "\"integer\",\"span\":{\"byte_end\":71,\"byte_offset\":66,\"column\":5,\"end_column\":10,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/repeat.say\"},\"symbo" ++
        "l\":\"sym-000001\"}}],\"format\":\"say-agent-ir\",\"functions\":[],\"program_id\":\"repeat\",\"source_id\":\"/tmp/opencode/seeds/repeat.say\",\"version\":\"0.1\"}",
    // Exporter-produced while document (canonical compact form).
    "{\"entry\":[{\"declared_type\":\"integer\",\"id\":\"op-000001\",\"kind\":\"let\",\"mutable\":true,\"name\":\"count\",\"span\":{\"byte_end\":18,\"byte_offset\":0,\"column\":1,\"end" ++
        "_column\":19,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"symbol\":\"sym-000001\",\"value\":{\"id\":\"op-000002\",\"kind\":\"integer_literal" ++
        "\",\"result_type\":\"integer\",\"span\":{\"byte_end\":18,\"byte_offset\":17,\"column\":18,\"end_column\":19,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/wh" ++
        "ile.say\"},\"value\":\"0\"}},{\"body\":[{\"id\":\"op-000004\",\"kind\":\"set\",\"span\":{\"byte_end\":74,\"byte_offset\":52,\"column\":5,\"end_column\":27,\"end_line\":3,\"line\":" ++
        "3,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"symbol\":\"sym-000001\",\"value\":{\"id\":\"op-000005\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000006\",\"kind\":\"variab" ++
        "le\",\"result_type\":\"integer\",\"span\":{\"byte_end\":70,\"byte_offset\":65,\"column\":18,\"end_column\":23,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/" ++
        "while.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"+\",\"result_type\":\"integer\",\"right\":{\"id\":\"op-000007\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"" ++
        "span\":{\"byte_end\":74,\"byte_offset\":73,\"column\":26,\"end_column\":27,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"value\":\"1\"},\"spa" ++
        "n\":{\"byte_end\":74,\"byte_offset\":65,\"column\":18,\"end_column\":27,\"end_line\":3,\"line\":3,\"source_id\":\"/tmp/opencode/seeds/while.say\"}}},{\"condition\":{\"id\"" ++
        ":\"op-000009\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000010\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":87,\"byte_offset\":82,\"column\":8,\"end" ++
        "_column\":13,\"end_line\":4,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"==\",\"result_type\":\"boolean\",\"right\":" ++
        "{\"id\":\"op-000011\",\"kind\":\"integer_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":101,\"byte_offset\":100,\"column\":26,\"end_column\":27,\"end_line\":4,\"" ++
        "line\":4,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"value\":\"3\"},\"span\":{\"byte_end\":101,\"byte_offset\":82,\"column\":8,\"end_column\":27,\"end_line\":4,\"lin" ++
        "e\":4,\"source_id\":\"/tmp/opencode/seeds/while.say\"}},\"else\":[],\"id\":\"op-000008\",\"kind\":\"if\",\"span\":{\"byte_end\":117,\"byte_offset\":79,\"column\":5,\"end_colu" ++
        "mn\":1,\"end_line\":6,\"line\":4,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"then\":[{\"id\":\"op-000012\",\"kind\":\"break\",\"span\":{\"byte_end\":116,\"byte_offset\"" ++
        ":111,\"column\":9,\"end_column\":14,\"end_line\":5,\"line\":5,\"source_id\":\"/tmp/opencode/seeds/while.say\"}}]}],\"condition\":{\"id\":\"op-000013\",\"kind\":\"binary\",\"" ++
        "left\":{\"id\":\"op-000014\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":30,\"byte_offset\":25,\"column\":7,\"end_column\":12,\"end_line\":2,\"line" ++
        "\":2,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"symbol\":\"sym-000001\"},\"operator\":\"<\",\"result_type\":\"boolean\",\"right\":{\"id\":\"op-000015\",\"kind\":\"integ" ++
        "er_literal\",\"result_type\":\"integer\",\"span\":{\"byte_end\":46,\"byte_offset\":44,\"column\":26,\"end_column\":28,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencod" ++
        "e/seeds/while.say\"},\"value\":\"10\"},\"span\":{\"byte_end\":46,\"byte_offset\":25,\"column\":7,\"end_column\":28,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/s" ++
        "eeds/while.say\"}},\"id\":\"op-000003\",\"kind\":\"while\",\"span\":{\"byte_end\":117,\"byte_offset\":19,\"column\":1,\"end_column\":1,\"end_line\":6,\"line\":2,\"source_id\":" ++
        "\"/tmp/opencode/seeds/while.say\"}},{\"id\":\"op-000016\",\"kind\":\"say\",\"span\":{\"byte_end\":126,\"byte_offset\":117,\"column\":1,\"end_column\":10,\"end_line\":6,\"lin" ++
        "e\":6,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"value\":{\"id\":\"op-000017\",\"kind\":\"variable\",\"result_type\":\"integer\",\"span\":{\"byte_end\":126,\"byte_off" ++
        "set\":121,\"column\":5,\"end_column\":10,\"end_line\":6,\"line\":6,\"source_id\":\"/tmp/opencode/seeds/while.say\"},\"symbol\":\"sym-000001\"}}],\"format\":\"say-agent-ir" ++
        "\",\"functions\":[],\"program_id\":\"while\",\"source_id\":\"/tmp/opencode/seeds/while.say\",\"version\":\"0.1\"}",
    // Exporter-produced input document (canonical compact form).
    "{\"entry\":[{\"declared_type\":\"text\",\"id\":\"op-000001\",\"kind\":\"let\",\"mutable\":false,\"name\":\"name\",\"span\":{\"byte_end\":21,\"byte_offset\":0,\"column\":1,\"end_co" ++
        "lumn\":22,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/input.say\"},\"symbol\":\"sym-000001\",\"value\":{\"id\":\"op-000002\",\"kind\":\"read_text\",\"result" ++
        "_type\":\"text\",\"span\":{\"byte_end\":21,\"byte_offset\":12,\"column\":13,\"end_column\":22,\"end_line\":1,\"line\":1,\"source_id\":\"/tmp/opencode/seeds/input.say\"}}}," ++
        "{\"id\":\"op-000003\",\"kind\":\"say\",\"span\":{\"byte_end\":48,\"byte_offset\":22,\"column\":1,\"end_column\":27,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seed" ++
        "s/input.say\"},\"value\":{\"id\":\"op-000004\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000005\",\"kind\":\"binary\",\"left\":{\"id\":\"op-000006\",\"kind\":\"text_literal\",\"resul" ++
        "t_type\":\"text\",\"span\":{\"byte_end\":35,\"byte_offset\":26,\"column\":5,\"end_column\":14,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/input.say\"},\"v" ++
        "alue\":\"Hello, \"},\"operator\":\"+\",\"result_type\":\"text\",\"right\":{\"id\":\"op-000007\",\"kind\":\"variable\",\"result_type\":\"text\",\"span\":{\"byte_end\":42,\"byte_offs" ++
        "et\":38,\"column\":17,\"end_column\":21,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/input.say\"},\"symbol\":\"sym-000001\"},\"span\":{\"byte_end\":42,\"by" ++
        "te_offset\":26,\"column\":5,\"end_column\":21,\"end_line\":2,\"line\":2,\"source_id\":\"/tmp/opencode/seeds/input.say\"}},\"operator\":\"+\",\"result_type\":\"text\",\"righ" ++
        "t\":{\"id\":\"op-000008\",\"kind\":\"text_literal\",\"result_type\":\"text\",\"span\":{\"byte_end\":48,\"byte_offset\":45,\"column\":24,\"end_column\":27,\"end_line\":2,\"line\"" ++
        ":2,\"source_id\":\"/tmp/opencode/seeds/input.say\"},\"value\":\"!\"},\"span\":{\"byte_end\":48,\"byte_offset\":26,\"column\":5,\"end_column\":27,\"end_line\":2,\"line\":2,\"" ++
        "source_id\":\"/tmp/opencode/seeds/input.say\"}}}],\"format\":\"say-agent-ir\",\"functions\":[],\"program_id\":\"input\",\"source_id\":\"/tmp/opencode/seeds/input.say\"" ++
        ",\"version\":\"0.1\"}",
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
    var args = try init.minimal.args.iterateAllocator(gpa);
    defer args.deinit();
    _ = args.next(); // program name
    const iterations: u64 = if (args.next()) |arg|
        std.fmt.parseInt(u64, arg, 10) catch 100_000
    else
        100_000;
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
            var buf: [8192]u8 = undefined;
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
