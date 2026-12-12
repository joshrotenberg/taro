# Contributing to Taro

Taro is early and experimental. Issues and pull requests are welcome.

## Setup

Install the pinned toolchain with [Rokit](https://github.com/rojo-rbx/rokit), or put the versions listed in `rokit.toml` on your path yourself. The codegen tests also need [Python](https://www.python.org) 3, and the editor grammar tests need [Node.js](https://nodejs.org); `test.sh` skips them without `npm`.

```sh
rokit install
./scripts/test.sh
```

`tasks.taro` holds the same checks as separate tasks: `lune run cli.luau tasks` lists them, and `lune run cli.luau task lib` runs one.

To check commit messages as you commit, enable the repository's hooks:

```sh
git config core.hooksPath .githooks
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
| `lib/` | Libraries that ship with Taro, required as `@taro/<name>` |
| `scripts/bundle.luau` | Bundles `cli.luau`, `src/` and `lib/` into one file for `lune build` |
| `tests/unit.luau` | Runtime results and compile errors, run with `luau` |
| `tests/codegen.py` | Strict [`luau-analyze`](https://github.com/luau-lang/luau), `--codegen` runs and native assembly checks |
| `tests/format.luau` | Formatter cases, and checks that examples are formatted, run with `lune` |
| `tests/docs.luau` | Examples in `docs/reference.md`, `docs/fennel.md`, `README.md` and `AGENTS.md`, run with `lune` |
| `tests/lib/` | Tests of the libraries in `lib/`, run with `taro test` and checked with `taro check` |
| `scripts/test.sh` | Runs every check that CI runs |
| `tasks.taro` | Development tasks for `taro task`: each check, formatting, and building the executable |
| `.githooks/commit-msg` | Optional hook that rejects commit subjects that are not Conventional Commits; `tests/commit-msg.sh` tests it |
| `examples/` | Example programs, compiled and run by the codegen tests |
| `docs/reference.md` | Language reference |
| `docs/fennel.md` | Form-by-form comparison with [Fennel](https://fennel-lang.org) |
| `docs/roadmap.md` | Planned phases and the issues for each |
| `AGENTS.md` | Instructions for coding agents: the loop, wrong first guesses, rules for this repository. `CLAUDE.md` imports it |
| `bench/` | Taro and Fennel benchmarks, run with `python3 bench/run.py` |
| `editors/vscode/` | [VS Code](https://code.visualstudio.com) extension: [TextMate grammar](https://macromates.com/manual/en/language_grammars), language configuration, formatting provider and their tests |

## Changes

- Open or find an issue first for anything larger than a bug fix.
- Add tests for each new form: a runtime `check` and compile-error `rejects` cases in `tests/unit.luau`, and a strict-analyzer case in `tests/codegen.py` when the form affects types or generated statements.
- Add a new special form or operator to the lists in `editors/vscode/syntaxes/taro.tmLanguage.json`.
- Document new forms in `docs/reference.md`, and in `docs/fennel.md` when Fennel has a counterpart. `tests/docs.luau` checks that each ` ```taro ` or ` ```clojure ` block compiles, that a ` ```luau ` block after one appears in its output, and that each row of a table headed `Taro | Luau` compiles to output containing its Luau, where ` ... ` matches any text. A `<!-- doctest: forms -->` line before a table adds `forms` before each row, and before a code block adds them before the block, for names they need. A name that is not bound is a compile error, so examples bind the names they use.
- Format changed `.taro` files with `lune run cli.luau fmt <paths...>`. `tests/format.luau` fails on an unformatted file under `examples/`, `bench/`, `lib/` or `tests/lib/`, or an unformatted `tasks.taro`.
- Generated code must pass `luau-analyze` in `--!strict` mode.
- CI runs on Linux, macOS and Windows. Write test fixtures and test input with `\n` line endings: Python's text mode writes `\r\n` on Windows, which `fmt --check` reports.
- When a change fixes an issue listed under "Wrong first guesses" in `AGENTS.md`, remove its row.
- Update `docs/reference.md`. Do not edit `CHANGELOG.md`; release-please writes it from PR titles.
- Title the PR and write each commit as a Conventional Commit; see [Commit messages](#commit-messages). Put a line such as "Closes #123" in the PR body.
- `./scripts/test.sh` must pass. CI runs the same script.

## Commit messages

Commits and PR titles follow [Conventional Commits](https://www.conventionalcommits.org): `type(scope): summary`, where the scope is optional.

```text
feat(compiler): add pick-values
fix(fmt): keep comments after the last form
docs: link Luau on first use
feat(macros)!: drop the one-argument import-macros form
```

| Type | For | In the changelog |
| --- | --- | --- |
| `feat` | A new form, option or command | Features |
| `fix` | A bug fix | Bug Fixes |
| `perf` | Faster generated code or a faster compiler | Performance |
| `revert` | Undoing an earlier commit | Reverts |
| `refactor`, `docs`, `test`, `ci`, `build`, `chore` | Changes that do not change behavior | Hidden |

| Scope | Area |
| --- | --- |
| `reader` | `src/reader.luau` |
| `compiler` | `src/taro.luau` |
| `macros` | `src/macros.luau` and macro forms |
| `types` | `src/types.luau` and type syntax |
| `fmt` | `src/format.luau` and `taro fmt` |
| `cli`, `repl` | `cli.luau` |
| `lib` | `lib/` |
| `vscode` | `editors/vscode/` |
| `docs`, `bench`, `ci`, `release` | Documentation, benchmarks, workflows, release tooling |

- A `!` before the `:`, or a `BREAKING CHANGE:` footer, marks a breaking change. Before 1.0 it bumps the minor version.
- PRs are squash-merged, so the PR title becomes the commit on main that release-please reads. The `pr-title` check enforces the format. The commits on a branch are not checked in CI, but write them the same way. `.githooks/commit-msg` checks them locally once enabled (see [Setup](#setup)).
- The types and scopes are listed in both `.githooks/commit-msg` and `.github/workflows/pr-title.yml`. `tests/commit-msg.sh` fails if the two lists differ.

## Releases

Releases are made by [release-please](https://github.com/googleapis/release-please):

1. Each push to main updates a release PR. It bumps the version in `cli.luau` and `editors/vscode`, and adds the `feat` and `fix` titles since the last release to `CHANGELOG.md`. Before 1.0, `feat` and breaking changes bump the minor version and `fix` the patch version.
2. Merging the release PR tags `v<version>` and creates the GitHub release.
3. The workflow then checks that the tag matches `cli.luau`, runs the tests, builds an executable for each platform, and attaches `taro-<version>-<os>-<arch>.zip` assets that Rokit can install.

To rebuild the assets of an existing release, run the `release-please` workflow by hand with its tag. Configuration is in `release-please-config.json` and `.release-please-manifest.json`.

To build an executable for your own platform:

```sh
lune run scripts/bundle.luau dist/taro.luau
lune build dist/taro.luau -o dist/taro
```
