# Taro and Fennel

Taro borrows [Fennel](https://fennel-lang.org)'s syntax and most of its core forms, and targets typed [Luau](https://luau.org) instead of [Lua](https://www.lua.org). This page compares Taro with [Fennel 1.6](https://fennel-lang.org/reference), form by form. [Coming from Fennel, Clojure or Luau](reference.md#coming-from-fennel-clojure-or-luau) lists the Fennel habits that compile to something else in Taro.

| Status | Meaning |
| --- | --- |
| Same | Same syntax and behavior, as far as Luau allows |
| Different | Available, with different syntax or behavior |
| No | Not available |
| Taro only | Not in Fennel |

## Target and tooling

| | Fennel | Taro |
| --- | --- | --- |
| Output | Lua 5.1 to 5.4 and [LuaJIT](https://luajit.org) | Luau, with `--!strict` |
| Compiler written in | Fennel (self-hosted) | Luau |
| Types | None | Luau type annotations, generics, aliases, checked by [`luau-analyze`](https://github.com/luau-lang/luau) |
| Runtime library | None | None. The `@taro/core` and `@taro/test` libraries ship with Taro and load only where required |
| Native code | No | `@native` and `(native)` |
| Compile and run | `fennel file.fnl` | `taro file.taro` |
| Compile only | `fennel --compile file.fnl` | `taro -c file.taro` or `taro --compile file.taro` |
| REPL | `fennel`, with completion and `,` commands | `taro` or `taro repl`, without completion or commands |
| Error positions | Compile errors at source lines | Compile errors and `check` diagnostics at source line and column; runtime errors from running a file at source lines |
| Multi-file builds | Per file, `--require-as-include` | `taro build src -o out` |
| Macros at compile time | Sandboxed compiler environment | `loadstring` in the host, with a fixed set of helpers |
| Formatter | [fnlfmt](https://git.sr.ht/~technomancy/fnlfmt), a separate tool | `taro fmt`, which re-indents and respaces but keeps line breaks |
| Editor support | Plugins for Emacs, Vim, [VS Code](https://code.visualstudio.com) and others | A VS Code extension with a [TextMate grammar](https://macromates.com/manual/en/language_grammars), in `editors/vscode` |

## Syntax

| Fennel | Status | Taro |
| --- | --- | --- |
| `;` comments | Same | |
| `(comment ...)` | Same | Compiles to no code |
| `:keyword` strings | Same | |
| `[1 2]` tables, `{:k v}` | Same | |
| `{: x : y}` shorthand in table literals | Same | |
| Hexadecimal and `_` in numbers | Same | Also `0b1010` binary |
| `.inf`, `-.inf`, `.nan` | Same | Compile to `math.huge`, `(-math.huge)`, `(0 / 0)` |
| String escapes | Same | Luau escapes: `\u{...}`, `\z`, `\xNN`, `\ddd` |
| Names with `-`, `?` and `!` | Same | Luau names: `make-xs` is `make_xs`, `empty?` is `empty_p`, `go!` is `go_bang`. Fennel writes `empty_3f` and `go_21` |
| `a.b.c` symbol indexing | Same | |
| `obj:method` symbol calls, `(obj:m)` | Same | |
| `#(+ $1 1)` hash functions | Same | Arguments cannot be annotated |
| `` ` `` `,` `,@` `'` | Same | Only inside a macro body |
| Docstrings on `fn` | Same | A named function keeps the docstring as a `---` comment in the generated Luau |
| Metadata on `fn`, such as `{:fnl/arglist [...]}` | No | |
| `?name` nilable binding names | No | `?name` is a pattern that allows nil in `case` and `match` |

## Functions

| Fennel | Status | Taro |
| --- | --- | --- |
| `(fn name [params] ...)` | Same | Parameters and results take types: `[x: number] -> number` |
| `(fn [params] ...)` | Same | |
| `(fn t.name [] ...)`, `(fn t:name [] ...)` | Same | |
| `(lambda [x] ...)`, `λ` | No | Use type annotations for nil checks at analysis time |
| `(partial f a)` | No | |
| `...` varargs | Same | Typed as `...: T`; a compile error where no `...` is in scope |
| `(tail! (f))` | No | A call in tail position already returns all its results |
| Generic functions | Taro only | `(fn id<T> [x: T] -> T x)` |

## Binding

| Fennel | Status | Taro |
| --- | --- | --- |
| `(let [x 1] ...)` | Same | |
| `(local x 1)`, `(var x 1)` | Same | Bindings take types: `(local x: number 1)` |
| `(local (a b) (f))` | Same | |
| `(each [(k v) (pairs t)] ...)`, parenthesized loop bindings | Same | Also in `icollect`, `collect` and `accumulate` |
| Sequential destructuring, `&` rest, `&as` | Same | |
| Table destructuring `{: x :key y}` | Same | |
| `(set x v)`, `(set t.k v)`, `(set (. t k) v)` | Same | |
| `(set (a b) (f))` | Same | |
| `(tset t k v)` | Same | Also `(set (. t k) v)` |
| `(global name v)` | No | `(set _G.name v)` |
| `(set-forcibly! x v)` | No | Only `var` names can be set |
| `(pick-values n ...)` | Same | `n` must be an integer literal |
| `(with-open [f (io.open ...)] ...)` | No | |

## Pattern matching

| Fennel | Status | Taro |
| --- | --- | --- |
| `case` | Same | Compiles to `if` statements; clauses share leading tests. In a function whose declared result type rules out `nil`, no match raises an error instead of giving `nil` |
| `match` (pins existing locals) | Same | |
| `case` on a non-call subject, such as `(do (g))`, with a list pattern | Different | Sees one value; Fennel sees all values |
| A guard that changes the subject | Different | Pattern names re-read the subject, so they see the change; in Fennel they keep the matched values |
| `(where pattern guard ...)` | Same | |
| `(or p1 p2)` patterns | Same | At any depth |
| `(= name)` pin | Different | Fennel accepts only a name, inside `where`. Taro accepts any expression, anywhere in a pattern |
| Multiple-value patterns `(true v)` | Same | |
| `case-try`, `match-try` | Same | Without `catch`, gives back as many failing values as the failed pattern looks at, not all of them |

## Flow control

| Fennel | Status | Taro |
| --- | --- | --- |
| `if` with `elseif` clauses | Same | |
| `when`, `do`, `while` | Same | |
| `(for [i 1 10 2] ...)` | Same | |
| `(each [k v (pairs t)] ...)` | Same | A plain table uses Luau's generalized iteration |
| `&until` in `for` and `each` | Same | |
| `(break)`, `(continue)` | Taro only | Fennel needs `(lua "break")` |
| Statement forms inside expressions | Same | Hoisted before the enclosing statement into a temporary. Taro keeps an immediately called function only for `case` guards |

## Data

| Fennel | Status | Taro |
| --- | --- | --- |
| Arithmetic, comparison, `and`, `or`, `not`, `..` | Same | `//` floor division. `(+)`, `(+ x)`, `(< a b c)` and other operand counts as in Fennel |
| `not=` | Same | Also `~=` |
| `(length x)` | Same | Also `(# x)` |
| `lshift`, `rshift`, `band`, `bor`, `bxor`, `bnot` | No | `bit32` library |
| `(. t k1 k2)` | Same | |
| `(?. t k1 k2)` nil-safe lookup | Same | Nested `if v ~= nil` tests, so Luau narrows each level |
| `icollect`, `collect`, `fcollect` | Same | `&into` and `&until` supported. Compiled to loops over temporaries |
| `accumulate`, `faccumulate` | Same | Several accumulators as `(a b)`. Elsewhere than tail position or a multiple binding, the form gives the first |
| `(values a b)` | Same | |
| `(f (g))`, `[(g)]`: a call as the last argument or last item keeps every value | Same | `(pick-values 1 (g))` passes one |
| `(: obj :method args)` | Same | Also a computed method name, `(: obj name)` |
| `(set unknown.x 1)` | Same | A name that is not bound and not a known global is a compile error, as when Fennel checks globals. `_G.name` reaches any global, and the `globals` compiler option adds names |
| `(:: value Type)` casts | Taro only | |

## Threading and other macros

| Fennel | Status | Taro |
| --- | --- | --- |
| `->` | Same | |
| `->>`, `-?>`, `-?>>` | Same | `-?>` compiles to nested `if t ~= nil` tests over temporaries |
| `doto` | Same | |
| `include` | No | |
| `(lua "code")` | No | |
| `assert-repl` | No | |

## Macros

| Fennel | Status | Taro |
| --- | --- | --- |
| `(macro name [args] ...)` | Same | |
| `(macros {:name (fn ...)})` | Same | Any expression that gives a table of functions, so macros can share helper functions |
| `(import-macros {: m} :module)`, `(import-macros M :module)` | Same | Module paths are relative files, such as `:./module`. Also `(import-macros :./module)`, which imports every macro the module defines. Importing a module twice is allowed, as in Fennel |
| `name#` auto-gensym | Same | |
| `gensym`, `sym`, `list`, `sym?`, `list?`, `assert-compile` | Same | Also `vector?` and `map?` |
| `table?`, `sequence?`, `varg?`, `multi-sym?`, `macroexpand`, `view` | Same | `macroexpand` expands nested macro calls too |
| `in-scope?` | No | Macros expand before compilation, so locals are not known yet |
| `macrodebug` | Different | `(macrodebug form)` gives the expansion as a string, where Fennel prints it; `(macrodebug form true)` gives the string and `(macrodebug form false)` prints it, as in Fennel |
| Template naming a macro its module imports | Different | Expands that macro; in Fennel it is an unknown name where the macro is called |
| `eval-compiler` | No | |
| `require-macros`, `pick-args`, `__fennelrest` (deprecated in Fennel) | No | |

## Types

Taro only. See [Types and native code](reference.md#types-and-native-code).

<!-- doctest: (local x 1) -->
| Taro | Luau |
| --- | --- |
| `(type-alias Point {:x number :y number})` | `type Point = {x: number, y: number}` |
| `(export-type Pair [number])` | `export type Pair = {number}` |
| `number?`, `[number]`, `{[string] number}` | `number?`, `{number}`, `{[string]: number}` |
| `(-> [number] string)`, `(of Box number)` | `((number) -> string)`, `Box<number>` |
| `(\| number string)`, `"circle"` | `(number \| string)`, singleton `"circle"` |
| `(:: x number)` | `(x :: number)` |
