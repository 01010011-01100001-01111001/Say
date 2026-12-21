# SAY examples

Five small, complete SAY v0.1 programs. Run them from the repository root
after building with Zig 0.17.1 (`zig build`):

| File | What it shows | Command |
|---|---|---|
| `hello.say` | Text output | `say run examples/hello.say` |
| `fibonacci.say` | Typed functions, recursion, conditionals | `say run examples/fibonacci.say` |
| `fizzbuzz.say` | Loops, modulo, nested conditionals | `say run examples/fizzbuzz.say` |
| `greet.say` | Standard input and text concatenation | `printf 'Ada\n' \| say run examples/greet.say` |
| `collatz.say` | While loop, arithmetic, conditional updates | `say run examples/collatz.say` |

Every example also passes static checking:

```sh
for file in examples/*.say; do say check "$file"; done
```

The same examples are rendered with expected outputs on the documentation site:
<https://01010011-01100001-01111001.github.io/Say/examples/>.
