# SAY Execution Flows v0.1

Status: **M0 decision baseline** for the v0.1 reference-interpreter flows
(resolves AUD-08). This document shows how human-written source and
agent-supplied Agent IR documents execute through one shared pipeline, and
how results return to each caller. Architecture contracts are in
`docs/architecture/overview.md`; the document format is in
`docs/agent-ir/design-v0.1.md`. The native/ICIR path described as future
work is deferred to M4/M5 gates.

## 1. Human flow

```text
┌─────────────┐   source bytes    ┌────────┐  tokens  ┌────────┐  AST
│  .say file  │ ─────────────────►│ Lexer  │ ────────►│ Parser │ ────┐
└─────────────┘                   └────────┘          └────────┘     │
                                                                        ▼
typed HIR ◄── semantic analysis (resolve, type-check, effects) ◄───────┘
    │
    ▼
reference interpreter over Typed HIR (v0.1; independent of optimizer)
    │
    ▼
execution result ──► human-readable rendering

(future M4+: HIR ──lower──► ICIR for the native backend, compared
 against this interpreter; no optimizer runs in v0.1)
```

## 2. Agent flow

```text
┌──────────────────┐  JSON document  ┌─────────────────────────┐
│  Agent / caller  │ ──────────────► │ Agent IR validator      │
└──────────────────┘                 │ (schema, limits, refs,  │
        ▲                            │  types, rules of §8)    │
        │                            └────────────┬────────────┘
        │                                         ▼
        │                                    typed HIR
        │                                         │
        └──────── diagnostics / results ──────────┘
                  (same pipeline from here)
```

The agent flow has no lexer/parser because the document *is* the parsed
form. It also has no path back to human source syntax: an agent that wants
to inspect a human-written program uses **export** (Typed HIR → canonical
Agent IR JSON), a read-only projection.

## 3. Convergence

Both flows converge at **Typed HIR**:

| Property | Human flow | Agent flow |
|---|---|---|
| Input | UTF-8 source bytes + `source_id` | JSON bytes (strict parse) |
| First failing stage reports | Lexer/parser diagnostics with spans | Validator diagnostics with `operation_id` and/or spans |
| Semantic rules | Core spec §11 (via semantic analysis) | Identical rules (validator §8) |
| After convergence | Reference interpreter over Typed HIR → execution (v0.1). Future native path: ICIR lowering → structural verification → backend, compared against the interpreter. |

Convergence is testable: for every program in the conformance corpus, the
source-derived HIR and the Agent-IR-derived HIR MUST be equivalent, and
both MUST execute identically (same output, same input consumption, same
error kind). Export followed by import MUST round-trip canonical documents
(design §7).

## 4. Execution, backends, and I/O

In v0.1 both flows execute on the **reference interpreter over Typed
HIR** (ADR-0005, as amended at M0):

- **Reference interpreter (v0.1).** Runs in-process with host I/O
  interfaces: input lines are supplied by the host, output is written to a
  host sink. This is what makes agent runs bounded and capturable, and
  what tests use. Finite step/call-depth/input/output/allocation limits
  are enforced under the normative logical accounting model (type-system
  §8). It executes HIR directly and is independent of any optimizer.
- **Native backend (future, M4/M5, ADR-0002).** Will execute a lowering of
  the same HIR via ICIR and must match this interpreter on the conformance
  corpus. Logical limit accounting must match when limits are enforced;
  physical resource use may differ.

There is no stage at which an LLM or external AI service participates.

## 5. What each caller receives

### 5.1 Diagnostics (pre-execution failures)

One structured diagnostic record per problem (overview §9): stable `code`,
`phase`, `severity`, `message`, and location (`span` for source-derived
problems, `operation_id` for Agent IR problems, both when exported from
source). Ordering is deterministic.

- **Human caller:** rendered as readable text with source excerpt and span
  by the future CLI; exit behavior is a CLI decision, not defined here.
- **Agent caller:** the JSON envelope of design §8.3
  (`status: "diagnostics"`), machine-readable, no text scraping needed.

### 5.2 Execution results

Internally one result shape, adapted per caller:

| Field | Meaning |
|---|---|
| `status` | `ok` (completed or `stop`), `runtime_error`, `limit_exceeded` |
| `error.kind` | Core-spec runtime error kind (§12.1), when applicable |
| `limit_kind` | Which host limit was exceeded (`steps`, `call_depth`, `input_bytes`, `text_bytes`, `output_bytes`), when `status` is `limit_exceeded` |
| `error.location` | Span and/or `operation_id` of the failing operation |
| `output` | Captured output in bounded/captured modes; absent when streaming to a real stdout |
| `usage` | Steps executed, peak call depth (bounded modes) |

- **Human caller:** program output goes to the terminal as it runs; on
  runtime error the CLI prints the error and location after the program’s
  own output (already-emitted output is never retracted).
- **Agent caller:** one JSON result (§8.3). The agent decides what to do
  next — fix the document, supply more input, or stop. The host enforces
  limits regardless of agent requests.

### 5.3 Optimization reports

No optimization runs in v0.1. When whitelisted transforms arrive (M6),
the compilation will return a report beside the execution result:
transforms applied with their contracts, structural re-verification
status, and graph sizes before/after. Humans may see a summary; agents
receive it as JSON (§8.4 of the design doc). Reports are outputs only —
never inputs, and not part of the Agent IR document. Structural
re-verification is not semantic evidence; transform contracts plus
differential tests against the HIR interpreter are (overview §6).

## 6. Failure behaviour by stage

| Stage | On failure |
|---|---|
| Lexer / parser / validator | Diagnostics only; nothing executes; no input consumed. |
| Semantic analysis | Diagnostics only; nothing executes. |
| Structural verification (future ICIR path, M4+) | Internal error for compiler-produced graphs (a bug); users cannot supply ICIR, so this is never a user diagnostic. |
| Optimization (future, M6+) | Preconditions unmet ⇒ transform skipped (normal). Applied transform failing structural re-verification ⇒ internal error and compilation fails; never silently fall back to questionable output. |
| Execution | Runtime error or limit: execution stops at once; output already emitted stands; host releases all execution memory (arena) on every path. |

## 7. Worked trace (both doors, same program)

Program (Hello, World via a function) imported from Agent IR (§11.5 of the
design doc):

1. Validator parses JSON, checks sizes/ids, resolves `fn-000001`, type-
   checks `greet`, recomputes `result_type`s.
2. Builds Typed HIR identical (modulo ids/spans) to the source-derived HIR.
3. The reference interpreter executes the HIR directly (call `greet` →
   compare text → conditional return → print), independent of any
   optimizer; no ICIR exists in this flow until M4.
4. Interpreter runs with supplied input (none needed), captured output
   `Hello, World\n`, status `ok`, under the logical accounting model
   (type-system §8).
5. Agent receives `{status: "ok", output: "Hello, World\n", ...}`.
   Running the `.say` original through the human flow yields the same
   output and semantics, with a span-bearing diagnostic surface instead
   of operation ids.
