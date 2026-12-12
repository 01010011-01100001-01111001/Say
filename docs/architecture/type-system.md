# SAY Type System and Memory Model v0.1

Status: **M0 decision baseline** for the reference-interpreter scope (see
`audit-resolution-m0.md`). It assumes the language surface of
`docs/language/core-v0.1.md`. Native-backend memory strategy remains
deferred to the M5 gate (ADR-0006).

The key words **MUST**, **MUST NOT**, **SHOULD**, and **MAY** are normative
within this proposal.

## 1. Design goals and honest limits

- Simple, predictable value semantics that a small reference interpreter can
  implement exactly.
- No user-visible pointers, references, or manual memory management in v0.1.
- Deterministic behavior independent of how an implementation chooses to
  store values internally.
- Explicit statements about what is **not** guaranteed. In particular, this
  design does not promise memory safety, bounded memory, or termination for
  arbitrary programs; §9 states precisely what follow from the rules here
  and what still depends on implementation discipline.

## 2. Primitive types

### 2.1 `integer` — signed 64-bit

`integer` is a signed 64-bit two's-complement value in the range
−9,223,372,036,854,775,808 to 9,223,372,036,854,775,807.

Alternatives considered:

| Candidate | Assessment |
|---|---|
| Signed 32-bit | Simple and matches many small systems, but restricts programs and makes overflow far more common. Rejected for v0.1. |
| Signed 64-bit | Matches mainstream native targets, the Zig host implementation, and JSON-string encoding in the Agent IR. **Adopted for v0.1.** |
| Arbitrary precision | Avoids overflow questions but complicates the reference interpreter, native code generation, memory bounds, and Agent IR numbers. Deferred; adding a separate big-integer type later remains possible. |
| Multiple widths (`i8`, `i32`, …) now | Rejected for v0.1: more surface, more conversion rules. Whether `integer` later gains width-specific siblings (with `integer` staying 64-bit) is an open question (ADR-0006). |

Rules:

- Integer literals are range-checked at compile time (core spec §3.2).
- All arithmetic is checked: overflow is `IntegerOverflow`, never wrapping.
- Division truncates toward zero; modulo follows the dividend's sign.
- Boundary cases are normative (core spec §7.2, resolves AUD-04):
  `INT64_MIN / -1` and unary `-INT64_MIN` trap with `IntegerOverflow`;
  `INT64_MIN % -1` is **`0`** by explicit special case — the overflowing
  quotient is never materialized. Addition, subtraction, and multiplication
  trap exactly when the mathematical result leaves the signed 64-bit range.
- There are no implicit conversions between integer widths — there is
  only one width in v0.1.

### 2.2 `boolean`

Exactly two values, `true` and `false`. Logic operators are `and`, `or`,
`not`. Boolean equality and inequality are defined; boolean ordering is not.
Conditions require real booleans — there is no truthiness.

### 2.3 `text` — immutable UTF-8

A `text` value is an immutable sequence of Unicode scalar values encoded as
valid UTF-8. Equality is exact scalar-sequence equality; ordering is by
scalar value (equivalently, by UTF-8 bytes). No Unicode normalization is
performed.

v0.1 operations on text are only: literals, concatenation (`+`), equality,
ordering comparisons, `say`, and `read text`. Length, indexing, slicing,
and search are explicitly deferred. When they arrive, the unit of length
(bytes vs. scalar values vs. grapheme clusters) must be decided first.

### 2.4 Unit (internal only)

A function definition without a `returning` clause has internal result type
*unit*. Unit is not writable by users, has no literal, cannot be stored in a
variable, printed, or compared. It exists so the type checker can reject
using a procedure's "value" in an expression. The Agent IR names this type
`"unit"` (§4 of `docs/agent-ir/design-v0.1.md`).

### 2.5 Future collection types

Collections (lists, maps, sets) are **not** part of v0.1. For the record,
the eventual design must answer, before any syntax is accepted:

1. Are elements immutable values, mutable cells, or owned containers?
2. What equality, ordering, and iteration semantics apply?
3. How do collections interact with function arguments (copy-on-write,
   sharing, or ownership transfer)?
4. What are the per-element resource limits?

None of these questions is answered by this document, deliberately.

## 3. Typing rules

### 3.1 General principles

- Checking is static, whole-program, and exact. No implicit conversions.
- Every expression has exactly one type; every binding has one immutable
  declared/inferred type for its whole scope.
- A mismatch is a compile-time diagnostic; a program with diagnostics does
  not execute.

### 3.2 Operators

| Construct | Operand types | Result |
|---|---|---|
| `a + b` | `integer`, `integer` | `integer` (checked) |
| `a + b` | `text`, `text` | `text` (new value) |
| `a - b`, `a * b`, `a / b`, `a % b` | `integer`, `integer` | `integer` (checked; `/`, `%` by zero is runtime error) |
| `-a` | `integer` | `integer` (checked) |
| `a is equal to b`, `a is not equal to b` | both `integer`, both `boolean`, or both `text` | `boolean` |
| ordering comparisons | both `integer` or both `text` | `boolean` |
| `a and b`, `a or b` | `boolean`, `boolean` | `boolean` (short-circuit) |
| `not a` | `boolean` | `boolean` |

### 3.3 Bindings, assignments, calls

- `let`/`mutable` without annotation: type is the initializer's type.
  With `as type`: initializer type MUST equal `type`.
- `set`: value type MUST equal the binding's type; target MUST be a visible
  mutable binding.
- Calls: argument count and each argument type MUST match the parameter
  types exactly; the call's type is the declared result type (or unit).
- `if`/`while`: condition MUST be `boolean`. `repeat`: count MUST be
  `integer`.
- `say`: operand MUST NOT be unit.
- `return`: operand type MUST equal the enclosing function's result type.

### 3.4 Function signatures and recursion

All top-level function signatures are collected before any body is checked,
so recursion and mutual recursion type-check. Because parameter types and
result types are written explicitly in v0.1 syntax, checking a body never
needs to guess a signature from a recursive call. If type inference for
signatures is ever proposed, its interaction with recursion must be
specified first; v0.1 does not infer signatures.

## 4. Mutability model

Mutability in SAY is a property of a **binding**, not of a value.

- `let` bindings and parameters are immutable: they cannot be targets of
  `set`. They are not "constant-folded away"; the restriction is on
  reassignment only.
- `mutable` bindings may be reassigned with `set` to a value of the same
  type. Reassignment replaces the binding's value; it never mutates a
  `text` value in place (text values are immutable, §2.3).
- Shadowing creates a new binding; it does not modify the shadowed one.
- There is no way to obtain a reference to a binding, so there is no aliasing
  of variables in v0.1. Two variables can never be observed to change
  together.

Immutability here gives a modest, precise guarantee: within its scope, a
`let` binding's value never changes. It is not a thread-safety or
const-correctness claim beyond that.

## 5. Ownership, borrowing, and value semantics

SAY v0.1 has **no user-visible ownership or borrowing rules**. There are no
pointers, references, lifetimes, moves, or borrow annotations in the syntax,
type system, or Agent IR.

Instead, the language defines **value semantics**:

- Assigning, passing, or returning a value produces a logically independent
  copy. For `integer` and `boolean` that copy is trivial. For `text`, the
  callee sees the same immutable scalar sequence; whether an implementation
  copies the bytes, shares them read-only, or interns them is unobservable
  and therefore left to the implementation.
- A function may return a text value built from its parameters or locals.
  Semantically the caller owns an independent value afterwards; an
  implementation that stores text on a callee frame MUST ensure the value
  remains valid for the caller (by copying, promoting the allocation, or
  equivalent). This is an implementation obligation, not a user rule.
- Because text is immutable and there are no references, dangling-reference
  and use-after-free states are not expressible in the language. This is a
  consequence of having no pointers at all — not of a borrow checker. If
  references are ever added, this section must be redesigned, not extended
  casually.

## 6. Allocation strategy

### 6.1 What allocates

- Integer and boolean values: no heap allocation required conceptually.
- Text literals: compile-time constants; stored wherever the host stores
  program constants.
- Text concatenation: allocates a new text value.
- `read text`: allocates a new text value from input bytes.
- Function calls: an interpreter uses host frames; a native backend uses
  native frames. Neither is specified by the language.

Only concatenation and input can grow memory during execution. Loops that
concatenate text every iteration therefore consume memory proportional to
total produced text unless an implementation reclaims dead values.

### 6.2 Reference interpreter (initial requirement)

The reference interpreter:

- MUST execute with host-managed memory;
- SHOULD use a per-execution arena so that all text allocated during one run
  is released together on completion or error (no leaks between runs, simple
  cleanup on every exit path);
- MUST enforce configurable limits on steps, call depth, input bytes, and
  total *logically allocated* text bytes (§8) — logical accounting is
  independent of whether this arena shares or copies text physically;
- MAY share immutable literal text; MUST NOT mutate shared text;
- MUST NOT let SAY recursion depth translate into unbounded host-stack
  recursion: the evaluator either uses explicit frames or enforces a
  measured safe depth, and the configured call-depth limit must be
  reachable and testable without crashing the host process (AUD-15).

Known limitation, stated plainly: an arena never frees individual values, so
a long-running or heavily concatenating program can grow memory without
bound until a limit stops it. That is acceptable for a bounded reference
interpreter; it is not a production memory strategy.

### 6.3 Future native backend

A generated native executable (see ADR-0002) will need runtime support for
concatenation and line input equivalent to §6.2. The leading candidate is a
per-process arena freed at exit and on error paths, with explicit cleanup —
but this is **not decided** here. Alternatives (reference counting, a small
tracing collector, copying-on-return with scoped buffers) remain open and
must be evaluated with benchmarks. What is decided: the backend must
preserve value semantics (§5) and must free memory on runtime-error paths,
not merely leak until exit, if it is ever used beyond short-lived CLI
programs.

### 6.4 Stack vs. heap

- Scalars and frames are conceptually stack-like; text payloads are
  heap/arena-like. Users cannot observe this split.
- Recursion depth is bounded by host limits (§8), which the interpreter
  enforces as a `limit_exceeded` result (call-depth limit) rather than
  crashing. A native
  backend MUST NOT silently overflow the machine stack for depths the
  reference semantics claims are legal; how it enforces equivalent limits is
  a backend design obligation recorded in ADR-0002.

## 7. Temporary values and cleanup

- Expression temporaries (for example the result of `+` feeding a `say`) have
  no observable lifetime; implementations may reuse buffers freely.
- There are no destructors, finalizers, `defer`/`finally`-style hooks, or
  user-visible cleanup actions in v0.1, because the language exposes no
  resources beyond text, input, and output.
- On a runtime error, implementation-internal resources (arena, buffers,
  frames) MUST be released by the host/interpreter. Output already emitted
  and input already consumed are not rolled back (core spec §10).
- There are no exceptions to catch; runtime errors terminate the program.
  Structured error handling, if ever added, changes this section.

## 8. Resource limits

Limit *values* are host configuration. Limit *accounting* below is
normative logical semantics (resolves AUD-09): given identical limit
values, every conforming bounded execution MUST produce the same
`limit_exceeded` kind at the same logical point, regardless of physical
implementation. `limit_exceeded` is a host execution status distinct from
language runtime errors (core spec §12.3), carrying a `limit_kind` of
`steps`, `call_depth`, `input_bytes`, `text_bytes`, or `output_bytes`.
A limit is exceeded only when a charge would make a counter **greater
than** its limit; reaching a limit exactly is allowed. Every charge is
checked *before* the event it pays for takes its observable effect, so an
exhausted budget prevents that event (no input consumed, no output
written, no call entered) — except that operands of an expression have
already been evaluated when its own result-level charges (text
allocation, output) are checked, per the ordering below.

### 8.1 Logical steps

One step is charged for each of:

- **Each statement execution**, charged when the statement begins:
  `let`, `mutable`, `set`, `say`, `expression_statement`, `return`,
  `stop`, `break`, `continue`, `if`, `while`, `repeat` (control
  statements charge once on entry).
- **Each expression node evaluated**, charged in pre-order — an operator
  node is charged before its operands: literals, variables, `binary`,
  `unary`, `read_text`, and `call` each cost 1. Parentheses cost 0.
  Short-circuited operands are not evaluated and not charged.
- **Each loop iteration**, charged once before the iteration’s body:
  for `while`, after a condition check that returned `true` (the final
  `false` check charges only its condition nodes); for `repeat`, once per
  executed iteration (zero iterations charge none).
- **Each function invocation**, charged once after the call node and its
  argument nodes, before the callee body runs. This charge is checked
  before the call-depth check.
- `while` conditions are charged as expression nodes on *every* check,
  including the final failing check. The `repeat` count expression is
  charged once; the count is not re-evaluated. Function definitions cost
  0. Program start/end cost 0.

Call depth is the number of active user-function activations (entry code
is depth 0); every activation counts, including tail-position calls — a
tail call is not free in the logical model.

### 8.2 Input, text, and output bytes

- **Input bytes** count every physical byte of each consumed line,
  including its terminator (`\n`, or `\r\n` counting both bytes); a final
  unterminated line counts all its bytes, and EOF with no bytes counts 0.
  The whole next line is measured *before* consumption: if it would exceed
  the `input_bytes` budget, the result is `limit_exceeded`
  (`input_bytes`) and nothing is consumed, decoded, or allocated.
- **Text bytes** count logical allocation: each `read text` result and
  each concatenation result charges its UTF-8 byte length exactly once,
  at production, whether the value is kept, discarded, shared, or copied
  physically. Literals, variable references, assignments, arguments, and
  returns charge 0. A result that would exceed the `text_bytes` budget
  stops with `limit_exceeded` (`text_bytes`) before the value is bound,
  returned, or printed. Lengths are computed with overflow-checked
  arithmetic before any allocation is attempted.
- **Output bytes** count, per `say`, the rendered value’s bytes plus 1
  for the newline. In captured mode the whole rendered output is checked
  before writing: exceeding `output_bytes` writes nothing for that `say`.
  In streaming mode with no output limit, a write failure is the runtime
  error `OutputFailure`; bytes already accepted by the host are not
  retracted.

### 8.3 Simultaneous violations

Charges happen at distinct logical points, which fixes precedence:

1. Step charges (pre-order) precede the effects they pay for.
2. At a call: invocation-step charge, then call-depth check.
3. At `read text`: step charge → input-budget check → consumption →
   UTF-8 validation (`InvalidInputEncoding`) → text-budget check.
4. At concatenation: operator charge → operands → text-budget check.
5. At `say`: statement charge → value nodes → output-budget check → write.
6. `repeat`: statement charge → count nodes (and their internal charges)
   → `NegativeRepeatCount` check → per-iteration charges.
7. Arithmetic traps (`IntegerOverflow`, `DivisionByZero`) fire after the
   operator charge and operand evaluation, i.e. after any step/text
   charges those operands incurred.

### 8.4 Worked examples (boundary cases)

| Program | Steps | Input bytes | Text bytes | Output bytes |
|---|---:|---:|---:|---:|
| `say "Hello, World!"` | 2 (say + literal) | 0 | 0 | 14 |
| `mutable count be 40` / `set count to count + 2` / `say count` | 8 | 0 | 0 | 3 |
| `mutable count be 0`, `repeat 3 times: set count to count + 1`, `say count` | 21 | 0 | 0 | 2 |
| `let name be read text` / `say "Hello, " + name + "!"` with input `Ada\n` | 8 | 4 | 24 (3 read + 10 + 11 concatenations) | 12 |
| `while`-with-`break` example (core §13.5) | 42 | 0 | 0 | 2 |

Boundary behavior: with `text_bytes` limit 23 the last-but-one example
stops with `limit_exceeded` (`text_bytes`) at the outer concatenation
(3 + 10 + 11 = 24 > 23), after consuming input and producing no output;
with limit 24 it completes. With a `steps` limit of 7 it stops before the
final `say` completes charging. These are conformance fixtures (RES-* in
`docs/architecture/lexer-parser-test-vectors.md`).

### 8.5 What must and must not match across backends

Must match, given identical limit values: all outputs, input consumption,
runtime-error kinds and locations, limit kinds and stopping points, and
termination status. Must **not** be claimed to match: physical memory
bytes, host stack usage, wall-clock time, or usage counters beyond the
logical model. A native CLI that applies no limits makes accounting
unobservable; a limit-enforcing native binary MUST use this logical model
for its limit decisions (physical enforcement strategy is an M5 gate,
ADR-0002).

## 9. What is and is not guaranteed

Given conforming implementations of the checker and runtime rules above:

- A SAY v0.1 program cannot observe invalid memory, dangling references, or
  aliasing surprises, because the language has no pointers and text is
  immutable. This holds **only if** the Zig implementation itself avoids
  unsafe operations on user-controlled data (for example, no unchecked
  casting of input bytes or length arithmetic on text buffers). Zig makes
  such mistakes possible to write; the discipline is ours, enforced by
  fuzz/property testing of the lexer, parser, and JSON validator from
  their first milestones (M1/M3), not deferred to hardening (AUD-15).
- Integer overflow and division by zero are always detected, never silent.
- Input is always validated as UTF-8 before it becomes a `text` value.

Not guaranteed:

- Termination (`while` and recursion can diverge).
- Bounded memory for arbitrary programs (arena growth, §6.2).
- Any performance property. Performance claims require benchmarks against
  stated baselines (see ADR-0002 and ADR-0007).
- Formal memory safety. There is no proof; there is an argument from a
  small, pointer-free surface plus implementation discipline and tests.

Any future feature that introduces references, mutable text, collections
with identity, or raw memory invalidates the first bullet until this
document is revised.

## 10. Open questions

1. Numeric defaults for every limit in §8, and who may raise them
   (profile values are proposed in the Agent IR design §10; to be
   confirmed at M2). The *accounting model* itself is settled by §8.
2. Native memory strategy (§6.3) and its benchmarking criteria (M5 gate).
3. Whether `text` gains length/indexing, in which unit, and with what
   allocation/copying semantics.
4. Collection types (§2.5) and their ownership/equality rules.
5. Whether immutable-by-default bindings should also support *compile-time
   constants* usable in positions requiring literal values (there is no such
   notion in v0.1).
