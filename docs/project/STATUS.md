# SAY Project Status

Last updated: 2026-12-15

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M2
- **Name:** Semantic Engine and Interpreter
- **Status:** In Progress — checker/HIR merged (PR #8), interpreter
  merged (PR #9); resource-accounting slice implemented on
  `feat/m2-semantics` (pending review/merge), completing M2 once merged;
  M1 completed (PR #6/#7)
- **Objective:** Semantic checker, Typed HIR, and the reference interpreter
  over HIR executing all v0.1 constructs, with checked arithmetic and
  logical resource accounting. See
  `docs/architecture/implementation-roadmap.md` (M2), core §§5, 8, 11, 12,
  and type-system §8.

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
(merged in PR #6 and PR #7) — the M2 semantic checker with Typed HIR
(merged in PR #8), and the M2 reference interpreter (merged in PR #9).
Logical resource accounting exists on `feat/m2-semantics` pending
review/merge.

## Active Work

| Task | Owner | Branch | Status |
|---|---|---|---|
| Project coordination documentation (STATUS/ROADMAP/AGENTS protocol) | Hasan Mohamed | `docs/project-coordination` | Completed — merged in PR #4 |
| M1 lexer (source loading, §2.4 lexer, LEX fixtures) | Hasan Mohamed | `feat/m1-lexer` | Completed — merged in PR #6 |
| M1 parser and AST (full §4 grammar, GR fixtures) | Hasan Mohamed | `feat/m1-parser` | Completed — merged in PR #7 |
| M2 semantic checker, Typed HIR, reference interpreter | Hasan Mohamed | `feat/m2-semantics` | In Progress — checker/HIR merged in PR #8, interpreter merged in PR #9; resource-accounting slice implemented, pending review/merge |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Before M3 |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Before M3 |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Before M3 / any public API |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Before M5 |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Before M6 |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | M4 design |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Draft at M1 |
| Native allocation strategy | ADR-0006; type-system §6.3 | M5 (G4) |

## Blockers

- **No blocker for M2.** M1 is merged (PR #6/#7); the semantic rules,
  Typed HIR decision (ADR-0005), integer edges, and resource-accounting
  model are settled at M0, and the numeric default profile is confirmed
  (Agent IR §10 values adopted as `eval.default_limits`).
- Gates G1–G3 block M3 (Agent IR implementation), G4 blocks M5 (native
  backend), and G5 blocks M6 (optimization). These are scheduled gates, not
  stalls on the current milestone.

## Next Step

Review and merge the M2 resource-accounting slice
(`feat/m2-semantics`: exact §8 charge points for steps/input/text/
output/call_depth matching RES-01…08 at their boundaries, with the
confirmed default profile), completing M2. Then start the G1–G3 gate
decisions (Agent IR schema, identifier policy, host contract) before
any M3 implementation. Continuous `zig build --fuzz` currently fails
in the Zig 0.17.1 harness (corrupted coverage file) before running
tests; revisit once that works.

## Last Updated

2026-12-15 — M1 completed and merged (PR #6 lexer, PR #7 parser; CI
green). M2 checker/HIR merged (PR #8) and interpreter merged (PR #9),
both CI green; resource-accounting slice implements the final M2 piece
on `feat/m2-semantics` (pending review/merge), with default limit
profile confirmed.
