# Changelog

## Unreleased

### Added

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
