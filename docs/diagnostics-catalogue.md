# Diagnostic Catalogue

Every `SAY-*` diagnostic code, its producing phase, and its meaning.
Codes are assigned per phase at the phase's origin milestone and are
**stable once assigned**: removing or renumbering a code is a breaking
change requiring an ADR amendment. New codes append at the end of
their phase range.

Catalogue status: **frozen for format version 0.1 at M8** (2026-12-21).

Coverage rule (M8 acceptance): **every code below has a named test
that asserts its emission** — via `expectParseCode` (parser),
`expectImportCode` (validator), `expectVerifyCode` (ICIR verifier),
direct `code == .tag` assertions in the lexer/checker suites, the
wire catalogue test (envelope error helper + W1/W2/W3 transcripts),
and the CLI internal-failure test (`SAY-ICE-000`). The audit that
closed the last gaps (PARSE-003/006/007/009/010/011,
VAL-012/014/016/017/019/020/021/024/025, ICE-003) is recorded in the
catalogue PR's test additions; `src/root.zig` explicitly references
`wire.zig` in its test block so the wire suite is part of the normal
`zig build test` run. Re-running a tag-vs-test-region scan over the
phase modules reproduces the zero-gap result.

Rendering: `path:line:col: error[SAY-XXX-NNN]: message` on stderr for
CLI commands; structured `{code, phase, severity, message, span}`
in JSON envelopes (`say run --json`, `say validate --json`, host
operations).

## SAY-LEX — lexer (`src/source.zig`)

| Code | Name | Meaning |
|---|---|---|
| SAY-LEX-001 | `invalid_utf8` | Source bytes are not valid UTF-8 |
| SAY-LEX-002 | `tab_in_indentation` | Tab character used in indentation |
| SAY-LEX-003 | `inconsistent_dedent` | Dedent to a level not on the indent stack |
| SAY-LEX-004 | `lone_carriage_return` | CR not followed by LF |
| SAY-LEX-005 | `invalid_character` | Character outside the language alphabet |
| SAY-LEX-006 | `malformed_integer_literal` | Integer literal is malformed |
| SAY-LEX-007 | `integer_literal_out_of_range` | Integer literal exceeds signed 64-bit range |
| SAY-LEX-008 | `unterminated_text_literal` | Text literal is never closed |
| SAY-LEX-009 | `invalid_escape_sequence` | Unknown escape sequence in a text literal |

## SAY-PARSE — parser (`src/syntax.zig`)

| Code | Name | Meaning |
|---|---|---|
| SAY-PARSE-001 | `unexpected_token` | Token cannot start/continue a construct here |
| SAY-PARSE-002 | `expected_indent` | Block header not followed by an indented block |
| SAY-PARSE-003 | `expected_dedent` | Block ends (EOF) without a dedent |
| SAY-PARSE-004 | `chained_comparison` | Comparisons do not chain (`a < b < c`) |
| SAY-PARSE-005 | `non_call_expression_statement` | Expression statement is not a call |
| SAY-PARSE-006 | `expected_identifier` | Identifier expected (binding/parameter/function name) |
| SAY-PARSE-007 | `expected_type` | Type expected (`integer`, `boolean`, or `text`) |
| SAY-PARSE-008 | `expected_newline_after_colon` | Block content starts on the header line |
| SAY-PARSE-009 | `expected_expression` | Expression expected |
| SAY-PARSE-010 | `expected_colon` | `:` expected to open a block |
| SAY-PARSE-011 | `expected_times` | `times` expected after a `repeat` count |
| SAY-PARSE-012 | `deep_nesting_exceeded` | Nesting depth exceeds the parser limit (256) |

## SAY-SEM — semantic checker (`src/check.zig`)

| Code | Name | Meaning |
|---|---|---|
| SAY-SEM-001 | `duplicate_function_definition` | Two functions with the same name |
| SAY-SEM-002 | `duplicate_parameter` | Parameter name repeated in one signature |
| SAY-SEM-003 | `redeclaration_in_same_scope` | Binding name redeclared in the same scope |
| SAY-SEM-004 | `binding_name_matches_function` | Binding name collides with a function name |
| SAY-SEM-005 | `undeclared_variable` | Variable not declared in scope |
| SAY-SEM-006 | `undeclared_function` | Call to an undefined function |
| SAY-SEM-007 | `assignment_to_immutable` | `set` on an immutable binding |
| SAY-SEM-008 | `type_mismatch` | Value type does not match the declared/expected type |
| SAY-SEM-009 | `operand_type_mismatch` | Operand types invalid for the operator |
| SAY-SEM-010 | `argument_count_mismatch` | Argument count differs from the signature |
| SAY-SEM-011 | `argument_type_mismatch` | Argument type differs from the parameter type |
| SAY-SEM-012 | `return_outside_function` | `return` outside any function |
| SAY-SEM-013 | `return_in_procedure` | `return` with a value in a unit procedure |
| SAY-SEM-014 | `return_type_mismatch` | Returned type differs from the declared result type |
| SAY-SEM-015 | `function_may_fall_off_end` | Typed function can end without returning |
| SAY-SEM-016 | `break_outside_loop` | `break` outside a loop body |
| SAY-SEM-017 | `continue_outside_loop` | `continue` outside a loop body |
| SAY-SEM-018 | `unreachable_statement` | Statement after a definitely-exiting statement |
| SAY-SEM-019 | `procedure_used_as_value` | Unit procedure call used as a value |
| SAY-SEM-020 | `function_used_as_value` | Typed function referenced as a value, not called |

## SAY-VAL — Agent IR validator (`src/agent_ir.zig`)

Structural phase (strict JSON + closed schema):

| Code | Name | Meaning |
|---|---|---|
| SAY-VAL-001 | `invalid_utf8` | Document bytes are not valid UTF-8 |
| SAY-VAL-002 | `duplicate_key` | Duplicate key in a JSON object |
| SAY-VAL-003 | `lone_surrogate` | Lone UTF-16 surrogate in a JSON string |
| SAY-VAL-004 | `invalid_json` | Malformed JSON |
| SAY-VAL-005 | `limit_exceeded` | Document size/count/text interval/depth limit exceeded |
| SAY-VAL-006 | `schema_violation` | Closed-schema violation (missing/unknown field, wrong kind) |

Semantic phase (mirrors SAY-SEM, after decoding):

| Code | Name | Meaning |
|---|---|---|
| SAY-VAL-007 | `duplicate_identifier` | Document-global identifier reused |
| SAY-VAL-008 | `duplicate_function_name` | Two functions share a name |
| SAY-VAL-009 | `binding_name_matches_function` | Binding name collides with a function name |
| SAY-VAL-010 | `undeclared_symbol` | Symbol not declared in scope |
| SAY-VAL-011 | `undeclared_function` | Function id/name not defined |
| SAY-VAL-012 | `redeclaration_in_same_scope` | Binding name redeclared in the same scope |
| SAY-VAL-013 | `assignment_to_immutable` | `set` on an immutable binding |
| SAY-VAL-014 | `type_mismatch` | Initializer/assigned/condition/count type mismatch |
| SAY-VAL-015 | `operand_type_mismatch` | Operand types invalid for the operator |
| SAY-VAL-016 | `argument_count_mismatch` | Argument count differs from the signature |
| SAY-VAL-017 | `argument_type_mismatch` | Argument type differs from the parameter type |
| SAY-VAL-018 | `result_type_mismatch` | Declared `result_type` differs from the recomputed type |
| SAY-VAL-019 | `return_outside_function` | `return` outside any function |
| SAY-VAL-020 | `return_in_procedure` | `return` with a value in a unit procedure |
| SAY-VAL-021 | `return_type_mismatch` | Returned type differs from the declared result type |
| SAY-VAL-022 | `function_may_fall_off_end` | Typed function can end without returning |
| SAY-VAL-023 | `break_outside_loop` | `break` outside a loop body |
| SAY-VAL-024 | `continue_outside_loop` | `continue` outside a loop body |
| SAY-VAL-025 | `unreachable_statement` | Statement after a definitely-exiting statement |
| SAY-VAL-026 | `procedure_used_as_value` | Unit procedure call used as a value |
| SAY-VAL-027 | `expression_statement_not_call` | Expression statement wraps a non-call |
| SAY-VAL-028 | `integer_literal_out_of_range` | Integer literal exceeds signed 64-bit range |
| SAY-VAL-029 | `span_inconsistent` | Span is internally inconsistent (end before start, etc.) |

## SAY-ICE — ICIR verifier (`src/icir.zig`)

Internal-invariant codes: emitted only for corrupted/lowered IR,
never for user source. The CLI maps lowering/verifier *failures*
(themselves not user diagnostics) to:

| Code | Name | Meaning |
|---|---|---|
| SAY-ICE-000 | *(CLI-internal)* | Internal lowering/verification failure (compiler bug guard) |
| SAY-ICE-001 | `invalid_register` | Register index out of range |
| SAY-ICE-002 | `duplicate_definition` | Register defined twice |
| SAY-ICE-003 | `undefined_register` | Register used before definition on some path |
| SAY-ICE-004 | `type_mismatch` | Register/instruction type inconsistency |
| SAY-ICE-005 | `invalid_block_target` | Terminator targets a nonexistent block |
| SAY-ICE-006 | `loop_structure_invalid` | Loop header/body/exit structure broken |
| SAY-ICE-007 | `effect_annotation_mismatch` | Effect annotations disagree with the instruction |
| SAY-ICE-008 | `summary_inconsistent` | Function effect summary inconsistent with blocks |
| SAY-ICE-009 | `missing_span` | Trapping instruction without a source span |

## SAY-WIRE — wire protocol server (`src/wire.zig`)

Envelope-level errors carry no source span; tests assert the code and
the compact JSON response shape / correlation id. Decided in
`docs/agent-ir/wire-api-decision.md`.

| Code | Name | Meaning |
|---|---|---|
| SAY-WIRE-001 | `invalid_request` | Malformed JSON, bad envelope, unknown op/field, wrong types, unsupported version, or limit above the server maximum |
| SAY-WIRE-002 | `request_too_large` | Request line exceeds the byte cap; stream resynchronizes at the next newline |
| SAY-WIRE-003 | `unsupported_operation` | `compile` is not offered in wire `0.1` |
| SAY-WIRE-004 | `internal_error` | Unexpected recoverable host failure; the loop continues |

## Reserved ranges

- No reserved `SAY-*` ranges remain for v0.1.
- Runtime kinds (`DivisionByZero`, `StepLimitExceeded`, …) are not
  `SAY-*` codes: they are the §8 vocabulary carried in the `kind` /
  `limit_kind` fields of run envelopes.
