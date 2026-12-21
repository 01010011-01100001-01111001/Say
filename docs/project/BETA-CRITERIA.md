# SAY Beta Criteria Report (M8)

Status: **PASS** — all five CI jobs green on PR #48; merged on `main`
(merge commit `dca4982`, 2026-12-21). Execute
`docs/project/RELEASE-CHECKLIST.md` for any published beta tag.

Last evaluated: 2026-12-21 against `main` after M7 completion (PR #46/
#47) and the M8 conformance/beta-preparation PR #48.

This report evaluates the M8/beta readiness criteria from issue #19 and
`docs/project/ROADMAP.md` for the v0.1 prototype core. Beta readiness
means the implemented v0.1 surface is fixture-backed, differentially
tested, documented, and free of unbacked performance claims. It does
not add language features deferred by core spec §14.

## Criteria and evidence

| ID | Criterion | Evidence | Status |
|---|---|---|---|
| B1 | **Full conformance suite in CI** | `zig build conformance` runs the unit corpus (LEX/GR fixtures, core §13, INT/RES, Agent IR strict/schema/validator/round-trip, ICIR verifier, optimizer preservation, CLI/host/wire), the integration corpus (verbatim design §11 documents, build sandbox, optimizer), and the `say serve` piped transcripts. CI job `build-and-test` runs this gate. | PASS |
| B2 | **Interpreter-vs-native differential corpus in CI** | `differential-debug` runs `zig build native-diff` over the full current 50-case corpus (source vs native: output, exit code, trap/limit kind, stderr). `differential-smoke` runs the ReleaseFast smoke corpus and the optimized smoke corpus. | PASS |
| B3 | **Optimizer differential corpus in CI** | `differential-optimized` runs `zig build native-diff -- --optimized` over the full corpus with TFOLD-01/DCE-01 enabled, compared against the HIR interpreter oracle; optimizer unit tests also check preservation, step accounting, and report output. | PASS |
| B4 | **Diagnostic catalogue finalization** | `docs/diagnostics-catalogue.md` is frozen for format `0.1`; every `SAY-LEX-*`, `SAY-PARSE-*`, `SAY-SEM-*`, `SAY-VAL-*`, `SAY-ICE-*`, and `SAY-WIRE-*` code has a named test asserting its emission. `src/root.zig` now includes `wire.zig` in the normal test run; M8 adds explicit tests for `SAY-WIRE-004` and `SAY-ICE-000`. | PASS |
| B5 | **Fuzzing consolidated in CI** | Two complementary gates run in CI: the project mutation runner (`zig build fuzz -Doptimize=ReleaseSafe -- 100000`) mutates 12 source seeds and 6 exporter-produced Agent IR seeds through lex/parse/check/interpret and strict JSON/schema/validator/interpret; the Zig builtin coverage-guided fuzzer (`zig build -Doptimize=ReleaseSafe --fuzz=5000 test`) fuzzes the `std.testing.fuzz` targets for the lexer, parser, checker, and Agent IR JSON parser/validator. `build.zig` propagates `optimize` to the test modules (required because the Zig 0.17.1 Debug fuzz harness reports `pcs_len was zero`; ReleaseSafe is the supported invocation). Seeded no-crash properties also run in the normal suite. | PASS |
| B6 | **Benchmark suite and published methodology** | `docs/benchmarking.md` is the M8 benchmark report: workloads W1–W5 against B1 interpreter, B2 generated-Zig native, and B3 hand-written Zig where applicable, with the exact command, repetition protocol, machine/date caveats, and findings. Every performance claim names its baseline and workload; `zig build bench` reproduces it. | PASS |
| B7 | **Version governance and documentation policy** | `docs/project/VERSIONING.md` states the compiler/CLI, Agent IR, wire, and diagnostic-code policies. M7 close-out recorded that Agent IR remains `0.1` because the `1.0` criteria are not all met (`docs/agent-ir/gates-decision-record.md`). `build.zig.zon`, `src/root.zig`, `say --version`, schema, and wire versions agree on their respective `0.1` lines. | PASS |
| B8 | **Beta criteria, release checklist, and docs** | This report and `docs/project/RELEASE-CHECKLIST.md` exist; README, STATUS, ROADMAP, ADRs, diagnostics catalogue, wire decision, and benchmarking docs are linked from README. Apache-2.0 license is present; no runtime AI service dependency exists. | PASS |
| B9 | **No open blocker-severity conformance failures** | CI on PR #48 is green across all five jobs: Build and test (conformance suite), Mutation fuzz, Differential corpus Debug, Optimizer differential corpus Debug, Differential smoke (ReleaseFast + optimized). Issue #18 closed by M7 close-out (PR #47); issue #19 closes with M8 close-out; issue #20 is an upstream toolchain tracker with an active CI workaround. No open blocker-severity conformance failure is known. | PASS |

## Verification commands

Run from the repository root with Zig 0.17.1:

```sh
zig fmt --check .
zig build
zig build conformance
zig build fuzz -Doptimize=ReleaseSafe -- 100000
zig build -Doptimize=ReleaseSafe --fuzz=5000 test
zig build native-diff
zig build native-diff -- --optimize release-fast --smoke
zig build native-diff -- --optimized --smoke
zig build native-diff -- --optimized
zig build bench -Doptimize=ReleaseSafe -- --workload all
```

CI executes the conformance, mutation-fuzz, full Debug differential,
full optimized differential, and differential-smoke gates for every PR
and every push to `main`.

## Result and caveats

The v0.1 prototype core meets the beta criteria above; M8 is complete
and all planned milestones M0–M8 are done. Known non-blocking caveats
are recorded rather than hidden:

- Agent IR and the wire binding remain version `0.1` and **experimental**
  (no compatibility promise); the `1.0` bump was evaluated and deferred
  at M7 close-out.
- Zig 0.17.1's builtin fuzzer fails in Debug mode (`pcs_len was zero`)
  and works in ReleaseSafe; CI uses the ReleaseSafe invocation, and the
  project mutation runner remains as the wider deterministic corpus
  gate.
- Benchmark numbers are machine- and date-specific; they are
  comparative protocol records, not absolute performance gates.
- Core spec §14 deferrals (additional text operations, collections,
  conversions, constants, formatter, project scaffolding) remain out of
  scope until separate proposals.
