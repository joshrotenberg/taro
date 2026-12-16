# Changelog

## [0.2.0](https://github.com/joshrotenberg/taro/compare/v0.1.0...v0.2.0) (2026-12-16)


### ⚠ BREAKING CHANGES

* **compiler:** spread a call's values in the last argument or array item ([#131](https://github.com/joshrotenberg/taro/issues/131))
* **cli:** run files by default, -c to compile, REPL with no arguments ([#115](https://github.com/joshrotenberg/taro/issues/115))

### Features

* **cli:** -i and -o, and parse-args for scripts ([#117](https://github.com/joshrotenberg/taro/issues/117)) ([88a24b9](https://github.com/joshrotenberg/taro/commit/88a24b9289ad82ebc5404a34a026c639e83f3d22))
* **cli:** [@taro](https://github.com/taro) libraries and taro test ([#113](https://github.com/joshrotenberg/taro/issues/113)) ([66e0344](https://github.com/joshrotenberg/taro/commit/66e0344070dd04fbfc6836851172a2b9dabf527f))
* **cli:** Lune's libraries without a require, and sh in @taro/script ([#116](https://github.com/joshrotenberg/taro/issues/116)) ([7744566](https://github.com/joshrotenberg/taro/commit/774456606f84b2dd7ae086646f12b1b9351f7af0))
* **cli:** run files by default, -c to compile, REPL with no arguments ([#115](https://github.com/joshrotenberg/taro/issues/115)) ([5b660f9](https://github.com/joshrotenberg/taro/commit/5b660f94e42ff8577ad2ea7db702dea9f12c2fd8))
* **cli:** scripting basics: shebang, taro -e, check with Lune types ([#99](https://github.com/joshrotenberg/taro/issues/99)) ([5bf758b](https://github.com/joshrotenberg/taro/commit/5bf758b0590ec127b5662428e2dd3be9ba85187d))
* **cli:** several paths for fmt and check ([#119](https://github.com/joshrotenberg/taro/issues/119)) ([908dd5c](https://github.com/joshrotenberg/taro/commit/908dd5cdeaecbbd3a13f30cf70712982528db39b))
* **cli:** taro task names each task and sh! command on stderr ([#140](https://github.com/joshrotenberg/taro/issues/140)) ([ff71ad7](https://github.com/joshrotenberg/taro/commit/ff71ad7124e0638c41f840735d6b556cd3b79de7))
* **cli:** task runner (tasks.taro, taro task, taro tasks) ([#118](https://github.com/joshrotenberg/taro/issues/118)) ([72684df](https://github.com/joshrotenberg/taro/commit/72684df9d3046f5f2ef60e5380e7b6e2440ab51e))
* **compiler:** accept non-identifier field names in (fn t.name ...) ([#146](https://github.com/joshrotenberg/taro/issues/146)) ([c7ce75c](https://github.com/joshrotenberg/taro/commit/c7ce75cc1454c3c3e8017860f9435b1e5a1a685a))
* **compiler:** declare a typed var with no value ([#151](https://github.com/joshrotenberg/taro/issues/151)) ([21b45b7](https://github.com/joshrotenberg/taro/commit/21b45b7a1e9f4cb0304bb4e3d63796f2ea1e02c3))
* **compiler:** report an unbound name at compile time ([#138](https://github.com/joshrotenberg/taro/issues/138)) ([4c99906](https://github.com/joshrotenberg/taro/commit/4c99906d96269c0ed0d3da5ad8b868bca0ec3272))
* **compiler:** spread a call's values in the last argument or array item ([#131](https://github.com/joshrotenberg/taro/issues/131)) ([39e859a](https://github.com/joshrotenberg/taro/commit/39e859a8572c4a259f477a9037962c30db6dedcc))
* **lib:** core library, required as @taro/core ([#114](https://github.com/joshrotenberg/taro/issues/114)) ([561dae6](https://github.com/joshrotenberg/taro/commit/561dae6d4ff01ada78831c1d7cb8cb2c74e1bb0c))
* **types:** suggest Taro syntax when a type uses Luau spelling ([#130](https://github.com/joshrotenberg/taro/issues/130)) ([87d7dd0](https://github.com/joshrotenberg/taro/commit/87d7dd0a1594da55783e22a498312022479988b6))


### Bug Fixes

* **cli:** errors caught by pcall and xpcall name .taro lines ([#134](https://github.com/joshrotenberg/taro/issues/134)) ([219b943](https://github.com/joshrotenberg/taro/commit/219b9438b0a3e271bdb65e24a3ba3378017c5f3a))
* **cli:** map check diagnostics for required modules, and report each once ([#133](https://github.com/joshrotenberg/taro/issues/133)) ([5bf61f9](https://github.com/joshrotenberg/taro/commit/5bf61f953fa8514e2b3e9852c002b6b657f64702))
* **compiler:** nest a case clause's presence tests under its tag test ([#132](https://github.com/joshrotenberg/taro/issues/132)) ([e81a57c](https://github.com/joshrotenberg/taro/commit/e81a57caa375d5e57cdb83f834d8f1ee3100b19a))
* **macros:** give a form built by hand the macro call's position ([#147](https://github.com/joshrotenberg/taro/issues/147)) ([ce631ca](https://github.com/joshrotenberg/taro/commit/ce631ca2202b9f7f084ab416d007c8b259bfaeff))
* **types:** report a ? after a closing bracket and show (| T nil) ([#143](https://github.com/joshrotenberg/taro/issues/143)) ([c8a1ea7](https://github.com/joshrotenberg/taro/commit/c8a1ea7b467f63f08bcaf468beba9a03eb548325))

## 0.1.0 (2026-12-09)


### Features

* publish versioned binaries with release-please ([#85](https://github.com/joshrotenberg/taro/issues/85)) ([f5903bd](https://github.com/joshrotenberg/taro/commit/f5903bd0c21606a9eae46b173cb1534cf27e3ee6))

## 0.1.0 detailed notes

Written by hand before release-please generated this file; they cover everything up to the first release.

### Changed

- A string followed directly by a name, number or string, such as `"a"b`, is a reader error instead of two forms. ([#61](https://github.com/joshrotenberg/taro/issues/61))
- Importing the same macro module twice, directly or through another macro module, is allowed instead of failing with "already defined". Each module is compiled once per compile. A different macro with a name already defined is still an error. ([#60](https://github.com/joshrotenberg/taro/issues/60))
- In a function whose declared result type rules out `nil`, such as `-> number`, a `case` or `match` in tail position that no clause matches raises `no case matched` instead of returning `nil`. Clauses that cover a union now pass strict `luau-analyze` without a catch-all clause. ([#44](https://github.com/joshrotenberg/taro/issues/44))
- Local names with `-`, `?` and `!` compile to readable Luau names, such as `make_xs` for `make-xs`, `empty_p` for `empty?` and `go_bang` for `go!`, instead of hex-encoded names. A name keeps the encoded form when its readable name is also written in the module. ([#39](https://github.com/joshrotenberg/taro/issues/39))
- A statement form inside an expression, such as `(+ 1 (do ... x))`, compiles to statements hoisted before the enclosing statement and a temporary instead of an immediately called function. Evaluation order and `and`/`or` short-circuiting are kept. ([#9](https://github.com/joshrotenberg/taro/issues/9))
- A call in tail position now returns all of its results (`return f(x)` instead of `return (f(x))`), so functions can pass on multiple values.
- `` ` ``, `,` and `'` end a symbol and start a quoted form.
- `check` analyzes in a temporary `.taro-check` directory instead of beside the source file.
- `require` calls compile without surrounding parentheses, so `luau-analyze` sees exported types.
- `case` and `match` test shared leading patterns, such as `type(x) == "table"`, once for consecutive clauses, and bind only the pattern names a clause body uses. Strict `luau-analyze` now accepts `case` on tagged unions, and the `match` benchmark runs about 1.2x faster. ([#30](https://github.com/joshrotenberg/taro/issues/30), [#32](https://github.com/joshrotenberg/taro/issues/32))
- `(. t :k)` with a key that is a Luau identifier compiles to `t.k` instead of `t["k"]`, also as a `set` target.
- Table literals write string keys that are Luau identifiers as `name = v` instead of `["name"] = v`, so Luau builds the table from a template. ([#31](https://github.com/joshrotenberg/taro/issues/31))
- `icollect`, `collect`, `fcollect`, `accumulate`, `faccumulate`, `doto`, `tset`, `length`, `comment`, `values`, `case`, `match`, `break`, `continue`, `export-type`, `macro`, `import-macros`, `quote`, `quasiquote`, `unquote`, `unquote-splicing`, `hashfn`, `case-try`, `match-try`, `macros` and `macrodebug` are reserved forms and can no longer be used as local names.

### Fixed

- A macro template that names a macro imported only into the macro's own file expands that macro instead of compiling to a call to an unknown global. ([#41](https://github.com/joshrotenberg/taro/issues/41))

Bugs found by replaying fixes from Fennel's history against Taro:

- A statement that starts with `(`, such as `((fn [] ...))` or `(: "x" :upper)`, no longer produces invalid Luau when it is the first statement of a file or block.
- A nested pattern after `&` in `case` and `match`, such as `[a & [b c]]`, no longer produces invalid Luau.
- A local named `type` or `table` no longer breaks generated pattern tests and rest patterns.
- `_` can repeat in function parameters and `each` bindings.
- A statement form in a `case` guard yields one value, as it does elsewhere.
- `set` evaluates its targets' tables and keys before a value that hoists statements.
- `and` and `or` with hoisted operands assign the result from the tested value, so `luau-analyze` refines its type.
- A macro that puts strings, numbers or booleans into a form's items no longer crashes the compiler; other values are a compile error at the call.

### Added

- `(pick-values n expr)` gives exactly the first `n` values of `expr`, padded with `nil`, as in Fennel. ([#75](https://github.com/joshrotenberg/taro/issues/75))
- Loop bindings can be wrapped in parentheses, as in Fennel: `(each [(k v) (pairs t)] ...)`, also in `icollect`, `collect` and `accumulate`. ([#76](https://github.com/joshrotenberg/taro/issues/76))
- `macrodebug` takes Fennel's optional second argument: `(macrodebug form true)` gives the expansion as a string, and `(macrodebug form false)` prints it. `(macrodebug form)` still gives the string. ([#74](https://github.com/joshrotenberg/taro/issues/74))
- Number literals `.inf`, `-.inf` and `.nan` for infinity and NaN, as in Fennel. Macros can return these values, and `view` prints them with the same names. ([#73](https://github.com/joshrotenberg/taro/issues/73))
- Fennel's `import-macros` bindings: `(import-macros {: unless :swap! swap} :./control)` imports only the named macros, optionally renamed, `(import-macros c :./control)` makes `(c.unless ...)` expand, and one form can take several binding and path pairs. ([#72](https://github.com/joshrotenberg/taro/issues/72))
- `accumulate` and `faccumulate` take several accumulators as a list, `(accumulate [(lo hi) (values 0 0) ...] (values ...))`, and give them all in tail position and to a multiple binding. ([#71](https://github.com/joshrotenberg/taro/issues/71))
- `{: x}` in a table literal is shorthand for `{:x x}`, as in Fennel and in patterns. ([#70](https://github.com/joshrotenberg/taro/issues/70))
- Operators accept Fennel's operand counts: `(+)` is `0`, `(+ x)` is `x`, `(/ x)` is `1 / x`, `(.. "a")` is `"a"`, and `(< a b c)`, `(= a b c)` and `(not= a b c)` are chains of comparisons that evaluate each operand once. `(: obj name)` with a computed or non-identifier method name compiles to `obj[name](obj)`. ([#59](https://github.com/joshrotenberg/taro/issues/59))
- Macro conveniences: `(macros {...})` defines several macros, which can share helper functions; `(macrodebug form)` gives a macro call's expansion as a string; macro bodies can use `table?`, `sequence?`, `varg?`, `multi-sym?`, `macroexpand` and `view`. ([#41](https://github.com/joshrotenberg/taro/issues/41))
- `case-try` and `match-try`: a pipeline of pattern steps, each matched before the next runs, with `(catch ...)` clauses for the first value that fails to match. ([#40](https://github.com/joshrotenberg/taro/issues/40))
- Hash functions: `#(+ $1 1)` is `(fn [$1] (+ $1 1))`, with `$` for `$1` and `$...` for varargs. `#` alone is still the length operator. ([#38](https://github.com/joshrotenberg/taro/issues/38))
- A string before other forms in a `fn` body is a docstring. A named function keeps it as `---` comment lines above the generated function; previously it was evaluated and discarded. ([#37](https://github.com/joshrotenberg/taro/issues/37))
- `taro fmt` formats `.taro` files in place, `taro fmt --check` lists files that need it, and `taro fmt -` formats standard input. It keeps line breaks, comments and strings, and re-indents and respaces each line. ([#12](https://github.com/joshrotenberg/taro/issues/12))
- A VS Code extension in `editors/vscode` with a TextMate grammar for `.taro` files: special forms, definitions, type annotations, keyword strings, escapes and numbers. Format Document runs `taro fmt -`, with the command line set by `taro.command`. ([#12](https://github.com/joshrotenberg/taro/issues/12))
- Fennel's `tset`, `length`, `not=` and `comment`. ([#36](https://github.com/joshrotenberg/taro/issues/36))
- `(?. t k1 k2)` nil-safe lookup. Each level is tested against `nil`, so `luau-analyze` narrows it. ([#35](https://github.com/joshrotenberg/taro/issues/35))
- `->>`, `-?>`, `-?>>` and `doto`. `-?>` saves and tests each step, so `luau-analyze` narrows it to a non-nil type. ([#34](https://github.com/joshrotenberg/taro/issues/34))
- `icollect`, `collect`, `fcollect`, `accumulate` and `faccumulate`, with `&into` and `&until`. They compile to loops with no function calls. ([#33](https://github.com/joshrotenberg/taro/issues/33))
- Command line: `-o file.luau` writes the compiled module, `run file.taro args...` compiles and runs a program and its `.taro` modules in Lune, `repl` starts an interactive session, and `--version` prints the version. The compiler option `repl` keeps top-level names and macros between entries. ([#11](https://github.com/joshrotenberg/taro/issues/11))
- Standalone `taro` executables for Linux, macOS and Windows, built by `scripts/bundle.luau` and `lune build` and published by the release workflow for each `v*` tag, installable with `rokit add joshrotenberg/taro`. ([#11](https://github.com/joshrotenberg/taro/issues/11))
- `tests/docs.luau` checks the examples in `docs/reference.md`, `docs/fennel.md` and `README.md` against the compiler, and runs in CI. ([#14](https://github.com/joshrotenberg/taro/issues/14))
- Macros: `(macro name [params] body)`, quasiquote `` ` ``, unquote `,`, `,@`, quote `'`, auto-gensym `name#`, `gensym`, `sym`, `list`, `assert-compile`, and `(import-macros :./file)`. ([#5](https://github.com/joshrotenberg/taro/issues/5))
- `(or ...)` alternatives in `case` and `match` patterns, at any depth. ([#17](https://github.com/joshrotenberg/taro/issues/17))
- Modules: `lune run cli.luau build src -o out` compiles a directory tree, `check` accepts a directory and follows relative requires, `(export-type Name T)` emits `export type`, and type names can be qualified by a module local, such as `item.Item`. ([#10](https://github.com/joshrotenberg/taro/issues/10))
- Loop control: `(break)`, `(continue)` and `&until cond` in `for` and `each` binding vectors. ([#13](https://github.com/joshrotenberg/taro/issues/13))
- `lune run cli.luau check file.taro` reports `luau-analyze` diagnostics at `.taro` lines and columns. The compiler API adds `compileWithMap` and `locate`. ([#8](https://github.com/joshrotenberg/taro/issues/8))
- Number literals: hexadecimal `0xff`, binary `0b1010` and `_` digit separators. ([#6](https://github.com/joshrotenberg/taro/issues/6))
- String escapes: `\xNN`, `\ddd`, `\u{XXXX}`, `\z`, `\a`, `\b`, `\f`, `\v`, `\'` and backslash-newline. ([#7](https://github.com/joshrotenberg/taro/issues/7))
- Pattern matching with `case` and `match`: literals, `_`, non-nil and `?nilable` names, table patterns, repeated names, `(= value)` pins, `(where pattern guard ...)` and multiple-value patterns such as `(true v)`. Compiles to an `if`/`elseif` chain. ([#4](https://github.com/joshrotenberg/taro/issues/4))
- Singleton string types: `"circle"` or `:circle` in type position.
- Multiple values: `(values a b)`, multiple bindings `(local (a b) ...)` in `local`, `let` and `var`, `(set (a b) ...)`, and result type packs `-> (values number string)` with variadic `...T`. ([#3](https://github.com/joshrotenberg/taro/issues/3))
- Varargs: `...` as the last parameter, with an optional type (`...: number`), usable in calls, tables and tail position. Wrapper closures forward `...`. ([#2](https://github.com/joshrotenberg/taro/issues/2))
- Destructuring in `let`, `local`, `var`, function parameters and `each`: `[a b & rest &as all]`, `{:key name : shorthand &as whole}`, nested, with type annotations.
- `var` and `set` for mutable locals and table fields.
- `while`, numeric `for`, `each`, `when`, and multi-clause `if`.
- Method calls `(obj:method ...)` and `(: obj :method ...)`.
- Field and method definitions `(fn M.f ...)`, `(fn M:f ...)`.
- Indexer types `{[string] number}`.
- Statement-level code generation, so loops and blocks in statement position compile without closures.
- MIT license, contributing guide, CI, pinned toolchain in `rokit.toml`.

## 0.0.1 (spike)

- Reader, expression compiler, `fn`, `let`, `local`, `do`, `if`, threading `->`, Luau type annotations, generics, `@native` and `(native)`.
