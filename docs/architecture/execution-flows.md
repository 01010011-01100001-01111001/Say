# SAY Execution Flows v0.1

Status: **Proposed**. This document shows how human-written source and
agent-supplied Agent IR documents execute through one shared pipeline, and
how results return to each caller. Architecture contracts are in
`docs/architecture/overview.md`; the document format is in
`docs/agent-ir/design-v0.1.md`.

## 1. Human flow

```text
┌─────────────┐   source bytes    ┌────────┐  tokens  ┌────────┐  AST
│  .say file  │ ─────────────────►│ Lexer  │ ────────►│ Parser │ ────┐
└─────────────┘                   └────────┘          └────────┘     │
                                                                        ▼
typed HIR ◄── semantic analysis (resolve, type-check, effects) ◄───────┘
    │
    ▼
lower to ICIR ──► verify ──► intent graph ──► optimize (identity in v0.1)
    │                                                    │
    └──────────────────────┬─────────────────────────────┘
                           ▼
              backend: interpreter (v0.1) / native (later)
                           │
                           ▼
              execution result ──► human-readable rendering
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
| After convergence | \multicolumn{2}{c}{Lowering → verification → intent graph → optimization → backend → execution} |

Convergence is testable: for every program in the conformance corpus, the
source-derived HIR and the Agent-IR-derived HIR MUST be equivalent, and
both MUST execute identically (same output, same input consumption, same
error kind). Export followed by import MUST round-trip canonical documents
(design §7).

## 4. Execution, backends, and I/O

From verified, optimized ICIR (or HIR, pending ADR-0005) the selected
backend executes:

- **Reference interpreter (v0.1 default).** Runs in-process with host I/O
  interfaces: input lines are supplied by the host, output is written to a
  host sink. This is what makes agent runs bounded and capturable, and
  what tests use. Finite step/call-depth/input/output/allocation limits
  are enforced (type-system §8).
- **Native backend (later, ADR-0002).** Produces an executable; the
  program’s `say`/`read text` use the process’s real stdout/stdin. Limits
  are host policy there.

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

When optimization runs (identity in v0.1, whitelisted transforms later),
the compilation returns a report beside the execution result: transforms
applied, verification status, graph sizes before/after. Humans may see a
summary; agents receive it as JSON (§8.4 of the design doc). Reports are
outputs only — never inputs, and not part of the Agent IR document.

## 6. Failure behaviour by stage

| Stage | On failure |
|---|---|
| Lexer / parser / validator | Diagnostics only; nothing executes; no input consumed. |
| Semantic analysis | Diagnostics only; nothing executes. |
| Verification (first pass) | Internal error for compiler-produced graphs (a bug); diagnostics are impossible here if earlier stages are correct. |
| Optimization | Transform rejected or re-verification fails ⇒ internal error; user code is never silently run unoptimized-or-optimized at random — the fallback policy (fail compilation) is the safe default until experience says otherwise. |
| Execution | Runtime error or limit: execution stops at once; output already emitted stands; host releases all execution memory (arena) on every path. |

## 7. Worked trace (both doors, same program)

Program (Hello, World via a function) imported from Agent IR (§11.5 of the
design doc):

1. Validator parses JSON, checks sizes/ids, resolves `fn-000001`, type-
   checks `greet`, recomputes `result_type`s.
2. Builds Typed HIR identical (modulo ids/spans) to the source-derived HIR.
3. Lowers to ICIR: call `greet` → compare text → conditional return →
   print; verifies; intent graph notes the `write_output` effect.
4. Optimizer: identity. Report: `transforms: []`, `verified: true`.
5. Interpreter runs with supplied input (none needed), captured output
   `Hello, World\n`, status `ok`.
6. Agent receives `{status: "ok", output: "Hello, World\n", ...}` plus
   the report. Running the `.say` original through the human flow yields
   the same output and semantics, with a span-bearing diagnostic surface
   instead of operation ids.
