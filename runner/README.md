# Spike: a Rust runner for Taro

An experiment, not for merging as it stands. It answers one question: what does `taro` gain as a Rust binary that embeds Lune's libraries, while the compiler stays in Luau?

## What it is

| File | Content |
| --- | --- |
| `src/runtime.rs` | A Luau VM with Lune's libraries and task scheduler, set up as `lune::Runtime` does it, in about 70 lines. The runner owns the VM |
| `src/main.rs` | Runs the Taro CLI from embedded bytecode, and registers `@native/host`, a module written in Rust |
| `build.rs` | Runs `scripts/bundle.luau` and compiles the bundle to bytecode, in the same runtime. Building needs no Lune install |

`cli.luau`, `src/` and `lib/` are unchanged. The crates are those of Lune 0.10.4, the version `rokit.toml` pins.

```sh
cd runner
cargo build --release
target/release/taro -e '(+ 1 2)'
```

## Results

Measured on Linux x86-64, best of nine runs.

| | Released binary (`lune build`) | Runner |
| --- | --- | --- |
| `taro -e '(+ 1 2)'` | 20.6 ms | 9.4 ms |
| `taro hello.taro` | 22.2 ms | 10.4 ms |
| `taro check lib/core.taro` | 48.6 ms | 38.6 ms |
| `taro fmt --check lib tests/lib` | 45.9 ms | 31.4 ms |
| `taro test tests/lib` | 245 ms | 228 ms |
| Binary size | 13.0 MB | 12.8 MB |

| | `lune run cli.luau` from a checkout | Runner |
| --- | --- | --- |
| `python3 tests/codegen.py` (39 tests, 197 runs of the CLI) | 21.4 s | 5.3 s |

**Parity.** `./scripts/test.sh` passes with every `lune run cli.luau ...` sent to the runner: all 39 tests in `tests/codegen.py`, `check`, `taro test` and the REPL test, with no change to `cli.luau`.

**Native functions.** A Taro program can call Rust:

```text
$ cat host.taro
(local host (require :@native/host))
(host.chdir "/tmp")
(print host.runner (host.cwd))
$ taro host.taro
taro-runner 0.0.0 /tmp
```

`chdir` is something Lune 0.10 does not have.

## What the numbers say

- Lune's 20 ms floor is its own `main`: it reads its whole executable at startup to look for appended bytecode. The Luau VM and the libraries are not the cost.
- Of the runner's startup, about 5 ms is setting up Lune's nine libraries and 1 ms is the Taro CLI. The CLI uses four of the nine, so loading them on first `require` could save 1 to 2 ms more.
- The gain is a fixed 10 ms a run. It matters for scripts, `-e` and test suites that start `taro` many times, and not for long runs.

## Costs and open questions

| Item | Finding |
| --- | --- |
| Build | 3 to 5 minutes from scratch, with a C++ compiler for Luau. `target/` is 2.3 GB. A rebuild after a change to `cli.luau` takes 31 s, so work on Taro itself should keep using `lune run cli.luau`, or the runner needs a mode that loads `cli.luau` from disk |
| Releases | `lune build --target` cross-builds every platform from one Linux job today. A Rust binary needs a build per platform, such as a CI matrix or cargo-dist |
| Lune upgrades | A version bump in `Cargo.toml`, tied to the crates' API. `runtime.rs` copies about 30 lines of `lune::Runtime`'s setup, which could change between versions |
| `panic = "abort"` | Cannot be used: Luau raises errors as C++ exceptions, which must unwind through Rust frames. The first build aborted in `taro test` |
| Native code generation | mlua turns it on by default, which cost 40 ms of startup. Lune turns it off unless asked, and the runner does the same. It could become a real `--native` |
| The `lune` crate | Usable as a library, and the first version of this spike used it. It always includes the Roblox library, and it keeps the VM private, so the runner uses `lune-std` directly |
| Windows and macOS | Not built or tested here. `build.rs` passes paths with `/` to `scripts/bundle.luau` |
| `taro check` | Unchanged: still runs `luau-analyze`, which mlua does not include |

## What it would open up

- Modules in Rust for what Lune lacks or does differently: `chdir`, standard input on Windows, script arguments.
- A `--native` that turns on Luau's code generation for a program.
- A cache of compiled bytecode for `.taro` files, keyed by content.
- One `cargo install`, and Taro as a crate other Rust programs can embed.
