# SAY Versioning and Documentation Policy

Status: active for the v0.1 beta preparation line (M8, 2026-12-21).

SAY has four versioned surfaces that are independent even when they
move together. This policy states how each changes and what
documentation must change with it.

## 1. Compiler / CLI package (`0.1.0`)

- Recorded in `build.zig.zon` and `src/root.zig`; reported by
  `say --version`.
- While the compiler is `0.x`, minor releases may include breaking CLI
  or library changes; patch releases are compatible fixes. Every
  observable breaking change is called out in the release notes and
  the relevant decision record.
- `1.0.0` is not declared until the beta criteria and release checklist
  pass for the full intended public surface.

## 2. Agent IR document format (`0.1`)

- The format is **experimental** at version `0.1` with no
  compatibility promise across minors. The schema constant
  (`docs/agent-ir/schema-v0.1.schema.json`) and the validator's
  supported set are exactly `{"0.1"}`.
- A format bump requires one coordinated PR that changes the schema
  constant, the validator supported-version set, the round-trip corpus,
  and a migration note. Unsupported versions are rejected
  deterministically; the server/exporter never guesses.
- The `1.0` criteria are defined in
  `docs/agent-ir/gates-decision-record.md`: a public host API,
  stable Level 1 bounded-run bindings, at least one `0.x` minor with
  usage data reviewed against the §10 profile limits, and a documented
  old-version migration/rejection path. They were reviewed at M7
  close-out and remain unmet, so `0.1` stays in force.

## 3. Wire protocol (`0.1`)

- `say serve` speaks JSON Lines over stdio with wire version `"0.1"`
  (`docs/agent-ir/wire-api-decision.md`). Its version field is separate
  from the document version on purpose, though the two are bumped
  together until a concrete reason to split them exists.
- Breaking envelope/operation changes require updating the decision
  record, `src/wire.zig`, and the golden transcripts under
  `tests/transcripts/serve/`; unsupported versions are rejected
  per-request.

## 4. Diagnostic codes (`SAY-*`)

- Codes are assigned per phase and **stable once assigned**:
  `SAY-LEX-*`, `SAY-PARSE-*`, `SAY-SEM-*`, `SAY-VAL-*`, `SAY-ICE-*`,
  `SAY-WIRE-*`. New codes append at the end of their phase range;
  removing or renumbering a code is a breaking change requiring an ADR
  amendment.
- `docs/diagnostics-catalogue.md` is the canonical list and is frozen
  per format version; every listed code must have a named emission
  test before a release.

## Documentation rules

- `README.md` is the entry point: it links the architecture set, the
  current project status/roadmap, the diagnostics catalogue, the wire
  decision, and the benchmark report. The exact local fuzzing commands
  are documented there: `zig build fuzz -- <iterations>` for the
  project mutation runner and
  `zig build -Doptimize=ReleaseSafe --fuzz=<limit> test` for the Zig
  builtin fuzzer (ReleaseSafe avoids the Zig 0.17.1 Debug harness bug).
- `docs/project/STATUS.md` is the current-state snapshot and is updated
  in the same PR that changes project state. `docs/project/ROADMAP.md`
  is updated when a milestone's status or scope changes.
- Architectural decisions are recorded as ADRs under
  `docs/architecture/decisions/`; changes are amendments, never silent
  edits. `docs/project/BETA-CRITERIA.md` and
  `docs/project/RELEASE-CHECKLIST.md` are re-evaluated for every
  release.

## Deprecation and migration

Before `1.0`, there is no multi-version support window: only the
current version is accepted, older versions are rejected with a
deterministic diagnostic, and any future migration path is documented
in the same change that introduces a new version. Feature deferrals
(core spec §14) remain out of scope until their own proposals.
