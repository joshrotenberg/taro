# Taro

[![test](https://github.com/joshrotenberg/taro/actions/workflows/test.yml/badge.svg)](https://github.com/joshrotenberg/taro/actions/workflows/test.yml)
[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Taro is a small Lisp that compiles to typed Luau, in the way Fennel compiles to Lua. The compiler is written in Luau.

- Output is a standalone Luau module with `--!strict`, checked by `luau-analyze`.
- Type annotations, generics and type aliases map directly to Luau types.
- `@native` and `(native)` request Luau native code generation.
- No runtime library: the generated code depends only on Luau.

> **Status: experimental.** The language is changing and has no releases yet. See the [roadmap](#roadmap).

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
for _, p in ipairs({{["x"] = 3, ["y"] = 4}, {["x"] = 1, ["y"] = 1}}) do
	total = (total + (dist2(p)))
end
return (print(total))
```

## Quick start

Install [Luau](https://github.com/luau-lang/luau) and [Lune](https://github.com/lune-org/lune). With [Rokit](https://github.com/rojo-rbx/rokit), `rokit install` installs the pinned versions from `rokit.toml`.

```sh
lune run cli.luau examples/words.taro > words.luau
luau-analyze words.luau
luau --codegen words.luau
# top = the (3)
```

`lune run cli.luau --native file.taro` adds `--!native` to the whole module. From Luau, call `require("./src/taro").compile(source, filename)`.

## Language

Taro covers a Fennel-inspired core: `fn`, `let`, `local`, `var`, `set`, `if`, `when`, `do`, `while`, `for`, `each`, method calls, threading with `->`, and destructuring. See the [language reference](docs/reference.md) for every form and type.

| Taro | Luau |
| --- | --- |
| `(fn add [a: number b: number] -> number (+ a b))` | `local function add(a: number, b: number): number` |
| `(let [[a b] pair] ...)` | `local a = pair[1]` ... |
| `(each [k v (pairs t)] ...)` | `for k, v in pairs(t) do ... end` |
| `(s:upper)` | `s:upper()` |
| `(fn M.new [] ...)` | `function M.new() ... end` |

## Roadmap

Work is tracked in [issues](https://github.com/joshrotenberg/taro/issues). The [v0.1 milestone](https://github.com/joshrotenberg/taro/milestone/1) targets small multi-file programs:

| Issue | Topic |
| --- | --- |
| [#2](https://github.com/joshrotenberg/taro/issues/2), [#3](https://github.com/joshrotenberg/taro/issues/3) | Varargs and multiple return values |
| [#4](https://github.com/joshrotenberg/taro/issues/4) | `match` / `case` |
| [#6](https://github.com/joshrotenberg/taro/issues/6), [#7](https://github.com/joshrotenberg/taro/issues/7) | Complete number and string literals |
| [#8](https://github.com/joshrotenberg/taro/issues/8) | Type errors at `.taro` source locations |
| [#10](https://github.com/joshrotenberg/taro/issues/10) | Multi-file builds and `require` |
| [#13](https://github.com/joshrotenberg/taro/issues/13) | `break`, `continue`, `&until` |

Later: macros ([#5](https://github.com/joshrotenberg/taro/issues/5)), closure-free expression codegen ([#9](https://github.com/joshrotenberg/taro/issues/9)), CLI and binary releases ([#11](https://github.com/joshrotenberg/taro/issues/11)), editor support ([#12](https://github.com/joshrotenberg/taro/issues/12)).

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md). Issues labeled [good first issue](https://github.com/joshrotenberg/taro/labels/good%20first%20issue) are small and self-contained. `./scripts/test.sh` runs every check CI runs.

## License

[MIT](LICENSE)
