# ADR-0003: Public Agent IR format (JSON, structured operations)

Status: **Accepted** (gates G1–G3 closed at M3 entry;
`docs/agent-ir/gates-decision-record.md`). The JSON structured-operation
format and its closed v0.1 schema
(`docs/agent-ir/schema-v0.1.schema.json`) are frozen for M3
implementation. The format remains labeled **experimental** (version
`0.1`) until the `1.0` criteria are met at M3 exit; there is no
compatibility promise across minors before then (design §9).

## Context

Agents must construct, inspect, validate, and modify SAY programs
structurally. The public interface must be stable and versioned, and must
converge with the human source frontend onto the same typed semantics
(`docs/agent-ir/design-v0.1.md`).

## Problem

Choose the public interchange format and document shape: encoding,
granularity (tree vs. flat graph), typing discipline, and identifier
scheme.

## Considered alternatives

- **JSON, structured operation tree (blocks nested, ids + symbol refs).**
- **JSON, flat SSA-style graph mirroring a plausible ICIR.** Rejected: it
  would freeze internal-compiler design choices into a public contract
  and make partial edits by agents error-prone (dominance, phi nodes,
  block surgery).
- **YAML.** Rejected for v0.1: anchors/tags/implicit typing complicate
  strict validation and canonicalization.
- **Binary format (MessagePack/protobuf/custom).** Rejected as premature:
  opaque to inspect/diff, tooling burden, no size problem yet.
- **Zig-native structs only, no wire format.** Rejected: agents are not
  Zig code; the interface must be language-neutral text.

## Decision (deferred; experimental direction)

Retain **JSON** documents with a closed v0.1 schema as the experimental
candidate: envelope (`format`/`version`/`program_id`/`functions`/`entry`),
operations with ids, symbol-id variable references, typed expression
results that the validator recomputes and checks, integer literals as
decimal strings, structured control flow only, and canonical deterministic
serialization (design doc §§3–7). Strict version rejection (§9). This
direction is **not** frozen: gate G1 (AUD-06, machine-readable schema),
G2 (AUD-07, identifier stability/merge policy — valid caller ids must be
preserved through import/export), and G3 (AUD-11, host protocol) must
close before M3 implementation or any stability claim.

## Consequences

- Agents get inspectable, diffable, tool-friendly documents; partial
  edits are local (rename a symbol, replace a subtree).
- The schema is a long-term maintenance surface: every field is a promise
  or a migration. Closed-schema strictness forces explicit version bumps
  instead of silent misreading.
- JSON's number problem is designed around (string integers); duplicate-
  key and surrogate pitfalls must be handled by conforming parsers.
- Humans almost never read raw Agent IR; the human source remains the
  friendly surface. Export exists for agent inspection, not for editing
  by hand.

## Closed by the gate decisions (M3 entry)

- Machine-readable schema completeness (G1): closed by
  `schema-v0.1.schema.json` plus the semantic-rule remainder listed in
  the gates decision record.
- Identifier stability through edits and merge/re-id policy (G2):
  closed — caller ids preserved through import/export; merge (future
  tooling only) requires an explicit re-id mapping.
- Host-operation contract and permissions (G3): closed for the M3
  schema/host parts (Level 0 inspect / Level 1 bounded run; Level 2
  compile remains gated on M5/G4; optimization-report detail on
  M6/G5). Any public wire API still requires its own review.
- Whether spans become required on exported documents: decided at G1
  — required on source export, optional on agent-authored import.

## Still open

- Governance of version bumps and the criteria for `1.0` (design §13):
  decided at M3 exit — remain at `0.1` (only supported version) until
  the `1.0` criteria in the gates decision record are all met (public
  API at M7, stable Level 1 bindings, reviewed usage data, migration
  path); see `gates-decision-record.md` §M3 exit versioning decision.
- Profile limit values (design §10) pending usage data. (Assigned: M3,
  revisited at M7.)
