# SAY Core Language Specification v0.1

Status: **Proposed specification**. This document is a design proposal for
review. It is not an approved or frozen language specification, and it does
not describe an implemented compiler.

The key words **MUST**, **MUST NOT**, **SHOULD**, and **MAY** are normative
within this proposal.

## 1. Scope

SAY v0.1 is intentionally small. It defines:

- lexical structure and indentation-based blocks;
- immutable and mutable variable bindings;
- integer, boolean, and text values;
- arithmetic, comparison, and logical expressions;
- procedures and value-returning functions defined at the top level;
- conditions, bounded repetition, condition loops, `break`, and `continue`;
- line-oriented standard input and standard output;
- static scope, type checking, runtime errors, and termination behavior.

SAY v0.1 deliberately does **not** define:

- collections, records, pointers, references, or closures;
- user-defined types, generics, modules, imports, or overloading;
- floating-point or arbitrary-precision numbers;
- exceptions or user-defined error handling;
- concurrency, coroutines, or threads;
- unrestricted natural-language parsing;
- object-oriented programming;
- text indexing, slicing, searching, or mutation of text values;
- compilation to native code.

The absence of a feature from v0.1 is a deliberate scope boundary, not a
promise that the feature will exist later.

## 2. Source text

### 2.1 Encoding and lines

A SAY source file MUST be valid UTF-8. A single UTF-8 byte-order mark at the
very beginning of the file MAY be present and is ignored by the lexer; source
spans still refer to positions in the original input.

Input bytes are divided into lines by `\n`. A `\r` immediately before `\n`
is treated as part of the line ending and not as source content. A lone `\r`
outside a text literal is a lexical error.

### 2.2 Comments

A `#` outside a text literal starts a comment that extends to, but does not
include, the end of the line. Comments have no semantic effect.

### 2.3 Whitespace and indentation

Tabs MUST NOT be used for indentation. A tab in indentation is a lexical
error.

Blank lines and comment-only lines do not affect block structure.

Blocks are formed by indentation:

- A block header ends with `:`. The following statement lines MUST be indented
  more than the header.
- All statements directly in a block MUST have exactly the same indentation.
- A line indented less than the current block closes that block.
- A dedent MUST land exactly on the indentation of an enclosing block;
  otherwise it is a syntax error.
- The indentation step does not have to be a fixed number of spaces, but all
  sibling statements in a block must align exactly.

Statements do not span multiple lines in v0.1. There are no line-continuation
markers and no implicit expression continuation inside parentheses.

## 3. Lexical structure

### 3.1 Identifiers and keywords

Identifiers match:

```text
[A-Za-z_][A-Za-z0-9_]*
```

Identifiers are case-sensitive. The following words are reserved and MUST NOT
be used as variable or function names:

```text
and  as  be  break  continue  define  else  false  if  integer  is
let  mutable  not  or  read  repeat  returning  say  set  stop  text
times  to  true  while  with  boolean
```

`integer`, `boolean`, and `text` are type names and are reserved in v0.1.

### 3.2 Integer literals

An integer literal is a sequence of decimal digits, optionally containing
single underscores between digits, for example `0`, `42`, and `1_000_000`.
It denotes a non-negative mathematical integer.

The literal itself MUST be in the range of the `integer` type (signed 64-bit,
see §6). A larger literal is a diagnostic, not a wrapped value. Negative
numbers are written with unary minus, for example `-42`. Consequently the
most negative `integer` value cannot be written as a single literal, because
its magnitude exceeds the largest literal; it can be produced by
`-9223372036854775807 - 1`, which does not overflow.

### 3.3 Text literals

A text literal is enclosed in double quotes. It MUST NOT contain an
unescaped double quote or a raw newline. The supported escape sequences are:

| Escape | Meaning |
|---|---|
| `\"` | double quote |
| `\\` | backslash |
| `\n` | line feed |
| `\r` | carriage return |
| `\t` | horizontal tab |
| `\u{XXXX}` | Unicode scalar value given by 1–6 hexadecimal digits |

`\u{...}` MUST denote a valid Unicode scalar value: at most `U+10FFFF` and
not a surrogate (`U+D800`–`U+DFFF`). Any other escape is a lexical error.
Other raw characters, including tab, are allowed inside a text literal.

### 3.4 Operators and punctuation

Symbols:

```text
+  -  *  /  %  (  )  ,  :
```

Comparison and logical operators are word phrases, defined in §7. There is no
`=` assignment operator; assignment uses the `set ... to ...` statement.

## 4. Grammar

The grammar below uses `{ x }` for zero or more repetitions and `[ x ]` for
optional parts. Multi-word operators are literal token sequences.

```text
program            := { program_item }
program_item       := function_definition | statement

statement          := let_statement
                    | mutable_statement
                    | set_statement
                    | say_statement
                    | if_statement
                    | while_statement
                    | repeat_statement
                    | return_statement
                    | stop_statement
                    | break_statement
                    | continue_statement
                    | call_statement

let_statement      := "let" IDENTIFIER [ "as" type ] "be" expression
mutable_statement  := "mutable" IDENTIFIER [ "as" type ] "be" expression
set_statement      := "set" IDENTIFIER "to" expression
say_statement      := "say" expression
return_statement   := "return" expression
stop_statement     := "stop"
break_statement    := "break"
continue_statement := "continue"
call_statement     := call_expression

if_statement       := "if" expression ":" block [ "else" ":" block ]
while_statement    := "while" expression ":" block
repeat_statement   := "repeat" expression "times" ":" block

block              := NEWLINE INDENT statement { statement } DEDENT

function_definition
                   := "define" IDENTIFIER [ "with" parameter_list ]
                      [ "returning" type ] ":" block
parameter_list     := parameter { "," parameter }
parameter          := IDENTIFIER "as" type
type               := "integer" | "boolean" | "text"

expression         := or_expression
or_expression      := and_expression { "or" and_expression }
and_expression     := not_expression { "and" not_expression }
not_expression     := "not" not_expression | comparison_expression
comparison_expression
                   := additive_expression [ comparison_operator
                                            additive_expression ]
comparison_operator
                   := "is" "equal" "to"
                    | "is" "not" "equal" "to"
                    | "is" "less" "than"
                    | "is" "greater" "than"
                    | "is" "less" "than" "or" "equal" "to"
                    | "is" "greater" "than" "or" "equal" "to"
additive_expression
                   := multiplicative_expression
                      { ("+" | "-") multiplicative_expression }
multiplicative_expression
                   := unary_expression { ("*" | "/" | "%") unary_expression }
unary_expression   := "-" unary_expression | primary_expression
primary_expression := INTEGER_LITERAL
                    | TEXT_LITERAL
                    | "true"
                    | "false"
                    | IDENTIFIER
                    | call_expression
                    | "read" "text"
                    | "(" expression ")"
call_expression    := IDENTIFIER "(" [ expression
                                      { "," expression } ] ")"
```

Notes on the grammar:

- A `call_statement` is a call used as a statement. Any other expression used
  as a statement is a syntax error in v0.1.
- Function definitions appear only at the top level of a program. Nested
  function definitions are not part of v0.1.
- Because `not_expression` recurses before `comparison_expression`,
  `not` binds less tightly than comparisons: `not x is less than y` means
  `not (x is less than y)`. See the precedence table in §7.1.
- `else` binds to the nearest preceding `if` at the same indentation.

## 5. Names, scope, and binding

### 5.1 Declarations

A program consists of top-level function definitions and top-level
statements. Function definitions are collected before execution, so a
statement or function may call a function defined later in the file. Function
definitions themselves are not executed as statements.

Two functions MUST NOT have the same name. Recursion and mutual recursion are
permitted.

### 5.2 Variable bindings

- `let name be expr` creates an immutable binding.
- `mutable name be expr` creates a binding that may later be reassigned.
- `let name as type be expr` and `mutable name as type be expr` additionally
  require the initializer to have exactly the named type. Omitting the type
  annotation infers the initializer's type.
- A binding becomes visible immediately **after** its initializer. The
  initializer therefore refers to an outer binding of the same name if one is
  visible, never to the binding being created.
- Parameters are immutable bindings visible throughout the function body.
- A function-body top-level `let` MUST NOT redeclare a parameter name in the
  same scope.
- A local variable MUST NOT have the same name as any defined function.
  This keeps one unambiguous program-level namespace in v0.1.

### 5.3 Scope and shadowing

Scope is lexical and block-based:

- The body of a function, each branch of an `if`, and each loop body is a
  scope. The top-level statements of a program form the program scope.
- A binding is visible from just after its declaration until the end of its
  enclosing block.
- Redeclaring a name in the **same** scope is a semantic error.
- Declaring a name in a nested scope that shadows an outer binding is
  permitted. The outer binding is visible again after the nested block ends.
- Each iteration of a loop body creates fresh bindings: a `let` inside a loop
  body is re-initialized on every iteration and does not persist between
  iterations.
- Functions can access only their parameters and their own locals. They
  cannot access top-level (program-scope) variables, and they do not capture
  variables from any surrounding scope. This is a deliberate v0.1
  simplification.

### 5.4 Assignment

`set name to expr` assigns to a visible `mutable` binding. Assigning to an
immutable binding, a parameter, or an undeclared name is a semantic error.
The value's type MUST match the binding's type exactly. There are no
implicit conversions.

## 6. Types

The user-visible primitive types in v0.1 are:

| Type | Meaning |
|---|---|
| `integer` | Signed 64-bit two's-complement integer, range −2^63 to 2^63−1. |
| `boolean` | Exactly `true` or `false`. |
| `text` | An immutable sequence of Unicode scalar values stored as valid UTF-8. |

There is no user-writable `nothing`/`unit` type name. Internally, a function
definition without a `returning` clause has result type *unit*; such a
procedure may only be called as a statement (§8).

Type checking is static and exact: operands, arguments, initializers,
assignments, conditions, and return values MUST have the required type. There
are no implicit conversions, no numeric widening, and no truthiness: an `if`
or `while` condition MUST have type `boolean`.

The full type and memory model is specified in
`docs/architecture/type-system.md`.

## 7. Expressions and operators

### 7.1 Precedence and associativity

From lowest to highest binding power:

| Level | Operators | Associativity / notes |
|---|---|---|
| 1 | `or` | left-associative |
| 2 | `and` | left-associative |
| 3 | `not` (prefix) | applies to a full comparison, so `not a is less than b` is `not (a < b)` |
| 4 | comparisons (`is equal to`, …) | non-associative; chaining such as `a is less than b is less than c` is a syntax error |
| 5 | `+`, `-` | left-associative |
| 6 | `*`, `/`, `%` | left-associative |
| 7 | unary `-` | right-associative; binds tighter than `*` |
| 8 | literals, variables, calls, `read text`, parentheses | primary expressions |

### 7.2 Arithmetic

`+`, `-`, `*`, `/`, and `%` operate on `integer` values, except that `+` also
concatenates two `text` values (§7.4).

- Division truncates toward zero: `-7 / 2` is `-3`.
- Modulo takes the sign of the dividend: `-7 % 2` is `-1`, and `7 % -2` is `1`.
  The identity `a == (a / b) * b + a % b` holds whenever both sides are
  defined.
- Division or modulo by zero is a runtime error (`DivisionByZero`).
- **Overflow traps.** Any arithmetic operation whose mathematical result is
  outside the `integer` range is a runtime error (`IntegerOverflow`). This
  includes `+`, `-`, `*`, unary `-` applied to the minimum value, and the
  special division case minimum `/ -1`. SAY integers never wrap silently.

Unary `-` negates an `integer`. Unary `not` negates a `boolean`.

### 7.3 Comparisons and logic

Comparison operators:

| Phrase | Meaning | Operand types |
|---|---|---|
| `is equal to` | equality | both `integer`, both `boolean`, or both `text` |
| `is not equal to` | inequality | same as equality |
| `is less than` | ordering | both `integer` or both `text` |
| `is greater than` | ordering | both `integer` or both `text` |
| `is less than or equal to` | ordering | both `integer` or both `text` |
| `is greater than or equal to` | ordering | both `integer` or both `text` |

Text ordering is lexicographic by Unicode scalar value. Because valid UTF-8
preserves scalar-value order byte-for-byte, comparing the UTF-8 bytes gives
the same result. Text comparison does no Unicode normalization.

`and` and `or` operate on `boolean` values and **short-circuit**: in
`a and b`, `b` is not evaluated if `a` is `false`; in `a or b`, `b` is not
evaluated if `a` is `true`. `not` is ordinary boolean negation.

### 7.4 Text concatenation

`left + right` where both operands are `text` produces a new `text` value
containing the left text followed by the right text. Mixing text and any
other type with `+` is a type error. There is no implicit conversion of
numbers or booleans to text. (Conversion for output is defined in §10, and
that is the only implicit rendering in v0.1.)

### 7.5 Variables, calls, and input

A variable expression evaluates to the current value of the visible binding.

A call expression evaluates its arguments and invokes a defined function
(§8).

`read text` reads one line of standard input and produces a `text` value
(§10).

### 7.6 Evaluation order

Evaluation is deterministic:

- Statements in a block execute in source order.
- Operands of a binary operator evaluate **left to right**. For `and`/`or`,
  the right operand is evaluated only if the left operand does not decide the
  result.
- Call arguments evaluate left to right before the callee body runs.
- The initializer of `let`/`mutable` evaluates before the new binding exists.
- In `set name to expr`, `expr` evaluates fully (seeing the old value of
  `name`) before the assignment occurs.
- The `repeat` count expression evaluates exactly once, before the first
  iteration (§9).
- A `while` condition evaluates before each iteration, including the final
  check that exits the loop.

Because calls and `read text` can have observable effects (output and input),
this order is observable and MUST be preserved by every implementation,
including any future optimizer.

## 8. Functions

### 8.1 Definition forms

Without a `returning` clause, a definition is a procedure whose result is
unit:

```text
define announce with message as text:
    say message
```

With a `returning` clause, every execution path must produce a value of the
named type:

```text
define greet with name as text returning text:
    if name is equal to "":
        return "Hello, stranger"
    return "Hello, " + name
```

A definition with no parameters omits the `with` clause:

```text
define answer returning integer:
    return 40 + 2
```

Parameter types are required in v0.1. Parameter names MUST be distinct
within one definition.

### 8.2 Return rules

- `return expr` is permitted only inside a function, and only in a function
  that has a `returning` clause. The expression's type MUST match the
  declared result type exactly.
- A procedure (no `returning` clause) MUST NOT contain a `return` statement.
  It completes by reaching the end of its body.
- A function with a `returning` clause MUST NOT be able to fall off the end
  of its body. This is checked structurally and conservatively (§11):
  falling off the end is a semantic error, even in cases a smarter analysis
  might prove unreachable. For this analysis, a statement *definitely exits
  the function* iff it is `return` or `stop`, or it is an `if` with an
  `else` whose two branch blocks both definitely exit. A block *definitely
  exits* iff at least one of its statements definitely exits (later
  statements are then unreachable and rejected, §11). Loops never
  definitely exit for this analysis, because they may run zero times or
  diverge. The function body block MUST definitely exit.
- `stop` inside a function terminates the whole program (§12); it does not
  return a value to the caller.
- `return` at the top level (in program statements) is a semantic error.

### 8.3 Calls

- Argument count and types MUST match the definition exactly.
- Arguments are passed by value: the callee receives copies of the argument
  values. Because `text` values are immutable in v0.1, this is observable
  only as ordinary value semantics (see `docs/architecture/type-system.md`).
- A call to a value-returning function is an expression. Using its result is
  optional: a call statement discards the result.
- A call to a procedure (unit result) may appear **only** as a statement.
  Using it inside an expression is a semantic error.
- Recursion and mutual recursion are permitted. Call depth is a host
  resource limit, not a language guarantee (§12).
- Functions have no access to program-scope variables and capture nothing
  (§5.3).

## 9. Statements and control flow

- **Sequence.** Statements in a block run in order.
- **`say expr`** writes the rendered value plus a newline to standard output
  (§10). The expression MUST NOT have unit type.
- **`if cond: block`** runs the block iff `cond` is `true`. The optional
  `else` block runs iff `cond` is `false`. Each branch is its own scope.
- **`while cond: block`** evaluates `cond` before each iteration and runs the
  block while it is `true`. A `while` loop may run zero times or may not
  terminate; non-termination is possible in v0.1 semantics (§12).
- **`repeat expr times: block`** evaluates `expr` once. It MUST be an
  `integer` greater than or equal to 0; a negative count is a runtime error
  (`NegativeRepeatCount`). The body then runs exactly that many times,
  including zero times. The count is **not** re-evaluated per iteration.
- **`break`** exits the innermost enclosing loop immediately.
- **`continue`** skips the rest of the innermost loop body for this iteration
  and proceeds to the next iteration (re-evaluating a `while` condition, or
  moving to the next counted iteration of a `repeat`).
- `break` and `continue` outside a loop are semantic errors. They are not
  permitted inside a function to break a loop that encloses the call site,
  because functions cannot capture loop scopes.
- **`stop`** terminates the entire program successfully and immediately,
  including from inside functions and loops (§12).

## 10. Input and output

Output: `say expr` renders the value and appends a single `\n`:

- `text` is written as-is;
- `integer` is written in decimal, with a leading `-` for negative values;
- `boolean` is written as `true` or `false`.

No spaces or other characters are added. Rendering is the only implicit
conversion in the language.

Input: `read text` reads one line from standard input:

- The trailing `\n` is removed. If the line ends with `\r\n`, the `\r` is
  also removed. Other leading/trailing whitespace is preserved.
- If the final line has no trailing newline, its content is returned once;
  the next `read text` then reports end of input.
- Reading when no input remains is a runtime error (`UnexpectedEndOfInput`).
- Input bytes that are not valid UTF-8 are a runtime error
  (`InvalidInputEncoding`).
- There is no integer-input or text-to-number conversion in v0.1. Reading a
  line always produces `text`.

What has already been written to standard output is never rolled back,
including when a runtime error occurs later. Input already consumed is
likewise not restored.

## 11. Static checks

The following are detected before execution and prevent the program from
running. Implementations MUST report them as diagnostics with source
spans (see `docs/architecture/overview.md`):

- lexical errors: invalid UTF-8, invalid characters, malformed literals,
  bad escapes, tabs in indentation;
- syntax errors: malformed statements or expressions, bad dedents, chained
  comparisons, expression used as a statement;
- duplicate function definitions or duplicate parameters;
- redeclaration in the same scope; a variable named like a function;
- use of an undeclared variable or function;
- assignment to an immutable binding or parameter;
- type mismatches: operands, arguments, initializers, assignments,
  conditions, `say` on a unit value, procedure used as a value, and so on;
- `return` outside a function, `return` in a procedure, or `return` of the
  wrong type (see §8.2 for the structural fall-off rule);
- `break`/`continue` outside a loop;
- statements after a point where a block definitely exits (for example after
  `return`, `stop`, or an `if`/`else` whose branches both definitely exit)
  are **unreachable-statement errors** in v0.1. This rule is deliberately
  simple and strict; an implementation may refine it later only by changing
  this specification.

## 12. Runtime errors, resource limits, and termination

### 12.1 Runtime errors

A runtime error stops execution immediately: no further code runs, and output
already produced remains produced. The defined runtime error kinds are:

| Kind | Cause |
|---|---|
| `IntegerOverflow` | arithmetic result outside the `integer` range (§7.2) |
| `DivisionByZero` | `/` or `%` with a zero divisor |
| `NegativeRepeatCount` | `repeat` count is negative |
| `UnexpectedEndOfInput` | `read text` with no input remaining |
| `InvalidInputEncoding` | input line is not valid UTF-8 |
| `OutputFailure` | writing output failed (host I/O error) |

Host resource limits (§12.2) are **not** runtime errors in this table: a
bounded host reports them as a distinct *limit exceeded* result (with a
limit kind such as steps or call depth), because they depend on the host,
not on the program's semantics.

### 12.2 Resource limits

Step limits, call-depth limits, input-size limits, and memory limits are
**host policies**, not part of the language semantics. A host MUST state the
limits it applies; a bounded execution environment (such as the reference
interpreter used by agents) MUST impose finite limits and report exhaustion
as a *limit exceeded* host result distinct from the runtime errors of
§12.1. Unbounded native execution is possible in principle: a `while` loop
may run forever, and unbounded recursion may exceed any physical stack. SAY
v0.1 therefore does NOT guarantee termination of arbitrary programs.

### 12.3 Termination

Execution ends in exactly one of these ways:

- **Normal completion:** the top-level statements finish. Success.
- **`stop`:** the program terminates immediately from any nesting depth,
  including inside a function. Success.
- **Runtime error:** execution stops with one of the kinds in §12.1.
- **Resource limit:** a host limit in §12.2 is exceeded. The host reports
  this distinctly from an ordinary runtime error where it can.

`return` ends only the current function call and resumes the caller. Program
exit codes and CLI-specific status mapping are host concerns and are not
defined by this specification.

## 13. Representative programs

Expected output shows exactly what `say` writes, including newlines.

### 13.1 Hello, World

```text
say "Hello, World!"
```

Output:

```text
Hello, World!
```

### 13.2 Counting with a loop

```text
mutable count be 0
repeat 4 times:
    set count to count + 1
say count
```

Output:

```text
4
```

### 13.3 Conditionals and text

```text
let score be 82
if score is greater than or equal to 90:
    say "excellent"
else:
    if score is greater than or equal to 60:
        say "pass"
    else:
        say "fail"
```

Note the nested `if` in the `else` block.

Output:

```text
pass
```

### 13.4 Functions and recursion

```text
define fib with n as integer returning integer:
    if n is less than 2:
        return n
    return fib(n - 1) + fib(n - 2)

say fib(10)
```

Output:

```text
55
```

Note that `n` is a parameter and therefore immutable; reassigning it with
`set` would be an error. Both recursive calls still receive the original
`n` because arguments are passed by value.

### 13.5 A `while` loop with `break`

```text
mutable count be 0
while count is less than 10:
    set count to count + 1
    if count is equal to 3:
        break
say count
```

Output:

```text
3
```

### 13.6 Input and output

Program:

```text
let name be read text
say "Hello, " + name + "!"
```

With the input line `Ada`:

Output:

```text
Hello, Ada!
```

With empty input, the program instead ends with the runtime error
`UnexpectedEndOfInput` and produces no output.

## 14. Deliberately unresolved questions

The following are NOT specified by this document and MUST NOT be guessed by
implementers. Each requires a new proposal or ADR before implementation:

1. Should `integer` remain permanently synonymous with signed 64-bit, or
   should narrower/wider integer types be added while keeping `integer`?
2. Text operations beyond concatenation and comparison — length, indexing,
   slicing, searching, splitting — and units for length (bytes vs. scalar
   values).
3. Converting input text to `integer` (and its failure semantics).
4. Collections and iteration over them.
5. Global constants (top-level immutable values usable by functions).
6. Whether unreachable-statement errors (§11) should be downgraded to
   warnings, or the definite-exit analysis refined.
7. Numeric defaults for host resource limits (§12.2).
