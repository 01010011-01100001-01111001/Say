# ADR-0005: Role of the interpreter (reference semantics first)

Status: **Amended — accepted** (M0 audit correction, AUD-08). The
reference interpreter executes Typed HIR directly in v0.1.

## Context

SAY v0.1 must be implementable and testable before any native backend
exists. The first implementation target is a minimal SAY program that can
be parsed and interpreted (roadmap). The interpreter also serves agent
execution, which needs bounded, capturable runs.

## Problem

What is the interpreter's role long-term: throwaway prototype, permanent
reference semantics, production execution mode, or some combination?

## Considered alternatives

- **Native-first, no interpreter.** Rejected: semantics would be defined
  implicitly by a code generator — the hardest thing to test against;
  agent bounded execution would wait for a native sandbox story.
- **Interpreter as the only backend.** Rejected: SAY targets efficient
  native executables; an interpreter-only language misses the point.
- **Interpreter as permanent reference oracle + agent execution engine,
  native backend(s) added later behind a conformance corpus.**
- **Interpreter executes ICIR from day one.** Rejected for v0.1 (M0):
  it would force ICIR design before semantics are pinned and couple the
  oracle to the native path it must judge.

## Decision (amended, accepted)

Build the **reference interpreter first, executing Typed HIR directly**,
and keep it permanently as: (a) the semantic oracle every backend must
match on the conformance corpus, and (b) the bounded execution engine
behind agent-facing runs (finite steps/depth/input/output, captured I/O,
logical accounting per type-system §8). ICIR (M4) is for the native path
only; the interpreter does not migrate to it in v0.1 and remains
independent of all optimization transforms. Native compilation
(ADR-0002) follows only after interpreter semantics are stable. The
interpreter MUST NOT be marketed as the performance path.

## Consequences

- Semantics get pinned by executable tests early; backend bugs become
  diagnosable as divergences from a trusted oracle.
- Two execution paths must be maintained and kept equivalent — real,
  ongoing cost, accepted deliberately.
- Interpreter resource accounting (type-system §8) is designed in from
  the start rather than retrofitted for agents.
- No optimization work is justified until the oracle and corpus are
  stable (ADR-0007).

## Unresolved questions

- ~~Interpreter executes HIR or ICIR~~ Resolved at M0 (AUD-08): HIR.
- ~~Step accounting~~ Resolved at M0 (AUD-09): normative logical model in
  type-system §8. Numeric limit defaults remain host configuration
  (confirmed at M2).
- Whether the interpreter surface becomes a supported user-facing mode
  ("run without compiling") or remains an internal/agent tool.
  (Assigned: M7 CLI design.)
- Performance expectations, if any, for interpreter startup on tiny
  programs (agent round-trips). (Assigned: M7 benchmarks.)
- Evaluator host-stack strategy at the call-depth limit (explicit frames
  or measured safe depth). (Assigned: M2, AUD-15.)
