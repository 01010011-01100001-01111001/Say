# G4 Backend Decision Record — Native Compilation Strategy for M5

Status: **Accepted on merge** (drafted on `docs/m3-gates` follow-up
branch `docs/g4-decision`). This record closes gate G4 (AUD-14) for
M5 entry and amends ADR-0002 from *Deferred* to *Accepted* for
Strategy A. The backend itself remains experimental until M5
acceptance (differential corpus) passes.

Context at decision time: M1–M4 are merged — frontend, Typed HIR,
reference interpreter with exact resource accounting, Agent IR, and
the ICIR lowering + structural verifier (PRs #6–#14, #21). The
interpreter is the semantic oracle every backend must match
(type-system §8.5); ADR-0002's provisional Strategy A is now decided
against its alternatives with that stable base in place.

## Alternatives considered

| Criterion | A. Generate Zig source, invoke pinned Zig | B. Generate LLVM IR directly | C. Generate C source (`zig cc`) / custom VM |
|---|---|---|---|
| Cost to first native binary | Lowest: emitter + Zig runtime helpers; one pinned toolchain already required by the project | Highest: LLVM IR correctness, ABI/linking, debug info | Medium: emitter is simple, but text/memory runtime is hand-built C |
| Safety | Zig memory safety for helpers; explicit overflow builtins; no UB surface in generated code when helpers avoid unsafe blocks | LLVM IR has no memory safety; all burden on emitter | Manual malloc/free and string handling forever; signed-overflow and buffer bugs are silent UB unless every helper is engineered against them |
| Optimization control | Zig optimizer on generated code; limited visibility | Full control, self-built | C compiler optimizer; opaque |
| Portability | Any Zig 0.17.1 target incl. experiment-friendly ones | LLVM target/version matrix | Very portable source; `zig cc` coupling similar to A |
| Maintenance | Tracks the one pinned Zig version | Tracks LLVM churn; large test surface | Permanent C string/memory safety burden |
| Evidence available now | Interpreter corpus + ICIR verifier to test against; deterministic snapshot testing of emitted Zig is straightforward | None in-tree | An experimental C11 prototype exists on an unmerged fork branch (PR #5). It proves C emission is *feasible*, but it predates the spec frontend/HIR/ICIR (different dialect), its differential test never successfully ran (CI red at its spawn step), and it specifies none of the G4 safety items below. It is evidence of possibility, not of safety or maintainability. |

**Decision: Strategy A — generated Zig source compiled with the pinned
Zig 0.17.1 — is adopted for the first native backend (M5).** Strategy B
remains rejected on cost. Strategy C is rejected for the first backend
on safety/maintenance grounds; it may be revisited only via a new ADR
superseding this one, with differential-corpus evidence on the current
pipeline (trigger criteria: generated-Zig compile latency or
capability demonstrably blocks measured goals at M8 benchmarks).

## Generated-code structure (resolves ADR-0002 open question 1)

- **One generated `.zig` file per program**, containing the emitted
  functions plus the runtime helpers as private declarations in the
  same file (no separate runtime module files in v0.1). The file is
  an internal artifact: never a user interface, never hand-edited.
- **Control flow:** each SAY function emits as a Zig function running
  an explicit state-machine dispatch loop (`while (true) { switch
  (state) { ... } }`), one case per ICIR block, because Zig has no
  `goto`. Deterministic by construction: emission order is ICIR
  order, with no timestamps, paths, or hash-iteration anywhere.
- **Values:** scalars as Zig `i64`/`bool`, text as `[]const u8`.

## Identifier mangling (G4 requirement)

User identifiers are **never** emitted as Zig identifiers — not even
in comments. Generated names are purely position-based:

- Functions: `sayFn<index>`; registers/locals: `r<id>`; state
  variables and helpers use the reserved `sayRt` prefix namespace.
- This closes three hazards at once: collisions with Zig keywords
  (e.g. a SAY function named `test` or `error`), collisions with
  helper names, and any injection through identifier text (SAY
  identifiers are an ASCII subset, but the emitter does not rely on
  that).

## Checked helpers in all optimization modes (G4 requirement)

Generated code must not depend on Zig safety-checked arithmetic
(`ReleaseFast` disables overflow checks). Every trapping operation
goes through a runtime helper using explicit builtins:

- `@addWithOverflow` / `@subWithOverflow` / `@mulWithOverflow` →
  `IntegerOverflow` trap on overflow.
- Division/modulo: zero-divisor guard first (`DivisionByZero`), then
  the `INT64_MIN / -1` guard (`IntegerOverflow` for `/`; result `0`
  for `%` per AUD-04), then `@divTrunc`/`@rem`.
- Unary negation: `INT64_MIN` guard before negating.
- Trap propagation is by Zig `error` return to a single `main`
  handler that prints the spec kind name to stderr (see exit
  contract below) — never by panic.

M5 acceptance includes building generated code at both `Debug` and
`ReleaseFast` and running the differential corpus on both.

## Sandboxed compiler invocation (G4 requirement)

The backend is a library operation (permission Level 2 in the G3
contract — not offered by M3, gated here). Invocation rules:

- **Argv only, no shell:** `zig build-exe <generated.zig> -femit-bin=<out>`
  (plus the optimization mode), spawned directly with an argument
  vector. SAY programs cannot influence argv: they have no file or
  process access in the language, and generated identifiers are
  position-based (above), so there is no injection path from program
  text into the invocation or the generated source.
- **Workspace isolation:** generated source is written into a fresh
  host-created workspace directory; the compiler runs with that as
  cwd, `HOME` pointed inside it, and only an allowlist environment
  (`PATH` plus `ZIG_GLOBAL_CACHE_DIR`/`ZIG_LOCAL_CACHE_DIR` inside
  the workspace). No inherited secrets, no network requirement.
- **Resource bounds:** wall-clock timeout (default 120 s, host-
  configurable) with process-group kill on expiry; captured
  stdout/stderr capped (1 MiB, truncated); artifact produced inside
  the workspace and renamed atomically to the caller's destination
  only on compiler success.
- **Cleanup:** the workspace is removed on success and failure,
  unless the caller explicitly requests keeping the generated source
  (snapshot tests). This mirrors the atomic-rename pattern proven
  in the PR #5 prototype, without adopting its backend.
- OS-level sandboxing (seccomp/landlock/containers) is hardening
  work for M7; the v0.1 boundary is: emitter-produced source only,
  argv-vector spawn, allowlisted environment, capped/timeboxed
  compiler process, workspace confinement.

## Call-depth and logical-limit enforcement (G4 requirement)

Logical *accounting* is already normative (§8); this decision covers
physical enforcement parity in generated code:

- **Step charges:** ICIR currently carries no step-charge annotations,
  and statement-level charges have no instruction to attach to. M5's
  first slice therefore extends ICIR with explicit charge
  instructions (`charge_steps`) emitted by the lowering at exactly
  the §8.1 points (statement entry, expression-node pre-order, loop
  iterations, invocation), and the verifier is updated to account for
  them. The emitter turns each into a counter check in generated
  code. This keeps one mechanical mapping from the interpreter's
  accounting instead of a second, divergent interpretation.
- **Call depth:** a runtime counter incremented at each call
  instruction (after its invocation step charge, §8.3) and decremented
  on return; exceeding the configured limit traps as
  `limit_exceeded(call_depth)` before the callee body runs. Tail
  calls count (no TCO), matching the logical model. With the default
  profile (1024), generated frames are shallow and the OS stack is
  not the limiter; raising the limit beyond tested stack depth is a
  documented host responsibility.
- **Input/text/output bytes:** runtime helper counters check the
  whole-line input measurement before consumption, text lengths
  (overflow-checked) before allocation, and whole-`say` rendered
  output before writing — same points as the interpreter (§8.3).

## Memory strategy (resolves the §6.3 deferral for the backend)

Per-process arena (`std.heap.ArenaAllocator` over the system
allocator), created in generated `main` and released via `defer` on
**every** exit path (completion, stop, trap, limit) — satisfying
§6.3's requirement to free on error paths, not leak until exit.
Physical allocation failure inside a text charge that passed its
logical check is reported as `limit_exceeded(text_bytes)` (the §8
rule for allocation failure inside accounting); other allocation
failure is `OutputFailure`. Alternatives (refcounting, tracing GC)
remain open only if benchmarks at M8 demonstrate arena growth is a
real problem for v0.1-scale programs.

## Interim exit contract for generated executables

Resolving ADR-0002's open question for M5 (the M7 CLI may remap):

| Exit | Meaning | stderr |
|---|---|---|
| 0 | Completed or `stop` | — |
| 3 | Runtime trap | exact spec kind name + `\n` (e.g. `IntegerOverflow`) |
| 4 | Limit exceeded | exact limit kind name + `\n` (e.g. `call_depth`) |
| other | Backend/host failure (compiler error, I/O failure) | not part of the contract; the differential harness treats it as failure |

Generated programs take no arguments; stdin/stdout are the only I/O.

## Consequences and revisit triggers

- M5 implementation is now ungated in design terms: emitter +
  runtime helpers + sandboxed invocation + differential harness
  (entire corpus, Debug and ReleaseFast), with compile-time measured
  and reported (budget gate is G5/M6, issue #17).
- Compile latency of the extra `zig build-exe` step is accepted for
  v0.1-scale programs.
- Revisit (new ADR superseding this one) if: M8 benchmarks show
  generated-Zig compile time dominates end-to-end costs on target
  workloads, the pinned-Zig coupling becomes a maintenance blocker,
  or a C/LLVM backend demonstrates equivalent differential results
  with lower total cost. PR #5's prototype may be re-evaluated as
  evidence under that future decision; it is not merged.

## Closure checklist

- [x] Backend strategy decided (A), alternatives evaluated (above).
- [x] Mangling/reserved-name mapping specified.
- [x] Checked-helper rules for all optimization modes specified.
- [x] Sandboxed invocation specified (argv, workspace, env allowlist,
  timeout, caps, atomic artifact, cleanup).
- [x] Call-depth and limit enforcement strategy specified (charge
  instructions in ICIR, runtime counters, arena memory).
- [x] Generated-code structure, exit contract, and revisit triggers
  recorded; ADR-0002 amended to Accepted.
