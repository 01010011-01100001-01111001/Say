# SAY Agent Rules

SAY is an agent-native systems programming language. Its compiler is written in Zig.

## Toolchain

- Use Zig 0.17.1, pinned in `mise.toml` and `build.zig.zon`.
- Do not use development/nightly Zig builds.
- Run `zig build`, `zig build test`, and `zig fmt --check .` before committing.

## Engineering Rules

- Keep dependencies minimal; do not add a dependency without a clear need.
- Preserve existing architecture, naming, and conventions.
- Write tests before or alongside implementation.
- Never claim that a command or test succeeded unless it was actually executed and its output was observed.
- Avoid unrelated refactoring and keep changes focused.
- Do not implement language syntax or features without approval.
- Do not use an LLM or any external AI service at program runtime.
- Keep the future Agent-native IR and internal compiler IR architecturally separate.
- Document architectural decisions before making major design changes.

## Project Coordination Protocol

The repository is the single source of truth. Chat history is never
authoritative over repository files. Coordination uses Markdown and Git only —
no external project-management tools, issue boards, databases, or automation
services.

### Startup Protocol

Before starting any task, every AI agent and contributor must:

1. Run `git status` and identify the current branch; pull the latest `main`
   from the team remote before starting new work.
2. Read this `AGENTS.md`.
3. Read `docs/project/STATUS.md` (current state and active-work table).
4. Read `docs/project/ROADMAP.md` (milestones and dependencies).
5. Inspect the relevant architecture documents and ADRs for the task.
6. Check the STATUS.md active-work table for conflicting assignments and for
   other contributors modifying the same files.
7. Understand the task's scope, dependencies, and acceptance criteria.

If the repository contains conflicting or outdated information, investigate
before proceeding; do not silently pick one version.

### Task Ownership

- Every active task has a named owner (a person or agent identity; use
  `Unassigned` in STATUS.md when none is known — never invent an owner).
- Use a dedicated branch per independent task (for example
  `feat/m1-lexer-parser`, `docs/project-coordination`).
- Define the scope and expected result before starting.
- Never overwrite another contributor's uncommitted work. If files you need
  to change are being modified by someone else, coordinate first.

### Completion Protocol

After finishing a task:

1. Run the relevant tests (`zig build`, `zig build test`,
   `zig fmt --check .` for code changes) and report actual results.
2. Update `docs/project/STATUS.md` if the project state changed; update
   `docs/project/ROADMAP.md` if a milestone's status or scope changed.
3. Update relevant ADRs when architectural decisions change.
4. Summarize completed work and remaining issues concisely.
5. Prepare the change for review (commit on your branch and open a PR).
   A task is complete only when its acceptance criteria pass and the change
   is reviewed and merged — not merely when implementation ends.

### Collaboration Rules

- Each contributor pulls the latest `main` before starting new work.
- Use separate branches for independent tasks; keep changes focused.
- Avoid simultaneous modifications to the same files.
- Pull and review other contributors' merged changes regularly.
- Do not silently change another contributor's work or decisions; propose
  changes through PRs and ADR amendments.
- Keep STATUS.md synchronized with merged repository changes: update it in
  the same PR that changes project state whenever practical.

### Synchronization Rules

- `docs/project/STATUS.md` = current project state (snapshot, not a diary).
- `docs/project/ROADMAP.md` = long-term development plan (M0…M8).
- `AGENTS.md` (this file) = mandatory development and collaboration protocol.
- Architecture specifications and ADRs under `docs/architecture/`,
  `docs/language/`, and `docs/agent-ir/` remain authoritative for technical
  decisions. Do not duplicate entire task descriptions across these files;
  link to the owning document instead.
