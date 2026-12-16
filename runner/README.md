# Spike: a Rust runner for Taro

An experiment, not for merging as it stands. It answers one question: what does `taro` gain as a Rust binary that embeds Lune's libraries, while the compiler stays in Luau?

## What it is

| File | Content |
| --- | --- |
| `src/runtime.rs` | A Luau VM with Lune's libraries and task scheduler, set up as `lune::Runtime` does it, in about 70 lines. The runner owns the VM |
| `src/main.rs` | Runs the Taro CLI from embedded bytecode, and registers `@native/host`, a module written in Rust |
| `src/standalone.rs` | Standalone programs: reads a program appended to the binary, and writes such a binary |
| `src/repl.rs` | Line editing and history for the REPL |
| `build.rs` | Runs `scripts/bundle.luau` and compiles the bundle to bytecode, in the same runtime. Building needs no Lune install |

The compiler in `src/` and the libraries in `lib/` are unchanged. `cli.luau` gains one command, `build --standalone`, and uses `@native/host` where it finds it: to load a program's code, and to read the REPL's lines. Under Lune alone it behaves as before. The startup results below were measured before those two uses and still hold. The crates are those of Lune 0.10.4, the version `rokit.toml` pins.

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

## Standalone programs

After `lune build`: `taro build --standalone` makes one executable from a Taro program.

```text
$ taro build --standalone main.taro -o greeter
built greeter from 3 modules
$ cd /tmp && ./greeter ada grace
hello, ada
hello, grace
```

| | |
| --- | --- |
| What goes in | The program, every `.taro` and `.luau` module it requires by a literal relative path, the `@taro/` libraries it requires, and the runtime with Lune's libraries. `main.taro` above requires `./lib/greet` and `@taro/core` |
| How | The modules compile into one Luau bundle, as bytecode. The runner copies itself and appends the bytecode, its length and a marker |
| Startup | 8.9 ms for the program above, against 20.2 ms for `taro main.taro`: the Taro compiler is not loaded. Finding the program reads the last 16 bytes of the file, where Lune reads all of it |
| Size | 12.8 MB, the runner's own size plus the program |
| Arguments | The program gets them as `...`, as under `taro main.taro`, and as `process.args`. This is the case #125 is about |

Not done in the spike:

- A runtime error names a line of the bundle, such as `app:371: requested failure`, not the `.taro` line. The source maps would have to go into the binary.
- `process.args` holds only the program's arguments, where `taro main.taro a b` also has `main.taro` first.
- A `require` of a path computed at run time is not bundled.
- Building for another platform needs that platform's runner, as `lune build --target` downloads one.
- On macOS, appending to a signed binary breaks its signature, so the output would need signing again. Not tested.

## Program speed and `--native`

Today `--native` changes nothing when `taro` runs a program, and every program runs slower than the same code built and run with `lune run`. Both come from how the CLI loads a program: through Lune's `luau.load` with the program's own globals, which replace `require`, `pcall` and `xpcall`.

| Cause | Effect |
| --- | --- |
| A chunk with its own globals is not marked safe | The VM stops trusting builtins: `math.floor` and the like become ordinary calls, and each global read is a table lookup |
| Lune's `luau.load` turns native code off when it is given globals | `--!native` and `@native` are ignored |

The runner has its own loader, `host.load`, which the CLI uses in place of `luau.load` when it runs in the runner. It loads the chunk on a new Luau thread whose globals are the program's, marked safe, which is how Luau means a host to give a script its own globals. It compiles to native code when the Luau starts with `--!native`, which `--native` and `(native)` emit, or holds a function marked `@native`.

Best of 7, in milliseconds, for four loops (recursive `fib 30`, 3 million `math.floor` and `math.abs` calls, 3 million `string.byte` calls, 2 million `table.insert` calls and reads):

| How it runs | fib | floors | bytes | tables |
| --- | --- | --- | --- | --- |
| `taro bench.taro` on Lune, as released today | 75.8 | 315.9 | 228.9 | 170.9 |
| The same with `--native` | 67.1 | 288.4 | 224.1 | 159.8 |
| Runner: `taro bench.taro` | 50.4 | 50.0 | 57.2 | 70.1 |
| Runner: `taro --native bench.taro` | 32.5 | 9.6 | 17.0 | 42.2 |
| For comparison: `taro build`, then `lune run bench.luau` | 32.3 | 7.7 | 13.9 | 49.0 |

- Without any flag, a loop that calls builtins is 2 to 6 times as fast.
- With `--native`, a program runs as fast as built Luau does under `lune run`, which compiles everything to native code.
- Two things had to be right for a program to behave as before, and `tests/codegen.py` found both. A global read is resolved once, at load, so it must be resolved against the program's globals, or the program gets Lune's `require` in place of the CLI's. And a field read through a global table that changes, such as `_G.count` or the REPL's bindings, must be read each time, which the compiler does for names it is told are mutable.

Not done: all of a chunk is compiled when it holds one `@native` function, since mlua's entry to the code generator has no option for less. `build --standalone` takes no `--native`.

## REPL line editing

In a terminal, the REPL reads lines with [rustyline](https://github.com/kkawakam/rustyline). Under Lune, the arrow keys print `^[[A`.

| | |
| --- | --- |
| Editing | Left, Right, Home, End, Ctrl-A, Ctrl-E, Ctrl-W and the rest of the Emacs keys |
| History | Up, Down and Ctrl-R, kept between sessions in `~/.taro_history`, up to 1000 lines. Each line of a form that spans lines is one entry |
| Brackets | The bracket that matches the one at the cursor shows in bold |
| Ctrl-C | Drops what was typed, the lines of an unfinished form included. It ended the session before |
| Ctrl-D | Ends the session, as before |
| Piped input | Unchanged: `echo '(+ 1 2)' \| taro repl` reads lines as before, with the same output |
| Tasks | The editor waits on its own thread, so a task started with `task.delay` still runs while the prompt waits. What it prints lands on the prompt's line |
| Cost | 0.5 MB in the binary, and no change to startup: 8.8 ms for `-e '(+ 1 2)'` |

Not done: completion with Tab, which the `,complete` command of #93 could supply. A Ctrl-D typed while a form is still running is lost. Not tried on Windows or macOS by hand; the test runs on Linux and macOS in CI.

## What the numbers say

- Lune's 20 ms floor is its own `main`: it reads its whole executable at startup to look for appended bytecode. The Luau VM and the libraries are not the cost.
- Of the runner's startup, about 5 ms is setting up Lune's nine libraries and 1 ms is the Taro CLI. The CLI uses four of the nine, so loading them on first `require` could save 1 to 2 ms more.
- The startup gain is a fixed 10 ms a run. It matters for scripts, `-e` and test suites that start `taro` many times. Long runs gain from the loader instead: see [Program speed and `--native`](#program-speed-and---native).

## Costs and open questions

| Item | Finding |
| --- | --- |
| Build | 3 to 5 minutes from scratch, with a C++ compiler for Luau. `target/` is 2.3 GB. A rebuild after a change to `cli.luau` takes 31 s, so work on Taro itself should keep using `lune run cli.luau`, or the runner needs a mode that loads `cli.luau` from disk |
| Releases | `lune build --target` cross-builds every platform from one Linux job today. A Rust binary needs a build per platform, such as a CI matrix or cargo-dist |
| Lune upgrades | A version bump in `Cargo.toml`, tied to the crates' API. `runtime.rs` copies about 30 lines of `lune::Runtime`'s setup, which could change between versions |
| `panic = "abort"` | Cannot be used: Luau raises errors as C++ exceptions, which must unwind through Rust frames. The first build aborted in `taro test` |
| Native code generation | mlua turns it on by default, which cost 40 ms of startup, since it compiled the CLI itself. The runner turns it off, and `host.load` turns it on for one program at a time |
| The `lune` crate | Usable as a library, and the first version of this spike used it. It always includes the Roblox library, and it keeps the VM private, so the runner uses `lune-std` directly |
| Windows and macOS | `.github/workflows/runner.yml` builds the runner on Linux, macOS and Windows and runs `scripts/test.sh` through it. A build from an empty cache took 3 min 37 s, 3 min 50 s and 7 min 26 s |
| `taro check` | Unchanged: still runs `luau-analyze`, which mlua does not include |

## What it would open up

- Modules in Rust for what Lune lacks or does differently: `chdir`, standard input on Windows, script arguments.
- A cache of compiled bytecode for `.taro` files, keyed by content.
- Standalone programs, as above, that start faster than `taro file.taro` and need no install.
- One `cargo install`, and Taro as a crate other Rust programs can embed.
