# SAY Project Status

Last updated: 2026-12-15

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M5
- **Name:** Native Backend
- **Status:** In Progress — G4 closed (PR #22); review-patch round,
  fuzz runner, and M5 charge-instruction slice merged (PR #23/#24/#25);
  M5 Zig emitter merged (PR #26); sandboxed invocation +
  differential harness implemented on `feat/m5-native-harness`
  (pending review/merge). M4–M1 completed (PR #21/#14/#10/#7 and
  earlier)
- **Objective:** Native executables matching interpreter semantics via
  the G4-decided generated-Zig backend (ADR-0002 as amended), behind
  the ICIR backend interface. See `docs/architecture/g4-backend-decision.md`
  and `docs/architecture/implementation-roadmap.md` (M5).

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
the complete M3 Agent IR (PR #11–#14), and M4 ICIR lowering +
structural verifier (PR #21). Gates G1–G4 are closed (PR #11, PR #22).
M1–M4 are complete; M5 implementation has not started yet.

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
| M5 sandboxed build invocation + differential harness | Hasan Mohamed | `feat/m5-native-harness` | In Progress — implemented, pending review/merge (issue #16) |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Closed — `schema-v0.1.schema.json` + gates record (this branch) |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Closed — caller-id preservation + explicit merge mapping (gates record) |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Closed for M3 parts — Level 0/1 permissions + envelopes (gates record); Level 2/report detail remain gated to M5/M6 |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Closed by `g4-backend-decision.md` on merge (Strategy A adopted; C11 rejected for M5) |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Before M6 |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | M4 design |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Draft at M1 |
| Native allocation strategy | ADR-0006; type-system §6.3 | M5 (G4) |

## Blockers

- **No blocker for M5 once this G4 decision merges.** Gates G1–G3 are
  closed (M3 complete); G4 closes with this change; G5 blocks M6
  (optimization) only. These are scheduled gates, not stalls on the
  current milestone.

## Next Step

Review and merge the M5 native-harness slice
(`feat/m5-native-harness`: sandboxed `buildNative` — argv-only
compiler invocation, workspace isolation, env allowlist,
process-group timeout, capped output, atomic artifact rename,
cleanup — plus the interpreter-vs-native differential harness and its
CI steps: full Debug corpus and ReleaseFast smoke). Then run the full
ReleaseFast corpus for M5 acceptance and review M5 completion
(issue #16). Continuous fuzzing runs via the project mutation runner
(`zig build fuzz`, wired in CI; issue #20) because the Zig 0.17.1
builtin fuzzer fails in its own harness (corrupted coverage file,
reproduced on a minimal single-file project).

## Last Updated

2026-12-15 — M4 and G4 completed and merged (PR #21/#22; issue #15
closed). Review-patch round merged (PR #23), mutation fuzz runner
merged (PR #24; issue #20 stays open), M5 charge-instruction slice
merged (PR #25), and M5 Zig emitter merged (PR #26). Sandboxed
`buildNative` + interpreter-vs-native differential harness
implemented on `feat/m5-native-harness` (pending review/merge;
issue #16).
