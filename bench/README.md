# Taro vs Fennel benchmarks

A small comparison, written out of curiosity. It measures how fast the code each compiler generates runs, how fast each compiler is, and how large the output is. It is not a claim that either language is faster in general.

```sh
FENNEL=/path/to/fennel python3 bench/run.py            # everything, about 7 minutes
python3 bench/run.py --runs 3 --only fib,match --no-compiler
```

`run.py` needs only the Python standard library, plus `lune`, `luau` and `luau-compile` (see `rokit.toml`), and uses `lua5.4` and `luajit` when they are on `PATH`. `FENNEL` names the `fennel` launcher (default: `fennel` on `PATH`). Without it the Fennel columns are skipped. Generated files go to `bench/out/`, which git ignores. Results are printed as Markdown on stdout.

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
| CPU | Intel(R) Xeon(R) Processor @ 2.10GHz, 4 logical CPUs (a cloud VM) |
| OS | Linux 6.18.44 |
| Taro | git 4d6c245 |
| Fennel | 1.6.1 (release tag), built from source, launcher on PUC Lua 5.4 |
| luau, luau-compile | 0.749 |
| lune | 0.10.4 |
| lua5.4 | 5.4.6 |
| luajit | 2.1.1703358377 |

## Results

### Runtime (median wall time of 5 runs, seconds)

| Benchmark | Taro / luau | Taro / luau --codegen | Taro untyped / luau --codegen | Fennel / luau | Fennel / luau --codegen | Fennel / lua5.4 | Fennel / luajit |
| --- | --- | --- | --- | --- | --- | --- | --- |
| fib | 0.692 | 0.502 | 0.479 | 0.693 | 0.493 | 0.722 | 0.131 |
| mandel | 1.273 | 0.343 | 0.292 | 1.096 | 0.296 | 1.517 | 0.136 |
| sort | 1.122 | 1.090 | 1.096 | 1.115 | 1.083 | 1.590 | 1.371 |
| strings | 0.986 | 1.044 | 1.018 | 1.108 | 0.981 | 1.216 | 0.882 |
| hof | 0.997 | 0.568 | 0.585 | 1.144 | 0.619 | 2.205 | 0.335 |
| match | 1.035 | 0.567 | 0.530 | 2.823 | 1.992 | 2.972 | 0.232 |

Every configuration printed the same result. The machine was noisy: the ratio between the slowest and fastest of the 5 runs reached 1.3x to 2.6x for the worst cell of each benchmark. Treat differences below about 15% as noise. For example, Taro's and Fennel's `mandel` compile to the same Luau bytecode, give or take one `JUMP`, yet their interpreted medians differ by 16%.

### Generated code size

| Benchmark | Taro lines | Taro bytes | Taro bytecode | Fennel lines | Fennel bytes | Fennel bytecode |
| --- | --- | --- | --- | --- | --- | --- |
| fib | 5 | 176 | 298 | 8 | 164 | 287 |
| mandel | 32 | 717 | 436 | 30 | 753 | 434 |
| sort | 27 | 665 | 938 | 27 | 582 | 921 |
| strings | 18 | 484 | 575 | 17 | 453 | 557 |
| hof | 45 | 1126 | 1153 | 50 | 974 | 1140 |
| match | 49 | 1596 | 1696 | 70 | 1933 | 1885 |

Bytecode is the size of `luau-compile --binary -O2` of each output. Taro indents with tabs and Fennel with two spaces. Taro's bytes include type annotations and the `--!strict` line.

### Compiler speed (26,005 source lines)

| Compiler | Seconds per compile | ms per 1000 lines |
| --- | --- | --- |
| Taro compiler on luau -O2 | 1.292 | 49.7 |
| Taro compiler on luau -O2 --codegen | 0.907 | 34.9 |
| Taro compiler on lune | 1.462 | 56.2 |
| Fennel compiler on lua5.4 | 10.909 | 419.5 |
| Fennel compiler on luajit | 5.165 | 198.6 |

| Whole command, process wall time | Seconds |
| --- | --- |
| `lune run cli.luau big.taro` | 1.678 |
| `fennel --compile big.fnl` (lua5.4) | 9.498 |

The output is 50,007 lines for Taro and 54,006 for Fennel. Both compilers are slightly superlinear: per 1000 lines, Taro took about 29 ms on a 1300-line input, 36 ms at 5200 lines and 50 ms at 26,000 lines. Fennel on LuaJIT took 168, 189 and 199 ms. Removing the `case` form from each function cut Fennel's time by about a third, and Taro's hardly at all.

## Interpretation

- **Most of the time, the two languages produce the same program.** For `fib`, `mandel`, `sort`, `strings` and `hof`, the Luau that Taro emits and the Lua that Fennel emits differ only in annotations, parentheses and layout, and their bytecode is almost identical. The timings agree within noise. Neither front end adds a runtime cost to plain loops, calls and closures.
- **Pattern matching is the exception: Taro is about 2.7x faster on Luau** (1.04 s against 2.82 s interpreted, 0.57 s against 1.99 s native). Both compile `case` to a similar `if`/`elseif` chain, but Fennel writes the table test as `_G.type(s) == "table"`, so that a local named `type` cannot shadow it. On Luau, `_G.type` is a table lookup plus an ordinary call, while a bare global `type` compiles to a fast builtin call. With `_G.type` replaced by `type` by hand, Fennel's `match` runs in about 1.2 s interpreted, the same as Taro. This costs much less on LuaJIT, which runs the same Lua in 0.23 s.
- **Type annotations made no measurable difference** under `luau --codegen`. The untyped Taro runs are within noise of the typed ones, and of Fennel's untyped output. These benchmarks use mostly numbers whose tags native code checks cheaply. Annotations may matter more for vector math or with table-shape types. The `--native` flag (`--!native`) also made no difference here, because `luau --codegen` compiles every function natively anyway. It matters in hosts such as Roblox.
- **Native Luau helps loops and calls, not library code.** `--codegen` gives 3.5–4x on `mandel` and about 1.8x on `hof` and `match`, but nothing on `sort` and `strings`, which spend their time in `table.sort` and the string library. On those two, LuaJIT is no faster than Luau either.
- **LuaJIT is in a different league on the CPU-bound loops**: 2–4x faster than native Luau and 4–9x faster than interpreted Luau on `fib`, `mandel`, `hof` and `match`. It is shown only for reference, since Taro targets Luau.
- **The Taro compiler is several times faster than Fennel's** on this input: 35–50 ms per 1000 lines, against 200–420 ms. Comparing the fastest host for each, Taro on `luau --codegen` against Fennel on LuaJIT, the gap is 5.7x. Part of the gap is in the hosts, since Luau's interpreter is faster than PUC Lua 5.4. Part is in the work done: Fennel expands its macros (including `case`) in a full compile-time Lua environment, and its compiler does more scope and name bookkeeping. Running the Taro compiler with `--codegen` saves another 30%.

### Caveats

- One noisy 4-CPU virtual machine, wall time including process startup, 5 runs. The differences that are clearly real are the ones much larger than the spread: `match` on Luau, the interpreter against native code against LuaJIT, and compiler speed.
- The benchmarks are small and synthetic. Real programs spend more time in library calls, allocation and I/O.
- The idioms were chosen to be equivalent. A Fennel programmer targeting Luau could avoid `case` on hot paths, and either language could be tuned further.
- The synthetic input for compiler speed has a fixed mix of forms, and it doesn't use macros. Real code may favour one compiler more than the other.
- Fennel was benchmarked at the 1.6.1 release, and Taro at the commit above.
