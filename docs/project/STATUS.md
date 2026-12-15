# SAY Project Status

Last updated: 2026-12-15

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M3
- **Name:** Agent-Native IR
- **Status:** In Progress — entry-gate decision drafting
  (G1 schema, G2 identifier policy, G3 host contract) on
  `docs/m3-gates`; M3 implementation does not start until the gates
  close. M2 completed (PR #8/#9/#10); M1 completed (PR #6/#7)
- **Objective:** Close the M3 entry gates with recorded decisions —
  G1 machine-readable Agent IR schema, G2 identifier stability and
  merge policy, G3 host protocol/permissions/report schema — before
  any validator/import/export implementation. See
  `docs/architecture/implementation-roadmap.md` (M3), Agent IR design
  §14, and ADR-0003.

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
plus the complete M1 frontend — lexer and parser with spanned ASTs
(merged in PR #6 and PR #7) — and the complete M2 engine: semantic
checker with Typed HIR (PR #8), reference interpreter (PR #9), and
exact logical resource accounting (PR #10). M2 is complete.

## Active Work

| Task | Owner | Branch | Status |
|---|---|---|---|
| Project coordination documentation (STATUS/ROADMAP/AGENTS protocol) | Hasan Mohamed | `docs/project-coordination` | Completed — merged in PR #4 |
| M1 lexer (source loading, §2.4 lexer, LEX fixtures) | Hasan Mohamed | `feat/m1-lexer` | Completed — merged in PR #6 |
| M1 parser and AST (full §4 grammar, GR fixtures) | Hasan Mohamed | `feat/m1-parser` | Completed — merged in PR #7 |
| M2 semantic checker, Typed HIR, reference interpreter | Hasan Mohamed | `feat/m2-semantics` | Completed — checker/HIR merged in PR #8, interpreter in PR #9, resource accounting in PR #10 |
| M3 entry gates G1–G3 (schema, identifiers, host contract) | Hasan Mohamed | `docs/m3-gates` | In Progress — draft decisions + machine-readable schema implemented as docs, pending review/merge (gates close on merge; no M3 implementation until then) |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Closed — `schema-v0.1.schema.json` + gates record (this branch) |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Closed — caller-id preservation + explicit merge mapping (gates record) |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Closed for M3 parts — Level 0/1 permissions + envelopes (gates record); Level 2/report detail remain gated to M5/M6 |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Before M5 |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Before M6 |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | M4 design |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Draft at M1 |
| Native allocation strategy | ADR-0006; type-system §6.3 | M5 (G4) |

## Blockers

- **No blocker for drafting the M3 gates.** M2 is complete and merged;
  the gate questions are enumerated in Agent IR design §14. Gates
  G1–G3 themselves block M3 *implementation* until their decisions are
  recorded and reviewed.
- Gates G1–G3 block M3 (Agent IR implementation), G4 blocks M5 (native
  backend), and G5 blocks M6 (optimization). These are scheduled gates, not
  stalls on the current milestone.

## Next Step

Review and merge the drafted G1–G3 gate decisions on
`docs/m3-gates` (`gates-decision-record.md` +
`schema-v0.1.schema.json`, validated as Draft 2020-12 against all
seven complete design examples), amending ADR-0003 to close the gates
for M3 on merge. Then start M3 implementation (strict JSON parsing,
validator to Typed HIR, canonical exporter). Continuous
`zig build --fuzz` currently fails in the Zig 0.17.1 harness
(corrupted coverage file) before running tests; revisit once that
works.

## Last Updated

2026-12-15 — M2 completed and merged (PR #8 checker/HIR, PR #9
interpreter, PR #10 resource accounting; all CI green). M3 entry-gate
decision drafting kicked off on `docs/m3-gates`; no M3 implementation
until G1–G3 close.
