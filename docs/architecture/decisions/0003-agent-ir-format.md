# ADR-0003: Public Agent IR format (JSON, structured operations)

Status: **Proposed**.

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

## Decision (proposed)

Adopt **JSON** documents with a closed v0.1 schema: envelope
(`format`/`version`/`program_id`/`functions`/`entry`), operations with
stable ids, symbol-id variable references, typed expression results that
the validator recomputes and checks, integer literals as decimal strings,
structured control flow only, and canonical deterministic serialization
(design doc §§3–7). Strict version rejection (§9 of the design doc).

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

## Unresolved questions

- Governance of version bumps and the criteria for `1.0` (design §13).
- Merge/re-id policy when an agent combines documents (§13.1).
- Whether spans become required on exported documents.
- Profile limit values (design §10) pending usage data.
