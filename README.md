# Say
A simple, agent-native programming language

## Architecture v0.1 (M0 baseline)

The initial language and compiler architecture is documented in:

- [Core language specification v0.1](docs/language/core-v0.1.md)
- [Compiler architecture overview](docs/architecture/overview.md)
- [Type system and memory model](docs/architecture/type-system.md)
- [Agent IR design v0.1](docs/agent-ir/design-v0.1.md)
- [Execution flows](docs/architecture/execution-flows.md)
- [Implementation roadmap](docs/architecture/implementation-roadmap.md)
- [Architecture decision records](docs/architecture/decisions/)
- [M0 audit resolution report](docs/architecture/audit-resolution-m0.md)
- [Lexer/parser test vectors](docs/architecture/lexer-parser-test-vectors.md)

Status: M0 audit corrections are recorded — the lexer/parser and
reference-interpreter semantics are the accepted baseline for Milestones
1–2. The Agent IR format remains experimental behind its M3 gates, and
the native backend and optimizer are deferred. No compiler features are
implemented yet beyond the bootstrap.
