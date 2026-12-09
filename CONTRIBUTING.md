# Contributing to Taro

Taro is early and experimental. Issues and pull requests are welcome.

## Setup

Install the pinned toolchain with [Rokit](https://github.com/rojo-rbx/rokit), or put the versions listed in `rokit.toml` on your path yourself. The codegen tests also need [Python](https://www.python.org) 3, and the editor grammar tests need [Node.js](https://nodejs.org); `test.sh` skips them without `npm`.

```sh
rokit install
./scripts/test.sh
```

## Layout

| Path | Contents |
| --- | --- |
| `src/reader.luau` | Reader: source text to nodes with line and column |
| `src/types.luau` | Type syntax to [Luau](https://luau.org) type annotations |
| `src/macros.luau` | Forms and helper functions for macro code at compile time |
| `src/format.luau` | Formatter for `taro fmt` |
| `src/taro.luau` | Compiler: nodes to a Luau module |
| `cli.luau` | [Lune](https://github.com/lune-org/lune) command-line driver |
| `scripts/bundle.luau` | Bundles `cli.luau` and `src/` into one file for `lune build` |
| `tests/unit.luau` | Runtime results and compile errors, run with `luau` |
| `tests/codegen.py` | Strict [`luau-analyze`](https://github.com/luau-lang/luau), `--codegen` runs and native assembly checks |
| `tests/format.luau` | Formatter cases, and checks that examples are formatted, run with `lune` |
| `tests/docs.luau` | Examples in `docs/reference.md`, `docs/fennel.md` and `README.md`, run with `lune` |
| `scripts/test.sh` | Runs every check that CI runs |
| `examples/` | Example programs, compiled and run by the codegen tests |
| `docs/reference.md` | Language reference |
| `docs/fennel.md` | Form-by-form comparison with [Fennel](https://fennel-lang.org) |
| `bench/` | Taro and Fennel benchmarks, run with `python3 bench/run.py` |
| `editors/vscode/` | [VS Code](https://code.visualstudio.com) extension: [TextMate grammar](https://macromates.com/manual/en/language_grammars), language configuration, formatting provider and their tests |

## Changes

- Open or find an issue first for anything larger than a bug fix.
- Add tests for each new form: a runtime `check` and compile-error `rejects` cases in `tests/unit.luau`, and a strict-analyzer case in `tests/codegen.py` when the form affects types or generated statements.
- Add a new special form or operator to the lists in `editors/vscode/syntaxes/taro.tmLanguage.json`.
- Document new forms in `docs/reference.md`, and in `docs/fennel.md` when Fennel has a counterpart. `tests/docs.luau` checks that each ` ```taro ` or ` ```clojure ` block compiles, that a ` ```luau ` block after one appears in its output, and that each row of a table headed `Taro | Luau` compiles to output containing its Luau, where ` ... ` matches any text. A `<!-- doctest: forms -->` line before a table adds `forms` before each row, for names the rows need.
- Format changed `.taro` files with `lune run cli.luau fmt <path>`. `tests/format.luau` fails on an unformatted file under `examples/` or `bench/`.
- Generated code must pass `luau-analyze` in `--!strict` mode.
- Update `docs/reference.md` and add a line under "Unreleased" in `CHANGELOG.md`.
- `./scripts/test.sh` must pass. CI runs the same script.

## Releases

1. Set `version` in `cli.luau`, and rename "Unreleased" in `CHANGELOG.md` to `## <version>`.
2. Merge, then push a tag `v<version>` on main.

The release workflow checks that the tag matches `cli.luau` and that the changelog has a section for the version, runs the tests, builds an executable for each platform, and publishes `taro-<version>-<os>-<arch>.zip` assets that Rokit can install.

To build an executable for your own platform:

```sh
lune run scripts/bundle.luau dist/taro.luau
lune build dist/taro.luau -o dist/taro
```
