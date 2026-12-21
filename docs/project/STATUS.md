# SAY Project Status

Last updated: 2026-12-21

## Project Overview

SAY is an agent-native systems programming language implemented in Zig. Its
goals are simple English-like syntax for humans, a first-class machine-readable
Agent IR for AI agents, efficient native executables, verified optimization,
predictable execution semantics, and no AI dependency at runtime.

## Current Milestone

- **Milestone IDs:** M0–M8 complete; no active milestone
- **Name:** Testing, Benchmarking and Beta Preparation (M8) — completed
  (beta-ready v0.1 prototype core)
- **Status:** Complete — **M7 complete** (PR #32/#33/#35/#36/#44/#45/
  #46/#47; issue #18 closed) and **M8 complete** (PR #37/#38/#39/#40/
  #43/#48; issue #19 closed). M8 delivered the benchmark harness and
  report (`docs/benchmarking.md`), diagnostics catalogue frozen for
  `0.1`, CI parallelization, compiler version `0.1.0`, fuzz-seed
  expansion, the `zig build conformance` gate with full optimizer
  differential CI, coverage-guided builtin fuzz in ReleaseSafe CI
  (issue #20 fix), beta criteria report, release checklist, and
  versioning/documentation policy. M7 version governance remains:
  Agent IR `0.1` (criteria not all met; recorded in
  `gates-decision-record.md`). M6 completed (PR #34); M5 completed
  (PR #25/#26/#27); M4–M1 completed (PR #21/#14/#10/#7 and earlier).
- **Objective:** Release readiness beyond the prototype core — achieved
  and released as **`v0.1.0-beta`** (tag/release from verified `main`
  commit `ff70760`, 2026-12-21; release checklist executed).
  Next: collect usage data for the Agent IR `1.0` review, or take new
  feature proposals/milestones (core §14 deferrals). See
  `docs/architecture/implementation-roadmap.md` (M8) and ADR-0007.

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

On `main`, the implemented compiler surface is the complete M1
frontend (PR #6/#7), the complete M2 engine — checker/Typed HIR,
interpreter, resource accounting (PR #8/#9/#10) — the complete M3
Agent IR (PR #11–#14), M4 ICIR lowering + structural verifier
(PR #21), the complete M5 native backend — charge instructions, Zig
emitter/runtime, sandboxed invocation, differential harness
(PR #25/#26/#27) — and the complete M6 optimizer (skeleton +
TFOLD-01 PR #30, DCE-01 PR #31; BRANCH-01 deferred by measurement,
PR #34). Gates G1–G5 are closed (PR #11, PR #22, PR #29). M7 so far:
CLI (PR #32), G3 host operations + `say explain` (PR #33), streaming
native runs + `--json` outputs (PR #35), wire-API decision (PR #36),
wire W1 (PR #44), wire W2 (PR #45), wire W3 (PR #46). **M7 is
complete** (issue #18); version governance remains Agent IR `0.1`
(M7 close-out decision in `docs/agent-ir/gates-decision-record.md`).
**M8 is complete** (issue #19): benchmark harness (PR #37),
diagnostics catalogue (PR #38), parallel CI (PR #39), compiler version
`0.1.0` (PR #40), fuzz-seed expansion (PR #43), conformance gate and
beta preparation reports (PR #48), and the issue #20 builtin-fuzz CI
gate (ReleaseSafe, lexer/parser/checker/Agent IR targets). The M8 beta
criteria report
(`docs/project/BETA-CRITERIA.md`) is PASS; `VERSIONING.md`,
`RELEASE-CHECKLIST.md`, and the frozen diagnostics catalogue are in
place. All planned milestones M0–M8 are done.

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
| M7 wire-API decision (JSON Lines over stdio) | Hasan Mohamed | `docs/wire-api` | Completed — merged in PR #36 (implementation W1–W3 merged, issue #18 closed) |
| M6 BRANCH-01 literal-branch simplification | Hasan Mohamed | `docs/branch01-assessment` | Deferred by measurement — merged in PR #34 (revisit triggers recorded) |
| M8 benchmark harness (G5 W1–W5 vs B1/B2/B3) | Hasan Mohamed | `feat/bench-harness` | Completed — merged in PR #37 (issue #19) |
| M8 diagnostics catalogue + coverage tests | Hasan Mohamed | `feat/diagnostics-catalogue` | Completed — merged in PR #38 (issue #19) |
| M8 CI parallelization (4 jobs + setup-zig action) | Hasan Mohamed | `feat/ci-parallel` | Completed — merged in PR #39 (issue #19) |
| Compiler version `0.1.0` | Hasan Mohamed | `chore/version-0.1.0` | Completed — merged in PR #40 (issue #19) |
| M7 wire W1 (serve loop + envelope + skeleton dispatch) | Hasan Mohamed | `feat/m7-wire` | Completed — merged in PR #44 (issue #18) |
| M7 wire W2 (operations wired to `say.host`) | Hasan Mohamed | `feat/m7-wire-w2` | Completed — merged in PR #45 (issue #18) |
| M7 wire W3 (piped golden transcripts through the real binary) | Hasan Mohamed | `feat/m7-wire-w3` | Completed — merged in PR #46 (issue #18 closed) |
| M7 close-out (version governance + STATUS/ROADMAP/README sync) | Hasan Mohamed | `docs/m7-close-out` | Completed — merged in PR #47 (issue #18 closed) |
| M8 conformance gating + beta criteria/release checklist | Hasan Mohamed | `feat/m8-conformance-beta-gate` | Completed — merged in PR #48 (issue #19) |
| M8 close-out (beta report status + final STATUS/ROADMAP/README sync) | Hasan Mohamed | `docs/m8-close-out` | Completed — merged in PR #49 (issue #19 closed) |
| Issue #20 builtin fuzz (test-module optimize propagation, checker/JSON fuzz targets, CI gate, docs) | Hasan Mohamed | `fix/builtin-fuzz` | Completed — merged in PR #50 (issue #20 closed) |
| Beta release `v0.1.0-beta` (tag + GitHub release notes, release checklist) | Hasan Mohamed | `v0.1.0-beta` (tag) | Completed — release published from `ff70760`; main CI green across all six jobs |
| Cross-platform installers (Linux/Arch/Windows packages + release workflow) | Hasan Mohamed | `feat/cross-platform-installers` | Completed — merged in PR #52; release assets attached to `v0.1.0-beta` |
| Astro documentation site + GitHub Pages deployment (brand logo/theme, search, responsive docs) | Hasan Mohamed | `feat/astro-docs-site` | Completed — merged in PR #53; pipeline layout/example fixes in PR #55/#56; live at `/Say/` |
| Examples + website examples page (`examples/*.say`, rendered outputs/copy commands) | Hasan Mohamed | `feat/examples-and-site` | In Progress — implemented, pending review/merge |

## Pending Decisions

| Decision | Reference | Due |
|---|---|---|
| G1: Agent IR machine-readable schema (AUD-06) | Agent IR design §14; ADR-0003 | Closed — `schema-v0.1.schema.json` + gates record (PR #11) |
| G2: Agent IR identifier stability and merge policy (AUD-07) | Agent IR design §14; ADR-0003 | Closed — caller-id preservation + explicit merge mapping (gates record) |
| G3: Agent host protocol, permissions, report schema (AUD-11) | Agent IR design §14 | Closed for M3 parts — Level 0/1 permissions + envelopes (gates record); Level 2/report detail remain gated to M5/M6 |
| G4: Generated-Zig backend safety and isolation (AUD-14) | ADR-0002; overview §8 | Closed by `g4-backend-decision.md` on merge (Strategy A adopted; C11 rejected for M5) |
| G5: Performance and optimization cost model (AUD-17) | ADR-0002; ADR-0007 | Closed — `g5-cost-model.md` (PR #29) |
| Numeric resource-limit profile defaults (accounting model is settled) | Type-system §§8, 10; Agent IR §10 | Confirmed at M2 — `eval.default_limits` (steps 1,000,000; call_depth 1024; input/output 1 MiB; text 16 MiB) |
| ICIR operation set and effect-summary placement | ADR-0004 | Resolved at M4 (mutable-slot ICIR; ICIR-level effect fixpoint) |
| Diagnostic per-code catalogue details (taxonomy is settled) | Overview §9 | Consolidated in `docs/diagnostics-catalogue.md` — merged in PR #38; every code has a named emission test |
| Native allocation strategy | ADR-0006; type-system §6.3 | Resolved at G4 (per-process arena, freed on every exit path) |

## Blockers

- **No blocker.** M0–M8 are complete and the v0.1 prototype core is
  beta-ready. BRANCH-01 stays deferred by measurement (documented in
  the G5 record). Both fuzzing gates are active in CI: the project
  mutation runner (100k iterations) and the Zig builtin coverage-guided
  fuzzer in ReleaseSafe mode (`zig build -Doptimize=ReleaseSafe
  --fuzz=5000 test`). The Zig 0.17.1 Debug-mode coverage-file bug is
  avoided by the documented ReleaseSafe invocation; issue #20 closes
  with the builtin-fuzz fix.

## Next Step

**`v0.1.0-beta` is released** from verified `main` commit `ff70760`
with release notes and all platform installers attached (PR #52);
post-merge CI is green across all six jobs and the release checklist
is complete. The Astro documentation site (`site/`, brand logo/theme,
full docs pages, search, responsive layout, GitHub Pages workflow) is
live; the `examples/` programs and rendered `/examples/` website page
are implemented on `feat/examples-and-site` pending review/merge. There
is no active milestone; open issues track CLI self-containment (#54)
and Agent IR large-program context cost (#57). Future work: collect
usage data for the Agent IR `1.0` review and take new feature
proposals/milestones (core §14 deferrals).
M8 close-out (#49), M8 conformance/beta preparation (#48), M7 close-out
(#47), and the issue #20 builtin-fuzz fix (#50) are merged; M8 slices
PR #37/#38/#39/#40/#43 and M7 slices PR #32/#33/#35/#36/#44/#45/#46
are merged. BRANCH-01 stays deferred per measurement. Both fuzzing
gates run in CI (mutation runner 100k; builtin ReleaseSafe 5k); no
open blocker remains.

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
STATUS/ROADMAP/README synchronized with merges through PR #41.
Fuzz-seed expansion merged in PR #43 and wire slice W1 merged in
PR #44. Wire slice W2 merged in PR #45 (`validate`/`run`/`run_source`/
`export`/`explain` wired to `say.host`; response shapes recorded in
`wire-api-decision.md`). Wire slice W3 merged in PR #46 (piped golden
transcripts through the real binary via `zig build wire-transcripts`
and `zig build test`). **M7 complete** (issue #18 closed); version
governance recorded in `gates-decision-record.md` (remains `0.1`).
STATUS/ROADMAP/README and `wire-api-decision.md` synchronized with
M7 close-out state. PR #47 (M7 close-out), PR #48 (M8 conformance
gate + beta criteria report, benchmark report, release checklist,
versioning policy) and PR #49 (M8 close-out) merged; issue #18 and
issue #19 closed. All planned milestones M0–M8 complete; v0.1
prototype core is beta-ready, with release tagging to follow
`docs/project/RELEASE-CHECKLIST.md`. Issue #20 fix implemented on
`fix/builtin-fuzz`: test-module optimize propagation, checker and
Agent IR JSON/validator builtin fuzz targets, `fuzz-builtin` CI job
(`zig build -Doptimize=ReleaseSafe --fuzz=5000 test`), and README
reproduction/ReleaseSafe documentation; merged in PR #50, issue #20
closed. **`v0.1.0-beta`** tagged and GitHub release published from
`main` commit `ff70760` (prerelease, release notes, all six CI jobs
green); release checklist executed. PR #51 (release record) and PR #52
(cross-platform installers + release workflow) merged; release workflow
attached all installers to `v0.1.0-beta`. Astro documentation site
implemented on `feat/astro-docs-site`: brand logo cropped from the
provided artwork, Crimson Orbit palette, responsive homepage + 28 docs
pages, search index/dialog, copy-code/TOC interactions, and GitHub
Pages deployment workflow; merged in PR #53 (plus layout/example fixes
PR #55/#56) and deployed live. `examples/` (five runnable `.say`
programs) and a website `/examples/` page with highlighted source,
run commands, expected outputs, and copy buttons implemented on
`feat/examples-and-site`; pending review/merge. Open issues #54 (CLI
self-contained test/input runner) and #57 (Agent IR context cost) track
future work; no active milestone.
