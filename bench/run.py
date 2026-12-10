#!/usr/bin/env python3
"""Compare the performance of Taro and Fennel output, and of the two compilers.

Usage: python3 bench/run.py [--runs N] [--only fib,match] [--functions N]
                            [--no-runtime] [--no-compiler] [--out DIR]

Environment:
  FENNEL  path to the `fennel` launcher (default: `fennel` on PATH). Fennel
          columns are skipped when it is missing.

Generated files go to bench/out/ (ignored by git) unless --out is given. The
script prints Markdown tables on stdout and progress on stderr. It uses only
the Python standard library.
"""

import argparse
import os
import platform
import re
import shutil
import statistics
import subprocess
import sys
import time
from pathlib import Path

BENCH = Path(__file__).resolve().parent
ROOT = BENCH.parent
BENCHMARKS = ["fib", "mandel", "sort", "strings", "hof", "match"]


def log(*parts):
    print(*parts, file=sys.stderr, flush=True)


def run(cmd, cwd=None, check=True):
    result = subprocess.run([str(c) for c in cmd], cwd=cwd, text=True, capture_output=True)
    if check and result.returncode != 0:
        raise RuntimeError(f"{' '.join(map(str, cmd))} failed:\n{result.stderr}{result.stdout}")
    return result


# Annotation stripping ---------------------------------------------------------
# Produces an untyped copy of a Taro benchmark so that the effect of type
# annotations on native code can be measured. It removes `name: Type` and the
# `-> Type` after a parameter vector. It only has to handle the benchmark
# sources, which keep to those two forms.

SYMBOL_CHARS = set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-?!*<>=+/.")


def skip_form(src, i):
    while src[i] == " ":
        i += 1
    if src[i] in "([{":
        depth = 0
        while True:
            if src[i] in "([{":
                depth += 1
            elif src[i] in ")]}":
                depth -= 1
                if depth == 0:
                    return i + 1
            i += 1
    while i < len(src) and src[i] not in " \t\n()[]{}":
        i += 1
    return i


def strip_types(src):
    out = []
    i = 0
    while i < len(src):
        c = src[i]
        if c == ";":
            j = src.find("\n", i)
            j = len(src) if j < 0 else j
            out.append(src[i:j])
            i = j
        elif c == '"':
            j = i + 1
            while src[j] != '"':
                j += 2 if src[j] == "\\" else 1
            out.append(src[i : j + 1])
            i = j + 1
        elif c == ":" and i > 0 and src[i - 1] in SYMBOL_CHARS and src[i + 1 : i + 2] == " ":
            i = skip_form(src, i + 1)
        elif src.startswith("] -> ", i):
            out.append("]")
            i = skip_form(src, i + 4)
        else:
            out.append(c)
            i += 1
    return "".join(out)


# Synthetic source for compiler speed ----------------------------------------
# The same functions in both languages, line for line.

TARO_FUNCTION = """(fn M.f{i} [a: number b: number] -> number
  (var acc 0)
  (for [i 1 b]
    (if (= (% i 3) 0)
        (set acc (+ acc (* a i)))
        (set acc (- acc 1))))
  (each [_ v (ipairs [a b {i}])]
    (when (> v 2) (set acc (+ acc v))))
  (let [t [a b acc]
        info {{:name "f{i}" :size (# t)}}]
    (case t
      [x y z] (+ acc x y z info.size (# (.. info.name "!")))
      _ 0)))
"""

FENNEL_FUNCTION = """(fn M.f{i} [a b]
  (var acc 0)
  (for [i 1 b]
    (if (= (% i 3) 0)
        (set acc (+ acc (* a i)))
        (set acc (- acc 1))))
  (each [_ v (ipairs [a b {i}])]
    (when (> v 2) (set acc (+ acc v))))
  (let [t [a b acc]
        info {{:name "f{i}" :size (length t)}}]
    (case t
      [x y z] (+ acc x y z info.size (length (.. info.name "!")))
      _ 0)))
"""

FOOTER = """(var total 0)
(for [i 1 {n}]
  (set total (+ total ((. M (.. "f" i)) i 5))))
(print (string.format "big({n}) = %d" total))
"""


def synthetic(template, n):
    body = "".join(template.format(i=i) for i in range(1, n + 1))
    return "(local M {})\n" + body + FOOTER.format(n=n)


TARO_DRIVER = """local taro = require("./taro_src/taro")
local source = [{eq}[
{source}]{eq}]
local reps = {reps}
local out = taro.compile(source, "big.taro")
local start = os.clock()
for _ = 1, reps do
	out = taro.compile(source, "big.taro")
end
print(string.format("%.6f", (os.clock() - start) / reps))
"""

FENNEL_DRIVER = """(local fennel (require :fennel))
(local path (. arg 1))
(local reps (tonumber (. arg 2)))
(local source (with-open [f (assert (io.open path))] (f:read "*a")))
(fennel.compile-string source {:filename path})
(local start (os.clock))
(for [_ 1 reps]
  (fennel.compile-string source {:filename path}))
(print (string.format "%.6f" (/ (- (os.clock) start) reps)))
"""


def long_bracket(source):
    eq = ""
    while f"]{eq}]" in source:
        eq += "="
    return eq


# Helpers ----------------------------------------------------------------------


def count_lines(text):
    return text.count("\n") + (0 if text.endswith("\n") or not text else 1)


def timed(cmd, cwd=None):
    start = time.perf_counter()
    result = subprocess.run([str(c) for c in cmd], cwd=cwd, text=True, capture_output=True)
    elapsed = time.perf_counter() - start
    out = result.stdout.strip() if result.returncode == 0 else "ERROR: " + (result.stderr.strip().splitlines() or ["?"])[-1]
    return elapsed, out


def fmt_s(x):
    return "n/a" if x is None else f"{x:.3f}"


def table(header, rows):
    lines = ["| " + " | ".join(header) + " |", "|" + "|".join(" --- " for _ in header) + "|"]
    lines += ["| " + " | ".join(str(c) for c in row) + " |" for row in rows]
    return "\n".join(lines)


def bytecode_size(luau_compile, path):
    if not luau_compile:
        return None
    result = subprocess.run([luau_compile, "--binary", "-O2", str(path)], capture_output=True)
    return len(result.stdout) if result.returncode == 0 else None


# Main -------------------------------------------------------------------------


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--runs", type=int, default=5, help="timed runs per configuration (median is reported)")
    parser.add_argument("--only", help="comma-separated benchmark names")
    parser.add_argument("--functions", type=int, default=2000, help="functions in the synthetic compiler input")
    parser.add_argument("--compile-reps", type=int, default=3, help="in-process compilations per compiler timing")
    parser.add_argument("--no-runtime", action="store_true")
    parser.add_argument("--no-compiler", action="store_true")
    parser.add_argument("--out", type=Path, default=BENCH / "out")
    args = parser.parse_args()

    names = args.only.split(",") if args.only else BENCHMARKS
    out = args.out.resolve()
    if out.exists():
        shutil.rmtree(out)
    out.mkdir(parents=True)

    luau = shutil.which("luau")
    luau_compile = shutil.which("luau-compile")
    lune = shutil.which("lune")
    lua54 = shutil.which("lua5.4")
    luajit = shutil.which("luajit")
    fennel = os.environ.get("FENNEL") or shutil.which("fennel")
    if fennel and not Path(fennel).is_file():
        log(f"FENNEL={fennel} does not exist; skipping Fennel")
        fennel = None
    if not lune or not luau:
        sys.exit("lune and luau are required (see rokit.toml)")
    if not fennel:
        log("Fennel launcher not found (set FENNEL=/path/to/fennel); Fennel columns are skipped")

    fennel_version = run([fennel, "--version"]).stdout.strip() if fennel else "not found"
    taro_rev = run(["git", "-C", ROOT, "rev-parse", "--short", "HEAD"], check=False).stdout.strip() or "?"

    print("## Environment\n")
    cpu = "?"
    try:
        for line in Path("/proc/cpuinfo").read_text().splitlines():
            if line.startswith("model name"):
                cpu = line.split(":", 1)[1].strip()
                break
    except OSError:
        cpu = platform.processor() or "?"
    env_rows = [
        ["CPU", f"{cpu} ({os.cpu_count()} logical CPUs)"],
        ["OS", f"{platform.system()} {platform.release()}"],
        ["Taro", f"git {taro_rev}"],
        ["Fennel", fennel_version],
        ["lune", run([lune, "--version"]).stdout.strip()],
        ["lua5.4", run([lua54, "-v"]).stdout.strip().split("  ")[0] if lua54 else "not found"],
        ["luajit", run([luajit, "-v"]).stdout.strip().split(" -- ")[0] if luajit else "not found"],
    ]
    print(table(["", "Version"], env_rows))
    print()

    def taro_compile(source_path, target_path, *flags):
        target_path.write_text(run([lune, "run", ROOT / "cli.luau", "-c", *flags, source_path], cwd=ROOT).stdout)

    # Compile the benchmarks --------------------------------------------------
    sizes = []
    configs = []  # (label, file-suffix, command prefix)
    configs.append(("Taro / luau", ".luau", [luau, "-O2"]))
    configs.append(("Taro / luau --codegen", ".luau", [luau, "-O2", "--codegen"]))
    configs.append(("Taro untyped / luau --codegen", ".untyped.luau", [luau, "-O2", "--codegen"]))
    if fennel:
        configs.append(("Fennel / luau", ".lua", [luau, "-O2"]))
        configs.append(("Fennel / luau --codegen", ".lua", [luau, "-O2", "--codegen"]))
        if lua54:
            configs.append(("Fennel / lua5.4", ".lua", [lua54]))
        if luajit:
            configs.append(("Fennel / luajit", ".lua", [luajit]))

    for name in names:
        log(f"compiling {name}")
        taro_src = BENCH / "taro" / f"{name}.taro"
        taro_compile(taro_src, out / f"{name}.luau")
        untyped = out / f"{name}.untyped.taro"
        untyped.write_text(strip_types(taro_src.read_text()))
        taro_compile(untyped, out / f"{name}.untyped.luau")
        row = [name]
        t_text = (out / f"{name}.luau").read_text()
        row += [count_lines(t_text), len(t_text.encode()), bytecode_size(luau_compile, out / f"{name}.luau")]
        if fennel:
            fnl_src = BENCH / "fennel" / f"{name}.fnl"
            (out / f"{name}.lua").write_text(run([fennel, "--compile", fnl_src]).stdout)
            f_text = (out / f"{name}.lua").read_text()
            row += [count_lines(f_text), len(f_text.encode()), bytecode_size(luau_compile, out / f"{name}.lua")]
        else:
            row += ["n/a"] * 3
        sizes.append(row)

    # Runtime ---------------------------------------------------------------------
    if not args.no_runtime:
        times = {(n, c[0]): [] for n in names for c in configs}
        outputs = {}
        for r in range(args.runs):
            log(f"runtime pass {r + 1}/{args.runs}")
            # Round-robin over configurations so that drift in machine load
            # affects all of them alike.
            for name in names:
                for label, suffix, prefix in configs:
                    elapsed, output = timed([*prefix, out / f"{name}{suffix}"], cwd=out)
                    times[(name, label)].append(elapsed)
                    outputs.setdefault((name, label), output)

        print(f"## Runtime (median wall time of {args.runs} runs, seconds)\n")
        header = ["Benchmark"] + [c[0] for c in configs] + ["Same output"]
        rows = []
        mismatches = []
        for name in names:
            expected = outputs[(name, configs[0][0])]
            same = all(outputs[(name, c[0])] == expected for c in configs)
            if not same:
                mismatches += [f"{name} / {c[0]}: {outputs[(name, c[0])]}" for c in configs]
            rows.append([name] + [fmt_s(statistics.median(times[(name, c[0])])) for c in configs]
                        + ["yes" if same else "**NO**"])
        print(table(header, rows))
        print()
        print("Spread (max/min over runs) per cell: " + ", ".join(
            f"{name} {max(max(times[(name, c[0])]) / min(times[(name, c[0])]) for c in configs):.2f}x"
            for name in names) + " (worst configuration per benchmark)")
        print()
        print("Outputs: " + "; ".join(outputs[(name, configs[0][0])] for name in names))
        print()
        if mismatches:
            print("Mismatched outputs:\n\n" + "\n".join("- " + m for m in mismatches) + "\n")

    print("## Generated code size\n")
    print(table(["Benchmark", "Taro lines", "Taro bytes", "Taro bytecode", "Fennel lines", "Fennel bytes",
                 "Fennel bytecode"], sizes))
    print()
    print("Bytecode is `luau-compile --binary -O2` of each output. Taro indents with tabs, Fennel with two spaces.\n")

    # Compiler speed --------------------------------------------------------------
    if args.no_compiler:
        return
    log("compiler speed")
    n = args.functions
    big_taro = synthetic(TARO_FUNCTION, n)
    big_fnl = synthetic(FENNEL_FUNCTION, n)
    (out / "big.taro").write_text(big_taro)
    (out / "big.fnl").write_text(big_fnl)
    shutil.copytree(ROOT / "src", out / "taro_src")
    (out / "taro_driver.luau").write_text(
        TARO_DRIVER.format(eq=long_bracket(big_taro), source=big_taro, reps=args.compile_reps))
    (out / "fennel_driver.fnl").write_text(FENNEL_DRIVER)

    taro_lines = count_lines(big_taro)
    fnl_lines = count_lines(big_fnl)
    rows = []

    def per_kloc(seconds, lines):
        return f"{seconds * 1000 / lines * 1000:.1f}"

    def add_inprocess(label, cmd, lines):
        samples = []
        for _ in range(3):
            result = run(cmd, cwd=out)
            samples.append(float(result.stdout.strip().splitlines()[-1]))
        s = statistics.median(samples)
        rows.append([label, lines, fmt_s(s), per_kloc(s, lines)])

    add_inprocess("Taro compiler on luau -O2", [luau, "-O2", "taro_driver.luau"], taro_lines)
    add_inprocess("Taro compiler on luau -O2 --codegen", [luau, "-O2", "--codegen", "taro_driver.luau"], taro_lines)
    add_inprocess("Taro compiler on lune", [lune, "run", "taro_driver.luau"], taro_lines)
    if fennel:
        if lua54:
            add_inprocess("Fennel compiler on lua5.4", [lua54, fennel, "fennel_driver.fnl", "big.fnl",
                                                         args.compile_reps], fnl_lines)
        if luajit:
            add_inprocess("Fennel compiler on luajit", [luajit, fennel, "fennel_driver.fnl", "big.fnl",
                                                         args.compile_reps], fnl_lines)

    # Whole command, including process start and loading the compiler.
    cli_rows = []
    taro_cli = [lune, "run", ROOT / "cli.luau", "-c", out / "big.taro"]
    samples = [timed(taro_cli, cwd=ROOT)[0] for _ in range(3)]
    cli_rows.append(["`lune run cli.luau -c big.taro`", fmt_s(statistics.median(samples))])
    taro_compile(out / "big.taro", out / "big.luau")
    big_out = [["Taro", taro_lines, count_lines((out / "big.luau").read_text())]]
    checks = [timed([luau, "-O2", out / "big.luau"])[1]]
    if fennel:
        fennel_cli = [fennel, "--compile", out / "big.fnl"]
        samples = [timed(fennel_cli)[0] for _ in range(3)]
        cli_rows.append(["`fennel --compile big.fnl` (lua5.4)", fmt_s(statistics.median(samples))])
        (out / "big.lua").write_text(run(fennel_cli).stdout)
        big_out.append(["Fennel", fnl_lines, count_lines((out / "big.lua").read_text())])
        checks.append(timed([lua54 or luau, out / "big.lua"])[1])

    print(f"## Compiler speed ({n} synthetic functions)\n")
    print(table(["Compiler", "Source lines", "Seconds per compile", "ms per 1000 lines"], rows))
    print()
    print(f"In-process `os.clock()` time per compilation, median of 3 processes, each averaging "
          f"{args.compile_reps} compilations after one warm-up.\n")
    print(table(["Command (process wall time, median of 3)", "Seconds"], cli_rows))
    print()
    print(table(["Language", "Source lines", "Output lines"], big_out))
    print()
    print("Running the compiled synthetic module: " + "; ".join(checks)
          + (" (same)" if len(set(checks)) == 1 else " (**DIFFERENT**)"))


if __name__ == "__main__":
    main()
