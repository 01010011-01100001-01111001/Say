# Wire API Decision — Agent Host Protocol over stdio (M7)

Status: **Accepted on merge** (drafted on `docs/wire-api`). This
record closes the wire-binding part of gate G3 deferred at M3 entry
(`gates-decision-record.md` §G3, design §8.2): the logical host
operations and permission levels were decided there, and this record
decides the concrete local binding so M7 implementation can proceed.
Implementation itself is the following slice(s); the format stays at
wire version `0.1` under the same governance as the document format
(gates record, M3-exit versioning decision).

## Decision: newline-delimited JSON over stdin/stdout (`say serve`)

One long-lived process per agent session:

```text
say serve            # reads request lines from stdin, writes one
                     # response line per request to stdout, until EOF
```

- **Framing:** UTF-8 JSON Lines — one complete JSON value per line,
  terminated by `\n` (a trailing `\r` is accepted and stripped).
  Blank lines are ignored. No length prefixes, no binary frames.
- **Processing:** strictly sequential, one request at a time, in
  arrival order. Responses are written in request order and flushed
  per response. A malformed request yields an error response and the
  loop continues; only EOF (clean) or a stdout write failure ends
  the process.
- **stderr** is never used for protocol data in `serve` mode
  (human diagnostics from the CLI live there in interactive modes);
  protocol errors are response objects.
- **Trust model:** whoever can spawn the process is the host
  operator. There is no authentication in v1 — the transport is a
  local subprocess pipe, and permission levels below are enforced
  by operation, not by credentials. Network exposure, if ever
  offered, needs its own gate (it would inherit Level 2 treatment).

Alternatives considered: HTTP (rejected for v1: network surface and
dependency weight for what is a local agent subprocess; revisit only
with a concrete remote-host requirement), one-shot CLI invocations
(already covered by `say run/validate --json`; insufficient for
long-lived agent sessions that avoid process startup per call and
need correlated error responses), and binary framing (rejected as
premature — documents are capped at 1 MiB and text JSON is the
format agents already consume).

## Request envelope

Each line is one JSON object:

```json
{"id": "req-1", "version": "0.1", "op": "run",
 "params": {"document": { "...": "Agent IR document" },
            "stdin": "Ada\n", "limits": {"steps": 1000}}}
```

| Field | Required | Meaning |
|---|---|---|
| `id` | yes | Caller-chosen correlation id matching the §5 id pattern; echoed verbatim in the response. Requests without a usable `id` get `id: null` in the error response. |
| `version` | yes | Wire version string. Only `"0.1"` is supported in v1; anything else is rejected per-request (no guessing). |
| `op` | yes | One of `validate`, `run`, `run_source`, `export`, `explain`, `compile` (see below). |
| `params` | yes | Operation parameters object (closed field sets per op). |

Unknown fields in the envelope or in `params` are rejected
(`SAY-WIRE-001`), mirroring the document schema's closed-world rule.

## Operations and permissions

Permission levels are the G3 levels; the level is a property of the
*operation*, never caller-declared:

| Op | Level | Params | Success response (`result`) |
|---|---|---|---|
| `validate` | 0 inspect | `document` (Agent IR object) | `{"status":"ok"}` or diagnostics envelope |
| `export` | 0 inspect | `source` (SAY source string), `program_id`?, `source_id`? | `{"document": <canonical Agent IR>}` |
| `explain` | 0 inspect | `source` | optimization report object (`report.toJson` shape) |
| `run` | 1 run_bounded | `document`, `stdin`?, `limits`? | §8.3-style envelope (see Response) |
| `run_source` | 1 run_bounded | `source`, `stdin`?, `limits`?, `optimized`? | same envelope as `run` |
| `compile` | 2 compile | — | **not offered in v1**: always `unsupported_operation` |

- `run`/`run_source` take limits only by *lowering* the server's
  configured maxima (below); fields are the §8 kinds
  (`steps`, `call_depth`, `input_bytes`, `text_bytes`,
  `output_bytes`), each a non-negative integer or `null`.
- `compile` is reserved: Level 2 exists as a permission concept, but
  no wire operation exercises it until a separate proposal covers
  output-path policy (a document must never name host filesystem
  paths through a second, implicit channel).
- `optimized: true` on `run_source` runs TFOLD-01/DCE-01 over the
  ICIR before interpretation is *not* meaningful (the interpreter
  executes HIR, pre-optimizer), so `run_source.optimized` is
  rejected in v1 rather than silently ignored. (Native execution
  through the wire is the deferred `compile` path.)

## Response envelope

One JSON object per request line, flushed immediately:

```json
{"id": "req-1", "status": "runtime_error",
 "error": {"kind": "DivisionByZero", "span": {...}},
 "output": "", "usage": {"steps": 4, ...}}
```

- `status` reuses the §8.3 vocabulary plus wire-only statuses:
  `ok`, `diagnostics`, `runtime_error`, `limit_exceeded`,
  `permission_denied` (reserved; v1 ops above cannot trigger it
  because level is implicit per op), `error`.
- `error` (status `error` only): `{"code": "SAY-WIRE-00X", "message": ...}`
  with codes allocated in the implementation slice and catalogued
  here on merge:
  - `SAY-WIRE-001` invalid_request — malformed JSON, bad envelope,
    unknown op/field, wrong types, unsupported wire `version`,
    limit above the server maximum.
  - `SAY-WIRE-002` request_too_large — line exceeds the byte cap
    (the remainder of the line is discarded to resynchronize).
  - `SAY-WIRE-003` unsupported_operation — `compile` in v1.
  - `SAY-WIRE-004` internal_error — unexpected host failure; the
    loop continues when recoverable.
- `output` is present on run results (captured stdout, may be
  partial after a trap/limit). Streaming run output is out of scope
  for v1 (captured mode matches the interpreter envelope).

### Response shapes as implemented (W2)

Every response is one compact JSON object per line with `id` and
`status` first. Authorization levels are implicit per operation.

| Op | Success fields (after `id`,`status`) | Failure/N/A |
|---|---|---|
| `validate` | none (`{"id":…,"status":"ok"}`) | `diagnostics` array (phase `validate`) |
| `run` | `output`, `usage` (plus `error`/`limit_kind` on run outcomes) | same `diagnostics` envelope |
| `run_source` | same as `run` | source `diagnostics` with `output:""` and zero usage |
| `export` | `document` (canonical Agent IR object) | source `diagnostics` |
| `explain` | report fields flattened: `instructions_before`, `instructions_after`, `pass_time_ns`, `records` | source `diagnostics` |
| `compile` | — | always `SAY-WIRE-003` |

- **Diagnostic phases:** document validation uses `validate`;
  source operations use `lex`, `parse`, and `check` in pipeline
  order. Each diagnostic is `{code, phase, severity, message, span}`.
- **Document diagnostics and spans:** an embedded `params.document`
  is re-serialized compactly before validation, so §8 diagnostic
  spans are positions in that compact serialization; validation
  limits (§10) still apply to it.
- **Limits:** omitted or `null` limit fields keep the server maximum
  (`eval.default_limits`); a numeric value above it is `SAY-WIRE-001`
  (never clamped); non-integer/negative values are also `001`.
- **`run_source.optimized`:** `false` is accepted as a no-op; `true`
  is rejected with `SAY-WIRE-001` (not silently ignored); a non-boolean
  is `001`.
- **Params validation:** unknown fields, wrong types, missing
  required fields, invalid `program_id` (must match the §5 id
  pattern; default `"say-program"`), and empty `source_id` are
  `SAY-WIRE-001`. `compile` is checked after envelope parsing and
  returns `SAY-WIRE-003` regardless of its params content.

## Bounds (server-side, all enforced before execution)

| Bound | Value | Basis |
|---|---|---|
| Request line bytes | 4 MiB | 1 MiB document cap (§10) + source/envelope headroom |
| Document / operation count / text sizes | §10 profile | parsed by the existing strict parser |
| Execution limits | host maxima, default = confirmed profile | per-request limits can only lower them (§8 asking for more is `SAY-WIRE-001`, clamped never) |
| Response line bytes | output is bounded by the run's own `output_bytes` limit | a response can therefore be large only when the run's output is |

Oversized lines are rejected with `SAY-WIRE-002` **without**
allocating proportionally to the offered bytes beyond the cap, and
the stream resynchronizes at the next newline.

## Versioning

Wire `0.1` tracks document `0.1`. The two version fields are
independent on purpose (a wire revision could ride over an unchanged
document version), but they bump together until a concrete reason to
split them exists. Unsupported wire versions are rejected
per-request; the server never guesses.

## Implementation slices after this decision

1. **W1 — serve loop + envelope:** line reader with the byte cap and
   resynchronization, envelope/field validation, dispatch skeleton
   returning `unsupported_operation` for unimplemented ops. — merged in
   PR #44.
2. **W2 — operations:** `validate`, `run`, `run_source`, `export`,
   `explain` wired to `say.host` with the `SAY-WIRE-*` catalogue
   finalized in code; `compile` returns `SAY-WIRE-003`. — merged in
   PR #45; response shapes recorded above.
3. **W3 — transcript tests:** piped stdin/stdout golden transcripts
   (ok, diagnostics, trap, limit, malformed line recovery, oversized
   line resync, EOF exit) through the real binary.

### Transcript fixtures (W3)

Golden transcripts live in `tests/transcripts/serve/` as paired `.in`
(request stream) and `.out` (exact expected stdout lines). The runner
`tests/serve_transcripts.zig` spawns the built `say` binary, pipes each
`.in` stream into `say serve`, closes stdin to signal EOF, and asserts
exit code 0, empty stderr, and byte-identical stdout. The oversized-line
case generates its >4 MiB input at runtime instead of committing a large
fixture. The runner is available as `zig build wire-transcripts` and is
part of `zig build test`; it receives the real executable path from the
build graph.

## Closure checklist

- [x] Transport chosen (JSON Lines over stdio, `say serve`).
- [x] Request/response envelopes and correlation ids decided.
- [x] Operations mapped to G3 levels; `compile` explicitly deferred.
- [x] Bounds (line cap, document limits, limit lowering-only rule)
  and resynchronization semantics decided.
- [x] Error catalogue shape (`SAY-WIRE-001…004`) decided.
- [x] Trust model recorded (local subprocess = operator; no auth in
  v1; network exposure needs its own gate).
- [x] W3 piped golden transcripts through the real binary (`zig build
  wire-transcripts`, also in `zig build test`).

On merge, design §8.2's "wire bindings not defined yet" sentence and
the gates record's G3 deferral note should be amended to point here
(done in the implementation PR, W1).
