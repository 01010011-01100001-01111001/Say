# SAY Project Status

Last updated: 2026-12-15

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M1
- **Name:** Lexer and Parser
- **Status:** In Progress — lexer slice implemented on `feat/m1-lexer`
  (pending review/merge); parser slice not started
- **Objective:** Implement source loading, the normative lexer, and the parser
  for the full core grammar, producing spanned ASTs with structured
  diagnostics and passing every LEX/GR fixture. See
  `docs/architecture/implementation-roadmap.md` (M1) and
  `docs/architecture/lexer-parser-test-vectors.md`.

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

On `main`, no compiler features beyond the bootstrap executable are
implemented yet; the M1 lexer slice exists on `feat/m1-lexer` pending
review/merge.

## Active Work

| Task | Owner | Branch | Status |
|---|---|---|---|
| Project coordination documentation (STATUS/ROADMAP/AGENTS protocol) | Hasan Mohamed | `docs/project-coordination` | Completed — merged in PR #4 |
| M1 lexer (source loading, §2.4 lexer, LEX fixtures) | Hasan Mohamed | `feat/m1-lexer` | In Progress — implemented, pending review/merge |
| M1 parser and AST (full §4 grammar, GR fixtures) | Unassigned | — | Not Started |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Before M3 |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Before M3 |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Before M3 / any public API |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Before M5 |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Before M6 |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirm at M2 |
| ICIR operation set and effect-summary placement | ADR-0004 | M4 design |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Draft at M1 |
| Native allocation strategy | ADR-0006; type-system §6.3 | M5 (G4) |

## Blockers

- **No blocker for M1.** M0 is merged; the normative lexer/parser rules and
  fixtures exist. The lexer slice is implemented on `feat/m1-lexer`
  pending review/merge; the parser slice is the immediate follow-up.
- Gates G1–G3 block M3 (Agent IR implementation), G4 blocks M5 (native
  backend), and G5 blocks M6 (optimization). These are scheduled gates, not
  stalls on the current milestone.

## Next Step

Review and merge the M1 lexer slice (`feat/m1-lexer`: source loading and
§2.4 lexer passing LEX-01…20 with `SAY-LEX-###` diagnostics and seeded
mutation/fuzz-properties tests in CI), then start the M1 parser slice on
a dedicated branch from the updated `main`: full §4 grammar, spanned AST,
GR-01…13 and §13 parse tests, `SAY-PARSE-###` diagnostics, without
semantic checking or execution. Continuous `zig build --fuzz` currently
fails in the Zig 0.17.1 harness (corrupted coverage file) before running
tests; revisit once that works.

## Last Updated

2026-12-15 — M1 lexer slice implemented on `feat/m1-lexer` (pending
review/merge). Project-coordination work recorded as completed (merged
PR #4). M1 parser slice not started.
