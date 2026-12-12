# Agent instructions

Taro is a Lisp that compiles to strict-typed Luau. [docs/reference.md](docs/reference.md) describes the whole language, and its examples are compiled by the tests: read it before writing Taro, and do not guess syntax from Fennel, Clojure or Luau. For work on Taro itself, follow [CONTRIBUTING.md](CONTRIBUTING.md); every rule there applies to agents.

## The loop

| Step | From a checkout | With the `taro` executable |
| --- | --- | --- |
| Run a file | `lune run cli.luau file.taro` | `taro file.taro` |
| Try a form | `lune run cli.luau -e '(+ 1 2)'` | `taro -e '(+ 1 2)'` |
| Type-check | `lune run cli.luau check paths...` | `taro check paths...` |
| Format | `lune run cli.luau fmt paths...` | `taro fmt paths...` |
| Test | `lune run cli.luau test tests/lib` | `taro test` |
| Everything CI runs | `./scripts/test.sh` | |

## Wrong first guesses

Each row is a guess that fails, or fails confusingly, today. Remove a row when the PR that fixes its issue merges. [Coming from Fennel, Clojure or Luau](docs/reference.md#coming-from-fennel-clojure-or-luau) has more, including guesses that compile to something else without an error, such as `#xs` and `(:name person)`. When code runs but fails `taro check`, see [Writing code that passes `check`](docs/reference.md#writing-code-that-passes-check).

| Guess | What happens | Write instead | Issue |
| --- | --- | --- | --- |
| `defn`, `lambda`, `str` | Compiles as a global, then fails at runtime: `attempt to call a nil value` | `fn`, `#(+ $ 1)`, `..` with `tostring` | [#126](https://github.com/joshrotenberg/taro/issues/126) |
| `{number}`, `number \| string`, `(number) -> string`, `Box<number>` | Compile error | `[number]`, `(\| number string)`, `(-> [number] string)`, `(of Box number)` | [#128](https://github.com/joshrotenberg/taro/issues/128) |
| `[T]?`, `{...}?` | Compile error that does not name the type | `(\| [T] nil)` | [#108](https://github.com/joshrotenberg/taro/issues/108) |
| `(fn M.my-name [] ...)` | `function field names must be Luau identifiers` | `(fn M.my_name [] ...)` | [#107](https://github.com/joshrotenberg/taro/issues/107) |
| `(var f: T)` for a forward reference | `var expects exactly one value` | `(var f: T (:: nil any))`, then `(set f ...)` | [#123](https://github.com/joshrotenberg/taro/issues/123) |
| A keyword in a macro is a string | It is a symbol whose name starts with `:` | See [Macros](docs/reference.md#macros) | [#112](https://github.com/joshrotenberg/taro/issues/112) |
| A script reads its arguments from `...` after `taro build` | `...` is empty when Lune runs the built file | Run scripts with `taro file.taro` | [#125](https://github.com/joshrotenberg/taro/issues/125) |
| `(require :@lune/fs)` first | Works, but is not needed: `fs`, `process`, `net`, `serde`, `stdio`, `regex` and `datetime` need no `require`. `task` does | `(fs.isFile path)` | |

## Working in this repository

| Rule | Why |
| --- | --- |
| Run new code with `-e` or a scratch file before it goes into a doc, an issue or a PR, and quote the real output | A first guess at Taro is often wrong, and only the docs are compiled by the tests |
| For a fix, add a test that fails on `main`, and say in the PR that it does | It shows that the test covers the bug |
| A ` ```taro ` or ` ```clojure ` block in the docs must compile; use ` ```text ` or ` ```sh ` for output, and start a `tasks.taro` example with `; tasks.taro` | `tests/docs.luau` compiles every such block, in this file too |
| Write test fixtures and test input with `\n` line endings, as bytes or with `newline="\n"` in Python | Python's text mode writes `\r\n` on Windows, where CI also runs, and `fmt --check` reports it |
| Check that a Lune API exists for the pinned version (`rokit.toml`) before designing around it | Lune 0.10 has no `chdir` and no `io` library, and `process.exec` gives a program no `:stdin` on Windows |
| One issue per PR. File other bugs you find as issues, or list them in the PR body | Reviews stay small |
| `luau-analyze cli.luau` reports only its existing `LocalShadow` warnings | `./scripts/test.sh` analyzes `src/` alone |
| Conventional Commits for every commit and PR title, "Closes #N" in the PR body, and no edits to `CHANGELOG.md` or version numbers | As in CONTRIBUTING.md; repeated here because they are easy to miss |
