# SAY Lexer / Parser Edge-Case Test Vectors (M0)

Status: **Normative fixtures for Milestone 1**. These vectors pin the
lexer algorithm (core spec §2.4), grammar disambiguation (§4), integer
edges (§7.2), and logical resource accounting (type-system §8). An M1/M2
implementation MUST reproduce every expected token stream, accept/reject
decision, and result below.

Conventions: inputs are shown as escaped strings (`\n` = LF, `\r` = CR,
`\t` = TAB) so invisible characters are explicit. Token streams omit span
details. `TEXT("…")` shows the decoded literal value; `<CR>` denotes a
carriage-return character inside a literal.

## 1. Lexical vectors (LEX)

| ID | Input | Expected |
|---|---|---|
| LEX-01 | `"if true:\n    say \"x\"\n"` | `IF TRUE COLON NEWLINE INDENT SAY TEXT("x") NEWLINE DEDENT EOF` |
| LEX-02 | `"if true:\n\n    # note\n    say \"x\"\n"` | Identical to LEX-01 (blank and comment-only lines ignored) |
| LEX-03 | `"say \"x\" # hi\n"` | `SAY TEXT("x") NEWLINE EOF` (trailing comment stripped) |
| LEX-04 | `"if true: # c\n    say \"x\"\n"` | Identical to LEX-01 |
| LEX-05 | `"if true:\n    if true:\n        say \"a\"\nsay \"b\"\n"` | `IF TRUE COLON NEWLINE INDENT IF TRUE COLON NEWLINE INDENT SAY TEXT("a") NEWLINE DEDENT DEDENT SAY TEXT("b") NEWLINE EOF` |
| LEX-06 | `"say \"x\""` (no final newline) | `SAY TEXT("x") NEWLINE(synthesized) EOF` |
| LEX-07 | `"if true:\n    say \"x\""` (no final newline) | `IF TRUE COLON NEWLINE INDENT SAY TEXT("x") NEWLINE(synthesized) DEDENT EOF` |
| LEX-08 | `"if true:\n"` | Tokens `IF TRUE COLON NEWLINE EOF`; **parser error**: empty block (expected `INDENT`) |
| LEX-09 | `"if true:\nsay \"x\"\n"` | Tokens as scanned; **parser error**: empty block (expected `INDENT`, found `SAY`) |
| LEX-10 | `"\tsay \"x\"\n"` and `"if true:\n\tsay \"x\"\n"` | **Lexical diagnostic**: tab in indentation; no token stream |
| LEX-11 | `"let\tx\tbe\t1\n"` | `LET ID(x) BE INT(1) NEWLINE EOF` (tabs as separators after first token are legal) |
| LEX-12 | `"say \"x\"\r\nsay \"y\"\r\n"` | `SAY TEXT("x") NEWLINE SAY TEXT("y") NEWLINE EOF` (CRLF ≡ LF) |
| LEX-13 | `"if true:\n        say \"a\"\n    say \"b\"\n"` | **Lexical diagnostic**: inconsistent dedent (4 ∉ stack `[0, 8]`) |
| LEX-14 | `"say \"a\"\n    say \"b\"\n"` | Lexer emits `INDENT` before second `SAY`; **parser error**: unexpected indent (no block header) |
| LEX-15 | `"# hi\n\n   \n"` | `EOF` only — valid empty program |
| LEX-16 | `"say \"x\"\rsay \"y\"\n"` | **Lexical diagnostic**: lone CR outside a literal |
| LEX-17 | `"say \"a\rb\"\n"` | `SAY TEXT("a<CR>b") NEWLINE EOF` (raw CR inside literal is content) |
| LEX-18 | BOM bytes + `"say \"x\"\n"` | Same tokens as LEX-06 with terminator; spans start at byte offset 3, column 1 |
| LEX-19 | `"if true: say \"x\"\n"` | Tokens `IF TRUE COLON SAY …`; **parser error**: expected `NEWLINE INDENT` after `:` (no same-line blocks) |
| LEX-20 | `"if true:\n    say \"a\"\nelse:\n    say \"b\"\n"` | `… SAY TEXT("a") NEWLINE DEDENT ELSE COLON NEWLINE INDENT SAY TEXT("b") NEWLINE DEDENT EOF` (`else` at the `if` indent) |

## 2. Grammar vectors (GR)

| ID | Input (source lines) | Expected |
|---|---|---|
| GR-01 | `say greet("World")` | Accepted: `greet` followed by `(` ⇒ call expression (not variable) |
| GR-02 | `count` (bare statement) | **Rejected**: expression statement that is not a call |
| GR-03 | `say a is less than or equal to b` | Accepted: one comparison `<=` (longest phrase match, not `<` + junk) |
| GR-04 | `say a is less than b is less than c` | **Rejected**: chained comparison |
| GR-05 | `say (a is less than b) is equal to true` | Accepted: parentheses group; boolean `==` boolean |
| GR-06 | `say not a is less than b` | Accepted as `not (a < b)` |
| GR-07 | `say not a and b` | Accepted as `(not a) and b` |
| GR-08 | `say x is not equal to y` | Accepted as one `!=` operator (phrase-internal `not`) |
| GR-09 | `repeat count() times:` + block | Accepted: count is a call, terminated by keyword `times` |
| GR-10 | `let isless be 1` | Accepted: `isless` is one identifier, not the `is …` phrase |
| GR-11 | `define answer returning integer:` + `return 40 + 2` | Accepted: no params, no `with` clause, returning function |
| GR-12 | Nested `if`/`else` (core §13.3 shape) | Accepted: `else` binds to nearest `if` at same indent |
| GR-13 | `say f (1)` (space before `(`) | Accepted as call: next token is `(` on the same line (GR-01 lookahead is token-based) |

## 3. Integer fixtures (INT)

Applied to programs that `say` the expression, with
`let m be -9223372036854775807 - 1` establishing `INT64_MIN` where needed.

| ID | Expression | Expected |
|---|---|---|
| INT-01 | `m % -1` | Output `0` (AUD-04 special case; no trap) |
| INT-02 | `m / -1` | Runtime error `IntegerOverflow` |
| INT-03 | `-m` | Runtime error `IntegerOverflow` |
| INT-04 | `9223372036854775807 + 1` | Runtime error `IntegerOverflow` |
| INT-05 | `9223372036854775807 - -1` | Runtime error `IntegerOverflow` |
| INT-06 | `m * -1` · `3037000500 * 3037000500` | Runtime error `IntegerOverflow` (each) |
| INT-07 | `9223372036854775807` · `m` | Outputs `9223372036854775807` · `-9223372036854775808` (exact boundaries accepted) |
| INT-08 | `5 % 0` · `5 / 0` | Runtime error `DivisionByZero` (each) |

## 4. Resource-accounting fixtures (RES)

Logical model: type-system §8. “Limit” cases state the single altered
limit; all others are unbounded. Equality with a limit is allowed;
exceeding it is `limit_exceeded` with the named `limit_kind`.

| ID | Program / input | Limits | Expected |
|---|---|---|---|
| RES-01 | `say "Hello, World!"` | `steps=1` | `limit_exceeded` (`steps`) at the literal charge; no output |
| RES-02 | Arithmetic example: `mutable count be 40` / `set count to count + 2` / `say count` | `steps=8` passes (output `42`); `steps=7` stops before the final variable charge, no output | Boundary equality passes |
| RES-03 | Repeat example (3 iterations, core §13.2 adapted) | `steps=21` passes; `steps=20` stops before final `say` value, no output | Loop-iteration charges included |
| RES-04 | Input example (`let name be read text` + greeting concat), input `Ada\n` | `text_bytes=24` passes (output `Hello, Ada!`); `text_bytes=23` stops `limit_exceeded` (`text_bytes`) at outer concat, input consumed, **no output** | Logical allocation: 3 + 10 + 11 |
| RES-05 | Same input program | `input_bytes=3` ⇒ `limit_exceeded` (`input_bytes`) before consumption (line incl. `\n` is 4 bytes); `input_bytes=4` passes | Input measured pre-consumption |
| RES-06 | Recursive countdown calling depth 3 | `call_depth=2` ⇒ `limit_exceeded` (`call_depth`) at third activation (invocation step charged first) | Depth = active activations |
| RES-07 | `say "Hello, World!"` | `output_bytes=13` ⇒ `limit_exceeded` (`output_bytes`), nothing written; `=14` passes | Whole-`say` check, no partial write |
| RES-08 | `while`/`break` example (core §13.5) | `steps=42` passes exactly (output `3`); `steps=41` stops before final `say` value charge | Condition re-checks charged |
