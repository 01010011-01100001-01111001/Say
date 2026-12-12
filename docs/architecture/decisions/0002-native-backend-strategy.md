# ADR-0002: Initial native backend strategy

Status: **Deferred** (M0 audit correction, AUD-14/AUD-17). Strategy A
remains the provisional candidate for the *first* native backend; final
adoption is deferred to the M5 entry gate G4. Not a permanent commitment,
and M5 may not start until G4 closes.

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

## Decision (deferred; provisional direction)

**Provisionally select A** for a first native-backend *trial* at M5,
implemented only after the reference interpreter and conformance corpus
are stable, and only once gate G4 (AUD-14) is closed: identifier
mangling/reserved-name mapping, checked helpers valid in all optimization
modes, sandboxed least-privilege compiler invocation, and an explicit
call-depth enforcement strategy. Kept behind the ICIR backend interface so
B or C can replace it without touching the frontend, HIR, Agent IR, or
verifier. Generated Zig is an internal artifact, never a public interface.
"Zig compiled it" is never treated as evidence of SAY-level correctness;
the shared conformance corpus is. If G4 cannot be satisfied, this ADR must
be revisited before M5 proceeds.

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
physical enforcement is part of G4.

## Unresolved questions

- Generated-code structure: one file per program? inlining of runtime
  helpers? deterministic output guarantees? (Assigned: G4 spec, M5 entry.)
- Compile-time budget for the backend on corpus-scale programs.
  (Assigned: G5 cost model, before M6; measured at M5.)
- Benchmark protocol (workloads, baselines — interpreter, hand-written
  Zig equivalent, C equivalent) before any optimization claims.
  (Assigned: G5, before M6; first suite at M7.)
- Exit-code and signal behavior mapping for native programs. (Assigned: M5.)
- When, if ever, B becomes worth its cost; trigger criteria. (Assigned:
  post-M5 review.)
