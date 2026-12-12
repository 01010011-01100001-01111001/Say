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
