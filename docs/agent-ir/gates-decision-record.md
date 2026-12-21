# Agent IR Entry Gates G1–G3 — Decision Record (Draft)

Status: **Accepted** — gates G1–G3 are closed by this record together
with the ADR-0003 amendment in the same change. The Agent IR remains
labeled experimental (version `0.1`) until the `1.0` criteria are met;
they were reviewed at M7 close and remain unmet (see the M7 close-out
version governance decision below). M3 implementation starts only
after this merges (implementation-roadmap M3 entry gates).

M2 is complete (checker/Typed HIR PR #8, interpreter PR #9, resource
accounting PR #10), so Typed HIR — the convergence point both front
doors target (overview §5) — now exists to design the gates against.

## G1 (AUD-06) — Machine-readable schema

**Decision:** the v0.1 document format is frozen *as a draft for M3
implementation* by the closed JSON Schema (draft 2020-12) in
[`schema-v0.1.schema.json`](schema-v0.1.schema.json), derived directly
from design §§3–6:

- Envelope: exactly `format` (`"say-agent-ir"`), `version`, `program_id`,
  `functions`, `entry`, plus optional `source_id`. No other top-level
  fields; unknown fields anywhere are rejected (`additionalProperties:
  false` on every object kind).
- `version` is the constant `"0.1"` in this schema revision. The
  supported-version set for the M3 validator is exactly `{"0.1"}`:
  unsupported majors and unsupported minors are rejected (design §9).
  A version bump requires a schema PR that changes the constant, the
  validator's supported set, and the round-trip corpus together.
- Every statement/expression kind has a closed field set with
  required/optional fields exactly as in design §4.1/§4.2.
  `else` is required on `if` (may be `[]`) and `declared_type` is
  required on `let` (may be `null`) — one canonical shape, answering
  design §13 question 3 in favour of strictness.
- Identifier patterns are the §5 patterns; `name` fields additionally
  exclude the §3.1 reserved words (via `not: enum`), which JSON
  Schema can express directly.
- Integer literals are decimal strings matching
  `^(0|-?[1-9][0-9]*)$` (design §4.2.1); the signed-64 range check is
  a validator rule (a grammar pattern cannot bound the magnitude).
- Spans, when present, require all seven fields with the §6 bounds
  (`line`/`column`/`end_*` ≥ 1, byte offsets ≥ 0). Exporters MUST emit
  spans on every operation when exporting from human source; agent-
  constructed documents may omit them (design §6, §13 question 5
  answered: required on export, optional on import).
- Literal-size measurement basis (G1 requirement): decoded UTF-8 byte
  lengths — a `text_literal` counts its string's UTF-8 bytes; an
  `integer_literal` counts its decimal string's bytes (all ASCII).
  Document limits adopt the §10 profile as validator defaults
  (document 1 MiB; 20,000 operations; nesting depth 256; single text
  literal 64 KiB; sum of text literals 1 MiB). Execution limits were
  already confirmed at M2 as `eval.default_limits` with the same
  profile numbers.

**What the schema cannot express** (validator rules, design §8 — this
list is the normative remainder, so nothing is silently dropped):

1. Uniqueness of operation ids, symbol ids, and function ids;
   function-name uniqueness; no variable shares a name with a function.
2. Reference/scope resolution under sequential visibility (§5.3);
   every `variable`/`set` symbol exists and is in scope; every `call`
   function id exists.
3. `result_type` recomputation for `variable`, `call`, `binary`, and
   `unary` nodes (literal kinds pin their own via `const`); supplied
   types must match exactly — including the blanket rule that a unit
   call appears only inside `expression_statement`, and that
   `expression_statement.value` is a `call`.
4. Control rules: `break`/`continue` only inside loops, `return` only
   in non-unit functions with matching type, the structural fall-off
   rule, and unreachable-statement rejection.
5. Integer-string range (signed 64-bit) beyond the pattern.
6. Span/source consistency when source bytes are available (§6).

**Evidence:** the schema was validated as legal Draft 2020-12 and run
against the design's own examples: all 7 complete documents in
`design-v0.1.md` (§3 envelope + §11.1–§11.6) validate, and mutated
copies (unknown field, `result_type` lie shape, non-string integer
value, malformed id) are rejected. The two non-document snippets (the
§6 span fragment and the §8.3 result envelopes) are fragments, not
documents, by design.

**Closure condition:** this record merged + ADR-0003 amended. The M3
validator then implements §8 rules 1–7 with the schema as its
structural layer; the §11 examples become corpus seeds.

## G2 (AUD-07) — Identifier stability and merge policy

**Decision:**

1. **Preservation through import/export (the G2 requirement):** valid
   caller-chosen ids are preserved verbatim. Canonicalization
   (design §7) normalizes formatting and key order only — it never
   renumbers. An exporter importing an agent document and re-exporting
   it emits the same operation ids, symbol ids, function ids, and
   `program_id` it received. (Renumbering happens only when an
   exporter *creates* ids, i.e. source → Agent IR export, which uses
   the canonical prefixed sequences of §7.)
2. **Namespaces stay separate** (operation / symbol / function /
   program), as in §5. Internal Typed HIR symbol ids are a separate
   numbering; the importer keeps a correspondence from caller symbol
   ids to HIR symbols so re-export can restore the caller's ids.
3. **Merge policy (decided now, implemented only if/when merge tooling
   is offered):** merging two documents requires an explicit,
   recorded re-id mapping for every colliding id in each namespace;
   non-colliding ids are preserved. `program_id` namespacing alone is
   **not** sufficient (ids are not required to embed it). A merge
   that cannot produce the mapping (e.g. duplicate function names
   across documents) is rejected rather than silently renamed.
   No merge/edit API is part of M3 scope.

**Closure condition:** recorded here + ADR-0003 amended. The M3
round-trip corpus must include an id-preservation test
(import → export is identity up to canonical formatting).

## G3 (AUD-11) — Host contract, permissions, report schema

**Decision (logical contract; library-level for M3, no wire protocol
in M3):**

- **Operations** (design §8.2): `validate` (document → diagnostics or
  Typed HIR), `import` (document → Typed HIR, same validation),
  `export` (Typed HIR → canonical document), `run` (document +
  supplied input bytes + limits → §8.3 result envelope), and
  `report` (deferred to M6, see below). M3 exposes these as library
  operations over documents/HIR; any network or IPC binding is a
  later, separately gated surface.
- **Permission levels:**
  - *Level 0 — inspect:* validate/import/export only. Documents are
    pure data; parsing and validation execute nothing and call no
    external services, bounded by the §10 document limits with strict
    JSON parsing (duplicate keys and lone surrogates rejected, §2).
  - *Level 1 — run bounded:* `run` under finite limits (default
    profile, host may lower). The only I/O is host-mediated: input
    bytes supplied by the caller, captured output returned in the
    envelope. No filesystem, network, environment, or process access.
  - *Level 2 — compile:* producing native executables. **Not offered
    by M3**; it inherits the M5/G4 backend-safety gate (ADR-0002) and
    GR- maturity of the format.
- **Atomicity:** no patch/edit operations in M3. Agents submit whole
  documents; validation is total and atomic (a document is accepted
  whole into Typed HIR or rejected with the full diagnostic list).
  Partial edits are how *agents* work on documents between calls,
  not a host operation.
- **Result/diagnostic envelopes:** as §8.3 — diagnostics carry stable
  `SAY-VAL-*` codes (catalogue drafted with the M3 validator),
  `operation_id` and/or `span`; run results use `status` ∈
  {`ok`, `diagnostics`, `runtime_error`, `limit_exceeded`} with
  `usage` counters from the §8 accounting model. Envelopes are host
  results, never part of the program document.
- **Optimization report schema (deferred detail, fixed shape now):**
  a sibling metadata envelope (design §8.4) emitted only by M6 runs,
  carrying per-transform records: rule id, operation ids affected,
  preconditions checked, verification status, and measured
  cost/benefit — rationale fields, not just kinds and sizes. The
  detailed JSON shape is specified with the M6/G5 cost model; M3
  reserves the envelope slot and defines nothing further.
- **Trust boundary:** documents are untrusted input. The validator
  must complete within the §10 limits with bounded work; the runner
  enforces finite limits by default; nothing in a document can name
  a host resource beyond its supplied input bytes.

**Closure condition:** recorded here + ADR-0003 amended for the
schema/host parts due before M3 (wire bindings, Level 2, and the
report's detailed shape explicitly remain gated to their milestones).
The wire binding was later decided at M7 in `wire-api-decision.md`
(JSON Lines over stdio; implementation slices W1–W3, issue #18).

## M3 exit versioning decision

The format stays at version `0.1` through M3 and M7's public-API
work; there is no compatibility promise across minors before `1.0`
(design §9). The validator supports exactly `{"0.1"}`. A version bump
requires a schema PR that changes the schema constant, the validator's
supported set, and the round-trip corpus together, with a migration
note. Criteria for a future `1.0` (all required): a public host API is
offered (M7), Level 1 bounded-run bindings are stable, at least one
`0.x` minor has usage data reviewed against the §10 profile limits,
and old-version documents are either migrated or explicitly rejected
with a documented path. Until then, `0.1` is the only supported
version and exporters always emit it.

## M7 close-out version governance decision

At M7 close (PR #46, 2026-12-21), the Agent IR format remains version
`0.1`; it is **not** bumped to `1.0`. The `1.0` criteria from the
section above are not all met:

- **Public host API offered — yes:** library host operations
  (`say.host`), the `say` CLI, and wire protocol `0.1` (`say serve`,
  W1–W3, PR #44/#45/#46).
- **Level 1 bounded-run bindings stable — no:** wire `0.1` was
  implemented in this milestone and remains experimental under the same
  no-compatibility-promise governance as the document format.
- **At least one `0.x` minor has usage data reviewed against the §10
  profile limits — no:** no usage data has been collected and reviewed
  yet.
- **Old-version migration or explicit rejection path documented — yes:**
  unsupported versions are rejected deterministically, and a version
  bump requires a schema PR with a migration note.

Bumping to `1.0` now would promise compatibility without stable
bindings or reviewed usage data. `0.1` remains the only supported
version and exporters always emit it. Revisit at M8 beta criteria once
binding stability and usage data exist.

## M8 beta version review

At M8 close (PR #48, 2026-12-21), the beta criteria report
(`docs/project/BETA-CRITERIA.md`) confirmed the decision: the wire
binding is now covered by CI conformance/transcript checks but has no
stability history or reviewed usage data yet. No `1.0` bump is made;
`0.1` remains the only supported version for the beta. Revisit after
real usage data is collected and reviewed against the §10 profile
limits.

## Not decided here (explicitly deferred)

- Version governance beyond "bump = schema PR + corpus update":
  support windows and the `1.0` criteria (design §9/§13) — due at M3
  exit with usage data.
- Streaming/partial documents for very large programs (§13 Q6) —
  out of scope until the size profile is proven too small.
- Any public/multi-document merge tooling (G2 policy above is the
  precondition, not an implementation commitment).
