<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/svg/taro-logo-with-tagline-on-dark.svg">
    <img src="assets/svg/taro-logo-with-tagline.svg" width="420" alt="Taro: a lisp on luau">
  </picture>
</h1>

[![test](https://github.com/joshrotenberg/taro/actions/workflows/test.yml/badge.svg)](https://github.com/joshrotenberg/taro/actions/workflows/test.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Taro is a small [Lisp](https://en.wikipedia.org/wiki/Lisp_(programming_language)) that compiles to typed [Luau](https://luau.org), in the way [Fennel](https://fennel-lang.org) compiles to [Lua](https://www.lua.org). The compiler is written in Luau.

- Output is a standalone Luau module with `--!strict`, checked by [`luau-analyze`](https://github.com/luau-lang/luau).
- Type annotations, generics and type aliases map directly to Luau types.
- `@native` and `(native)` request Luau native code generation.
- No runtime library: the generated code depends only on Luau, and on the libraries that ship with Taro, such as `@taro/core`, only where it requires them.
- Scripting on [Lune](https://github.com/lune-org/lune): `taro script.taro` runs a file, Lune's `fs`, `process` and other libraries need no `require`, `@taro/script` runs programs with `sh` and parses arguments, `-i`/`-o` turn `taro -e` into a line filter, and `taro task` runs tasks written in Taro in `tasks.taro`.

> **Status: experimental.** The language is changing, and releases before 1.0 can break code. See the [roadmap](#roadmap) and [releases](https://github.com/joshrotenberg/taro/releases).

```clojure
(type-alias Point {:x number :y number})

(fn @native dist2 [{: x : y}: Point] -> number
  (+ (* x x) (* y y)))

(var total 0)
(each [_ p (ipairs [{:x 3 :y 4} {:x 1 :y 1}])]
  (set total (+ total (dist2 p))))
(print total)
```

compiles to

```luau
--!strict
type Point = {x: number, y: number}
@native local function dist2(__taro_tmp1: Point): number
	local x = __taro_tmp1.x
	local y = __taro_tmp1.y
	return ((x * x) + (y * y))
end
local total = 0
for _, p in ipairs({{x = 3, y = 4}, {x = 1, y = 1}}) do
	total = (total + dist2(p))
end
return print(total)
```

## Quick start

[Releases](https://github.com/joshrotenberg/taro/releases) publish a standalone `taro` executable for Linux, macOS and Windows. Install one with [Rokit](https://github.com/rojo-rbx/rokit):

```sh
rokit add joshrotenberg/taro
```

Or run from a checkout: install Luau and [Lune](https://github.com/lune-org/lune) (`rokit install` installs the versions pinned in `rokit.toml`) and use `lune run cli.luau` in place of `taro`.

```sh
taro examples/words.taro                      # compile and run in Lune
# top = the (3)
taro                                          # interactive session
taro check examples/words.taro                # strict type check, errors at .taro positions
taro fmt examples                             # format every .taro file in place
taro fmt --check examples                     # list files that need formatting
taro -c examples/words.taro -o words.luau     # compile to a file
luau --codegen words.luau
```

Running a file compiles `.taro` modules on first `require`, and passes the arguments after the file to the program as `...`. `check` needs `luau-analyze` on the path.

`check` runs `luau-analyze` on the compiled module and reports each diagnostic at its `.taro` line and column:

```text
bad.taro:6:10: TypeError: Expected this to be 'number', but got 'string'
```

For a project of several modules, `build` compiles every `.taro` file under a directory into a mirrored tree of `.luau` files, and `check` also accepts a directory:

```sh
taro check examples/inventory
taro build examples/inventory -o out
luau out/main.luau
# stock = 35
```

`--native` adds `--!native` to each module. From Luau, call `require("./src/taro").compile(source, filename)`.

## Language

Taro covers a Fennel-inspired core: `fn` and hash functions `#(...)`, `let`, `local`, `var`, `set`, `if`, `when`, `do`, `while`, `for`, `each`, `break` and `continue`, comprehensions such as `icollect` and `accumulate`, method calls, threading with `->`, `->>` and `-?>`, nil-safe lookup with `?.`, destructuring, pattern matching with `case`, `match` and `case-try`, varargs, multiple values, modules and macros. See the [language reference](docs/reference.md) for every form and type.

<!-- doctest: (local pair [1 2]) (local t {}) (local s "a") (local M {}) -->
| Taro | Luau |
| --- | --- |
| `(fn add [a: number b: number] -> number (+ a b))` | `local function add(a: number, b: number): number` |
| `(let [[a b] pair] ...)` | `local __taro_tmp1 = pair`, `local a = __taro_tmp1[1]` |
| `(each [k v (pairs t)] ...)` | `for k, v in pairs(t) do ... end` |
| `(s:upper)` | `s:upper()` |
| `(fn M.new [] {})` | `function M.new() ... end` |
| `(local geo (require :./geo))` | `local geo = require("./geo")` |
| ``(macro unless [c ...] `(when (not ,c) ,@...))`` | Expanded at compile time |

## Examples

| File | Shows |
| --- | --- |
| [`triangular.taro`](examples/triangular.taro) | Type aliases, `@native`, `let`, `->` |
| [`words.taro`](examples/words.taro) | Module tables, `each` over iterators, `set` on fields |
| [`rpn.taro`](examples/rpn.taro) | A calculator: macros, multiple values, nested `case`, `pcall` results |
| [`json.taro`](examples/json.taro) | A JSON encoder: recursion, string escapes, sorting |
| [`shapes.taro`](examples/shapes.taro) | A tagged union of singleton types, matched with `case` and `where` |
| [`life.taro`](examples/life.taro) | Game of Life: `(native)`, nested arrays, `continue`, destructuring in `each` |
| [`inventory/`](examples/inventory) | Two modules, `require`, `export-type` |

Each runs with `taro file.taro`. The test suite type-checks them in strict mode and checks their output.

See [Taro and Fennel](docs/fennel.md) for a form-by-form comparison with Fennel, and [bench/](bench/README.md) for a performance comparison.

## Editor support

[`editors/vscode`](editors/vscode) is a [VS Code](https://code.visualstudio.com) extension with a [TextMate grammar](https://macromates.com/manual/en/language_grammars) for syntax highlighting, formatting through `taro fmt`, bracket matching and comment toggling. See its README to install it from a checkout. `taro fmt` formats files in place, and `taro fmt -` formats standard input for editors that pipe through a command.

## Roadmap

[docs/roadmap.md](docs/roadmap.md) lays out the next phases: scripting basics, tests and a core library, REPL and editor support, Babashka-style scripting and tasks, and Roblox. Work is tracked in [issues](https://github.com/joshrotenberg/taro/issues).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues labeled [good first issue](https://github.com/joshrotenberg/taro/labels/good%20first%20issue) are small and self-contained. `./scripts/test.sh` runs every check CI runs.

## License

[MIT](LICENSE)
