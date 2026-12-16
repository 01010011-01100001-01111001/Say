# SAY Project Status

Last updated: 2026-12-16

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M7
- **Name:** Agent Tooling and Sandboxed Execution
- **Status:** In Progress — CLI merged (PR #32), host operations +
  `say explain` merged (PR #33), BRANCH-01 deferred and M6 closed
  (PR #34), M7 hardening merged (PR #35); wire-API decision drafted
  on `docs/wire-api` (pending review/merge). M5 completed
  (PR #25/#26/#27); M4–M1 completed (PR #21/#14/#10/#7 and earlier)
  M5 completed (PR #25/#26/#27); M4–M1 completed (PR #21/#14/#10/#7 and
  earlier)
- **Objective:** Developer/agent-facing surfaces: usable CLI, G3 host
  operations with permission levels, explainable reports, and bounded
  sandboxed execution hardening. See
  `docs/architecture/implementation-roadmap.md` (M6) and ADR-0007.

## Completed Work

- Repository initialized on GitHub with Apache-2.0 license.
- Zig 0.17.1 project bootstrapped (module, executable, tests) — PR #1.
- GitHub Actions CI configured (format check, build, test with pinned Zig) —
  PR #1.
- Initial architecture set created: core language spec, compiler overview,
  type/memory model, Agent IR design, execution flows, ADRs, and detailed
  implementation roadmap — PR #2.
- Independent architecture audit completed (AUD-01…AUD-21).
- **M0 Architecture Corrections completed and merged** — PR #3
  (`docs/architecture/audit-resolution-m0.md`): lexer/indentation semantics,
  grammar disambiguation, integer edges (`INT64_MIN % -1 = 0`), HIR-first
  interpreter decision, logical resource accounting, diagnostic taxonomy,
  and ADR dispositions.

On `main`, the implemented compiler surface is the bootstrap executable
plus: the complete M1 frontend (PR #6/#7), the complete M2 engine —
checker/Typed HIR, interpreter, resource accounting (PR #8/#9/#10) —
the complete M3 Agent IR (PR #11–#14), M4 ICIR lowering + structural
verifier (PR #21), and the complete M5 native backend — charge
instructions, Zig emitter/runtime, sandboxed invocation, differential
harness (PR #25/#26/#27), and the M6 optimizer skeleton + TFOLD-01
(PR #30). Gates G1–G5 are closed (PR #11, PR #22, PR #29).
M1–M5 are complete; M6 (`DCE-01`) is in progress on `feat/m6-dce-01`.

## Active Work

| Task | Owner | Branch | Status |
|---|---|---|---|
| Project coordination documentation (STATUS/ROADMAP/AGENTS protocol) | Hasan Mohamed | `docs/project-coordination` | Completed — merged in PR #4 |
| M1 lexer (source loading, §2.4 lexer, LEX fixtures) | Hasan Mohamed | `feat/m1-lexer` | Completed — merged in PR #6 |
| M1 parser and AST (full §4 grammar, GR fixtures) | Hasan Mohamed | `feat/m1-parser` | Completed — merged in PR #7 |
| M2 semantic checker, Typed HIR, reference interpreter | Hasan Mohamed | `feat/m2-semantics` | Completed — checker/HIR merged in PR #8, interpreter in PR #9, resource accounting in PR #10 |
| M3 entry gates G1–G3 (schema, identifiers, host contract) | Hasan Mohamed | `docs/m3-gates` | Completed — merged in PR #11 |
| M3 strict JSON parser + structural schema decoding | Hasan Mohamed | `feat/m3-agent-ir` | Completed — merged in PR #12 |
| M3 semantic validator/import to Typed HIR | Hasan Mohamed | `feat/m3-agent-ir` | Completed — merged in PR #13 |
| M3 canonical exporter + round-trip corpus | Hasan Mohamed | `feat/m3-agent-ir` | Completed — merged in PR #14 |
| M4 ICIR lowering + structural verifier | Hasan Mohamed | `feat/m4-icir` | Completed — merged in PR #21 (issue #15 closed) |
| M5 gate G4 backend decision | Hasan Mohamed | `docs/g4-decision` | Completed — merged in PR #22 |
| Review-patch round (parser depth limit, §11 corpus, docs refresh) | Hasan Mohamed | `fix/review-patches` | Completed — merged in PR #23 |
| M5 ICIR charge instructions (§8.1 step charges) | Hasan Mohamed | `feat/m5-backend` | Completed — merged in PR #25 |
| M5 Zig emitter + runtime helpers | Hasan Mohamed | `feat/m5-emitter` | Completed — merged in PR #26 |
| M5 sandboxed build invocation + differential harness | Hasan Mohamed | `feat/m5-native-harness` | Completed — merged in PR #27 (issue #16 closed) |
| M6 gate G5 cost model | Hasan Mohamed | `docs/m6-g5` | Completed — merged in PR #29 |
| M6 optimizer skeleton + TFOLD-01 | Hasan Mohamed | `feat/m6-optimizer` | Completed — merged in PR #30 (issue #17) |
| M6 DCE-01 dead pure-op elimination | loayabdalslam | `feat/m6-dce-01` | Completed — merged in PR #31 (issue #17) |
| M7 CLI first slice (run/check/build/export/validate) | Hasan Mohamed | `feat/m7-cli` | Completed — merged in PR #32 |
| M7 host operations (G3 levels) + `say explain` | Hasan Mohamed | `feat/m7-cli` | Completed — merged in PR #33 |
| M7 hardening (streaming native runs, `--json` outputs) | Hasan Mohamed | `feat/m7-hardening` | Completed — merged in PR #35 |
| M7 wire-API decision (JSON Lines over stdio) | Hasan Mohamed | `docs/wire-api` | In Progress — decision drafted, pending review/merge (issue #18) |
| M6 BRANCH-01 literal-branch simplification | Hasan Mohamed | `docs/branch01-assessment` | Deferred by measurement (assessment on this branch; revisit triggers recorded) |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Closed — `schema-v0.1.schema.json` + gates record (this branch) |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Closed — caller-id preservation + explicit merge mapping (gates record) |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Closed for M3 parts — Level 0/1 permissions + envelopes (gates record); Level 2/report detail remain gated to M5/M6 |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Closed by `g4-backend-decision.md` on merge (Strategy A adopted; C11 rejected for M5) |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Drafted in `g5-cost-model.md`; closes on merge |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | Resolved at M4 (mutable-slot ICIR; ICIR-level effect fixpoint) |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Consolidated in `docs/diagnostics-catalogue.md` on `feat/diagnostics-catalogue` (pending review/merge); every code now has a named emission test |
| Native allocation strategy | ADR-0006; type-system §6.3 | Resolved at G4 (per-process arena, freed on every exit path) |

## Blockers

- **No blocker.** M5 and the M6 whitelist transforms TFOLD-01/DCE-01
  are merged; BRANCH-01 is deferred by measurement (documented in the
  G5 record) and does not block M7 CLI work.

## Next Step

Expand the mutation fuzz seeds (source + Agent IR corpora, longer
bounded runs; issue #19/#20). The version bump (PR #40), CI
parallelization (PR #39), diagnostics catalogue (PR #38), and
benchmark harness (PR #37) are merged; merged feature branches
were cleaned up on the remote (only `main` remains). The wire-API
implementation
(W1–W3, issue #18) is expected as small spec-compliant PR(s) from
latest `main` per the PR #5 closure note. BRANCH-01 stays deferred
per measurement.
Continuous fuzzing runs via the project mutation runner
(`zig build fuzz`, wired in CI; issue #20) because the Zig 0.17.1
builtin fuzzer fails in its own harness (corrupted coverage file,
reproduced on a minimal single-file project).

## Last Updated

2026-12-16 — DCE-01 merged in PR #31 (by loayabdalslam; TFOLD-01 in
PR #30), M7 CLI merged in PR #32, host operations + `say explain`
merged in PR #33, and BRANCH-01 deferred by measurement with M6
closed in PR #34. M7 hardening merged in PR #35 and the wire-API
decision merged in PR #36, the benchmark harness merged in PR #37,
the diagnostics catalogue merged in PR #38, and CI parallelization
merged in PR #39, and the compiler version bump to `0.1.0` merged
in PR #40 (`say --version` → `say 0.1.0`). Merged remote feature
branches cleaned up (only `main` remains on the org remote).
