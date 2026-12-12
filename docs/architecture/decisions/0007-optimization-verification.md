# ADR-0007: Optimization verification strategy

Status: **Proposed**.

## Context

SAY aims at verifiable optimization: efficiency gains that cannot change
observable semantics (output, input consumption, trap occurrence/order,
error kinds). The pipeline already has a verifier for ICIR invariants
(overview §6) and an Intent Graph for dependency/effect analysis (§5).

## Problem

How much optimization, gated by what evidence, and in what order relative
to the interpreter and native backend?

## Considered alternatives

- **Trust-the-optimizer:** ship transforms and rely on end-to-end tests.
  Rejected: silent semantic drift is exactly the failure mode a
  "verified optimization" goal exists to prevent.
- **Full formal proof of transforms.** Aspirational; disproportionate for
  v0.1. Our transforms will carry stated, checkable correctness arguments
  plus mechanical re-verification — strong engineering, honestly labeled
  as not a proof.
- **No optimization ever.** Rejected: contradicts project goals; but the
  initial optimizer is the identity transform until semantics stabilize.
- **Verify–transform–re-verify with a whitelist of transforms, effect-
  order preservation, and an optimization report.**

## Decision (proposed)

Adopt the fourth option:

1. Nothing is optimized before the reference interpreter and conformance
   corpus are stable (ADR-0005).
2. The optimizer starts as identity. Each later transform MUST: have a
   stated semantics-preservation argument; be whitelisted individually;
   respect effect/trap ordering (overview §7); run only on verified ICIR;
   have its output re-verified; and appear in an optimization report.
3. Candidate first transforms (only after stability): trapping-free
   constant folding, dead pure-operation elimination, literal-branch
   simplification. Each needs corpus + differential tests as specified in
   the roadmap.
4. Performance improvements are reported as measurements against named
   baselines, never as consequences of using Zig.

## Consequences

- Optimization can never silently change what a program prints, reads, or
  which trap fires — failures surface as verifier/internal errors during
  development, not as wrong output in production.
- The whitelist discipline slows optimization work; that is the point.
- The Intent Graph earns its keep here: dependency/effect edges are the
  evidence transforms consult (ADR-0004).
- Reports give agents and users an inspectable record of what was done to
  their program, supporting the agent-native goal.

## Unresolved questions

- Which transform is first, and what differentialtesting harness
  (interpreter vs. optimized) gates it.
- Report format and its stability (it is not part of the Agent IR, §8.4
  of the design doc).
- Whether any transform may ever remove a *non-trapping* allocation whose
  only observable effect is memory consumption under a limit (§7 of
  overview) — needs a limits-policy decision.
- Benchmark suite selection and publication discipline.
