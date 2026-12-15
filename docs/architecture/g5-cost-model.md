# G5 Cost Model — Optimization Benefit and Budget (M6 Entry Gate)

Status: **Accepted on merge** (drafted on `docs/m6-g5`). This record
closes gate G5 (AUD-17) for M6 entry and amends ADR-0002/ADR-0007
accordingly. No optimizer code lands before this merges; the first
transform PRs then work to the criteria below.

Context at decision time: M1–M5 are merged — frontend, Typed HIR,
bounded reference interpreter (the semantic oracle), Agent IR, ICIR
with structural verifier and explicit step charges, and the
generated-Zig native backend with its differential harness (full
46-case corpus passing at Debug in CI and at ReleaseFast locally).
The optimizer is currently absent (identity by construction).

## Principle

No transform is accepted on semantic safety alone. Every accepted
transform must show **measured benefit within the budgets below**,
on top of its preservation contract, structural re-verification, and
differential evidence (ADR-0007 policy, unchanged). "Faster" without
a named baseline and workload is not an argument.

## Workloads (named, fixed set for M6 decisions)

All workloads run with limits set to `null` (unbounded) unless the
point of the measurement is accounting behaviour itself, and are
defined as SAY source programs checked/lowered/emitted through the
normal pipeline:

| ID | Workload | What it stresses |
|---|---|---|
| W1 | Arithmetic loop: `while i < 10^7` accumulate sum | Dispatch + steps + checked arithmetic (measured below) |
| W2 | `fib(20)` recursion | Call overhead, depth handling, frame cost |
| W3 | Text build: loop concatenating 1-char strings 10^4 times, then `say` length via comparison chain to a literal | Text allocation, concat helper, output |
| W4 | Input echo: read 10^4 lines, concatenate lengths, `say` total | Input path, UTF-8 validation, allocation |
| W5 | §13 corpus compile set | Compile-time and generated-size accounting (not runtime) |

Transforms identify their target workload(s) by ID. A transform with
no target workload in W1–W4 must justify a categorical benefit under
the criteria below instead.

## Baselines (named, fixed set)

- **B1 — Reference interpreter** (`eval.run` in-process, ReleaseSafe
  host build). The semantic oracle and the correctness reference;
  also the context baseline for "is native worth it" questions.
- **B2 — Native generated Zig, unoptimized** (current emitter output
  at `-OReleaseFast`). **The primary comparison for every transform:**
  optimized vs unoptimized generated binaries.
- **B3 — Hand-written Zig equivalent** for a workload, where a fair one
  exists. Hand-written baselines must take their bound/input at
  runtime (argv/stdin) so the Zig optimizer cannot closed-form the
  loop at compile time, and must consume the result observably.

## Measurement protocol

- Runtime: median of 5 runs after 1 warmup, A/B interleaved
  (unoptimized/optimized alternating) on the same machine; record
  machine, Zig version (pinned 0.17.1), and optimize mode in the PR
  report. Native comparisons at `-OReleaseFast`; interpreter
  comparisons state the host build mode.
- Compile time: wall-clock `zig build-exe` of the generated file,
  median of 3, reported separately per optimize mode. Debug timing
  is the sensitive budget signal; ReleaseFast timing is dominated by
  the Zig 0.17.1 std startup baseline (see evidence) and is reported
  for information.
- Optimizer overhead (in-process): time spent in the optimize pass
  itself, measured around the call in the bench/test harness that
  the first transform PR introduces.

## Budgets (decided)

| Budget | Limit |
|---|---|
| Optimizer pass overhead | ≤ 5% of (lower + emit) time **and** ≤ 50 ms per corpus-scale program, whichever is reached first |
| Generated source growth | ≤ 10% bytes vs unoptimized output for the same program |
| Zig compile-time increase | ≤ 5% median (Debug timing as the sensitive signal) |
| Runtime regression | No W1–W4 workload median regression > 2% |

Budgets are per-transform-PR gates, measured on W5 (compile) and
W1–W4 (runtime/regression). Exceeding a budget rejects the transform
regardless of its correctness evidence.

## Benefit criteria (decided)

A transform is accepted only if **all** hold:

1. **Preservation contract** stated in the PR and in code: preconditions,
   observable equivalence (including trap occurrence/order and effect
   order), and the accounting rule below.
2. **Accounting parity:** the total step charges along every path are
   unchanged. Because charges are explicit `charge_steps` instructions
   since PR #25, transforms must retain every charge instruction of
   the operations they fold/eliminate (they are separate instructions
   with their own spans). A transform that cannot preserve charges
   exactly is rejected unless it ships a G5 amendment arguing the
   accounting change explicitly.
3. **Structural re-verification** passes on the transformed ICIR.
4. **Differential evidence:** zero semantic differences vs the
   interpreter/unoptimized native on the full corpus, including
   limit-boundary cases (RES fixtures) that exercise the retained
   charges.
5. **Measured benefit**, one of:
   - *Runtime:* ≥ 10% median runtime reduction on its target
     workload (B2 vs optimized, protocol above), with no regression
     budget breach anywhere; or
   - *Categorical:* ≥ 20% reduction in instruction count in affected
     functions (dead-code elimination class), with no regression
     budget breach. Categorical acceptance still requires items 1–4.
6. **Report entry:** the §8.4 optimization-report record (rule id,
   operation ids, preconditions checked, verification status,
   measured cost/benefit numbers) is emitted and golden-tested.

### First whitelisted transforms (in order)

1. **TFOLD-01 — trapping-free constant folding.** Fold `binary`/
   `unary` instructions whose operands are literals in the same
   block, only when the operation cannot trap: integer `+`/`-`/`*`
   with in-range pairwise results (checked at fold time), comparisons
   and boolean ops on literals, negation of a non-`INT64_MIN`
   literal. Excluded in v1: division/modulo (even with known nonzero
   divisor — revisit with evidence), text operations (allocation
   charges). All `charge_steps` instructions are retained verbatim.
2. **DCE-01 — dead pure-op elimination.** Remove value-producing
   instructions with no uses when the instruction is pure and
   non-trapping per its ICIR effect annotation (literals, boolean
   logic, comparisons, `logical_not`). Calls are never eligible in
   v1 (even when a summary looks pure — revisit only with a summary
   proof covering traps/allocation/divergence). Charge instructions
   of removed operations are retained.
3. **BRANCH-01 — literal-branch simplification.** Deferred until
   TFOLD-01/DCE-01 are measured: replacing a `branch` on a literal
   with a jump and deleting the dead side interact with register
   dominance and block removal, and need their own contract review.

Algebraic closed-forms (e.g. SUM-01/SQ-01 from the unmerged PR #5
prototype) are **not** in the first whitelist: replacing a loop with
a formula changes step/text accounting along the path, so under
criterion 2 they require a separate G5 amendment (synthetic charges
or an explicit accounting-change argument) plus the same measured-
benefit evidence. They may be proposed after TFOLD-01/DCE-01 land.

## Evidence appendix (measured at G5 drafting, Zig 0.17.1)

Workload W1 (10^7-iteration arithmetic loop, result 50000005000000):

| Baseline | Result |
|---|---|
| B1 interpreter (in-process, ReleaseSafe host, unbounded limits) | 1,271 ms |
| B2 native generated (`-OReleaseFast`, whole process) | 39 ms wall |
| B3 hand-written Zig (naive loop) | ~1 ms — **not comparable**: the compiler closed-forms the loop; this is why the protocol requires runtime bounds for B3 |

Compile times for a generated hello program (`zig build-exe`):
Debug ~0.35 s; ReleaseSmall ~4.6 s; ReleaseSafe ~15.4 s;
ReleaseFast ~14.6 s — versus ~14.1 s for a minimal
`pub fn main(std.process.Init)` std program and ~0.18 s for a
no-std `main`. The Release* cost is the pinned toolchain's std
startup baseline, not generated-code size (246-line hello); budgets
above are therefore relative (percentages), never absolute seconds.

## Closure checklist

- [x] Workloads W1–W5 named.
- [x] Baselines B1–B3 named with the B2-primary rule.
- [x] Measurement protocol fixed (median-of-5 A/B, recorded modes).
- [x] Compile-time and regression budgets decided (table above).
- [x] Per-transform benefit criteria decided (runtime ≥10% or
  categorical ≥20% instruction reduction, both with zero-regression
  and accounting-parity requirements).
- [x] First whitelist ordered (TFOLD-01, DCE-01, BRANCH-01 deferred);
  closed-form candidates explicitly gated behind a G5 amendment.
- [x] ADR-0002/ADR-0007 unresolved compile-budget items amended.

On merge, M6 implementation starts with the identity optimizer
skeleton + report emission, then TFOLD-01 as the first transform PR.
