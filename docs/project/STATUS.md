# SAY Project Status

Last updated: 2026-12-15

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M6
- **Name:** Optimization Engine
- **Status:** In Progress — G5 cost-model decision drafting on
  `docs/m6-g5`. M5 completed (PR #25/#26/#27; full 46-case corpus
  passes at both Debug and ReleaseFast). M4–M1 completed
  (PR #21/#14/#10/#7 and earlier)
- **Objective:** Close G5 (benchmark workloads/baselines, compile-time
  budget, per-transform benefit criteria), then ship individually
  whitelisted, differentially verified transforms. See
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
harness (PR #25/#26/#27). Gates G1–G4 are closed (PR #11, PR #22).
M1–M5 are complete; the optimizer is identity (absent) until G5/M6.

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
| M6 gate G5 cost model | Hasan Mohamed | `docs/m6-g5` | In Progress — decision drafting (docs only; no optimizer code until G5 closes) |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Closed — `schema-v0.1.schema.json` + gates record (this branch) |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Closed — caller-id preservation + explicit merge mapping (gates record) |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Closed for M3 parts — Level 0/1 permissions + envelopes (gates record); Level 2/report detail remain gated to M5/M6 |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Closed by `g4-backend-decision.md` on merge (Strategy A adopted; C11 rejected for M5) |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Drafting on `docs/m6-g5`; blocks M6 implementation |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | Resolved at M4 (mutable-slot ICIR; ICIR-level effect fixpoint) |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Drafted per phase at M1–M4 (`SAY-LEX/PARSE/SEM/VAL/ICE`); final freeze at M8 |
| Native allocation strategy | ADR-0006; type-system §6.3 | Resolved at G4 (per-process arena, freed on every exit path) |

## Blockers

- **No blocker for drafting G5.** M5 is complete and merged; G5 blocks
  M6 *implementation* only until its cost model is recorded and
  reviewed. This is a scheduled gate, not a stall.

## Next Step

Draft the G5 cost model on `docs/m6-g5` (docs only): benchmark
workloads and named baselines (interpreter, generated-Zig native,
hand-written Zig equivalents), compile-time overhead budget including
the measured cold-workspace compile costs, and per-transform benefit
criteria with preservation-contract requirements for the first
whitelisted transforms. No optimizer code until G5 closes
(issue #17). Continuous fuzzing runs via the project mutation runner
(`zig build fuzz`, wired in CI; issue #20) because the Zig 0.17.1
builtin fuzzer fails in its own harness (corrupted coverage file,
reproduced on a minimal single-file project).

## Last Updated

2026-12-15 — M5 completed (PR #25 charge instructions, #26 emitter,
#27 sandboxed harness; full 46-case corpus passes at Debug in CI and
at ReleaseFast locally). G5 cost-model drafting kicked off on
`docs/m6-g5` (issue #17); issue #16 closed.
