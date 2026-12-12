# ADR-0006: Memory model (value semantics, binding mutability, host-managed allocation)

Status: **Amended — accepted for the reference interpreter** (M0).
Value semantics, binding mutability, per-execution arena, and logical
resource accounting are accepted for v0.1/M2. Native allocation strategy
remains deferred to the M5 gate. Full specification:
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

## Decision (amended, accepted for v0.1 interpreter scope)

Adopt value semantics with no user-visible ownership: text is immutable,
passes/returns are logical copies (implementations may share immutable
storage physically), `mutable` binds reassignable slots rather than
mutable objects, and allocation is host-managed — per-execution arena in
the reference interpreter. *Logical* allocation accounting (type-system
§8.2) is normative and independent of physical sharing/copying; physical
memory use is never claimed identical across backends. Native allocation
strategy remains deferred to M5 (G4). No memory-safety claim beyond the
conditional argument of type-system §9.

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
  (Assigned: M5 gate G4.)
- Whether `integer` stays synonymous with i64 if width-specific types are
  added (type-system §2.1). (Assigned: post-v0.1 proposal.)
- Text operations beyond concatenation and their copying costs.
  (Assigned: post-v0.1 proposal; core spec §14.)
- Allocation-limit numeric values (accounting model settled at M0,
  type-system §8). (Assigned: confirm profile at M2.)
