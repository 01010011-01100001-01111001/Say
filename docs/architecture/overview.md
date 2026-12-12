# SAY Compiler Architecture Overview v0.1

Status: **Proposed architecture**. Except for the pre-existing project
direction "the SAY compiler is implemented in Zig with the pinned 0.17.1
toolchain," the design in this document is a proposal for review, not an
approved or frozen architecture. Architecture Decision Records (ADRs) in
`docs/architecture/decisions/` record the status of each major choice.

Repository state note: this proposal was drafted on the
`docs/architecture-v0.1` branch, which is based on `main` at the initial
commit (README and LICENSE only). The Zig project bootstrap exists as a
separate, unmerged pull request on the organization repository. References
to `build.zig`, `src/`, and the local `say` executable describe that
bootstrap once merged, not files present on this documentation branch.

## 1. Architectural principles

1. **One semantics, two front doors.** Human-written SAY source and the
   public Agent IR are different inputs that MUST converge to the same
   typed representation and therefore to identical semantics, diagnostics
   rules, and execution behavior.
2. **The reference interpreter is the semantic oracle.** Until a native
   backend demonstrably matches it on the conformance corpus, the
   interpreter defines what programs mean (ADR-0005).
3. **Verification before optimization.** No optimization runs on a graph
   that has not been verified, and optimized output is re-verified.
   Optimizers may only apply transforms whose correctness argument is
   stated and checkable (ADR-0007).
4. **No AI at runtime.** Agents may construct or inspect programs through
   the Agent IR, but executing a SAY program never calls an LLM or any
   external AI service.
5. **Determinism.** Given the same input (source bytes or Agent IR
   document, input lines, and host limits), every stage produces the same
   output, including diagnostic ordering. Iteration over hash maps MUST NOT
   leak into any observable output.
6. **No performance claims without benchmarks.** Using Zig does not by
   itself guarantee faster programs. Any future performance claim MUST
   name its baseline and workload.

## 2. Pipeline

```text
HUMAN FLOW
  source bytes
      │  Lexer
      ▼
    tokens ──► Parser ──► AST (untyped, spanned)
                              │
AGENT FLOW                        │  Semantic analysis
  Agent IR (JSON)                 ▼
      │  Validator            Typed HIR (structured, typed, resolved)
      └──────────┬──────────────────┘
                 ▼
        Lowering to Internal Compiler IR (CFG of operations)
                 │
                 ▼
        Verifier ──fail──► diagnostics, stop
                 │ pass
                 ▼
        Intent Graph (derived analysis view)
                 │
                 ▼
        Optimization planning / transforms (initially identity)
                 │
                 ▼
        Verifier again ──fail──► internal error (must not happen)
                 │
                 ▼
        Backend: reference interpreter  |  native (generated Zig, later)
                 │
                 ▼
        Execution result + diagnostics / optimization report
```

The sole convergence point is **Typed HIR**. Both front doors produce it;
everything downstream is shared. The Agent IR is exported from Typed HIR
for inspection; it is never required to mirror the internal graph
(`docs/agent-ir/design-v0.1.md`).

## 3. Component contracts

| Component | Input | Output | Errors / notes |
|---|---|---|---|
| Lexer | Source bytes + source id | Token stream with spans, indentation (INDENT/DEDENT/NEWLINE) | Invalid UTF-8, bad literals/escapes, tabs in indentation. No semantics. |
| Parser | Token stream | AST | Syntax errors only. Multi-word phrases are normalized to operator enums here. |
| Semantic analysis | AST + all function signatures | Typed HIR | Name resolution, scope/mutability, exact type checking, return completeness, loop context (§11 of core spec). Produces diagnostics; on any error diagnostic there is no HIR. |
| Agent IR validator | JSON document (bytes) | Typed HIR — or diagnostics | Schema, limits, reference, type, scope, and construct rules identical to semantic analysis, enforced on the document. See Agent IR design. |
| Lowering | Typed HIR | Internal Compiler IR (ICIR) | Structured control becomes basic blocks; expressions become operations with explicit operands. Source spans carried in a side table. |
| Verifier | ICIR (+ HIR invariants) | Pass/fail + diagnostics | Structural and semantic invariants (§6). Runs before optimization and on optimized output. |
| Intent Graph builder | Verified ICIR | Intent Graph (derived) | Index of operations with data/control/effect edges and intent annotations (§5). Rebuilt, never trusted as input. |
| Optimizer | Verified ICIR + Intent Graph | Optimized ICIR + report | Initially identity. Later only §7 transforms, each re-verified. |
| Backend | Optimized ICIR | Executable behavior | Interpreter executes ICIR directly (or HIR, see ADR-0005 note); native backend compiles ICIR (§8). |
| Runtime services | Backend calls | Checked arithmetic, text concat, line input with UTF-8 validation, output, resource accounting | Shared semantics even if implemented per-backend; conformance-tested. |
| Diagnostics | All phases | Structured diagnostic records | §9. Rendered differently for humans vs. agents; same codes. |

## 4. Frontend: lexer and parser

- The lexer is the only component that sees raw bytes. It validates UTF-8,
  checks literals and escapes, resolves indentation into block tokens, and
  attaches spans (byte offsets plus line/column) to every token.
- Keywords and multi-word operators (`is less than or equal to`, …) are
  recognized by the lexer/parser and normalized to single operator enums
  immediately; downstream phases never see phrases.
- The parser builds a plain AST mirroring the grammar in
  `docs/language/core-v0.1.md`. AST nodes carry spans but no types and no
  resolved symbols. The AST is an internal detail, not a public interface.

## 5. Typed HIR and the Intent Graph

**Typed HIR** is structured like the source — blocks, `if`/`while`/`repeat`,
functions — but with every symbol resolved to a unique binding id, every
expression annotated with its type, operators normalized, procedure calls
distinguished from value calls, and effect summaries attached to functions.
HIR is the canonical semantic form: both front doors must produce
equivalent HIR for equivalent programs, and the Agent IR exporter reads
from HIR.

**Internal Compiler IR (ICIR)** is a flat control-flow graph: basic blocks
of operations over typed values (register-like, defined before use within
the graph discipline of §6), terminated by branch/jump/call/return/stop
operations, with explicit effect annotations on operations such as
`read_text`, `write_output`, and checked arithmetic. Lowering from HIR to
ICIR is where residuals like "is this `and` short-circuiting?" become
explicit blocks.

**Intent Graph** is a *derived* analysis view over verified ICIR: one node
per operation (or per region, for control constructs), with typed edges for
data dependence, control dependence, effect ordering, and source intent
(the user's construct that produced the operation, via the span side
table). Its consumers are the verifier (effect consistency), the optimizer
(dependency-safe transform planning), optimization reports, and future
agent-facing explanations. It is always rebuildable from ICIR and is never
a persisted source of truth, never an input format, and never codegenned
directly in v0.1. This separation is deliberate: the public Agent IR is a
stable external contract, the Intent Graph is a private, disposable
analysis artifact (ADR-0004).

## 6. Verification

The verifier checks, on ICIR (and rebuilds these from HIR invariants):

1. Every value is defined exactly once before use on every path
   (dominance), and all block merges agree on types.
2. Every operation's operand types match its result type; no unit value is
   consumed as data.
3. Control flow is well-formed: block terminators are legal, loops have the
   required header/exit structure, `break`/`continue` target real loops.
4. Effect annotations are sound against function summaries: an operation
   that reads input, writes output, allocates text, or can trap
   (overflow, division by zero, negative repeat, end of input) is
   annotated as such. Resource-limit accounting is a host concern and is
   not an operation effect.
5. Function call graph summaries are consistent (fixpoint over the call
   graph, including recursion).
6. Source spans are present for every operation that can produce a
   diagnostic.

Verification failure on user input is reported as diagnostics. Verification
failure on optimizer output is an internal compiler error: it must be
impossible for a verified transform to produce it, and hitting it is a bug
to fix, not a result to ship.

## 7. Effect tracking and optimization policy

**Effects** tracked from the start: `read_input`, `write_output`,
`allocates_text`, `may_trap` (each trap kind), `may_not_terminate`
(loops and recursion), and `calls` edges. Effects are inferred, never
user-annotated in v0.1.

Optimization policy for v0.1 and the first milestones:

- The optimizer is the **identity transform**. Correctness first.
- Later, only transforms with stated correctness arguments are allowed, for
  example: constant folding of pure checked arithmetic **when the fold
  cannot trap** (a trapping fold must remain a runtime trap at the same
  observable point), elimination of pure operations with no trap and no
  effect, and branch simplification for literal conditions.
- Transforms MUST NOT remove, duplicate, or reorder `read_text`/`say`
  operations relative to each other or to trapping operations whose error
  would become observable at a different point; MUST NOT change overflow
  or division-by-zero behavior; and MUST NOT speculate a trapping operation
  onto a path where it would not have executed.
- Every applied transform is recorded in an optimization report and the
  result is re-verified (§6). "Faster" is not an argument; semantics
  preservation is.

## 8. Native compilation strategy

Three strategies were evaluated for producing native executables after the
reference interpreter exists (detail and status in ADR-0002):

| Criterion | A. Generate Zig source, invoke pinned Zig | B. Generate LLVM IR directly | C. Other backend (e.g. C source, custom bytecode) |
|---|---|---|---|
| Implementation complexity | Low–medium: emit Zig code + runtime helpers; leverage Zig's checker and optimizer | High: LLVM IR correctness, debug info, linking, platform ABI details | C: medium (C is simple to emit but unsafe for text/memory) or high for a custom VM |
| Compile time | One extra `zig build` of generated code; fine for v0.1-scale programs | Fast per program once built, but huge upfront cost | C similar to A; VM adds runtime startup instead |
| Optimization opportunities | Zig's optimizer on generated code; limited control | Full control, but we must build the optimizations ourselves | C: C compiler's; VM: interpreter-grade only |
| Portability | Anywhere Zig 0.17.1 targets, including Wasm | LLVM targets, but matrix of exact versions | C: very portable; VM: most portable |
| Maintenance | Tracks pinned Zig only; generated code is an internal detail | Tracks LLVM churn; large test surface | C string/memory safety burden forever; VM is a second interpreter to maintain |
| Cost to first native binary | Lowest | Highest by far | Medium |

**Recommendation (proposed, ADR-0002):** adopt **A** for the first native
backend, behind the same ICIR interface as the interpreter, once the
interpreter and conformance corpus are stable. Generated Zig source is an
internal artifact — never a user-facing interface and never a correctness
argument ("Zig compiled it" proves nothing about SAY semantics; the
conformance corpus does). The backend boundary MUST be drawn so B or C can
replace A without touching the frontend, HIR, or Agent IR. This is
explicitly **not** a permanent commitment.

## 9. Diagnostics, results, and reports

Every phase emits structured diagnostics:

```json
{
  "code": "SAY-TYPE-001",
  "phase": "semantic",
  "severity": "error",
  "message": "cannot assign text to integer binding 'count'",
  "span": { "source_id": "main.say", "line": 4, "column": 5,
            "end_line": 4, "end_column": 11, "byte_offset": 37,
            "byte_end": 43 },
  "operation_id": "op-0007",
  "related": []
}
```

(`operation_id` is present when the diagnostic originates from Agent IR or
lowered operations; phases and codes are stable identifiers, messages are
for humans. The concrete code catalogue is an implementation milestone,
not fixed by this document.)

Execution returns one structured result to its caller: completed, stopped,
runtime error (kind + span/operation), or resource limit — see
`docs/architecture/execution-flows.md` for how human and agent callers each
receive it. Optimization reports (transforms applied, verification status,
sizes) are separate, optional, machine-readable records; they are not part
of the Agent IR program document.

## 10. Runtime

"SAY runtime" in v0.1 means the small set of host services with language-
defined semantics, however implemented:

- checked integer arithmetic and division/modulo rules;
- text concatenation and validation;
- line input: newline stripping and UTF-8 validation with the specified
  error kinds;
- output rendering of `say`.
- resource accounting (steps, call depth, input/output bytes, text
  allocation) for bounded hosts.

The interpreter implements these directly with host I/O interfaces so tests
can supply input lines and capture output without touching the terminal.
A native backend implements the same contract via generated code plus
runtime helpers. There is no background service, daemon, or AI component
at runtime.

## 11. Determinism and scope limits of v0.1 architecture

- Single-threaded execution; no concurrency, no shared mutable global
  state between functions (functions see only parameters and locals).
- No modules: one program is one source (or one Agent IR document) plus
  its top-level function definitions.
- No separate-linking, plugins, or dynamic loading.
- Source identity (`source_id`) is caller-provided; the compiler never
  invents file-system paths for in-memory inputs.

## 12. Open questions

1. Does the interpreter execute Typed HIR directly (simpler, structured,
   arguably its own backend) or ICIR (maximally shared with the native
   backend)? ADR-0005 proposes HIR-first with ICIR after stabilization;
   the conformance corpus must pass either way.
2. Concrete diagnostic code catalogue and severity policy (warnings?).
3. Where function effect summaries live in HIR vs. ICIR after recursion
   fixpoints.
4. CLI shape: subcommands, exit-code mapping, and how (or whether) humans
   invoke Agent IR import/export.
5. Native backend: generated-code structure, runtime helper ownership, and
   how call-depth/step limits are enforced natively (ADR-0002).
