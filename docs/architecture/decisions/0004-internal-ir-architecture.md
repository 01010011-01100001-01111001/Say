# ADR-0004: Internal IR architecture (Typed HIR → ICIR + derived Intent Graph)

Status: **Proposed**.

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
- **Typed HIR → flat CFG ICIR, plus a derived Intent Graph.**
- **Persist the Intent Graph as canonical.** Rejected: a derived analysis
  view must never become input that can disagree with the program.

## Decision (proposed)

Adopt a three-layer internal architecture:

1. **Typed HIR** — structured, fully resolved and typed; the convergence
   point of both front doors and the source of Agent IR exports.
2. **Internal Compiler IR (ICIR)** — flat basic-block CFG with explicit
   typed operations and effect annotations; the verifier's and backends'
   input.
3. **Intent Graph** — a rebuildable analysis view over verified ICIR
   (data/control/effect edges + source intent). Private, disposable,
   never persisted as truth, never codegenned in v0.1.

Lowering HIR→ICIR is a total, deterministic function; the verifier (§6 of
the overview) checks ICIR invariants before and after optimization.

## Consequences

- Two front doors share semantics by construction: they meet at HIR.
- The optimizer works on one flat form; the interpreter may initially
  execute HIR instead (ADR-0005), with the corpus guarding equivalence.
- Costs: maintaining lowering + verifier + HIR/ICIR correspondence tests;
  span side-tables must survive every stage.
- The Intent Graph concept risks becoming a dumping ground; its allowed
  contents are fixed by the overview (§5) and changes need an ADR.

## Unresolved questions

- Exact ICIR operation set, especially calls, text ops, and terminator
  forms; how much SSA discipline (single assignment vs. mutable slots for
  `set`) ICIR adopts in v0.1.
- Where effect summaries are computed (HIR annotations vs. ICIR fixpoint).
- Whether the interpreter ultimately executes HIR or ICIR long-term.
- Intent Graph granularity (operation-level vs. region-level nodes).
