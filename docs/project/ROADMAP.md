# SAY Project Roadmap

Last updated: 2026-12-21

This is the coordination-level long-term plan. Technical detail and acceptance
tests live in `docs/architecture/implementation-roadmap.md` (M0–M7), which this
roadmap extends to M8 (beta preparation). Architecture specifications and ADRs
remain authoritative for technical decisions; `docs/project/STATUS.md` is the
current snapshot.

## M0 — Architecture Corrections

- **Objective:** Resolve audit-blocking design issues before implementation.
- **Scope:** ADR dispositions; normative lexer/indentation and grammar rules;
  integer edge semantics; HIR-first interpreter decision; logical resource
  accounting; diagnostic taxonomy; lexer/parser fixtures.
- **Dependencies:** Zig bootstrap (PR #1), initial architecture (PR #2),
  independent audit (AUD-01…AUD-21).
- **Expected deliverables:** Revised specs/ADRs; `audit-resolution-m0.md`;
  `lexer-parser-test-vectors.md`.
- **Acceptance criteria:** Blocking findings AUD-01–05, 08–10, 12–13, 15–16
  resolved in documentation; later findings behind gates G1–G5.
- **Current status:** **Completed** — merged in PR #3.

## M1 — Lexer and Parser

- **Objective:** First parseable SAY program.
- **Scope:** Source loading (UTF-8/BOM); lexer per core §2.4; parser for the
  full core grammar with deterministic disambiguation; spanned AST; structured
  `SAY-LEX-*`/`SAY-PARSE-*` diagnostics; CI fuzz targets.
- **Dependencies:** M0.
- **Expected deliverables:** Frontend library types, parser test harness,
  passing LEX/GR fixtures.
- **Acceptance criteria:** All core §13 examples parse; every fixture yields
  the specified tokens/AST/diagnostic; malformed input never crashes.
- **Current status:** **Completed** — lexer merged in PR #6, parser
  merged in PR #7 (CI green).

## M2 — Semantic Engine and Interpreter

- **Objective:** Minimal SAY program checked and interpreted end-to-end.
- **Scope:** Semantic checker; Typed HIR; reference interpreter over HIR
  executing all v0.1 constructs; checked arithmetic; host I/O interfaces;
  logical resource accounting.
- **Dependencies:** M1.
- **Expected deliverables:** Interpreter library + in-process test runner;
  conformance corpus execution.
- **Acceptance criteria:** Core §13 outputs exact; INT/RES fixtures pass
  including `INT64_MIN % -1 = 0`; depth-limit stops without host crash.
- **Current status:** **Completed** — checker/HIR merged in PR #8,
  interpreter in PR #9, resource accounting in PR #10 (all CI green).

## M3 — Agent-Native IR

- **Objective:** Agents validate, import, inspect, and export programs through
  the public Agent IR, converging with source at Typed HIR.
- **Scope:** Machine-readable schema; strict JSON parsing; validator;
  canonical exporter; diagnostics/results envelopes.
- **Dependencies:** M2; gates **G1** (schema), **G2** (identifier/merge
  policy), **G3** (host protocol/permissions) — Agent IR design §14.
- **Expected deliverables:** Schema file, validator/import/export (library
  level), round-trip equivalence corpus. Format remains experimental until
  gates close.
- **Acceptance criteria:** Design §11 examples round-trip source ↔ Agent IR ↔
  execution; corrupted documents rejected deterministically.
- **Current status:** **Completed** — gates (PR #11), parser (PR #12),
  validator (PR #13), exporter (PR #14), all CI green; versioning
  decision recorded (remain `0.1` until `1.0` criteria).

## M4 — Internal Compiler IR and Verification

- **Objective:** Lower Typed HIR to a verifiable internal form for backends.
- **Scope:** Deterministic HIR→ICIR lowering; structural verifier; effect
  summaries as ICIR annotations. HIR interpreter remains the oracle; no
  standalone Intent Graph unless M6 demonstrates need.
- **Dependencies:** M2 (stable HIR), M3 (no HIR shape changes expected).
- **Expected deliverables:** Lowering + structural verifier; golden/negative
  tests.
- **Acceptance criteria:** Corpus lowers and verifies; corrupted graphs
  rejected per invariant; spans survive for trappable operations.
- **Current status:** **Completed** — merged in PR #21 (issue #15
  closed).

## M5 — Native Backend

- **Objective:** Produce native executables matching interpreter semantics.
- **Scope:** Provisional generated-Zig backend (ADR-0002) behind the ICIR
  interface; runtime helpers for checked arithmetic, text, input, output,
  and logical limits.
- **Dependencies:** M4; gate **G4** (mangling, optimized-mode checked
  helpers, sandboxed invocation, call-depth strategy); M2 corpus.
- **Expected deliverables:** Experimental native executables; differential
  interpreter-vs-native harness.
- **Acceptance criteria:** Full corpus matches outputs, error kinds, and
  configured logical limits; deterministic generated source.
- **Current status:** **Completed** — G4 closed in PR #22;
  charge instructions (PR #25), Zig emitter (PR #26), sandboxed
  invocation + differential harness (PR #27); full 46-case corpus
  passes at Debug (CI) and ReleaseFast (local).

## M6 — Optimization Engine

- **Objective:** Semantics-preserving optimization with evidence.
- **Scope:** Individually whitelisted transforms (constant folding, dead
  pure-op elimination, literal-branch simplification first), each with a
  preservation contract, structural re-verification, differential tests,
  measured benefit, and a report entry.
- **Dependencies:** M4; M2 corpus; gate **G5** (cost model). M5 not required.
- **Expected deliverables:** Optimizer pass + optimization reports.
- **Acceptance criteria:** Zero semantic differences on differential corpus;
  each accepted transform shows measured benefit within the G5 budget.
- **Current status:** **Completed** — G5 closed in PR #29; TFOLD-01
  merged in PR #30 and DCE-01 merged in PR #31; BRANCH-01 deferred by
  measurement (`docs/architecture/branch01-assessment.md`, this
  branch) with recorded revisit triggers (issue #17).

## M7 — Agent Tooling and Sandboxed Execution

- **Objective:** Developer/agent-facing surfaces: CLI, host operations,
  permissions, explainable reports, and bounded sandboxed runs.
- **Scope:** Human CLI (run/validate/export, exit codes); Agent IR host
  operations per G3; permission levels; optimization-report presentation;
  captured/bounded execution hardening. (In-process bounded interpreter
  execution already arrives at M2; this milestone productizes the surfaces.)
- **Dependencies:** M3; M6 for optimization reports; M5/G4 for any
  native-compile sandboxing.
- **Expected deliverables:** Usable `say` CLI; host-operation contract
  implementation; sandbox/resource enforcement tests.
- **Acceptance criteria:** CLI golden tests pass; agents can validate, run
  bounded programs, and receive machine-readable diagnostics/reports;
  untrusted documents cannot escape declared limits or I/O mediation.
- **Current status:** **Completed** — CLI (PR #32), host operations +
  `say explain` (PR #33), hardening (PR #35), wire-API decision
  (PR #36), wire W1 serve loop (PR #44), wire W2 operations (PR #45),
  wire W3 piped golden transcripts (PR #46). Issue #18 closed. Version
  governance reviewed at close-out: Agent IR remains `0.1` (`1.0`
  criteria not all met; recorded in `gates-decision-record.md`).

## M8 — Testing, Benchmarking and Beta Preparation

- **Objective:** Release readiness beyond the prototype core.
- **Scope:** Full conformance/differential/fuzz suites in CI; diagnostic
  catalogue finalization; benchmark suite with named baselines and published
  methodology; documentation and versioning policy for beta.
- **Dependencies:** M7; benchmarks measured at M5/M6 feed this milestone.
  (Testing and fuzzing run from M1 onward; M8 consolidates and gates beta.)
- **Expected deliverables:** Beta criteria report; benchmark report; release
  checklist.
- **Acceptance criteria:** Every diagnostic code has a test; benchmark
  methodology reproducible from the repo; no performance claim without a
  named baseline and workload.
- **Current status:** **Completed** — benchmark harness and report
  (PR #37, `docs/benchmarking.md`), diagnostics catalogue frozen for
  `0.1` (PR #38), CI parallelization (PR #39), compiler version
  `0.1.0` (PR #40), fuzz-seed expansion (PR #43), conformance gate with
  full optimizer differential CI plus beta criteria report, release
  checklist, and versioning policy (PR #48). Issue #19 closed. M7
  completed (PR #46/#47). Two fuzzing gates run in CI: the project
  mutation runner (`zig build fuzz -- 100000`) and the Zig builtin
  coverage-guided fuzzer in ReleaseSafe mode
  (`zig build -Doptimize=ReleaseSafe --fuzz=5000 test`) over
  lexer/parser/checker/Agent IR targets; issue #20 closes with this
  gate (the Zig 0.17.1 Debug coverage-file bug is avoided by the
  documented ReleaseSafe invocation). All planned milestones M0–M8
  complete; v0.1 prototype core is beta-ready and released as
  `v0.1.0-beta` from `ff70760` (2026-12-21).

## Post-M8 — Distribution and documentation site

- **Cross-platform installers:** PR #52 adds static Linux x86_64/aarch64
  archives, `.deb`, `.rpm`, Arch `.pkg.tar.zst`, Alpine `.apk`, Windows
  x86_64/aarch64 NSIS setup and portable zips, `say-install-*.sh`, and a
  release workflow; assets are attached to `v0.1.0-beta`.
- **Documentation site:** `site/` is an Astro docs site using the
  supplied SAY logo and Crimson Orbit palette, with a responsive landing
  page, all repository docs rendered as pages, client-side search,
  copy-code/TOC interactions, and a GitHub Pages deployment workflow.
  Merged in PR #53 (layout/example fixes in PR #55/#56), live at
  `https://01010011-01100001-01111001.github.io/Say/`.
- **Examples:** five runnable `.say` programs in `examples/` plus a
  rendered `/examples/` website page with highlighted source, commands,
  and expected outputs (in progress on `feat/examples-and-site`).

## Dependency summary

```text
Bootstrap ✓ ──► M0 ✓ ──► M1 ✓ ──► M2 ✓ ──► M3 ✓ ──► M4 ✓ ──► M5 ✓ (G4)
                                                │            └──► M6 ✓ (G5)
                                                └────► M7 ✓ ──► M8 ✓
```
