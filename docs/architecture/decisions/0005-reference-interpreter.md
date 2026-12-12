# ADR-0005: Role of the interpreter (reference semantics first)

Status: **Proposed**.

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
- **Interpreter executes ICIR from day one.** Deferred as an open
  question (ADR-0004): executing Typed HIR first is simpler; ICIR
  execution maximizes shared code. Either way, HIR/ICIR equivalence is
  corpus-tested.

## Decision (proposed)

Build the **reference interpreter first** and keep it permanently as:
(a) the semantic oracle every backend must match on the conformance
corpus, and (b) the bounded execution engine behind agent-facing runs
(finite steps/depth/input/output, captured I/O). Native compilation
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

- Interpreter executes HIR or ICIR (see above).
- Step accounting: what exactly counts as one step (statements? calls?
  operations?), for limit reporting stability.
- Whether the interpreter surface becomes a supported user-facing mode
  ("run without compiling") or remains an internal/agent tool.
- Performance expectations, if any, for interpreter startup on tiny
  programs (agent round-trips).
