# ADR-0002: Initial native backend strategy

Status: **Accepted** (gate G4 closed at M5 entry;
`docs/architecture/g4-backend-decision.md`). Strategy A is adopted for
the first native backend. This is not a permanent commitment: the
backend stays behind the ICIR interface, remains experimental until
M5 acceptance, and may be superseded by a future ADR on the revisit
triggers recorded in the G4 decision.

## Context

After the reference interpreter defines SAY semantics (ADR-0005), SAY
needs a path to efficient native executables. The compiler pipeline
(`docs/architecture/overview.md` §8) isolates code generation behind the
Internal Compiler IR so the backend can change.

## Problem

Choose the **first** native compilation strategy for v0.1-scale programs,
balancing implementation cost against control, portability, and
maintenance.

## Considered alternatives

- **A. Generate Zig source and invoke the pinned Zig compiler.**
  Emit a Zig program (plus runtime helpers for text, input, checked
  arithmetic) from ICIR and build it with Zig 0.17.1.
- **B. Generate LLVM IR directly.** Emit LLVM bitcode/IR and drive
  linking/optimization ourselves.
- **C. Another backend.** Emit C source, or design a custom bytecode VM
  (effectively a second, compiled interpreter), or emit machine code
  directly.

## Decision (accepted at G4; see g4-backend-decision.md)

**Adopt A** for the first native backend at M5, with the G4 safety
specification (position-based mangling with no user identifiers
emitted, checked helpers valid in all optimization modes, sandboxed
least-privilege compiler invocation, call-depth/limit enforcement via
runtime counters fed by explicit ICIR charge instructions, per-process
arena memory, and the interim exit contract) defined in
`docs/architecture/g4-backend-decision.md`. Kept behind the ICIR
backend interface so B or C can replace it without touching the
frontend, HIR, Agent IR, or verifier. Generated Zig is an internal
artifact, never a public interface. "Zig compiled it" is never treated
as evidence of SAY-level correctness; the shared conformance corpus
(differential vs the interpreter) is.

## Consequences

Positive: lowest cost to a native binary; Zig's optimizer and safety
checks on generated code; portable targets including experiment-friendly
ones; one pinned toolchain; fast to abandon if it disappoints.

Negative: an extra compiler invocation's latency; limited optimization
control and visibility; generated code must be engineered (not ad hoc)
to preserve effect order, traps, and error mapping; runtime helpers for
text/input/limits become a permanent-looking component that must be
maintained for whichever backend survives.

Explicitly not decided: that A is the long-term backend; any performance
expectation. Logical limit *accounting* is decided (type-system §8);
physical enforcement for strategy A is decided in the G4 record
(charge instructions + runtime counters).

## Resolved at G4

- Generated-code structure: one generated file per program, runtime
  helpers as private declarations in the same file, state-machine
  dispatch per function, deterministic emission (G4 record).
- Exit-code mapping for generated executables: interim 0/3/4 contract
  (G4 record); the M7 CLI may remap.
- Native memory strategy: per-process arena freed on every exit path
  (G4 record; resolves type-system §6.3's deferral for the backend).

## Unresolved questions

- Compile-time budget for the backend on corpus-scale programs:
  decided in `docs/architecture/g5-cost-model.md` (pass overhead,
  source growth, and compile-time increase budgets with measured
  baselines).
- Benchmark protocol (workloads, baselines — interpreter, hand-written
  Zig equivalent, C equivalent) before any optimization claims.
  (Assigned: G5, before M6; first suite at M8.)
- When, if ever, B or C becomes worth its cost; trigger criteria
  recorded in the G4 decision. (Assigned: post-M5 review.)
