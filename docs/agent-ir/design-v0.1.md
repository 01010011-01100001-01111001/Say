# SAY Agent IR Design v0.1

Status: **Experimental design (M0)**. The JSON/structured-operation
direction is the accepted candidate format, but the schema is **not frozen
and not stable**: implementation is deferred behind the mandatory gates in
§14 (AUD-06 schema, AUD-07 identifiers/merge, AUD-11 host protocol). No
compatibility promise in §9 applies until those gates close and an ADR
declares a version stable. Do not build external dependencies on `0.1`
documents yet.

## 1. Purpose and boundary

The Agent IR is SAY's **public, versioned, machine-readable program
representation**. It lets an AI agent (or any other programmatic caller)
construct, inspect, validate, and modify SAY programs without parsing or
generating human source text.

Two representations must never be conflated:

1. **Public Agent IR (this document)** — the intended external contract
   (experimental until the §14 gates close): JSON documents with explicit
   version, operation ids, typed values, references, and deterministic
   serialization. Agents read and write this.
2. **Internal Compiler IR (ICIR)** — the compiler's private CFG of
   operations (`docs/architecture/overview.md` §5). Agents never see it; it
   may change freely between versions.

The public schema deliberately does **not** mirror ICIR. It is a structured
tree close to Typed HIR — operations nested by block scope — because that is
what is easy to construct, check, diff, and modify piecewise. Both the
human source frontend and the Agent IR importer lower to the same Typed
HIR; from there on, semantics are identical (ADR-0003, ADR-0004).

Executing a SAY program never involves an LLM or any AI service. "Agent"
here means an external caller using this interface before or between
executions.

## 2. JSON as the transport format

JSON is proposed for v0.1 interchange (files, stdin/stdout between tools,
stored documents). Rationale and mitigations:

| Concern | Handling in this design |
|---|---|
| Ubiquitous tooling for agents and tools | Primary reason for choosing JSON. |
| 64-bit integer precision in JavaScript etc. | Integer literal values are encoded as decimal **strings** (§4.2), never JSON numbers. |
| Duplicate object keys | A conforming parser MUST reject duplicate keys in any object. |
| Unicode | JSON strings decode to Unicode scalar sequences; unpaired surrogates in `\uXXXX` escapes MUST be rejected. Decoded text values are therefore always valid scalar sequences, matching SAY `text`. |
| Key order | Semantically irrelevant on input; canonicalized on output (§7). |
| Schema strictness | v0.1 schema is closed: unknown fields are rejected (§8). Size/depth limits (§10) bound parser work. |

JSON is a *transport and storage* encoding only. A host API may expose
equivalent native structures in memory; canonical JSON serialization (§7)
is the interoperability profile. YAML was considered and rejected for
v0.1: its data model (anchors, tags, implicit types) makes strict,
canonical validation harder. A binary format was rejected as premature:
the IR is small, inspectable text is worth more at this stage.

## 3. Document envelope

A document is a single JSON object:

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "hello-world",
  "functions": [],
  "entry": [
    { "kind": "say", "id": "op-000001",
      "value": { "kind": "text_literal", "id": "op-000002",
                 "value": "Hello, World!", "result_type": "text" } }
  ]
}
```

| Field | Required | Meaning |
|---|---|---|
| `format` | yes | Literally `"say-agent-ir"`. |
| `version` | yes | `"major.minor"` string. Only exact supported versions are accepted (§9). |
| `program_id` | yes | Caller-chosen program identifier matching the id pattern (§5). Not semantically significant. |
| `source_id` | no | Identifies the human source a span refers to, when the document was exported from source. |
| `functions` | yes | Array (possibly empty) of function definitions (§4.4). Order is definition order; it has no semantic effect beyond readability. |
| `entry` | yes | Array of statement operations forming program scope (the `main` body). |

No other top-level fields exist in v0.1. Unknown fields are rejected.

## 4. Operations

Every statement and expression node is an object with:

- `kind` — operation kind (§4.1–§4.3);
- `id` — unique operation identifier (§5);
- `span` — optional source mapping (§6).

Expression nodes additionally carry `result_type` (§4.2). Statement nodes
do not carry a result type, except that an `expression_statement` wraps its
expression (which carries one, possibly `"unit"`).

### 4.1 Statement kinds

| `kind` | Fields | Semantics |
|---|---|---|
| `let` | `name`, `symbol`, `mutable` (bool), `declared_type` (type or `null`), `value` (expr) | Creates a binding. `mutable:true` corresponds to source `mutable`; `false` to `let`. Type is `declared_type` or the value's type. |
| `set` | `symbol`, `value` (expr) | Assigns to a visible mutable binding (§8). |
| `say` | `value` (expr) | Output statement; value type MUST NOT be `unit`. |
| `expression_statement` | `value` (expr) | Evaluates a call expression and discards its result. The expression MUST be a `call`. |
| `if` | `condition` (expr), `then` (stmt list), `else` (stmt list, MAY be `[]`) | Structured branch. Each list is its own scope. |
| `while` | `condition` (expr), `body` (stmt list) | Condition re-evaluated before each iteration. |
| `repeat` | `count` (expr), `body` (stmt list) | Count evaluated once; runtime error if negative. |
| `return` | `value` (expr) | Returns from the enclosing function. Only in functions with non-unit result. |
| `stop` | — | Terminates the whole program successfully. |
| `break` | — | Exits innermost enclosing loop. |
| `continue` | — | Next iteration of innermost enclosing loop. |

### 4.2 Expression kinds and typed values

| `kind` | Fields | Result type rule |
|---|---|---|
| `integer_literal` | `value` (decimal **string**, §4.2.1) | `integer` |
| `text_literal` | `value` (string) | `text` |
| `boolean_literal` | `value` (bool) | `boolean` |
| `variable` | `symbol` | Declared type of that binding |
| `call` | `function` (function id), `args` (expr list) | Declared result type of the function (MAY be `"unit"`) |
| `binary` | `operator`, `left`, `right` | Per operator table (§4.2.2) |
| `unary` | `operator` (`"-"` or `"not"`), `operand` | Per operator table |
| `read_text` | — | `text` |

Types are the strings `"integer"`, `"boolean"`, `"text"`, and `"unit"`
(unit only as a call result / function result; see §4.4).

Every expression node includes `result_type`. The validator recomputes the
type of every expression from these rules and MUST reject the document if
a supplied `result_type` disagrees. `result_type` is therefore both
documentation for agent tooling and a checked assertion, never a place to
smuggle a type the rules would not derive.

#### 4.2.1 Integer literal encoding

`value` is a string matching `(0|-?[1-9][0-9]*)`, within the signed 64-bit
range (`-0`, leading zeros, and `+` prefixes are rejected). This avoids
JSON-number precision loss. Canonical output (§7) never emits underscores
or leading zeros.

#### 4.2.2 Operators

`binary.operator` is one of:
`+  -  *  /  %  ==  !=  <  <=  >  >=  and  or`.
These are the canonical forms of the human phrases (`is equal to` → `==`,
etc.); operand/result typing follows §3.2 of
`docs/architecture/type-system.md`, including `text + text`.

`and`/`or` are short-circuiting exactly as in source. Expression order is
left-to-right everywhere, including call arguments.

### 4.3 References and dependencies

- A `variable` references a binding by its `symbol` id; a `set` targets a
  binding the same way. Symbols are created by `let` operations and by
  function parameters. Symbol ids are the stable handles agents use to
  refer to variables without relying on (non-unique, shadowable) names.
- A `call` references a function by function `id` (§4.4).
- Data dependencies are the expression tree contents (a node depends on
  the nodes in its operand/argument/value fields).
- Control dependencies are the structured nesting: a statement's position
  inside `then`/`else`/`body` arrays, loop bodies, and function bodies.
  v0.1 has no goto-like edges; the validator derives loop context,
  dominance, and scope purely from nesting and order.
- There is deliberately no free-form `depends_on` field in v0.1: it would
  duplicate structural information and invite inconsistency. If analysis
  annotations are ever needed publicly, they belong in a separate report
  document, not in the program.

### 4.4 Functions

Each entry of the top-level `functions` array:

```text
{ "id": "fn-greet", "name": "greet",
  "params": [ { "symbol": "p-name", "name": "name", "type": "text" } ],
  "result_type": "text", "body": [ /* statement[] */ ] }
```

(Schematic fragment; complete valid documents are in §11.)

- `id` — unique function identifier (call target).
- `name` — display/source name; MUST be a valid identifier, not a keyword,
  and unique across functions. `name` carries no scoping semantics.
- `params` — ordered; `symbol` is the binding id referenced by `variable`
  nodes in the body; `name` is a valid, distinct parameter name; `type` is
  one of `integer`/`boolean`/`text`.
- `result_type` — `integer`/`boolean`/`text` for value-returning
  functions, `"unit"` for procedures.
- `body` — statement list; its scope contains the parameters. `return`
  operations are legal iff `result_type` is not `"unit"`, and the §8.2
  fall-off rules apply exactly as for source.

Function definitions exist only at the top level of the document (mirroring
source). There are no nested functions, closures, or function values.

## 5. Identifiers

| Identifier class | Pattern | Uniqueness |
|---|---|---|
| Operation `id` | `^[A-Za-z][A-Za-z0-9_-]{0,63}$` | Unique among all operation nodes (statements and expressions). |
| Symbol id (`symbol`) | same pattern | Unique among all bindings (parameters and `let`s). |
| Function `id` | same pattern | Unique among functions. |
| `program_id` | same pattern | Document-level; no constraint vs. other docs. |
| Variable/function `name` | source identifier rule, not a keyword | Function names unique; variable names unique per scope (§8). |

Namespaces are separate (an operation id may equal a symbol id), but a
canonical exporter (§7) generates ids in distinct prefixed spaces
(`op-…`, `sym-…`, `fn-…`) to keep diagnostics unambiguous.

## 6. Source mapping

Any operation MAY carry `span`:

```json
"span": {
  "source_id": "main.say",
  "line": 3, "column": 5,
  "end_line": 3, "end_column": 12,
  "byte_offset": 18, "byte_end": 25
}
```

- `line`/`column` are 1-based; `column` counts Unicode scalar values.
- `end_column` is exclusive. `byte_offset`/`byte_end` are UTF-8 byte
  offsets, end exclusive — the authoritative form for tooling.
- When a document is exported from human source, every operation carries a
  span. Agent-constructed documents MAY omit spans entirely; diagnostics
  then reference `operation_id` instead (§8.3).
- If the host has the referenced source bytes, it MUST verify that spans
  are in-bounds and consistent; if it does not, it validates only the
  internal ordering constraints (`end >= start`, values ≥ 0).

## 7. Deterministic serialization

Canonical output (the form exporters MUST produce) is:

- UTF-8 JSON, object keys sorted lexicographically at every level.
- Arrays preserved in semantic order. (Statement order is semantic;
  function array order is preserved from construction.)
- Two-space indentation, `\n` line endings, exactly one trailing newline.
- Strings escaped minimally: only `"`, `\`, and control characters are
  escaped (`\n`, `\r`, `\t`, `\b`, `\f` short forms; other controls as
  `\u00XX`). Non-ASCII characters are emitted as raw UTF-8.
- Numbers: the schema contains no free JSON numbers except span fields and
  `version` parts, which are emitted as canonical decimals. Integer
  literals are strings (§4.2.1), so no precision is ever at risk.
- Canonical ids assigned by an exporter: operations `op-000001`, … in
  depth-first traversal (functions in array order, body before entry
  statements); symbols `sym-000001`, … in order of first binding
  introduction along the same traversal (parameters before their body);
  functions `fn-000001`, … in array order.

Input need not be canonical: any valid JSON encoding of a conforming
document is accepted. Two documents that are semantically equal MUST have
the same canonical form up to their (caller-chosen) ids and `program_id`;
agents that diff documents should canonicalize first. This is a
consequence of the rules above, not an additional normalization pass.

## 8. Validation

Validation is total (no partial program escapes) and deterministic:
diagnostics are returned in document traversal order, then by code. A
document is accepted only if every rule passes; the result is Typed HIR or
a diagnostic list (§8.3). Rules, mirroring the core spec exactly:

1. **Envelope/transport:** valid JSON, no duplicate keys, `format` and
   exactly-supported `version` (§9), size/depth limits (§10), closed
   schema (no unknown fields anywhere).
2. **Identifiers:** patterns and uniqueness per §5; `name` fields are valid
   non-keyword identifiers; function names unique; no variable shares a
   name with any function (core spec §5.2).
3. **References:** every `variable`/`set` symbol exists and is in scope at
   that point under the sequential visibility rules of the core spec
   (visible after its `let`, within its block, correctly shadowed);
   every `call` function id exists.
4. **Types:** recompute every expression type (§4.2); supplied
   `result_type` MUST match. Binding, assignment, condition, argument,
   and return types MUST match exactly, with no conversions. Unit values
   MUST NOT be consumed as data, stored, printed, or compared; a unit
   call MUST appear only inside `expression_statement`.
5. **Control:** `break`/`continue` only inside a loop body;
   `return` only in a non-unit function body, with the result type;
   structural fall-off rule for value-returning functions (core spec
   §8.2); statements after definite exit are rejected (core spec §11).
6. **Literals:** integer strings in range and canonicalizable (§4.2.1);
   text values valid scalar sequences (guaranteed by strict JSON parsing,
   §2); boolean values are JSON booleans.
7. **Spans:** if present, internally consistent (§6).

Validation never executes anything and never calls external services. It
MUST complete within the §10 limits without unbounded work.

### 8.1 Equivalence with source checking

The Agent IR validator and the source semantic checker enforce the same
language rules, expressed over different inputs. Where the core spec says
an construct is legal/illegal, this section says the same thing in document
terms. Any future core-spec change MUST be reflected in both — this
duplication is accepted deliberately so neither front door can become a
loophole into the other’s semantics. (Implementation may share one checker
core over Typed HIR construction; the observable rules must not diverge.)

### 8.2 Host operations (logical, not wire-prescribed)

A host exposing the Agent IR logically offers: **validate** (document →
diagnostics or HIR), **export** (HIR/program → canonical document),
**run** (document + supplied input bytes + limits → execution result,
§8.3), and **explain/report** (optimization report, §8.4). Permission
levels (validate vs. run vs. compile) were decided with gate G3; the
wire binding is decided in `wire-api-decision.md` (JSON Lines over
stdio via `say serve`, implemented in slices W1–W3 at M7). Atomic
edit/patch semantics remain undefined. This document fixes only the
document format and result shapes, and only experimentally.

### 8.3 Error and result representation

Diagnostics are JSON objects (stable `code`, `phase`, `severity`,
human-readable `message`, `operation_id` and/or `span` when available):

```json
{
  "status": "diagnostics",
  "diagnostics": [
    { "code": "SAY-VAL-014", "phase": "validate", "severity": "error",
      "message": "set target 'count' is an immutable binding",
      "operation_id": "op-0009" }
  ]
}
```

Runtime results in a bounded run:

```json
{
  "status": "runtime_error",
  "error": { "kind": "IntegerOverflow", "operation_id": "op-0012" },
  "output": "3\n",
  "usage": { "steps": 41, "max_call_depth": 3 }
}
```

`status` is one of `ok`, `diagnostics`, `runtime_error`, `limit_exceeded`.
`output` is captured only in bounded/captured modes; a native CLI streams
to real stdout instead. Error `kind` values are the core-spec runtime
error kinds. For `limit_exceeded`, `error` is omitted and a `limit_kind`
field is present instead (`steps`, `call_depth`, `input_bytes`,
`text_bytes`, or `output_bytes`), together with `usage` where available.
These envelopes are host results, **not** part of the program
document.

### 8.4 Optimization reports

A run MAY return an `optimization_report` sibling to the result: transforms
applied (kind, operation ids), verification status, and size deltas. It is
metadata *about* a compilation, never input to it, and never part of the
Agent IR document.

## 9. Versioning and compatibility

- `version` is `"major.minor"`. The schema is **closed** in v0.1:
  validators reject unknown fields, kinds, and operators, so unknown
  content can never be silently ignored. Until the §14 gates close,
  `0.1` is experimental: there is no compatibility promise across minors,
  and the version may be revised before any implementation milestone
  consumes it.
- While the version is `0.x`, minor versions MAY make breaking changes;
  each minor MUST be handled by updating the validator, and exporters
  always emit the current version.
- A validator MUST reject an unsupported major version, and any minor it
  does not explicitly support. There is no forward-compatibility guessing.
- Policy intent after a future `1.0`: within a major version, only
  additive changes (new optional fields, new operation kinds) that old
  validators reject explicitly rather than misinterpret; removals/renames
  require a major bump and a migration note. This is a policy goal, not a
  promise made by v0.1.
- The concrete supported-version set and its governance (who may bump,
  deprecation windows) are open questions (§11). Nothing in v0.1 documents
  is promised to remain valid across minors.

## 10. Resource and input limits

A conforming validator/enforcer MUST impose finite, host-configured limits
aligned with the reference profile below. Numbers are **proposed profile
values, not language semantics**; hosts MAY lower them. The §8.3
`limit_exceeded` status covers document-limit rejection during processing,
distinct from execution limits.

| Limit | Proposed profile default |
|---|---|
| Document size | 1 MiB |
| Total operations (statements + expressions + functions) | 20,000 |
| Nesting depth (blocks + expressions) | 256 |
| Single text literal | 64 KiB |
| Sum of text literals | 1 MiB |
| Identifier length | 64 (already in §5 pattern) |
| Execution steps (bounded run) | 1,000,000 |
| Call depth | 1,024 |
| Input bytes supplied to a bounded run | 1 MiB |
| Captured output bytes | 1 MiB |
| Text allocated during a bounded run | 16 MiB |

These defaults exist so the validator design is testable. They are open
questions (§11) and MUST be revisited with usage data.

## 11. Examples

Span fields are omitted in these examples for brevity; generated documents
from source include them (§6). Each example is a complete document.

### 11.1 Hello, World

Human source: `say "Hello, World!"` → output `Hello, World!`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "hello-world",
  "functions": [],
  "entry": [
    { "kind": "say", "id": "op-000001",
      "value": { "kind": "text_literal", "id": "op-000002",
                 "value": "Hello, World!", "result_type": "text" } }
  ]
}
```

### 11.2 Integer arithmetic

Human source:

```text
mutable count be 40
set count to count + 2
say count
```

→ output `42`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "arithmetic",
  "functions": [],
  "entry": [
    { "kind": "let", "id": "op-000001", "name": "count",
      "symbol": "sym-000001", "mutable": true, "declared_type": null,
      "value": { "kind": "integer_literal", "id": "op-000002",
                 "value": "40", "result_type": "integer" } },
    { "kind": "set", "id": "op-000003", "symbol": "sym-000001",
      "value": { "kind": "binary", "id": "op-000004", "operator": "+",
                 "result_type": "integer",
                 "left": { "kind": "variable", "id": "op-000005",
                           "symbol": "sym-000001",
                           "result_type": "integer" },
                 "right": { "kind": "integer_literal", "id": "op-000006",
                            "value": "2", "result_type": "integer" } } },
    { "kind": "say", "id": "op-000007",
      "value": { "kind": "variable", "id": "op-000008",
                 "symbol": "sym-000001", "result_type": "integer" } }
  ]
}
```

### 11.3 Conditions

Human source:

```text
let score be 82
if score is greater than or equal to 90:
    say "excellent"
else:
    say "keep going"
```

→ output `keep going`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "conditions",
  "functions": [],
  "entry": [
    { "kind": "let", "id": "op-000001", "name": "score",
      "symbol": "sym-000001", "mutable": false, "declared_type": null,
      "value": { "kind": "integer_literal", "id": "op-000002",
                 "value": "82", "result_type": "integer" } },
    { "kind": "if", "id": "op-000003",
      "condition": { "kind": "binary", "id": "op-000004",
                     "operator": ">=", "result_type": "boolean",
                     "left": { "kind": "variable", "id": "op-000005",
                               "symbol": "sym-000001",
                               "result_type": "integer" },
                     "right": { "kind": "integer_literal", "id": "op-000006",
                                "value": "90", "result_type": "integer" } },
      "then": [
        { "kind": "say", "id": "op-000007",
          "value": { "kind": "text_literal", "id": "op-000008",
                     "value": "excellent", "result_type": "text" } }
      ],
      "else": [
        { "kind": "say", "id": "op-000009",
          "value": { "kind": "text_literal", "id": "op-000010",
                     "value": "keep going", "result_type": "text" } }
      ] }
  ]
}
```

### 11.4 Loops

Human source:

```text
mutable count be 0
repeat 3 times:
    set count to count + 1
say count
```

→ output `3`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "loops",
  "functions": [],
  "entry": [
    { "kind": "let", "id": "op-000001", "name": "count",
      "symbol": "sym-000001", "mutable": true, "declared_type": null,
      "value": { "kind": "integer_literal", "id": "op-000002",
                 "value": "0", "result_type": "integer" } },
    { "kind": "repeat", "id": "op-000003",
      "count": { "kind": "integer_literal", "id": "op-000004",
                 "value": "3", "result_type": "integer" },
      "body": [
        { "kind": "set", "id": "op-000005", "symbol": "sym-000001",
          "value": { "kind": "binary", "id": "op-000006", "operator": "+",
                     "result_type": "integer",
                     "left": { "kind": "variable", "id": "op-000007",
                               "symbol": "sym-000001",
                               "result_type": "integer" },
                             "right": { "kind": "integer_literal",
                                        "id": "op-000008", "value": "1",
                                        "result_type": "integer" } } }
      ] },
    { "kind": "say", "id": "op-000009",
      "value": { "kind": "variable", "id": "op-000010",
                 "symbol": "sym-000001", "result_type": "integer" } }
  ]
}
```

### 11.5 Function calls

Human source:

```text
define greet with name as text returning text:
    if name is equal to "":
        return "Hello, stranger"
    return "Hello, " + name

say greet("World")
```

→ output `Hello, World`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "function-calls",
  "functions": [
    { "id": "fn-000001", "name": "greet",
      "params": [ { "symbol": "sym-000001", "name": "name", "type": "text" } ],
      "result_type": "text",
      "body": [
        { "kind": "if", "id": "op-000001",
          "condition": { "kind": "binary", "id": "op-000002",
                         "operator": "==", "result_type": "boolean",
                         "left": { "kind": "variable", "id": "op-000003",
                                   "symbol": "sym-000001",
                                   "result_type": "text" },
                         "right": { "kind": "text_literal", "id": "op-000004",
                                    "value": "", "result_type": "text" } },
          "then": [
            { "kind": "return", "id": "op-000005",
              "value": { "kind": "text_literal", "id": "op-000006",
                         "value": "Hello, stranger",
                         "result_type": "text" } }
          ],
          "else": [] },
        { "kind": "return", "id": "op-000007",
          "value": { "kind": "binary", "id": "op-000008", "operator": "+",
                     "result_type": "text",
                     "left": { "kind": "text_literal", "id": "op-000009",
                               "value": "Hello, ",
                               "result_type": "text" },
                     "right": { "kind": "variable", "id": "op-000010",
                                "symbol": "sym-000001",
                                "result_type": "text" } } }
      ] }
  ],
  "entry": [
    { "kind": "say", "id": "op-000011",
      "value": { "kind": "call", "id": "op-000012", "function": "fn-000001",
                 "result_type": "text",
                 "args": [ { "kind": "text_literal", "id": "op-000013",
                             "value": "World", "result_type": "text" } ] } }
  ]
}
```

### 11.6 Input and output

Human source:

```text
let name be read text
say "Hello, " + name + "!"
```

With input line `Ada` → output `Hello, Ada!`

```json
{
  "format": "say-agent-ir",
  "version": "0.1",
  "program_id": "input-output",
  "functions": [],
  "entry": [
    { "kind": "let", "id": "op-000001", "name": "name",
      "symbol": "sym-000001", "mutable": false, "declared_type": null,
      "value": { "kind": "read_text", "id": "op-000002",
                 "result_type": "text" } },
    { "kind": "say", "id": "op-000003",
      "value": { "kind": "binary", "id": "op-000004", "operator": "+",
                 "result_type": "text",
                 "left": { "kind": "binary", "id": "op-000005",
                           "operator": "+", "result_type": "text",
                           "left": { "kind": "text_literal",
                                     "id": "op-000006", "value": "Hello, ",
                                     "result_type": "text" },
                           "right": { "kind": "variable", "id": "op-000007",
                                      "symbol": "sym-000001",
                                      "result_type": "text" } },
                 "right": { "kind": "text_literal", "id": "op-000008",
                            "value": "!", "result_type": "text" } } }
  ]
}
```

Every construct of the core language (§4 of the core spec) has a
representation above; §12 lists the coverage check used in review.

## 12. Coverage of the core language

| Core construct | Agent IR kind(s) |
|---|---|
| `let` / `mutable` / annotation | `let` (`mutable`, `declared_type`) |
| `set` | `set` |
| `say` | `say` |
| `if`/`else` | `if` (`else` may be `[]`) |
| `while` | `while` |
| `repeat … times` | `repeat` |
| `return` | `return` |
| `stop` / `break` / `continue` | same-named kinds |
| function definition, parameters, `returning` | `functions[]` (§4.4) |
| call (value or statement) | `call`, wrapped in `expression_statement` when a statement |
| literals | `integer_literal`, `text_literal`, `boolean_literal` |
| variable | `variable` |
| arithmetic / comparison / logic operators | `binary` (`and`/`or` short-circuit as in source) |
| unary `-`, `not` | `unary` |
| `read text` | `read_text` |
| comments, indentation, parentheses | no representation (comments and layout are not semantics; spans preserve position) |

## 13. Open questions

1. Risk: operation ids like `op-000001` collide across documents that an
   agent merges. A merge policy (re-id on import, or namespacing by
   `program_id`) is needed before multi-document editing is offered.
2. Are the §10 profile numbers right? They need revision with real usage.
3. Should validation accept (and normalize) omitted `else` and omitted
   `declared_type` equivalent forms, or stay strict? v0.1 as written
   requires the fields (`else` MAY be `[]`; `declared_type` MAY be
   `null`) to keep one canonical shape.
4. Version governance: who bumps minors, support window for old versions,
   and the eventual `1.0` criteria (§9).
5. Whether spans should be required fields on exported documents (they
   are generated, but a strict consumer could require them).
6. Streaming/partial documents for very large programs: out of scope until
   the size profile is proven too small.

## 14. Mandatory deferred gates (M0 audit corrections)

The Agent IR MUST NOT be frozen, declared stable, or implemented for
external use until all of the following gates close. Internal design may
proceed for M1–M2 planning, but M3 implementation is gated on G1–G3.

| Gate | Audit item | Requirement | Due |
|---|---|---|---|
| G1 | AUD-06 | Publish a complete machine-readable schema (JSON Schema or equivalent field matrix): required/optional fields for every kind, types, nullability, closed field sets for function/parameter/span objects, numeric bounds for span fields, and literal-size measurement basis (decoded UTF-8 bytes). All snippets must be valid or marked as fragments. | Before M3 implementation |
| G2 | AUD-07 | Decide identifier stability: valid caller ids are preserved through import/export (canonicalization normalizes formatting/key order only, never renumbers), and define the multi-document merge/re-id policy with explicit id mappings before merge tooling exists. | Before M3; merge policy before any merge feature |
| G3 | AUD-11 | Define the host-operation contract: logical operations (§8.2) with concrete local bindings, permission levels for validate/run/compile, atomic edit semantics, the optimization-report schema (transform rationale and preconditions, not just kinds/sizes), and the trust boundary (documents are untrusted; execution receives only host-mediated I/O). | Before any public agent API; schema parts before M3 |

Until G1–G3 close, this format remains **experimental**. The roadmap
(`implementation-roadmap.md` M3) carries these gates as entry criteria.
