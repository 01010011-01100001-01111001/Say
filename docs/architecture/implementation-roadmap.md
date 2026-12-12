# SAY Implementation Roadmap (from the v0.1 architecture proposal)

Status: **Proposed plan**. The architecture this roadmap implements is the
proposal in this documentation set; ADR statuses govern. No milestone is
scheduled before its gating decisions are recorded as accepted, except
where a milestone explicitly produces the evidence for a decision.

Ordering principle: **semantics before optimization, interpreter before
native code, conformance corpus before everything.** Zig 0.17.1 is the
pinned toolchain throughout (ADR-0001). The Zig project bootstrap
(separate PR on the organization repository) is a prerequisite for M1.

## Milestone 0 — Proposal approval and test-corpus design

- **Scope:** Review this documentation set; accept or amend ADRs
  0002–0007; assign owners to open questions that block each milestone;
  design (not yet implement) the conformance corpus format: source
  program + stdin + expected output and/or error kind + Agent IR twin.
- **Dependencies:** Bootstrap PR merged to `main`.
- **Expected output:** Accepted ADRs list; corpus format documented;
  the six Agent IR examples from the design doc become corpus seeds.
- **Acceptance criteria:** Every open question in the docs is either
  assigned to a milestone below or explicitly deferred; no milestone
  below starts with an unowned blocker.
- **Tests required:** None (design). Corpus seeds are enumerated.
- **Explicitly deferred:** All implementation.

## Milestone 1 — Lexer, parser, AST (first parseable SAY)

- **Scope:** Source loading (UTF-8 validation, BOM handling); lexer with
  indentation tokens and spans; parser for the full core grammar
  (§4 of the core spec), normalizing phrase operators to enums; structured
  diagnostics (lexer/parser phases). AST only — no checking, no execution.
- **Dependencies:** M0.
- **Expected output:** `say` frontend library types (Source, Span,
  Token, Ast) and a parser test harness; every corpus seed parses.
- **Acceptance criteria:** Hello World, arithmetic, conditions, loops,
  function, and input programs (core spec §13) parse; malformed programs
  (tab indentation, bad dedent, chained comparisons, bad escapes,
  unterminated text) produce span diagnostics, never crashes.
- **Tests required:** Lexer token-stream tests incl. indentation edge
  cases; parser acceptance tests per grammar production; parser rejection
  tests per §11 lexical/syntax bullet; fuzz-lite random-byte inputs must
  not crash the lexer/parser.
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
- **Dependencies:** M1; M0 decisions on step accounting and limit error
  kinds.
- **Expected output:** Interpreter library + in-process test runner
  executing corpus programs with supplied stdin and captured stdout.
- **Acceptance criteria:** All core-spec §13 examples produce the exact
  documented outputs; overflow, division by zero, negative repeat,
  end-of-input, and invalid-UTF-8 inputs produce the specified runtime
  error kinds at the correct statements; immutable-assignment and type
  errors are rejected pre-execution with spans.
- **Tests required:** Conformance corpus (source programs cover every
  statement/expression kind, scoping/shadowing, short-circuit with
  observable effects, left-to-right evaluation order via `say`/`read
  text` in nested calls, loop/fresh-binding semantics, recursion depth
  limit); diagnostic tests per §11 static bullet.
- **Explicitly deferred:** Agent IR (M3), ICIR/verifier (M4), native
  backend (M5), optimization (M6), polished CLI (M7). A minimal internal
  test runner is *not* deferred.

## Milestone 3 — Agent IR validator, import, export

- **Scope:** Strict JSON parsing (duplicate-key and surrogate rejection),
  document limits (§10 of the design), schema/reference/type/control
  validation producing Typed HIR; canonical exporter HIR → Agent IR
  (§7 of the design); diagnostics/results envelopes (§8.3).
- **Dependencies:** M2 (shared semantic rules finalized), design doc §13
  question 1 (merge policy) at least provisionally answered.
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
- **Explicitly deferred:** Public wire API for host operations, streaming
  documents, multi-document merge tooling, schema file publication.

## Milestone 4 — ICIR lowering, verifier, Intent Graph

- **Scope:** Deterministic lowering Typed HIR → ICIR (basic blocks,
  explicit terminators, effect annotations, span side table); verifier
  implementing overview §6 invariants; Intent Graph builder (derived
  edges incl. effect summaries with fixpoint over recursive calls).
  Decision gate: whether the interpreter migrates to ICIR or stays on
  HIR (ADR-0004/0005), recorded as an ADR amendment.
- **Dependencies:** M2 (HIR stable), M3 (no HIR shape changes expected).
- **Expected output:** Verified ICIR + Intent Graph behind library APIs;
  optimizer still identity.
- **Acceptance criteria:** Whole corpus lowers and verifies; deliberately
  corrupted graphs (in tests) are rejected with the right invariant;
  lowering is deterministic (same HIR → identical ICIR serialization in
  tests); spans survive lowering for every trappable operation.
- **Tests required:** Lowering golden tests; verifier negative tests per
  invariant; effect-summary tests (pure function, printing function,
  recursive function, input-reading function); determinism test (no
  hash-order leakage).
- **Explicitly deferred:** Any optimization transform, any backend.

## Milestone 5 — Native backend (generated Zig, experimental)

- **Scope:** ADR-0002 strategy A: ICIR → generated Zig source + runtime
  helpers (checked arithmetic, text concat/input validation, rendered
  output, limit enforcement strategy decided here), built with the
  pinned Zig 0.17.1. Behind the backend interface; clearly labeled
  experimental.
- **Dependencies:** M4; ADR-0002 accepted; M2 corpus complete.
- **Expected output:** `say`-built native executables for corpus
  programs, runnable standalone.
- **Acceptance criteria:** Full conformance corpus passes natively with
  the same outputs and runtime-error *kinds* as the interpreter
  (resource-limit behavior may differ only where explicitly documented);
  generated source is deterministic for the same ICIR; a program that
  traps mid-output leaves the same partial output as the interpreter.
- **Tests required:** Differential harness interpreter-vs-native over
  the entire corpus; generated-code snapshot tests; build-from-clean
  test in CI with pinned Zig.
- **Explicitly deferred:** LLVM/other backends, optimization (M6),
  performance claims of any kind, limit parity beyond the documented
  exceptions.

## Milestone 6 — Verified optimization (first transforms)

- **Scope:** Identity optimizer replaced by individually whitelisted
  transforms (overview §7), each with: stated preservation argument,
  verifier re-check, optimization report entry, differential tests.
  Candidates in order: trapping-free constant folding; dead pure-op
  elimination; literal-branch simplification. (Any one may be dropped
  rather than forced; the discipline is the deliverable.)
- **Dependencies:** M5 not required — M4 suffices; M2 corpus mandatory.
- **Expected output:** Optimization reports on corpus programs; report
  format documented (not part of Agent IR).
- **Acceptance criteria:** Differential corpus (optimized vs.
  interpreter, incl. trap/order-sensitive cases with `read text`/`say`
  interleavings) shows zero semantic differences; a deliberately wrong
  transform in tests is caught by re-verification.
- **Tests required:** Per-transform unit + differential tests; report
  golden tests; regression corpus grown with every bug found.
- **Explicitly deferred:** Effect-reordering optimizations, inlining,
  loop optimizations, any transform needing effect-summary weakening.

## Milestone 7 — Hardening: CLI, diagnostics, fuzzing, benchmarks

- **Scope:** Human CLI over the existing library surfaces (run source,
  validate/run Agent IR, export) with readable span diagnostics and an
  exit-code policy; diagnostic code catalogue finalized; source formatter
  takes effect only if specified by then; fuzzing targets for lexer,
  parser, JSON validator; resource-limit defaults revisited with data;
  first benchmark suite (interpreter vs. native vs. hand-written Zig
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
Bootstrap PR ──► M0 ──► M1 ──► M2 ──► M3 ──► M4 ──► M5 ──► M6 ──► M7
                              │            └──────► M6 (needs M4/M2)
                              └─ corpus grows at every milestone
```

No milestone may weaken the conformance corpus; backends and optimizers
earn their place by matching it.
