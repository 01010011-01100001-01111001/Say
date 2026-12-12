# ADR-0001: Implement the SAY compiler in Zig

Status: **Accepted** (pre-existing project direction, confirmed unchanged
at M0). Toolchain pin: Zig **0.17.1**.

## Context

SAY needs a compiler implementation language for a lightweight,
agent-native systems programming language targeting efficient native
executables, with a versioned public Agent IR and verified optimization.

## Problem

Choose the implementation language for the compiler itself — frontend,
semantic analysis, IRs, verifier, optimizer, backends, and the reference
interpreter.

## Considered alternatives

- **C/C++**: maximal control and portability, but memory-unsafe
  implementation language for a compiler that must parse untrusted text
  (agent-supplied documents included); slow to write correct string/graph
  code safely.
- **Rust**: strong safety story, but a second toolchain and idiom to
  learn alongside target semantics; borrow-checker friction for graph
  rewriting workloads.
- **Go**: productive and safe, but weaker low-level control and no path
  to leveraging the same toolchain for the first native backend.
- **Zig**: C-like control with safety checks, an integrated build system
  and package manager, a standard library suitable for parsers and
  runtimes, and the ability for the first native backend to generate Zig
  source (ADR-0002). Pre-release language: API churn is real.

## Decision

Implement the SAY compiler in **Zig**, pinned to **0.17.1** for the
bootstrap and initial milestones (see `mise.toml`, `build.zig.zon`, and CI
in the bootstrap change). No nightly/development builds.

## Consequences

- One toolchain serves compiler, tests, and (planned) native backend
  code generation.
- The team accepts pre-1.0 Zig API churn as a managed cost: version bumps
  are deliberate, tested events.
- Zig implementation code that touches untrusted input MUST avoid unsafe
  operations that could turn malformed input into memory unsafety (see
  type-system §9).
- Performance is **not** claimed by this decision. Any speed claim
  requires benchmarks against named baselines (ADR-0002, ADR-0007).

## Unresolved questions

- Supported host/target platform matrix for the compiler itself.
  (Assigned: confirm at M5 when the native backend defines targets;
  revisit at M7.)
- Zig upgrade policy: cadence, and how generated-code backends are
  revalidated after an upgrade. (Assigned: M5 gate G4 / M7 hardening.)
