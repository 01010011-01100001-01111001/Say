# BRANCH-01 Opportunity Assessment — Deferred by Measurement

Status: **Deferred** (M6 exit record). This assessment was run at M6
close-out, after TFOLD-01 (PR #30) and DCE-01 (PR #31) merged, to
decide whether the third whitelisted transform, BRANCH-01
(literal-branch simplification), should be implemented to complete
M6 or dropped. The implementation roadmap explicitly allows this:
*"Any one may be dropped rather than forced; the discipline is the
deliverable."* The G5 cost model set the evidence bar; this record
applies it.

## Method

For each program below: source → check → lower (pre-optimizer ICIR),
then the same program through the current optimizer (TFOLD-01 +
DCE-01). A **candidate** is a `branch` terminator whose condition
register is defined by a `boolean_literal` instruction in the same
block (the only shape BRANCH-01 v1 would simplify: replace the branch
with a jump to the taken side). Counts were taken with a probe
program over `say.icir`/`say.optimize` on Zig 0.17.1.

Corpus: the eight differential/§13-style programs
(hello, repeat loop, nested conditionals, fib, while/break, input,
arithmetic, short-circuit calls), plus three synthetic controls that
contain literal conditions by construction (to prove the detector
works).

## Results

| Program | Branches (pre) | Candidates (pre) | Branches (post) | Candidates (post) |
|---|---:|---:|---:|---:|
| hello | 0 | 0 | 0 | 0 |
| loop (repeat ×4) | 1 | 0 | 1 | 0 |
| cond (§13.3 nested if) | 2 | 0 | 2 | 1 |
| fib | 1 | 0 | 1 | 0 |
| while/break (§13.5) | 2 | 0 | 2 | 0 |
| input | 0 | 0 | 0 | 0 |
| arith | 0 | 0 | 0 | 0 |
| shortcut (`and`/`or` calls) | 3 | 0 | 3 | 0 |
| **Real corpus total** | **9** | **0** | **9** | **1** |
| synthetic `if true` | 1 | 1 | 1 | 1 |
| synthetic `if 1 < 2` | 1 | 0 | 1 | 1 |
| synthetic `while true … break` | 1 | 1 | 1 | 1 |

Notes:

- Before optimization there are **zero** literal-branch candidates in
  the real corpus: every condition is computed from variables or
  calls.
- After TFOLD-01, constant propagation through `let` slots folds
  exactly **one** condition (the §13.3 inner comparison against the
  literal-bound `score`), creating one candidate out of 9 branches.
- The synthetic controls confirm the detector works: hand-written
  literal conditions are found both before and after TFOLD.

## Decision

**Defer BRANCH-01 indefinitely; close M6 on TFOLD-01 + DCE-01.**

Reasons, in evidence terms:

1. **Opportunity is negligible in the current corpus:** 1 of 9 real
   branches, affecting one small block in one program. Even a perfect
   implementation would move no workload in W1–W5 measurably — it
   cannot meet the G5 benefit bar (≥10% runtime on a target workload
   or ≥20% categorical instruction reduction in affected functions;
   the affected function here retains its charges and both arms'
   blocks in any case, since simplification only removes the
   *untaken* arm, whose instructions here are a single `say`).
2. **Downstream redundancy:** generated Zig at `-OReleaseFast` already
   folds literal conditions at the Zig/LLVM level; BRANCH-01 would
   duplicate that work in our optimizer for no measurable gain,
   while adding the riskiest transform class (block removal interacts
   with register dominance and must re-prove definedness).
3. **Cost-model discipline:** forced implementation to "complete the
   list" would violate the G5 rule this project adopted — accepted
   transforms need measured benefit. Dropping a candidate on
   evidence is the discipline working as intended.

## Revisit triggers

Reopen BRANCH-01 (as a new G5-amendment proposal) if any of:

- M8 benchmarks surface a workload with a meaningful count of
  literal-condition branches (e.g. agent-authored Agent IR documents
  that use constant conditions heavily — detector: rerun this
  assessment counting candidates per 100 branches on that corpus).
- Generated-code measurements show literal branches surviving to
  runtime in optimized builds in a way that costs >2% on a W1–W4
  workload.

Until then, `say explain` reports will simply never show a
BRANCH-01 record, and the dashboard of shipped transforms is
TFOLD-01 + DCE-01.

## M6 closure statement

M6 is complete with TFOLD-01 (PR #30) and DCE-01 (PR #31) shipped
under the G5 contracts, measured benefit recorded per transform in
their PRs, and BRANCH-01 deferred by this measurement. Remaining
roadmap: M7 hardening/polish (issue #18), M8 (issue #19), continuous
fuzz harness (issue #20).
