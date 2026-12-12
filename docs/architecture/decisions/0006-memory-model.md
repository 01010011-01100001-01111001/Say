# ADR-0006: Memory model (value semantics, binding mutability, host-managed allocation)

Status: **Proposed**. Full specification:
`docs/architecture/type-system.md`.

## Context

Systems-language expectations invite ownership/borrowing designs, but
SAY v0.1's surface is tiny: three value types, immutable text, no
pointers, no collections. The memory model must be honest about what such
a surface allows us to promise — and what it does not (type-system §9).

## Problem

Choose v0.1 value/mutation/allocation semantics that are simple,
implementable in the interpreter now, and replaceable in a native backend
later, without implying guarantees we cannot yet enforce.

## Considered alternatives

- **Rust-style ownership/borrowing now.** Rejected for v0.1: with no
  references in the language there is nothing for a borrow checker to
  check; imposing ownership syntax would be ceremony without payoff.
  Revisit only if references/collections arrive.
- **Manual memory management (malloc/free exposed in language).**
  Rejected outright: incompatible with agent-constructed programs and
  with the safety argument.
- **Tracing garbage collection from the start.** Deferred: correct but
  out of proportion for a reference interpreter; the arena gets us
  leak-free bounded runs far more simply.
- **Value semantics + binding-only mutability + host-managed allocation
  (arena first).**

## Decision (proposed)

Adopt value semantics with no user-visible ownership: text is immutable,
passes/returns are logical copies (implementations may share immutable
storage), `mutable` binds reassignable slots rather than mutable objects,
and allocation is host-managed — per-execution arena in the reference
interpreter, with native strategy decided later (type-system §6).
No memory-safety claim beyond the conditional argument of type-system §9.

## Consequences

- Interpreter cleanup is trivially correct on all exit paths; agent runs
  cannot leak across executions.
- Arena growth on text-heavy loops is a known, documented limitation
  (§6.2), mitigated by allocation limits rather than solved.
- A future native backend inherits explicit obligations: preserve value
  semantics, free on error paths, enforce call-depth limits.
- Adding references or mutable collections later is a redesign of this
  ADR, not an extension — by design.

## Unresolved questions

- Native allocation strategy and its benchmark criteria (type-system §6.3).
- Whether `integer` stays synonymous with i64 if width-specific types are
  added (type-system §2.1).
- Text operations beyond concatenation and their copying costs.
- Allocation-limit values and error kinds (type-system §10).
