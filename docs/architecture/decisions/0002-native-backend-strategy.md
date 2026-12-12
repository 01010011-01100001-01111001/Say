# ADR-0002: Initial native backend strategy

Status: **Proposed** (recommendation for review; not approved, not a
permanent commitment).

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

## Decision (proposed)

Adopt **A** for the first native backend, implemented **after** the
reference interpreter and conformance corpus are stable, and kept behind
the ICIR backend interface so B or C can replace it without touching the
frontend, HIR, Agent IR, or verifier. Generated Zig is an internal
artifact, never a public interface. "Zig compiled it" is never treated as
evidence of SAY-level correctness; the shared conformance corpus is.

## Consequences

Positive: lowest cost to a native binary; Zig's optimizer and safety
checks on generated code; portable targets including experiment-friendly
ones; one pinned toolchain; fast to abandon if it disappoints.

Negative: an extra compiler invocation's latency; limited optimization
control and visibility; generated code must be engineered (not ad hoc)
to preserve effect order, traps, and error mapping; runtime helpers for
text/input/limits become a permanent-looking component that must be
maintained for whichever backend survives.

Explicitly not decided: that A is the long-term backend; how native
execution enforces step/call-depth limits; any performance expectation.

## Unresolved questions

- Generated-code structure: one file per program? inlining of runtime
  helpers? deterministic output guarantees?
- Compile-time budget for the backend on corpus-scale programs.
- Benchmark protocol (workloads, baselines — interpreter, hand-written
  Zig equivalent, C equivalent) before any optimization claims.
- Exit-code and signal behavior mapping for native programs.
- When, if ever, B becomes worth its cost; trigger criteria.
