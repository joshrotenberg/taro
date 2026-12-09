# Contributing to Taro

Taro is early and experimental. Issues and pull requests are welcome.

## Setup

Install the pinned toolchain with [Rokit](https://github.com/rojo-rbx/rokit), or put the versions listed in `rokit.toml` on your path yourself. The codegen tests also need Python 3.

```sh
rokit install
./scripts/test.sh
```

## Layout

| Path | Contents |
| --- | --- |
| `src/reader.luau` | Reader: source text to nodes with line and column |
| `src/types.luau` | Type syntax to Luau type annotations |
| `src/macros.luau` | Forms and helper functions for macro code at compile time |
| `src/taro.luau` | Compiler: nodes to a Luau module |
| `cli.luau` | Lune command-line driver |
| `tests/unit.luau` | Runtime results and compile errors, run with `luau` |
| `tests/codegen.py` | Strict `luau-analyze`, `--codegen` runs and native assembly checks |
| `examples/` | Example programs, compiled and run by the codegen tests |
| `docs/reference.md` | Language reference |

## Changes

- Open or find an issue first for anything larger than a bug fix.
- Add tests for each new form: a runtime `check` and compile-error `rejects` cases in `tests/unit.luau`, and a strict-analyzer case in `tests/codegen.py` when the form affects types or generated statements.
- Generated code must pass `luau-analyze` in `--!strict` mode.
- Update `docs/reference.md` and add a line under "Unreleased" in `CHANGELOG.md`.
- `./scripts/test.sh` must pass. CI runs the same script.
