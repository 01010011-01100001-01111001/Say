# SAY Implementation Roadmap (from the v0.1 architecture proposal)

Status: **M0-corrected plan**. ADR statuses govern per decision. No
milestone starts before its gating decisions are recorded, except where a
milestone explicitly produces the evidence for a decision.

Ordering principle: **semantics before optimization, interpreter before
native code, conformance corpus before everything.** Zig 0.17.1 is the
pinned toolchain throughout (ADR-0001).

## Milestone 0 — Audit corrections and test-corpus design

- **Status: complete** (documentation corrections; see
  `docs/architecture/audit-resolution-m0.md` for the AUD-01…AUD-21 map).
- **Scope completed:** ADR-0001…0007 reviewed and recorded as accepted,
  amended, or deferred; normative lexer/indentation rules, deterministic
  grammar disambiguation, integer edge semantics (`INT64_MIN % -1 = 0`),
  HIR-first interpreter decision, and the logical resource-accounting
  model specified; Agent IR frozen behind gates G1–G3; conformance corpus
  format designed: source program + stdin + expected output and/or error
  kind + Agent IR twin; lexer/parser fixtures published in
  `docs/architecture/lexer-parser-test-vectors.md`.
- **Dependencies:** Bootstrap merged to `main` (done).
- **Expected output:** Accepted/amended/deferred ADR list (this roadmap);
  corpus format documented; the six Agent IR examples from the design doc
  become corpus seeds.
- **Acceptance criteria:** Every open question is assigned to a milestone
  below or explicitly deferred behind a named gate; no milestone starts
  with an unowned blocker.
- **Tests required:** None (design). Corpus seeds are enumerated.
- **Explicitly deferred:** All implementation; Agent IR schema freeze
  (G1–G3), native backend (G4), cost model (G5) — see M3/M5/M6 entry gates.

## Milestone 1 — Lexer, parser, AST (first parseable SAY)

- **Scope:** Source loading (UTF-8 validation, BOM handling); lexer with
  indentation tokens and spans implementing core spec §2.4 exactly;
  parser for the full core grammar (§4) including the deterministic
  disambiguation rules (call lookahead, longest phrase match, chained-
  comparison rejection, negation binding); structured diagnostics using
  the initial taxonomy (overview §9: `SAY-LEX-*`, `SAY-PARSE-*`). AST
  only — no checking, no execution.
- **Dependencies:** M0 (complete).
- **Expected output:** `say` frontend library types (Source, Span,
  Token, Ast) and a parser test harness; every corpus seed parses.
- **Acceptance criteria:** Hello World, arithmetic, conditions, loops,
  function, and input programs (core spec §13) parse; every LEX-*/GR-*
  fixture in `lexer-parser-test-vectors.md` produces the specified tokens,
  AST shape, or diagnostic; malformed programs (tab indentation,
  inconsistent dedent, empty block, chained comparisons, bad escapes,
  unterminated text) produce span diagnostics, never crashes.
- **Tests required:** Lexer token-stream tests incl. all §2.4 edge cases;
  parser acceptance tests per grammar production; parser rejection tests
  per §11 lexical/syntax bullet; **fuzz targets for lexer and parser
  (random bytes, indentation mutations, seeded corpus mutations) running
  in CI from this milestone** (AUD-15), not deferred to M7.
- **Explicitly deferred:** Semantic analysis, execution, Agent IR,
  formatting of source, multi-file programs.

## Milestone 2 — Semantic checker, Typed HIR, reference interpreter

*First implementation target complete: a minimal SAY program is parsed,
checked, and interpreted end-to-end.*

- **Scope:** Name resolution and exact type checking per core spec §11;
  Typed HIR with resolved symbol ids and effect summaries; reference
  interpreter over HIR (ADR-0005) executing **all** v0.1 constructs:
  bindings, mutation, calls/recursion, conditions, `while`/`repeat`,
  `break`/`continue`, `stop`, `say`, `read text`; checked arithmetic;
  host I/O interfaces and resource accounting (steps, call depth, input
  bytes; allocation limit decided here from type-system §10).
- **Dependencies:** M1. (Step accounting, integer edges, and interpreter
  representation were decided at M0: type-system §8, core §7.2, ADR-0005.)
- **Expected output:** Interpreter library + in-process test runner
  executing corpus programs with supplied stdin and captured stdout.
- **Acceptance criteria:** All core-spec §13 examples produce the exact
  documented outputs; overflow (including `INT64_MIN % -1 = 0` and
  `INT64_MIN / -1` trapping), division by zero, negative repeat,
  end-of-input, and invalid-UTF-8 inputs produce the specified runtime
  error kinds at the correct statements; immutable-assignment and type
  errors are rejected pre-execution with spans; logical step/input/text/
  output accounting matches every RES-* fixture exactly, including
  boundary (equal-to-limit) cases; recursion at the configured depth
  limit stops with `limit_exceeded` (`call_depth`) without crashing the
  host process.
- **Tests required:** Conformance corpus (source programs cover every
  statement/expression kind, sequential-visibility/shadowing examples of
  core §5.3, short-circuit with observable effects, left-to-right
  evaluation order via `say`/`read text` in nested calls, loop/
  fresh-binding semantics, recursion depth limit, all INT-*/RES-*
  fixtures); diagnostic tests per §11 static bullet using the overview
  §9 taxonomy.
- **Explicitly deferred:** Agent IR (M3), ICIR/verifier (M4), native
  backend (M5), optimization (M6), polished CLI (M7). A minimal internal
  test runner is *not* deferred.

## Milestone 3 — Agent IR validator, import, export

- **Scope:** Strict JSON parsing (duplicate-key and surrogate rejection),
  document limits (§10 of the design), schema/reference/type/control
  validation producing Typed HIR; canonical exporter HIR → Agent IR
  (§7 of the design); diagnostics/results envelopes (§8.3).
- **Entry gates (AUD-06/07/11):** G1 machine-readable schema published,
  G2 identifier-stability/merge policy decided, G3 host-operation and
  permission contract drafted (Agent IR design §14). M3 does not start
  until G1–G3 close; the format stays experimental until then.
- **Dependencies:** M2 (shared semantic rules finalized), gates G1–G3.
- **Expected output:** Validate/import/export operations (library level);
  the design-doc §11 examples validate and execute identically to their
  source twins.
- **Acceptance criteria:** Every §11 example round-trips: source → export
  → import → execution reproduces output/error kinds; hand-corrupted
  documents (unknown kind, bad reference, `result_type` lie, immutable
  `set`, out-of-range integer string, oversized document) are rejected
  with deterministic diagnostics; canonical serialization is byte-stable
  across runs on the same HIR.
- **Tests required:** Golden canonical files for §11 examples; validator
  rejection suite mirroring each numbered rule of design §8; equivalence
  corpus (source twin vs. Agent IR twin → same HIR behavior); limit tests.
- **Explicitly deferred:** Public wire API for host operations (beyond the
  G3 local contract), streaming documents, multi-document merge tooling.
  (The machine-readable schema itself is G1, an entry gate — not deferred.)

## Milestone 4 — ICIR lowering and structural verifier

- **Scope:** Deterministic lowering Typed HIR → ICIR (basic blocks,
  explicit terminators, effect annotations, span side table); structural
  verifier implementing overview §6 invariants; effect summaries with
  fixpoint over recursive calls, stored as ICIR annotations. The HIR
  interpreter stays the oracle and does **not** migrate (ADR-0004/0005,
  decided at M0). No standalone Intent Graph is built (AUD-13 deferred;
  revisit at M6 only on demonstrated need).
- **Dependencies:** M2 (HIR stable), M3 (no HIR shape changes expected).
- **Expected output:** Lowering + structural verifier behind library APIs;
  optimizer still identity; interpreter still executes HIR.
- **Acceptance criteria:** Whole corpus lowers and structurally verifies;
  deliberately corrupted graphs (in tests) are rejected with the right
  invariant; lowering is deterministic (same HIR → identical ICIR
  serialization in tests); spans survive lowering for every trappable
  operation.
- **Tests required:** Lowering golden tests; verifier negative tests per
  invariant; effect-summary tests (pure function, printing function,
  recursive function, input-reading function); determinism test (no
  hash-order leakage).
- **Explicitly deferred:** Any optimization transform, any backend, any
  standalone Intent Graph.

## Milestone 5 — Native backend (generated Zig, experimental)

- **Entry gate G4 (AUD-14):** generated-Zig safety/isolation spec closed
  — identifier mangling and reserved-name mapping, checked helpers valid
  in all optimization modes, sandboxed least-privilege compiler
  invocation, explicit call-depth enforcement strategy. M5 does not start
  until G4 is specified; the strategy choice itself remains provisional
  (ADR-0002).
- **Scope:** ADR-0002 strategy A (provisional): ICIR → generated Zig source
  + runtime helpers (checked arithmetic, text concat/input validation,
  rendered output, logical limit enforcement per type-system §8), built
  with the pinned Zig 0.17.1. Behind the backend interface; clearly
  labeled experimental.
- **Dependencies:** M4; gate G4; M2 corpus complete.
- **Expected output:** `say`-built native executables for corpus
  programs, runnable standalone.
- **Acceptance criteria:** Full conformance corpus passes natively with
  the same outputs, runtime-error *kinds*, and — when the same logical
  limits are configured — the same `limit_exceeded` kinds/points as the
  interpreter (type-system §8.5); generated source is deterministic for
  the same ICIR; a program that traps mid-output leaves the same partial
  output as the interpreter.
- **Tests required:** Differential harness interpreter-vs-native over
  the entire corpus; generated-code snapshot tests; build-from-clean
  test in CI with pinned Zig.
- **Explicitly deferred:** LLVM/other backends, optimization (M6),
  performance claims of any kind, limit parity beyond the documented
  exceptions.

## Milestone 6 — Verified optimization (first transforms)

- **Entry gate G5 (AUD-17):** cost model specified — benchmark workloads
  and baselines, compile-time overhead budget, and per-transform
  benefit criteria. No transform is accepted on semantic safety alone.
- **Scope:** Identity optimizer replaced by individually whitelisted
  transforms (overview §7), each with: a preservation *contract*
  (preconditions; observable equivalence incl. traps, effect order,
  logical resource accounting; nontermination behavior), structural
  re-verification, differential tests against the HIR interpreter,
  measured cost/benefit, and an optimization-report entry. Structural
  re-verification is necessary, never sufficient (AUD-10).
  Candidates in order: trapping-free constant folding; dead pure-op
  elimination; literal-branch simplification. (Any one may be dropped
  rather than forced; the discipline is the deliverable.)
- **Dependencies:** M5 not required — M4 suffices; M2 corpus mandatory;
  gate G5.
- **Expected output:** Optimization reports on corpus programs; report
  format documented (not part of Agent IR).
- **Acceptance criteria:** Differential corpus (optimized vs.
  interpreter, incl. trap/order-sensitive cases with `read text`/`say`
  interleavings and limit-boundary cases) shows zero semantic
  differences; each accepted transform shows measured benefit within the
  G5 budget; a deliberately wrong transform in tests is caught by
  re-verification or differential tests.
- **Tests required:** Per-transform unit + differential tests; report
  golden tests; regression corpus grown with every bug found.
- **Explicitly deferred:** Effect-reordering optimizations, inlining,
  loop optimizations, any transform needing effect-summary weakening.

## Milestone 7 — Hardening: CLI, diagnostics, fuzzing, benchmarks

- **Scope:** Human CLI over the existing library surfaces (run source,
  validate/run Agent IR, export) with readable span diagnostics and an
  exit-code policy; diagnostic code catalogue finalized (taxonomy drafted
  at M0/M1, overview §9); source formatter takes effect only if specified
  by then; fuzzing extended to interpreter/validator corpora (lexer/parser
  fuzzing already runs from M1); resource-limit defaults revisited with
  data; first benchmark suite (interpreter vs. native vs. hand-written Zig
  baselines) with published methodology.
- **Dependencies:** M3 (agent surfaces), M5 (native), M6 (reports).
- **Expected output:** Usable `say` CLI; catalogue + fuzz corpus in CI;
  benchmark report (measurements, baselines named — no naked speed
  claims).
- **Acceptance criteria:** CI runs conformance + differential + fuzz
  smoke suites; every diagnostic code in the catalogue has a test;
  benchmark methodology is reproducible from the repo alone.
- **Tests required:** CLI golden tests; fuzz smoke runs; benchmark
  regression gates are *reported*, not blocking, until baselines exist.
- **Explicitly deferred:** Everything in §14 of the core spec (text
  operations, collections, conversions, constants) — each needs its own
  proposal before scheduling.

## Dependency summary

```text
Bootstrap (merged) ──► M0 ✓ ──► M1 ──► M2 ──► M3 ──► M4 ──► M5 ──► M6 ──► M7
                                 │            └──────► M6 (needs M4/M2)
                                 └─ corpus grows at every milestone
Gates: M3 ← G1–G3 (Agent IR), M5 ← G4 (backend safety), M6 ← G5 (cost model)
```

No milestone may weaken the conformance corpus; backends and optimizers
earn their place by matching it.
