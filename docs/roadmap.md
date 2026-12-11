# Roadmap

Taro compiles to typed Luau. The next step is to make it useful beyond the compiler: for everyday scripts and task running, as [Babashka](https://babashka.org) is for Clojure, and in the places Luau already runs, above all Roblox.

This page groups the planned work into phases and links each piece to its issue. Work is tracked in [issues](https://github.com/joshrotenberg/taro/issues); this page explains the order.

## Where Taro stands (0.1.0)

| Area | State |
| --- | --- |
| Language | Most Fennel forms, macros, pattern matching, strict Luau types. See [fennel.md](fennel.md) |
| Binary | One `taro` executable for Linux, macOS and Windows, built on [Lune](https://github.com/lune-org/lune) |
| Startup | About 21 ms for `taro hello.taro`, of which Lune itself takes about 18 ms. Babashka quotes about 17 ms |
| Runtime libraries | Lune's `fs`, `process`, `net`, `serde` (JSON, YAML, TOML), `regex`, `datetime` and `stdio` without `require`, and its `task` with one. Taro's `@taro/core`, `@taro/test`, `@taro/script` and `@taro/task` |
| Tools | `run`, `repl`, `build`, `check`, `fmt`, `test`, `task`, a VS Code extension for highlighting and formatting |
| Missing | Editor integration beyond highlighting, dependencies |

## Phases

### 1. Scripting basics

Small fixes so a `.taro` file works as a script.

| Issue | Work |
| --- | --- |
| [#88](https://github.com/joshrotenberg/taro/issues/88) | Allow a `#!` shebang line |
| [#89](https://github.com/joshrotenberg/taro/issues/89) | `taro -e` for one-liners |
| [#90](https://github.com/joshrotenberg/taro/issues/90) | `taro check` understands `@lune/*` requires |

### 2. Tests and a core library

The two things every project needs, and both need a way to require modules bundled in the binary.

| Issue | Work |
| --- | --- |
| [#91](https://github.com/joshrotenberg/taro/issues/91) | `taro test`, with assertions named after [fennel-test](https://gitlab.com/andreyorst/fennel-test)'s |
| [#92](https://github.com/joshrotenberg/taro/issues/92) | One official core library: collections, strings, sets. Eager, table-based and typed |

### 3. REPL and editors

What lets an editor evaluate code, following Fennel's REPL commands and protocol.

| Issue | Work |
| --- | --- |
| [#93](https://github.com/joshrotenberg/taro/issues/93) | REPL commands: `,doc`, `,reload`, `,complete`, `,compile` |
| [#94](https://github.com/joshrotenberg/taro/issues/94) | A machine-readable REPL protocol, used by the VS Code extension |

### 4. Everyday scripting

The Babashka-style layer on top of phases 1 and 2.

| Issue | Work |
| --- | --- |
| [#102](https://github.com/joshrotenberg/taro/issues/102) | Run files by default (`taro file.taro`), `-c` to compile, the REPL with no arguments. Lands first |
| [#95](https://github.com/joshrotenberg/taro/issues/95) | Scripting mode: libraries without `require`, `sh`, `-i`/`-o`, argument parsing |
| [#96](https://github.com/joshrotenberg/taro/issues/96) | Task runner: `tasks.taro`, `taro task`, `taro tasks` |

### 5. Roblox

| Issue | Work |
| --- | --- |
| [#97](https://github.com/joshrotenberg/taro/issues/97) | Watch builds for [Rojo](https://rojo.space), Roblox types in `taro check`, an example project |

### Later

Not yet filed:

- Editor diagnostics from `taro check`, then a language server
- Dependencies on other Taro and Luau libraries, through git or [pesde](https://pesde.dev)
- `taro doc`, to generate documentation from docstrings
- A Luau → Taro converter, like Fennel's antifennel

## Decided

| Decision | Outcome |
| --- | --- |
| What `taro file.taro` does | Runs the file, as `fennel file.fnl` and `bb file.clj` do. `taro -c file.taro` prints the compiled Luau, `taro` alone starts the REPL, and the subcommands stay, winning over a file of the same name. A breaking change, released as 0.2.0 ([#102](https://github.com/joshrotenberg/taro/issues/102)) |
| Core library style | Clojure-style names, function first and collection last. Eager and table-based: no lazy sequences or persistent structures. Required as `@taro/core` ([#92](https://github.com/joshrotenberg/taro/issues/92)) |

## Open decisions

| Decision | Options | Leaning |
| --- | --- | --- |
| One binary or two | Scripting features in `taro`, or a separate tool | One binary |
| Runtime | Stay on Lune, or move to [Lute](https://github.com/luau-lang/lute) | Stay on Lune. Keep the compiler independent of it (it is plain Luau), and reach Lune through a small layer so a Lute host stays possible |

## Background

The phases come from comparing Taro with three neighbors:

- **Babashka:** fast startup and one binary, many built-in libraries, tasks, `-e` with line input and output, an editor-connected REPL. Lune already supplies most of the runtime side, so the gaps are on Taro's side.
- **The Fennel ecosystem:** Fennel spread through programs that embed Lua and through editor evaluation (Conjure, nfnl). Its community core libraries split up and were abandoned, so Taro should ship one. fennel-test and the REPL commands are designs worth following.
- **Lune and Lute:** Lune is mature for scripting and is what Taro ships on. Lute is Roblox's runtime, with a standard library written in Luau and its own test runner, formatter and linter; worth watching as a second host.
