"""End-to-end checks against the Luau analyzer and native backend."""

from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent


def run(*args, check=True):
    return subprocess.run(args, cwd=ROOT, text=True, capture_output=True, check=check)


class CodegenTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir=ROOT)
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)

    def compile(self, program, *flags):
        source = self.directory / "case.taro"
        target = self.directory / "case.luau"
        source.write_text(program)
        target.write_text(run("lune", "run", "cli.luau", *flags, source).stdout)
        return target

    def test_native_targets(self):
        for directive, flag, attribute in [
            ("", [], "@native "),
            ("(native)\n", [], ""),
            ("", ["--native"], ""),
        ]:
            with self.subTest(directive=directive, flag=flag, attribute=attribute):
                target = self.compile(
                    directive + f"(fn {attribute}square [n: number] -> number "
                    "(let [x: number n] (* x x)))\n"
                    "(print (square 6))",
                    *flag,
                )
                code = target.read_text()
                self.assertTrue(code.startswith("--!strict\n"))
                self.assertEqual("--!native" in code.splitlines(), bool(directive or flag))
                self.assertEqual("@native local function square" in code, bool(attribute))
                self.assertNotIn("function()", code)
                run("luau-analyze", target)
                self.assertEqual(run("luau", "--codegen", target).stdout, "36\n")
                assembly = run("luau-compile", "--codegenasm", "-t1", target).stdout
                square = assembly.split("; function square(", 1)[1].split("; function ", 1)[0]
                # arm64 and x64 floating-point multiplication mnemonics.
                self.assertRegex(square, r"(?m)^\s+(?:fmul|v?mulsd)\s")

    def test_strict_types(self):
        target = self.compile("""
            (type-alias Box<T> {:value T})
            (fn unbox<T> [box: (of Box T)] -> T box.value)
            (fn apply [f: (-> [number] number) x: number] -> number (f x))
            (fn fallback [n: number?] -> number (if (= n nil) 0 n))
            (local label: (| string number) "ok")
            (let [nums: [number] [(unbox {:value 42})]]
              (print label (apply fallback (. nums 1))))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["ok", "42"])

    def test_type_errors(self):
        for program in [
            '(local x: number "wrong") x',
            '(fn f [] -> number "wrong") (f)',
            '(fn square [x: number] -> number (* x x)) (square "wrong")',
        ]:
            with self.subTest(program=program):
                target = self.compile(program)
                result = run("luau-analyze", target, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("TypeError", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
