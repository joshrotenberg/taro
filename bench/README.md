# Taro vs Fennel benchmarks

A small comparison, written out of curiosity. It measures how fast the code each compiler generates runs, how fast each compiler is, and how large the output is. It is not a claim that either language is faster in general.

```sh
FENNEL=/path/to/fennel python3 bench/run.py            # everything, about 7 minutes
python3 bench/run.py --runs 3 --only fib,match --no-compiler
```

`run.py` needs only the [Python](https://www.python.org) standard library, plus [`lune`](https://github.com/lune-org/lune), [`luau`](https://luau.org) and `luau-compile` (see `rokit.toml`), and uses [`lua5.4`](https://www.lua.org) and [`luajit`](https://luajit.org) when they are on `PATH`. `FENNEL` names the [`fennel`](https://fennel-lang.org) launcher (default: `fennel` on `PATH`). Without it the Fennel columns are skipped. Generated files go to `bench/out/`, which git ignores. Results are printed as Markdown on stdout.

## Method

**Benchmarks.** Each one is in `taro/` and `fennel/`, with the same algorithm, written the way each language's documentation writes it. They differ only in what the languages differ in: Taro has type annotations and camelCase names, Fennel has kebab-case names and `length` instead of `#`.

| Benchmark | What it exercises |
| --- | --- |
| `fib` | `fib(35)`, naive recursion: calls and arithmetic |
| `mandel` | 1000x1000 grid, 100 iterations: float math in nested loops and a `while` |
| `sort` | Two 1,000,000-element Park-Miller arrays, `table.sort` with the default order and with a comparator closure |
| `strings` | 150,000 lines built with `..`, `tostring`, `string.format`, then `table.concat` and a `gmatch` scan |
| `hof` | `map`/`filter`/`reduce` over 10,000 numbers, 1000 rounds, with three fresh closures per round |
| `match` | `case` over 10,000 values, 1000 rounds: tagged tables `{:kind :circle : r}`, `[x y]` pairs, a `where` guard |

**Configurations.** Taro output is compiled with `lune run cli.luau` and run with `luau -O2`, both interpreted and with `--codegen`. An untyped copy of each Taro benchmark, made by `run.py` by removing every annotation, shows what the annotations do for native code. Fennel output (`fennel --compile`) runs on the same `luau` builds, on `lua5.4` and on `luajit`. Every program prints its result, and `run.py` checks that all configurations print the same thing.

**Timing.** Wall time of the whole process, including startup (a few milliseconds), median of 5 runs. The runs go round-robin over all configurations so that changes in machine load hit all of them alike.

**Compiler speed.** `run.py` generates 2000 functions with loops, `if`, `each`, `let`, table literals, string concatenation and a `case`, in both languages, line for line (26,005 lines each). A driver loads each compiler once and times `taro.compile` / `fennel.compile-string` in-process with `os.clock()`: one warm-up, then the mean of 3 compilations, median of 3 processes. The Taro compiler runs on the plain `luau` CLI (the source is embedded in the driver, since the CLI has no file API), on `luau --codegen` and on Lune. The Fennel compiler runs on `lua5.4` and `luajit`. It does not run on Luau, which has no `package` library. Both compiled modules are run to check they compute the same total.

## Environment

| | Version |
| --- | --- |
| CPU | Intel(R) Xeon(R) Processor @ 2.30GHz, 4 logical CPUs (a cloud VM) |
| OS | Linux 6.18.44 |
| Taro | git b492164 |
| Fennel | 1.6.1 (release tag, the latest release), built from source, launcher on PUC Lua 5.4 |
| luau, luau-compile | 0.749 |
| lune | 0.10.4 |
| lua5.4 | 5.4.6 |
| luajit | 2.1.1703358377 |

## Results

### Runtime (median wall time of 5 runs, seconds)

| Benchmark | Taro / luau | Taro / luau --codegen | Taro untyped / luau --codegen | Fennel / luau | Fennel / luau --codegen | Fennel / lua5.4 | Fennel / luajit |
| --- | --- | --- | --- | --- | --- | --- | --- |
| fib | 0.462 | 0.306 | 0.322 | 0.460 | 0.293 | 0.455 | 0.080 |
| mandel | 0.687 | 0.197 | 0.190 | 0.738 | 0.191 | 0.902 | 0.082 |
| sort | 0.677 | 0.660 | 0.665 | 0.685 | 0.703 | 0.968 | 0.767 |
| strings | 0.530 | 0.456 | 0.499 | 0.474 | 0.542 | 0.625 | 0.532 |
| hof | 0.587 | 0.382 | 0.381 | 0.603 | 0.402 | 1.163 | 0.212 |
| match | 0.493 | 0.257 | 0.256 | 1.673 | 1.137 | 1.712 | 0.166 |

Every configuration printed the same result. The ratio between the slowest and fastest of the 5 runs reached 1.2x to 1.7x for the worst cell of each benchmark. Treat differences below about 15% as noise. For example, Taro's and Fennel's `mandel` compile to the same Luau bytecode, give or take one `JUMP`, yet their interpreted medians differ by 7%.

### Generated code size

| Benchmark | Taro lines | Taro bytes | Taro bytecode | Fennel lines | Fennel bytes | Fennel bytecode |
| --- | --- | --- | --- | --- | --- | --- |
| fib | 5 | 176 | 298 | 8 | 164 | 287 |
| mandel | 32 | 717 | 436 | 30 | 753 | 434 |
| sort | 27 | 665 | 938 | 27 | 582 | 921 |
| strings | 18 | 484 | 575 | 17 | 453 | 557 |
| hof | 45 | 1126 | 1153 | 50 | 974 | 1140 |
| match | 54 | 1446 | 1398 | 70 | 1933 | 1885 |

Bytecode is the size of `luau-compile --binary -O2` of each output. Taro indents with tabs and Fennel with two spaces. Taro's bytes include type annotations and the `--!strict` line.

### Compiler speed (26,005 source lines)

| Compiler | Seconds per compile | ms per 1000 lines |
| --- | --- | --- |
| Taro compiler on luau -O2 | 0.761 | 29.3 |
| Taro compiler on luau -O2 --codegen | 0.682 | 26.2 |
| Taro compiler on lune | 0.859 | 33.0 |
| Fennel compiler on lua5.4 | 6.820 | 262.2 |
| Fennel compiler on luajit | 3.411 | 131.2 |

| Whole command, process wall time | Seconds |
| --- | --- |
| `lune run cli.luau -c big.taro` | 0.955 |
| `fennel --compile big.fnl` (lua5.4) | 5.839 |

The output is 50,007 lines for Taro and 54,006 for Fennel. Both compilers are slightly superlinear: per 1000 lines on `luau -O2`, Taro took 20 ms on a 1305-line input (`--functions 100`), 23 ms at 5205 lines and 29 ms at 26,005 lines. Fennel on LuaJIT took 78, 106 and 131 ms.

## Interpretation

- **Most of the time, the two languages produce the same program.** For `fib`, `mandel`, `sort`, `strings` and `hof`, the Luau that Taro emits and the Lua that Fennel emits differ only in annotations, parentheses and layout, and their bytecode is almost identical. The timings agree within noise. Neither front end adds a runtime cost to plain loops, calls and closures.
- **Pattern matching is the exception: Taro is about 3.4x faster on Luau** (0.49 s against 1.67 s interpreted, 0.26 s against 1.14 s native). Most of the gap is one call: Fennel writes the table test as `_G.type(s) == "table"`, so that a local named `type` cannot shadow it. On Luau, `_G.type` is a table lookup plus an ordinary call, while a bare global `type` compiles to a fast builtin call. With `_G.type` replaced by `type` by hand, Fennel's `match` runs in 0.72 s interpreted and 0.32 s native. Taro is still about 1.5x faster interpreted, because consecutive clauses share their leading tests and only the pattern names a body uses are bound, which also makes its output smaller. `_G.type` costs much less on LuaJIT, which runs the same Lua in 0.17 s.
- **Type annotations made no measurable difference** under `luau --codegen`. The untyped Taro runs are within noise of the typed ones, and of Fennel's untyped output. These benchmarks use mostly numbers whose tags native code checks cheaply. Annotations may matter more for vector math or with table-shape types. The `--native` flag (`--!native`) also made no difference here, because `luau --codegen` compiles every function natively anyway. It matters in hosts such as [Roblox](https://create.roblox.com).
- **Native Luau helps loops and calls, not library code.** `--codegen` gives 3.5x on `mandel`, about 1.9x on `match` and 1.5x on `hof` and `fib`, but little or nothing on `sort` and `strings`, which spend their time in `table.sort` and the string library. On those two, LuaJIT is no faster than Luau either.
- **LuaJIT is in a different league on the CPU-bound loops**: 1.5–4x faster than native Luau and 3–8x faster than interpreted Luau on `fib`, `mandel`, `hof` and `match`. It is shown only for reference, since Taro targets Luau.
- **The Taro compiler is several times faster than Fennel's** on this input: 26–33 ms per 1000 lines, against 131–262 ms. Comparing the fastest host for each, Taro on `luau --codegen` against Fennel on LuaJIT, the gap is 5x. Part of the gap is in the hosts, since Luau's interpreter is faster than PUC Lua 5.4. Part is in the work done: Fennel expands its macros (including `case`) in a full compile-time Lua environment, and its compiler does more scope and name bookkeeping. Running the Taro compiler with `--codegen` saves another 10%.

### Caveats

- One 4-CPU virtual machine, wall time including process startup, 5 runs. The differences that are clearly real are the ones much larger than the spread: `match` on Luau, the interpreter against native code against LuaJIT, and compiler speed.
- The benchmarks are small and synthetic. Real programs spend more time in library calls, allocation and I/O.
- The idioms were chosen to be equivalent. A Fennel programmer targeting Luau could avoid `case` on hot paths, and either language could be tuned further.
- The synthetic input for compiler speed has a fixed mix of forms, and it doesn't use macros. Real code may favour one compiler more than the other.
- Fennel was benchmarked at the 1.6.1 release, and Taro at the commit above.
