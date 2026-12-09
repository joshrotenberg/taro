# Taro language reference

Taro compiles to a standalone Luau module with `--!strict`. This page lists every form the compiler accepts. For planned features, see the [roadmap issues](https://github.com/joshrotenberg/taro/issues).

## Compiler API

```luau
local taro = require("./src/taro")
local luau = taro.compile(source, "file.taro", { native = false })
```

Taro reports syntax and form errors as `file:line:column: message`, with byte columns. Run `luau-analyze` on the output for strict type diagnostics; its locations refer to the generated Luau file.

## Language

| Source | Meaning |
| --- | --- |
| `(fn f [x: number] (+ x 1))` | Local recursive function with an optional Luau type name on the parameter |
| `(fn [x] (+ x 1))` | Anonymous function |
| `(fn f [a ...] (g ...))` | Variable arguments. `...` must be the last parameter |
| `(local x value)` | Bind an immutable name for the rest of the enclosing body |
| `(var x value)` | Bind a mutable name. Only `var` names can be targets of `set` |
| `(set x v)`, `(set t.field v)`, `(set (. t k) v)` | Assign to a `var` or a table field. Fields of any table can be set |
| `(let [x 2 y (+ x 1)] (* x y))` | Sequential bindings in a new scope |
| `(do expr ... last)` | Evaluate in order and return the final value |
| `(if test yes no)` | Evaluate one branch. Omitting the else yields `nil` |
| `(if a x b y z)` | Multiple clauses compile to `elseif` |
| `(when test body ...)` | Run the body when `test` is truthy. Yields `nil` otherwise |
| `(while test body ...)` | Loop while `test` is truthy |
| `(for [i 1 10 2] body ...)` | Numeric loop with an optional step |
| `(each [k v (pairs t)] body ...)` | Generic loop. The last item is the iterator; a plain table uses Luau's generalized iteration |
| `[10 20]`, `{:name "Taro"}` | One-based arrays and tables, with `:name` denoting the string `"name"` |
| `(. data :items 1)`, `data.items` | Index a table. Each extra key indexes the previous result |
| `(table.concat xs ", ")` | Call a Luau function |
| `(s:upper)`, `(: s :upper)` | Method call |
| `(fn M.add [a b] ...)`, `(fn M:get [] self.n)` | Define a table field or method (`self` is implicit) |
| `(-> x (f a) g)` | Insert the previous result as the first argument, giving `(g (f x a))` |

The last expression of a file or function supplies its return value. Loops and `set` yield `nil`. Loop variables and parameters are immutable; bind a `var` inside the loop to change a copy. Loop bindings take type annotations, such as `(for [i: number 1 3] ...)`.

## Destructuring

`let`, `local`, `var`, function parameters and `each` accept patterns wherever they accept a name.

| Pattern | Binds |
| --- | --- |
| `[a b]` | `a = t[1]`, `b = t[2]` |
| `[a _ c]` | `_` skips a position |
| `[a & rest]` | `rest = {table.unpack(t, 2)}` |
| `[a b &as all]` | `all = t` |
| `{:name n}`, `{"key" k}`, `{1 first}` | `n = t.name`, `k = t["key"]`, `first = t[1]` |
| `{: name}` | `name = t.name` |
| `{:x x &as p}` | `p = t` |
| `{:pos [x y]}` | Patterns nest |

Annotate a name inside a pattern as usual, `[x: number y]`, or the whole pattern with a separate colon: `(fn len [{: x : y}: Point] ...)`. A pattern compiles to a temporary local followed by one `local` per name, so it adds no function calls.

Forms in statement or tail position compile to Luau statements. A statement form used inside an expression, such as `(+ 1 (do ... x))`, is wrapped in a function call. Calls produce a single value. Numbers use decimal notation, including exponents. A semicolon starts a line comment. The prefix operators are `+`, `-`, `*`, `/`, `//`, `%`, `^`, `..`, `=`, `~=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`, and `#`.

## Varargs

A function whose last parameter is `...` receives any further arguments. Annotate them with `...: Type`.

| Taro | Luau | Values |
| --- | --- | --- |
| `(g a ...)` | `g(a, ...)` | All of them, as the last argument |
| `[...]` | `{...}` | All of them, as the last element |
| `...` in tail position | `return ...` | All of them |
| `(select "#" ...)` | `select("#", ...)` | The count |
| `(+ ... 1)` | `(... + 1)` | The first one |

`...` is available at the top level of a module, where it holds the module's arguments, and in functions that declare it. Using it anywhere else is a compile error, including in a nested function that does not declare its own `...`. A statement form inside an expression keeps `...` working by forwarding it: `(function(...) ... end)(...)`.

A call still produces one value, so `(select 2 ...)` yields only the second argument. Use `[...]` with destructuring or `table.unpack` to work with the rest.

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
| `{[string] number}` | `{[string]: number}` |
| `(\| number string)` | `(number \| string)` |
| `(& Left Right)` | `(Left & Right)` |
| `(-> [number number] number)` | `((number, number) -> number)` |
| `(of Box number)` | `Box<number>` |
| `(:: x number)` | `(x :: number)` |

`(fn @native ...)` marks one named or anonymous function. Put `(native)` first in a file to emit `--!native` for the whole module. The CLI flag `--native` and the compiler option `{native = true}` request the same module directive. These markers request native compilation when the host enables it. To inspect assembly, run `luau-compile --codegenasm -t1 out.luau`. [Luau function attributes](https://luau.org/attributes/)

## Not yet supported

User-defined macros and multi-value returns. See the open issues.
