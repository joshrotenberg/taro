# Taro

Taro is a small Lisp written in Luau. It emits standalone Luau modules with `--!strict` and supports native code generation for individual functions or a whole file. The command-line driver uses Lune for file I/O.

```taro
(fn @native triangular [n: number] -> number
  (if (<= n 0) 0 (+ n (triangular (- n 1)))))

(print (-> 6 triangular))
```

## Run it

Run the example from this directory with Lune and the Luau command-line tools on your path.

```sh
lune run cli.luau examples/triangular.taro > triangular.luau
luau-analyze triangular.luau
luau --codegen triangular.luau
# total = 21

luau tests.luau
python3 test_codegen.py
```

Use `require("./taro").compile(source, filename)` to get the generated text from Luau. Taro reports syntax errors at the source filename, line and byte column. Run `luau-analyze` on the output for strict type diagnostics. Its locations refer to the generated Luau file.

## Types and native code

```taro
(type-alias Box<T> {:value T})
(fn unbox<T> [box: (of Box T)] -> T box.value)
(local answer: number (unbox {:value 42}))
```

Write `name: Type` for a parameter, a `local` or a `let` binding. Write `-> Type` after the parameter vector to declare a return type. Omitted annotations use Luau’s inference.

| Taro type or expression | Generated Luau |
| --- | --- |
| `number?` | `number?` |
| `[number]` | `{number}` |
| `{:label string :values [number]}` | `{label: string, values: {number}}` |
| `(\| number string)` | `(number \| string)` |
| `(& Left Right)` | `(Left & Right)` |
| `(-> [number number] number)` | `((number, number) -> number)` |
| `(of Box number)` | `Box<number>` |
| `(:: x number)` | `(x :: number)` |

`(fn @native ...)` marks one named or anonymous function. Put `(native)` first in a file to emit `--!native` for the whole module. The CLI flag `--native` and the compiler option `{native = true}` request the same module directive. These markers request native compilation when the host enables it. To inspect assembly for the example, run `luau-compile --codegenasm -t1 triangular.luau`. [Luau function attributes](https://luau.org/attributes/)

## Language

| Source | Meaning |
| --- | --- |
| `(fn f [x: number] (+ x 1))` | Local recursive function with an optional Luau type name on the parameter |
| `(fn [x] (+ x 1))` | Anonymous function |
| `(local x value)` | Bind a name for the rest of the enclosing body |
| `(let [x 2 y (+ x 1)] (* x y))` | Sequential bindings in a new scope |
| `(do expr ... last)` | Evaluate in order and return the final value |
| `(if test yes no)` | Evaluate one branch. Omitting the else yields `nil` |
| `[10 20]`, `{:name "Taro"}` | One-based arrays and tables, with `:name` denoting the string `"name"` |
| `(. data :items 1)`, `data.items` | Index a table. Each extra key indexes the previous result |
| `(table.concat xs ", ")` | Call a Luau function |
| `(-> x (f a) g)` | Insert the previous result as the first argument, giving `(g (f x a))` |

The last expression of a file or function supplies its return value. Calls produce a single value. Numbers use decimal notation, including exponents. A semicolon starts a line comment. The prefix operators are `+`, `-`, `*`, `/`, `//`, `%`, `^`, `..`, `=`, `~=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`, and `#`.

This spike covers a Fennel-inspired subset. User-defined macros, destructuring and multi-value returns are outside its scope.
