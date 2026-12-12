# SAY Compiler Architecture Overview v0.1

Status: **M0 decision baseline** (resolves AUD-01, AUD-08, AUD-10, AUD-12,
AUD-13). The HIR-first interpreter architecture and verification policy
below are the decisions recorded in the ADRs; the Agent IR schema freeze,
native backend, and optimizer remain behind their milestone gates. This
document is not a frozen architecture. ADR statuses in
`docs/architecture/decisions/` are authoritative per-decision.

Repository state: the Zig bootstrap and the initial architecture documents
have merged to `main`; the compiler itself remains unimplemented beyond
the bootstrap executable.

## 1. Architectural principles

1. **One semantics, two front doors.** Human-written SAY source and the
   public Agent IR are different inputs that MUST converge to the same
   typed representation and therefore to identical semantics, diagnostics
   rules, and execution behavior.
2. **The reference interpreter is the semantic oracle.** Until a native
   backend demonstrably matches it on the conformance corpus, the
   interpreter defines what programs mean (ADR-0005).
3. **Verification before optimization.** Once ICIR exists (M4), no
   optimization runs on a graph that has not passed *structural*
   verification, and optimized output is re-verified structurally.
   Structural verification checks graph well-formedness; it does **not**
   by itself prove semantic equivalence — each transform additionally
   needs a stated preservation contract and differential/conformance
   evidence (ADR-0007, §6 below).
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
  Agent IR (JSON, experimental)   ▼
      │  Validator            Typed HIR (structured, typed, resolved)
      └──────────┬──────────────────┘
                 ▼
        Reference interpreter over Typed HIR (v0.1, M2)
        — independent of any optimizer —
                 │
                 ▼
        Execution result + diagnostics

FUTURE (M4+) — only when a native backend is built:
  Typed HIR ──lower──► ICIR ──structural verify──► optimizer (M6)
                          │                          │
                          └──── native backend ◄─────┘
                          compared against the HIR interpreter
                          on the conformance corpus
```

The sole convergence point is **Typed HIR** (resolves AUD-08). Both front
doors produce it. In v0.1 the reference interpreter executes Typed HIR
directly and remains independent of optimization; ICIR is introduced at
M4 solely as the native backend’s input. The Agent IR is exported from
Typed HIR for inspection; it is never required to mirror ICIR
(`docs/agent-ir/design-v0.1.md`).

## 3. Component contracts

| Component | Input | Output | Errors / notes |
|---|---|---|---|
| Lexer | Source bytes + source id | Token stream with spans, indentation (INDENT/DEDENT/NEWLINE) | Invalid UTF-8, bad literals/escapes, tabs in indentation. No semantics. |
| Parser | Token stream | AST | Syntax errors only. Multi-word phrases are normalized to operator enums here. |
| Semantic analysis | AST + all function signatures | Typed HIR | Name resolution, scope/mutability, exact type checking, return completeness, loop context (§11 of core spec). Produces diagnostics; on any error diagnostic there is no HIR. |
| Agent IR validator | JSON document (bytes) | Typed HIR — or diagnostics | Schema, limits, reference, type, scope, and construct rules identical to semantic analysis, enforced on the document. See Agent IR design. |
| Reference interpreter | Typed HIR | Execution result | v0.1 backend (M2). Executes HIR directly; independent of ICIR and optimizer (ADR-0005). Enforces logical resource accounting (type-system §8). |
| Lowering (future, M4) | Typed HIR | Internal Compiler IR (ICIR) | Structured control becomes basic blocks; expressions become operations with explicit operands. Source spans carried in a side table. Not built before M4. |
| Structural verifier (future, M4) | ICIR (+ HIR invariants) | Pass/fail + diagnostics | Graph invariants only (§6). Runs before optimization and on optimized output. Does not by itself prove semantic equivalence. |
| Optimizer (future, M6) | Structurally verified ICIR | Optimized ICIR + report | Identity until M6. Later only §7 transforms under per-transform contracts, each structurally re-verified and differentially tested. |
| Native backend (future, M5) | ICIR | Native executable | Compiles ICIR (§8); must match the HIR interpreter on the conformance corpus. |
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

## 5. Typed HIR, ICIR, and the deferred Intent Graph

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

**Intent Graph — deferred (resolves AUD-13).** No standalone Intent Graph
is built in v0.1. Earlier drafts described a derived graph view over ICIR
(data/control/effect edges) for the verifier and optimizer, but no v0.1
consumer concretely requires it: the reference interpreter executes HIR,
and ICIR does not exist until M4. Analysis annotations (effects, source
intent) will live on HIR/ICIR nodes directly. A separate Intent Graph may
be introduced at M6 only if optimization work demonstrates a concrete need
that node annotations cannot meet; if introduced it remains a private,
rebuildable view — never a persisted source of truth, never an input
format, and never codegenned directly.

## 6. Verification: structural vs. semantic (resolves AUD-10)

Two different obligations must not be conflated:

- **Structural verification** (ICIR, from M4): the graph is well-formed
  per the invariants below. Necessary before optimization; never
  sufficient evidence that a transform preserves semantics.
- **Semantic conformance** (all milestones): behavior is checked against
  the specification and the reference interpreter — golden corpus,
  differential interpreter-vs-backend/optimizer runs, and per-transform
  preservation contracts (ADR-0007). This is the evidence that execution
  behavior is preserved.

The structural verifier checks, on ICIR (and rebuilds these from HIR invariants):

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

Because ICIR is only ever compiler-generated (users cannot supply it), a
first-pass structural failure is an internal compiler error, not a user
diagnostic. A transform whose preconditions do not hold is simply **not
applied** (normal planning, not an error); a transform that is applied but
produces output failing structural re-verification is an internal compiler
error and compilation fails rather than running questionable output. Passing
structural re-verification alone never licenses a transform: the semantic
evidence of §7/ADR-0007 is additionally required.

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
  onto a path where it would not have executed. In limit-enforcing modes,
  a transform MUST NOT change the logical resource accounting of
  type-system §8 either: eliminating a computation whose logical
  step/text charges are observable under the configured limits requires
  charging them synthetically or is forbidden — this is decided per
  transform in its contract, not assumed.
- A call is never a "pure operation" unless an effect summary proves it
  cannot read, write, trap, allocate observable text, or diverge.
- Every applied transform is recorded in an optimization report, its
  output is structurally re-verified (§6), **and** it carries a stated
  preservation contract backed by differential tests against the HIR
  interpreter. Structural re-verification alone is not semantic evidence.
  "Faster" is not an argument; semantics preservation is. A transform
  whose preconditions fail is skipped; one whose output fails
  re-verification fails compilation as an internal error.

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

**Provisional recommendation (ADR-0002, deferred to the M5 gate):** try
**A** for the first native backend, behind an ICIR backend interface, once
the interpreter and conformance corpus are stable. Generated Zig source is
an internal artifact — never a user-facing interface and never a correctness
argument ("Zig compiled it" proves nothing about SAY semantics; the
conformance corpus does). The backend boundary MUST be drawn so B or C can
replace A without touching the frontend, HIR, or Agent IR. This is
explicitly **not** a permanent commitment, and M5 may not start until the
AUD-14 safety/isolation requirements (identifier mangling, checked helpers
in optimized modes, sandboxed compiler invocation, explicit call-depth
strategy) and AUD-17 cost/benchmark gates are specified (ADR-0002).

## 9. Diagnostics, results, and reports

Every phase emits structured diagnostics:

```json
{
  "code": "SAY-SEM-014",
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

Initial diagnostic taxonomy (resolves AUD-12; the per-code catalogue is
drafted at M1 and frozen with each format version, not deferred to M7):

| Phase | Code prefix | Emitted by |
|---|---|---|
| `lex` | `SAY-LEX-###` | Lexer (§4) |
| `parse` | `SAY-PARSE-###` | Parser |
| `semantic` | `SAY-SEM-###` | Semantic analysis |
| `validate` | `SAY-VAL-###` | Agent IR validator |
| `lower` | `SAY-LOW-###` | HIR→ICIR lowering (M4) |
| `verify` | `SAY-VER-###` | Structural verifier (M4) |
| `optimize` | `SAY-OPT-###` | Optimizer (M6) |
| `run` | `SAY-RUN-###` | Runtime errors / limits |
| `host` | `SAY-HOST-###` | Host I/O and environment failures |

Rules: `severity` is `"error"` for every v0.1 diagnostic (warnings are not
defined yet). Codes are stable identifiers, allocated uniquely within a
phase and never reused for a different meaning; `message` is for humans
and may change. `operation_id` is present when the diagnostic originates
from Agent IR or lowered operations. Ordering is deterministic: by phase
in the table’s order, then by span (`source_id`, `byte_offset`,
`byte_end`), then by `operation_id`, then by `code`, then by `message`.
Validator diagnostics without spans order by document traversal
(functions in array order, each body in pre-order, then entry in
pre-order), then the same tie-breaks.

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

1. ~~HIR vs. ICIR interpreter~~ Resolved at M0 (AUD-08): the reference
   interpreter executes Typed HIR; ICIR arrives at M4 for the native path.
2. ~~Diagnostic taxonomy~~ Resolved at M0 (AUD-12, §9): phases, code
   format, severity, ordering. The per-code catalogue is drafted at M1.
3. Where function effect summaries live in HIR vs. ICIR after recursion
   fixpoints (M4, with ICIR lowering).
4. CLI shape: subcommands, exit-code mapping, and how (or whether) humans
   invoke Agent IR import/export (M7).
5. Native backend: generated-code structure, runtime helper ownership, and
   how call-depth/step limits are enforced natively (M5 gate, AUD-14,
   ADR-0002). Logical accounting itself is settled (type-system §8).
