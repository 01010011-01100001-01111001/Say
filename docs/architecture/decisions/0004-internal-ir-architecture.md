# ADR-0004: Internal IR architecture (Typed HIR first; ICIR at M4)

Status: **Amended** (M0 audit corrections, AUD-08/AUD-13) — **ICIR
implemented at M4** (PR #21). Typed HIR as the convergence and v0.1
execution form is accepted. ICIR (native path only) is implemented as
decided below; the standalone Intent Graph remains deferred beyond
v0.1 unless M6 demonstrates a concrete need.

## Context

The compiler needs internal representations that serve three different
jobs: faithful structured semantics (shared by source and Agent IR),
lowering to executable form, and analysis for verification/optimization
(`docs/architecture/overview.md` §§2, 5).

## Problem

Decide the internal IRs and their relationships, keeping the public Agent
IR independent of internal design (ADR-0003).

## Considered alternatives

- **AST straight to backends.** Rejected: every backend re-implements
  resolution, typing quirks, and control-flow edge cases; no single
  verifiable semantic form.
- **One SSA-style IR only.** Rejected as the *sole* form: structured
  constructs (`repeat` counts, short-circuiting, nearest-scope binding
  rules) are lossy to reconstruct and painful for the Agent IR exporter
  and for readable diagnostics.
- **Typed HIR first; flat CFG ICIR at M4 for the native path.** (Adopted
  as amended.)
- **Derived Intent Graph view over ICIR.** Deferred: no v0.1 consumer
  requires it (AUD-13); revisit at M6 only on demonstrated need.
- **Persist the Intent Graph as canonical.** Rejected: a derived analysis
  view must never become input that can disagree with the program.

## Decision (amended)

1. **Typed HIR (accepted, v0.1)** — structured, fully resolved and typed;
   the convergence point of both front doors, the source of Agent IR
   exports, and the form the reference interpreter executes (ADR-0005).
2. **Internal Compiler IR (deferred to M4)** — flat basic-block CFG with
   explicit typed operations and effect annotations; input to the native
   backend only. Lowering HIR→ICIR is a total, deterministic function;
   the *structural* verifier (overview §6) checks graph invariants before
   and after optimization. Structural verification is not semantic
   equivalence evidence (AUD-10).
3. **Intent Graph (deferred beyond v0.1)** — if ever introduced, a
   private, rebuildable analysis view over ICIR; never persisted as
   truth, never an input format, never codegenned directly. Until then,
   analysis annotations live on HIR/ICIR nodes.

## Consequences

- Two front doors share semantics by construction: they meet at HIR.
- The v0.1 interpreter executes HIR and stays independent of ICIR and of
  any optimizer; ICIR equivalence is established at M4 by corpus tests
  against that interpreter, not assumed.
- Costs: maintaining lowering + structural verifier + HIR/ICIR
  correspondence tests from M4; span side-tables must survive every stage.
- Deferring the Intent Graph avoids a duplicate derived representation
  with no v0.1 consumer; introducing one later requires demonstrating
  need and amending this ADR.

## Resolved at M4

- Exact ICIR operation set, especially calls, text ops, and terminator
  forms; mutable-slot vs. SSA discipline for `set`: **mutable-slot
  discipline adopted** (one register slot per binding, `assign`
  redefines it; value instructions define fresh temporaries), as
  implemented and documented in `src/icir.zig`.
- Where effect summaries are computed (HIR annotations vs. ICIR fixpoint):
  **ICIR-level fixpoint** over the call graph, seeded from instruction
  annotations (HIR summaries remain as the starting evidence).

## Unresolved questions

- ~~Interpreter executes HIR or ICIR~~ Resolved at M0 (AUD-08): HIR.
- Intent Graph granularity, if ever introduced. (Assigned: M6 need review.)
