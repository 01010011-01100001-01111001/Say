<p align="center">
  <a href="https://01010011-01100001-01111001.github.io/Say/">
    <img src="assets/brand/say-logo.png" alt="SAY logo" width="520">
  </a>
</p>

# SAY

A simple, agent-native programming language implemented in Zig (pinned
0.17.1; compiler version 0.1.0). SAY programs can be written as human
source with simple English-like syntax, exchanged as machine-readable
Agent IR documents (format 0.1, experimental), and executed either by
the reference interpreter or as compiled native executables
(generated Zig, sandboxed build). Both paths converge on the same
Typed HIR and are differentially tested. The public surfaces are the
`say` CLI and the `say` Zig library, including the G3 host operations
used by agent harnesses.

## Status

| Milestone | State |
|---|---|
| M0 — Architecture corrections | ✅ complete |
| M1 — Lexer, parser, AST | ✅ complete |
| M2 — Semantic checker, Typed HIR, reference interpreter, resource accounting | ✅ complete |
| M3 — Agent IR (schema, strict JSON parser, validator, canonical exporter) | ✅ complete |
| M4 — ICIR lowering + structural verifier | ✅ complete |
| Gates G1–G3 (Agent IR), G4 (native backend strategy), G5 (cost model) | ✅ closed |
| M5 — Native backend (generated Zig) | ✅ complete (issue #16 closed) |
| M6 — Verified optimization (TFOLD-01, DCE-01; BRANCH-01 deferred by measurement) | ✅ complete (issue #17 closed) |
| M7 — Agent tooling, CLI, wire protocol, sandbox | ✅ complete (issue #18 closed) |
| M8 — Testing, benchmarking, beta | ✅ complete (issue #19 closed) |

**Current beta release:** [`v0.1.0-beta`](https://github.com/01010011-01100001-01111001/Say/releases/tag/v0.1.0-beta)
(tagged from verified `main` commit `ff70760`).

**Documentation site:** https://01010011-01100001-01111001.github.io/Say/
**Examples:** [examples/](examples/) · [rendered examples page](https://01010011-01100001-01111001.github.io/Say/examples/)

All planned milestones M0–M8 are complete: the v0.1 prototype core is
beta-ready (`docs/project/BETA-CRITERIA.md`). The Agent IR format
remains frozen at version `0.1` and **experimental** (no compatibility
promise); the `1.0` criteria were reviewed at M7/M8 and remain unmet,
so `0.1` stays the only supported version. See
`docs/agent-ir/gates-decision-record.md`.

## Architecture

```text
SAY source ──lex──► tokens ──parse──► AST ──check──► Typed HIR ──interpret──► result
Agent IR document ──strict JSON + schema──► validate/import ────────┘    (bounded, §8 accounting)
Typed HIR ──export──► canonical Agent IR document
Typed HIR ──lower──► ICIR (basic blocks) ──verify──► optimize ──► native executable (generated Zig)
```

Modules (`src/`): `source.zig` (lexer, spans, `SAY-LEX-*` diagnostics),
`syntax.zig` (parser, spanned AST, `SAY-PARSE-*`), `check.zig`
(semantic checker → Typed HIR, `SAY-SEM-*`, effect summaries),
`eval.zig` (reference interpreter over HIR with exact logical resource
accounting), `agent_ir.zig` (strict JSON parsing, closed-schema
decoding, semantic validator/import, canonical exporter, `SAY-VAL-*`),
`icir.zig` (HIR→ICIR lowering and the §6 structural verifier,
`SAY-ICE-*`), `native.zig` (Zig emitter + sandboxed build/run),
`optimize.zig` (TFOLD-01/DCE-01 + reports), `host.zig` (G3 host
operations with permission levels), `wire.zig` (JSON Lines `say serve`
wire protocol), `cli.zig` (the `say` executable).

## Library usage

```zig
const std = @import("std");
const say = @import("say");

var lexed = try say.source.lex(alloc, source_text);
defer lexed.deinit(alloc);
var parsed = try say.syntax.parseProgram(alloc, lexed.tokens.items);
defer parsed.deinit(alloc);
var checked = try say.check.checkProgram(alloc, &parsed.program);
defer checked.deinit(alloc);
// No HIR exists when any phase above reported diagnostics.

var result = try say.eval.run(alloc, &checked.hir.?, .{ .stdin = "Ada\n" });
defer result.deinit();
// result.stdout, result.outcome (completed | stopped | runtime_error | limit_exceeded)

// Agent IR:
var doc = try say.agent_ir.parseDocument(alloc, json_bytes);
defer doc.deinit(alloc);
var imported = try say.agent_ir.importDocument(alloc, &doc.document.?);
defer imported.deinit(alloc);
var exported = try say.agent_ir.exportDocument(alloc, &checked.hir.?, .{
    .program_id = "hello-world",
    .source_id = "main.say",
});
defer exported.deinit();

// ICIR:
var lowered = try say.icir.lowerProgram(alloc, &checked.hir.?);
defer lowered.deinit();
var verification = try say.icir.verifyProgram(alloc, &lowered);
defer verification.deinit(alloc);
```

## Installation

Installers and packages are produced by the release workflow for Linux
(x86_64 and aarch64: generic static tarball + `install.sh`, `.deb`,
`.rpm`, Arch `.pkg.tar.zst`, Alpine `.apk`, and a remote
`say-install-<version>.sh`) and Windows (x86_64/aarch64 NSIS setup
`.exe` and portable `.zip`). See [docs/packaging.md](docs/packaging.md)
for all asset names, install commands, signature/trust notes, and local
packaging instructions.

## Command line

```sh
say run <file> [--native] [--optimized] [--mode <mode>]   # interpret (default) or run compiled
say check <file>                                          # lex/parse/check diagnostics
say build <file> [-o <output>] [--optimized] [--mode <mode>]
say export <file> [-o <output>]                           # source -> canonical Agent IR
say validate <file>                                       # Agent IR document -> diagnostics or ok
say serve                                                 # JSON Lines wire protocol over stdio
say --help / --version
```

Exit codes: `0` ok, `1` diagnostics, `2` usage/IO/build failure,
`3` runtime trap, `4` limit exceeded (stderr carries the exact kind
name for 3/4). Modes: `debug` (default), `release-safe`,
`release-fast`, `release-small`. `--optimized` applies the ICIR
optimizer (TFOLD-01 + DCE-01) on the native build path.

## Development

```sh
zig build            # build the say executable
zig build test       # unit + integration tests (incl. normative fixture suites)
zig build conformance  # full conformance gate (tests + wire transcripts)
zig build wire-transcripts  # piped golden transcripts through the real `say serve`
zig build fuzz -- 20000   # mutation fuzz runner (seeded; CI runs this bounded)
zig build -Doptimize=ReleaseSafe --fuzz=5000 test  # Zig builtin fuzzer (lexer/parser/checker/Agent IR)
zig build native-diff     # interpreter-vs-native differential corpus (Debug)
zig build native-diff -- --optimize release-fast --smoke
zig fmt --check .    # formatting gate
```

The Zig 0.17.1 builtin fuzzer requires `ReleaseSafe` for its coverage
harness; `Debug` hits the upstream `pcs_len was zero` coverage-file
error. The project mutation runner (`zig build fuzz -- <iterations>`)
remains the wider deterministic gate.

Toolchain: Zig **0.17.1** pinned in `mise.toml` / `build.zig.zon`.
See `AGENTS.md` for the collaboration protocol; the single source of
truth for project state is `docs/project/STATUS.md` and
`docs/project/ROADMAP.md`.

## Documentation

- [Core language specification v0.1](docs/language/core-v0.1.md)
- [Compiler architecture overview](docs/architecture/overview.md)
- [Type system and memory model](docs/architecture/type-system.md)
- [Agent IR design v0.1](docs/agent-ir/design-v0.1.md) ·
  [machine-readable schema](docs/agent-ir/schema-v0.1.schema.json) ·
  [G1–G3 gate decisions](docs/agent-ir/gates-decision-record.md)
- [G4 backend decision](docs/architecture/g4-backend-decision.md)
- [G5 cost model](docs/architecture/g5-cost-model.md) ·
  [benchmarking](docs/benchmarking.md) ·
  [diagnostics catalogue](docs/diagnostics-catalogue.md)
- [Wire API decision (M7)](docs/agent-ir/wire-api-decision.md)
- [Beta criteria report](docs/project/BETA-CRITERIA.md) ·
  [release checklist](docs/project/RELEASE-CHECKLIST.md) ·
  [versioning policy](docs/project/VERSIONING.md)
- [Packaging and installers](docs/packaging.md)
- [Online documentation site](https://01010011-01100001-01111001.github.io/Say/)
  (source in [`site/`](site/), deployed to GitHub Pages)
- [Runnable examples](examples/) · [examples page](https://01010011-01100001-01111001.github.io/Say/examples/)
- [Execution flows](docs/architecture/execution-flows.md)
- [Implementation roadmap](docs/architecture/implementation-roadmap.md)
- [Architecture decision records](docs/architecture/decisions/)
- [M0 audit resolution report](docs/architecture/audit-resolution-m0.md)
- [Lexer/parser test vectors](docs/architecture/lexer-parser-test-vectors.md)
- [Project status](docs/project/STATUS.md) · [Roadmap](docs/project/ROADMAP.md)
