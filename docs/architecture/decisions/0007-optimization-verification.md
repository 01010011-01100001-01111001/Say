# ADR-0007: Optimization verification strategy

Status: **Amended — policy accepted; G5 closed at M6 entry** (M0
AUD-10; `docs/architecture/g5-cost-model.md`). The verify/whitelist/
report policy below is accepted and the cost model is decided; the
optimizer itself remains identity until the first whitelisted
transform lands at M6.

## Context

SAY aims at verified optimization: efficiency gains that cannot change
observable semantics (output, input consumption, trap occurrence/order,
error kinds, logical resource accounting). From M4 the pipeline has a
*structural* verifier for ICIR invariants (overview §6); structural
verification alone does not prove semantic equivalence (AUD-10). Analysis
annotations live on ICIR nodes (no standalone Intent Graph in v0.1,
AUD-13).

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
  order preservation, and an optimization report.** (Adopted as policy;
  "verify" here means structural verification plus per-transform semantic
  contracts and differential evidence.)

## Decision (amended policy, accepted)

Adopt the fourth option:

1. Nothing is optimized before the reference interpreter and conformance
   corpus are stable (ADR-0005).
2. The optimizer starts as identity. Each later transform MUST: have a
   stated preservation *contract* (preconditions and equivalence over
   output, input, traps/order, non-termination, and logical resource
   accounting); be whitelisted individually; respect effect/trap
   ordering (overview §7); run only on structurally verified ICIR; have
   its output structurally re-verified **and** pass differential tests
   against the HIR interpreter; and appear in an optimization report.
   Structural re-verification is necessary, never sufficient. A transform
   whose preconditions fail is skipped; one whose output fails
   re-verification fails compilation as an internal error.
3. Candidate first transforms (only after stability): trapping-free
   constant folding, dead pure-operation elimination, literal-branch
   simplification. Each needs corpus + differential tests as specified in
   the roadmap.
4. Performance improvements are reported as measurements against named
   baselines, never as consequences of using Zig.

## Consequences

- The *goal* is that optimization cannot change what a program prints,
  reads, or which trap fires. The mechanisms are transform contracts,
  effect-order constraints, structural re-verification, and differential
  testing — strong engineering evidence, honestly not a formal proof, and
  never a blanket guarantee from re-verification alone.
- The whitelist discipline slows optimization work; that is the point.
- Dependency/effect annotations on ICIR nodes are the evidence transforms
  consult; a standalone Intent Graph is introduced only if M6 shows node
  annotations insufficient (ADR-0004).
- Reports give agents and users an inspectable record of what was done to
  their program, supporting the agent-native goal.

## Resolved at G5

- Which transform is first, and what differential-testing harness
  (interpreter vs. optimized) gates it: decided in
  `docs/architecture/g5-cost-model.md` (TFOLD-01 first, then DCE-01;
  BRANCH-01 deferred; closed-forms gated behind a G5 amendment).

## Unresolved questions

- Report format stability beyond the first transform records
  (it is not part of the Agent IR, §8.4 of the design doc).
  (Assigned: M6, revisited at M7.)
- Whether any transform may ever remove a *non-trapping* allocation whose
  logical text-byte charge is observable under configured limits.
  Logical accounting is settled (type-system §8); per-transform treatment
  (synthetic charge vs. forbidden) is decided in each contract at M6.
- Benchmark suite selection, cost model, and publication discipline.
  (Assigned: G5 before M6; first suite M7.)
