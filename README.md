# Say
A simple, agent-native programming language implemented in Zig (`0.17.1`).

## Compiler & Engine Architecture (v0.1.0)

| Module | File | Responsibility |
|---|---|---|
| `say-source` | [src/source.zig](src/source.zig) | UTF-8 validation, 1-based line/column spans, 4-space indentation pass, comment preservation, diagnostics (`E001`–`E060`) |
| `say-syntax` | [src/syntax.zig](src/syntax.zig) | Recursive descent parser, precedence climbing, error recovery, canonical formatter (`say fmt`) |
| `say-check` | [src/check.zig](src/check.zig) | Scoped symbols, static types (`Integer`, `Boolean`, `Text`), forward calls, recursion cycle detection (`E040`), typed HIR |
| `say-eval` | [src/eval.zig](src/eval.zig) | Independent checked reference interpreter oracle (no planner or closed forms) |
| `say-graph` | [src/graph.zig](src/graph.zig) | SSA basic-block intent graph with explicit effect tokens and full CFG/dominance/effect verifier |
| `say-plan` | [src/plan.zig](src/plan.zig) | Verified guarded algebraic rules (`SUM-01`, `SQ-01`), proof records, and schema v1 JSON explain output |
| `say-native` | [src/native.zig](src/native.zig) | Checked C11/LLVM intrinsic code generator + embedded runtime, compiled via `zig cc` with atomic artifact rename |
| `say-cli` | [src/main.zig](src/main.zig) | CLI commands (`new`, `check`, `run`, `build`, `explain`, `fmt`, `test`) and standard exit codes (`0`–`4`) |

## Quick Start

```powershell
# Run all unit, fixture (F01-F14), verifier, and differential tests
zig build test

# Run the built-in CLI fixture suite
.\zig-out\bin\say.exe test

# Explain the optimization plan for the squares demo
.\zig-out\bin\say.exe explain examples\squares.say --json

# Run with the reference interpreter
echo 4 | .\zig-out\bin\say.exe run examples\squares.say --interpret

# Build and run natively (optimized with SQ-01)
.\zig-out\bin\say.exe build examples\squares.say --release -o squares.exe
echo 4 | .\squares.exe
```

## Architecture Documentation

- [Core language specification v0.1](docs/language/core-v0.1.md)
- [Compiler architecture overview](docs/architecture/overview.md)
- [Type system and memory model](docs/architecture/type-system.md)
- [Agent IR design v0.1](docs/agent-ir/design-v0.1.md)
- [Execution flows](docs/architecture/execution-flows.md)
- [Implementation roadmap](docs/architecture/implementation-roadmap.md)
- [Architecture decision records](docs/architecture/decisions/)
- [M0 audit resolution report](docs/architecture/audit-resolution-m0.md)
- [Lexer/parser test vectors](docs/architecture/lexer-parser-test-vectors.md)
