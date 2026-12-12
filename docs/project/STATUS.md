# SAY Project Status

Last updated: 2026-12-12

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone ID:** M1
- **Name:** Lexer and Parser
- **Status:** Not Started — ready to begin; M0 exit criteria are met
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

No compiler features beyond the bootstrap executable are implemented yet.

## Active Work

| Task | Owner | Branch | Status |
|---|---|---|---|
| Project coordination documentation (STATUS/ROADMAP/AGENTS protocol) | Unassigned | `docs/project-coordination` | In Progress |
| M1 lexer, parser, and AST implementation | Unassigned | — | Not Started |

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
  fixtures exist. The only gap is that M1 has no assigned owner yet.
- Gates G1–G3 block M3 (Agent IR implementation), G4 blocks M5 (native
  backend), and G5 blocks M6 (optimization). These are scheduled gates, not
  stalls on the current milestone.

## Next Step

Assign an owner and start **M1: lexer, parser, and AST** on a dedicated branch
from the latest `main`. Objective: pass every LEX-*/GR-* fixture in
`docs/architecture/lexer-parser-test-vectors.md` with structured diagnostics
and CI fuzz targets, without semantic checking or execution. Prerequisites:
M0 merged (done); this coordination change merged so the protocol in
`AGENTS.md` is active for the implementer.

## Last Updated

2026-12-12 — Initial coordination snapshot. M0 verified merged (PR #3);
current milestone recorded as M1 (Not Started).
