"""Checks of how the taro command runs a program and ends, and of what it writes and reports."""

from pathlib import Path
import functools
import http.server
import os
import json
import socket
import shutil
import stat
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.error
import urllib.request


ROOT = Path(__file__).resolve().parent.parent
CLI = str(ROOT / "cli.luau")

# Prints "end of file", then what two pending threads print. A form that ends a program can follow.
PENDING = """(local t (require :@lune/task))
(var woke false)
(t.delay 0.05 (fn [] (while (not woke) (t.wait 0.01)) (print "later")))
(t.spawn (fn [] (t.wait 0.05) (print "spawned, woke") (set woke true)))
(print "end of file")
"""
PRINTED = ["end of file", "spawned, woke", "later"]
# Pending for longer than the timeout of a run, so a program that waits for it fails its test.
FOREVER = """(local t (require :@lune/task))
(t.delay 600 (fn [] (print "too late")))
"""


class CliTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        # Resolved, so that Windows gives the long form of the path, not RUNNER~1.
        self.directory = Path(temp.name).resolve()

    def write(self, name, source):
        (self.directory / name).write_bytes(source.encode())
        return name

    def lune(self, *args, input=None):
        return subprocess.run(["lune", "run", *args], cwd=self.directory, text=True,
                              capture_output=True, input=input, timeout=120)

    def taro(self, *args, input=None):
        return self.lune(CLI, *args, input=input)

    def run_mode(self, mode, program):
        """Runs a program in one of the ways that taro runs one."""
        if mode == "file":
            return self.taro(self.write("main.taro", program))
        if mode == "-e":
            return self.taro("-e", program)
        if mode == "standard input":
            return self.taro("-", input=program)
        self.write("tasks.taro", f'; tasks.taro\n(task :go "Go"\n{program}\nnil)\n')
        return self.taro("task", "--quiet", "go")

    def modes(self, program):
        """Runs a program in each way that taro runs one."""
        for mode in ["file", "-e", "standard input", "task"]:
            yield mode, self.run_mode(mode, program)

    def test_pending_work_runs(self):
        for mode, result in self.modes(PENDING):
            with self.subTest(mode=mode):
                self.assertEqual(result.stdout.splitlines(), PRINTED)
                self.assertEqual(result.stderr, "")
                self.assertEqual(result.returncode, 0)

    def test_value_is_printed_when_the_code_has_run(self):
        program = '(local t (require :@lune/task))\n(t.delay 0.05 (fn [] (print "later")))\n[1 2]'
        result = self.taro("-o", "-e", program)
        self.assertEqual(result.stdout.splitlines(), ["1", "2", "later"])
        self.assertEqual(result.returncode, 0)

    SOURCE = "(print 1)\n"

    def refused(self, source, out, why):
        """Each command that writes one file refuses `out`, and leaves the directory as it was."""
        before = {path.name: path.read_bytes() for path in self.directory.iterdir()}
        for command in [["build"], ["-c"]]:
            with self.subTest(command=command, out=out):
                result = self.taro(*command, source, "-o", out)
                self.assertEqual(result.returncode, 1)
                self.assertRegex(result.stderr, why)
                self.assertEqual({path.name: path.read_bytes() for path in self.directory.iterdir()}, before)

    def test_the_input_is_not_replaced(self):
        # A script needs no extension.
        self.write("script", self.SOURCE)
        spellings = ["script", "./script", str(self.directory / "script")]
        if (self.directory / "SCRIPT").exists():
            spellings.append("SCRIPT")
        try:
            os.symlink("script", self.directory / "link.luau")
            spellings.append("link.luau")
        except OSError:
            pass  # Windows allows links only to some users.
        for out in spellings:
            self.refused("script", out, "the output is the input file")
        self.write("keep.taro", self.SOURCE)
        for out in ["keep.taro", "./keep.taro", str(self.directory / "keep.taro")]:
            self.refused("keep.taro", out, "the output is the input file")

    def test_taro_source_is_not_written(self):
        self.write("keep.taro", self.SOURCE)
        self.write("other.taro", "(print 2)\n")
        for out in ["other.taro", "new.taro", "new.TARO"]:
            self.refused("keep.taro", out, "ends in .taro")

    def test_another_output_is_written(self):
        self.write("keep.taro", self.SOURCE)
        for command in [["build"], ["-c"], ["build"]]:
            self.assertEqual(self.taro(*command, "keep.taro", "-o", "keep.luau").returncode, 0)
        self.assertEqual(self.lune("keep").stdout, "1\n")

    def test_a_name_that_windows_shortens_is_refused(self):
        self.write("input.taro", self.SOURCE)
        self.write("other.taro", "(print 2)\n")
        for out in ["other.taro.", "other.TARO. ."]:
            self.refused("input.taro", out, "would be Taro source")

    def test_a_directory_builds_into_a_name_that_ends_in_taro(self):
        (self.directory / "src").mkdir()
        self.write("src/main.taro", self.SOURCE)
        for out in [".taro", "built.taro"]:
            with self.subTest(out=out):
                result = self.taro("build", "src", "-o", out)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((self.directory / out / "main.luau").is_file())

    def test_a_copy_with_other_times_is_replaced(self):
        # The same text, with times that differ by less than a millisecond.
        self.write("input.taro", self.SOURCE)
        self.write("out.luau", self.SOURCE)
        for name, nanoseconds in [("input.taro", 100_000), ("out.luau", 900_000)]:
            stamp = 1_600_000_000_000_000_000 + nanoseconds
            os.utime(self.directory / name, ns=(stamp, stamp))
        if (self.directory / "input.taro").stat().st_mtime_ns == (self.directory / "out.luau").stat().st_mtime_ns:
            self.skipTest("the file system does not keep times this precisely")
        result = self.taro("build", "input.taro", "-o", "out.luau")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotEqual((self.directory / "out.luau").read_text(), self.SOURCE)

    def check(self, *args, input=None):
        result = self.taro("check", "--json", *args, input=input)
        return result.returncode, json.loads(result.stdout)

    def test_a_missing_path_leaves_every_given_file_unchecked(self):
        (self.directory / "src").mkdir()
        self.write("src/a.taro", "(print 1)\n")
        self.write("e.taro", "(print (+ 1 :a))\n")
        failure = "nothing.taro: no such file or directory"
        self.assertEqual(self.check("e.taro", "nothing.taro"), (1, {
            "diagnostics": [], "unchecked": ["e.taro", "nothing.taro"], "failure": failure}))
        self.assertEqual(self.check("nothing.taro", "src", "src/a.taro", "./e.taro"), (1, {
            "diagnostics": [], "unchecked": ["nothing.taro", "src/a.taro", "e.taro"], "failure": failure}))
        texts = json.dumps({"new.taro": "1\n"})
        self.assertEqual(self.check("--unsaved", "new.taro", "nothing.taro", input=texts), (1, {
            "diagnostics": [], "unchecked": ["new.taro", "nothing.taro"], "failure": failure}))
        # The text is as it was.
        result = self.taro("check", "e.taro", "nothing.taro")
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, "", failure + "\n"))

    def test_a_path_that_cannot_be_listed_keeps_the_first_failure(self):
        self.write("file", "")
        self.assertEqual(self.check("nothing.taro", "file/below.taro"), (1, {
            "diagnostics": [], "unchecked": ["nothing.taro", "file/below.taro"],
            "failure": "nothing.taro: no such file or directory"}))

    def test_a_path_below_a_file_is_a_path_that_does_not_exist(self):
        self.write("file", "")
        self.write("e.taro", "1\n")
        failure = "file/below.taro: no such file or directory"
        self.assertEqual(self.check("e.taro", "file/below.taro"), (1, {
            "diagnostics": [], "unchecked": ["e.taro", "file/below.taro"], "failure": failure}))
        self.assertEqual(self.check("file/below.taro"), (1, {
            "diagnostics": [], "unchecked": ["file/below.taro"], "failure": failure}))
        for command in ["check", "fmt"]:
            with self.subTest(command=command):
                result = self.taro(command, "file/below.taro")
                self.assertEqual((result.returncode, result.stdout, result.stderr), (1, "", failure + "\n"))

    def test_other_checks_that_end_early(self):
        self.write("e.taro", "1\n")
        code, report = self.check("--unsaved", "e.taro", input="[")
        self.assertEqual((code, report["unchecked"]), (2, ["e.taro"]))
        # No file was given that could be checked.
        (self.directory / "empty").mkdir()
        self.assertEqual(self.check("empty"), (1, {
            "diagnostics": [], "unchecked": [], "failure": "empty: no .taro files to check"}))

    def put(self, name, text):
        (self.directory / name).parent.mkdir(parents=True, exist_ok=True)
        self.write(name, text)

    def bytes_of(self, *names):
        return [(self.directory / name).read_bytes() for name in names]

    def layout(self, root, files, links):
        """Writes `files` and then makes `links`, each (kind, target, path), all below `root`."""
        for name, text in files.items():
            self.put(f"{root}/{name}", text)
        for kind, target, name in links:
            target, path = self.directory / root / target, self.directory / root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            try:
                if kind == "hard":
                    os.link(target, path)
                else:
                    # A relative target with the separators of the system, which Windows needs.
                    os.symlink(os.path.relpath(target, path.parent), path, target_is_directory=target.is_dir())
            except OSError as problem:
                self.skipTest(f"the system refuses to make a link: {problem}")
            # Windows makes a link whose target it cannot follow without an error.
            self.assertTrue(os.path.samefile(path, target), f"{name} does not lead to its target")

    def tree(self, root):
        found = {}
        for directory, _, names in os.walk(self.directory / root):
            for name in names:
                path = Path(directory) / name
                found[path.relative_to(self.directory / root).as_posix()] = path.read_bytes() if path.is_file() else None
        return found

    def test_build_refuses_to_change_a_file_of_the_source(self):
        five, six, kept = "(print 5)\n", "(print 6)\n", "return 2\n"
        written = '// Written by taro build. It is replaced or removed on the next build.\n{"aliases": {}}\n'
        # The files, the links, the directory to build and the output, the planned path and the source.
        cases = {
            "an output file to its source": ({"src/a.taro": five}, [("soft", "src/a.taro", "dist/a.luau")],
                "src", "dist", "dist/a.luau", "src/a.taro"),
            "an output file to another source": ({"src/a.taro": five, "src/b.taro": six}, [("soft", "src/b.taro", "dist/a.luau")],
                "src", "dist", "dist/a.luau", "src/b.taro"),
            "a hard link": ({"src/a.taro": five}, [("hard", "src/a.taro", "dist/a.luau")],
                "src", "dist", "dist/a.luau", "src/a.taro"),
            "an output file to a hidden file": ({"src/a.taro": five, "src/.keep/a.luau": kept}, [("soft", "src/.keep/a.luau", "dist/a.luau")],
                "src", "dist", "dist/a.luau", "src/.keep/a.luau"),
            "the output to a directory of the source": ({"src/main.taro": five, "src/sub/main.luau": kept}, [("soft", "src/sub", "alias")],
                "src", "alias", "alias/main.luau", "src/sub/main.luau"),
            "the output to a hidden directory": ({"src/main.taro": five, "src/.private/main.luau": kept}, [("soft", "src/.private", "dist")],
                "src", "dist", "dist/main.luau", "src/.private/main.luau"),
            "a directory of the output": ({"src/sub/main.taro": five, "src/other/main.luau": kept}, [("soft", "src/other", "dist/sub")],
                "src", "dist", "dist/sub/main.luau", "src/other/main.luau"),
            "a file to remove": ({"src/sub/main.taro": five, "src/old/.luaurc": written}, [("soft", "src/old", "dist/sub")],
                "src", "dist", "dist/sub/.luaurc", "src/old/.luaurc"),
            "a source file to an output": ({"dist/c.luau": "(print 3)\n"}, [("soft", "dist/c.luau", "src/c.taro")],
                "src", "dist", "dist/c.luau", "src/c.taro"),
            "a source file to another output": ({"src/main.taro": five, "dist/main.luau": kept}, [("soft", "dist/main.luau", "src/helper.luau")],
                "src", "dist", "dist/main.luau", "src/helper.luau"),
            "a source directory to one of the output": ({"src/sub/main.taro": five, "dist/sub/main.luau": kept}, [("soft", "dist/sub", "src/data")],
                "src", "dist", "dist/sub/main.luau", "src/data/main.luau"),
        }
        for number, (label, (files, links, source, out, planned, named)) in enumerate(cases.items()):
            with self.subTest(label):
                root = f"case{number}"
                self.layout(root, files, links)
                before = self.tree(root)
                result = self.taro("build", f"{root}/{source}", "-o", f"{root}/{out}")
                self.assertEqual(result.returncode, 1, result.stderr)
                verb = "remove" if label == "a file to remove" else "replace"
                self.assertIn(f"{root}/{planned}: the output would {verb} {root}/{named}, a file of the source", result.stderr)
                # Nothing was written or removed.
                self.assertEqual(self.tree(root), before)

    def test_one_file_is_not_written_over_a_file_that_it_reads(self):
        self.put("m.taro", "(macro five [] 5)\n")
        self.put("a.taro", "(import-macros {: five} :./m)\n(print (five))\n")
        before = self.bytes_of("a.taro", "m.taro")
        self.layout(".", {}, [("soft", "m.taro", "out.luau")])
        for command in [["build"], ["-c"]]:
            with self.subTest(command=command[0]):
                result = self.taro(*command, "a.taro", "-o", "out.luau")
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertRegex(result.stderr, r"out\.luau: the output would replace (\./)?m\.taro, a file of the source")
                self.assertEqual(self.bytes_of("a.taro", "m.taro"), before)

    def test_build_writes_through_a_link_to_no_source(self):
        files = {"src/a.taro": "(print 5)\n", "src/sub/b.taro": "(print 6)\n", "other.txt": "old\n", "one.taro": "(print 7)\n",
                 "named.txt": "old\n", "elsewhere/keep.txt": ""}
        self.layout("w", files, [("soft", "other.txt", "dist/a.luau"), ("soft", "elsewhere", "dist/sub"), ("soft", "named.txt", "one.luau")])
        self.assertEqual(self.taro("build", "w/src", "-o", "w/dist").returncode, 0)
        self.assertEqual(self.taro("build", "w/one.taro", "-o", "w/one.luau").returncode, 0)
        self.assertTrue((self.directory / "w/dist/a.luau").is_symlink())
        self.assertTrue((self.directory / "w/one.luau").is_symlink())
        self.assertIn(b"print(5)", self.bytes_of("w/other.txt")[0])
        self.assertIn(b"print(7)", self.bytes_of("w/named.txt")[0])
        self.assertEqual(self.lune("w/elsewhere/b").stdout, "6\n")

    def test_build_again(self):
        self.put("src/main.taro", "(print 5)\n")
        self.put("src/helper.luau", "return 1\n")
        self.put("src/sub/other.taro", "(print 1)\n")
        # Beside the source, and inside it, however its path is spelled.
        for out in ["dist", "src/dist", str(self.directory / "src/built")]:
            with self.subTest(out=out):
                for number in [5, 6, 6]:
                    self.put("src/main.taro", f"(print {number})\n")
                    result = self.taro("build", "src", "-o", out)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(self.lune(Path(out, "main").as_posix()).stdout, f"{number}\n")

    def test_build_into_a_copy_of_the_source_with_its_times(self):
        self.put("src/main.taro", "(print (require :./helper))\n")
        self.put("src/helper.luau", "return 1\n")
        self.put("src/sub/deep.luau", "return 2\n")
        shutil.copytree(self.directory / "src", self.directory / "dist")
        # The files keep their times. The directories get others, so that none is taken for one of src.
        for name in ["dist", "dist/sub"]:
            os.utime(self.directory / name, (1_000_000_000, 1_000_000_000))
        before = self.tree("src")
        for _ in range(2):
            result = self.taro("build", "src", "-o", "dist")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.tree("src"), before)
        self.assertEqual(self.lune("dist/main").stdout, "1\n")

    def test_build_again_beside_links_that_lead_back(self):
        self.put("src/main.taro", "(print 5)\n")
        links = [("src/.cache", ".cache"), ("src/.up", ".."), ("src/.root", str(self.directory))]
        for name, target in links:
            try:
                os.symlink(os.path.normpath(target), self.directory / name, target_is_directory=True)
            except OSError as problem:
                self.skipTest(f"the system refuses to make a link: {problem}")
        # The first leads to itself on purpose.
        for name, reached in [("src/.up", self.directory), ("src/.root", self.directory)]:
            self.assertTrue(os.path.samefile(self.directory / name, reached), f"{name} does not lead to its target")
        locked = self.directory / "src/.locked"
        locked.mkdir()
        locked.chmod(0)
        self.addCleanup(locked.chmod, 0o700)
        for number in [5, 6]:
            self.put("src/main.taro", f"(print {number})\n")
            result = self.taro("build", "src", "-o", "dist")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.lune("dist/main").stdout, f"{number}\n")

    def refuses_the_input(self, source, out):
        """Runs `build source -o out`, and expects the refusal, and the source as it was."""
        before = self.tree(source)
        result = self.taro("build", source, "-o", out)
        self.assertEqual((result.returncode, result.stderr.splitlines()),
                         (1, [f"{Path(os.path.normpath(out)).as_posix()}: the output is the input directory; choose another path"]))
        self.assertEqual(self.tree(source), before)

    def test_build_refuses_the_input_directory_as_output(self):
        self.put("src/main.taro", "(print (require :./helper))\n")
        self.put("src/helper.luau", "return 1\n")
        self.put("src/init.luau", 'return require("./src/main")\n')
        self.put("src/sub/a.taro", "1\n")
        for out in ["src", "src/", "./src", "src/sub/..", str(self.directory / "src")]:
            with self.subTest(out=out):
                # The paths show that these are one directory, so nothing is written to tell.
                os.utime(self.directory / "src", (1_000_000_000, 1_000_000_000))
                self.refuses_the_input("src", out)
                self.assertEqual((self.directory / "src").stat().st_mtime, 1_000_000_000)
        if (self.directory / "SRC").is_dir():  # a file system that ignores case
            self.refuses_the_input("src", "SRC")
        # The input is the directory taro runs in.
        before = self.tree("src")
        result = self.lune(CLI, "build", str(self.directory), "-o", ".")
        self.assertEqual((result.returncode, result.stderr),
                         (1, ".: the output is the input directory; choose another path\n"))
        self.assertEqual(self.tree("src"), before)

    def test_build_refuses_a_link_to_the_input_directory_as_output(self):
        self.layout(".", {"src/main.taro": "(print 1)\n"}, [("soft", "src", "linked")])
        self.refuses_the_input("src", "linked")
        self.refuses_the_input("linked", "src")

    def test_build_into_a_directory_inside_the_input(self):
        self.put("src/main.taro", "(print (require :./helper))\n")
        self.put("src/helper.luau", "return 1\n")
        for _ in range(2):
            result = self.taro("build", "src", "-o", "src/out")
            self.assertEqual((result.returncode, result.stderr), (0, "compiled 1 .taro file to src/out\n"))
            self.assertEqual(sorted(self.tree("src/out")), ["helper.luau", "main.luau"])
        self.assertEqual(self.lune("src/out/main").stdout, "1\n")

    def test_build_into_a_directory_that_holds_the_input(self):
        self.put("src/main.taro", "(print 5)\n")
        for _ in range(2):
            result = self.taro("build", "src", "-o", ".")
            self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.lune("main").stdout, "5\n")

    def test_build_into_a_copy_of_the_input(self):
        self.put("src/main.taro", "(print (require :./sub/helper))\n")
        self.put("src/sub/helper.luau", "return 1\n")
        shutil.copytree(self.directory / "src", self.directory / "dist")
        # A copy keeps its times, and another time tells it from the input for certain.
        for name in ["dist", "dist/sub"]:
            os.utime(self.directory / name, (1_000_000_000, 1_000_000_000))
        for number in [1, 2]:
            self.put("src/sub/helper.luau", f"return {number}\n")
            before = self.tree("src")
            result = self.taro("build", "src", "-o", "dist")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.tree("src"), before)
            self.assertEqual(self.bytes_of("dist/sub/helper.luau"), [f"return {number}\n".encode()])
            self.assertEqual(self.lune("dist/main").stdout, f"{number}\n")

    def test_build_and_print_write_to_a_device_and_a_pipe(self):
        if os.name != "nt" and os.geteuid() == 0:
            self.skipTest("root could replace a device")
        self.write("a.taro", "(print 5)\n")
        commands = [["-c", "a.taro", "-o"], ["build", "a.taro", "-o"]]
        for command in commands:
            for out in [os.devnull] + ([] if os.name == "nt" else ["/dev/stdout"]):
                with self.subTest(command=command[0], out=out):
                    result = self.taro(*command, out)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn("panic", result.stderr)
                    if out == "/dev/stdout":
                        self.assertIn("return print(5)", result.stdout)
        if os.name == "nt":
            return
        # A directory build cannot go there, and says so without more.
        self.put("src/main.taro", "(print 5)\n")
        self.assertNotIn("panic", self.taro("build", "src", "-o", os.devnull).stderr)
        # Standard output that goes to a file is a link to one, and stays.
        with (self.directory / "out.txt").open("wb") as out:
            subprocess.run(["lune", "run", str(CLI), "-c", "a.taro", "-o", "/dev/stdout"], cwd=self.directory, stdout=out, timeout=120, check=True)
        self.assertIn(b"return print(5)", (self.directory / "out.txt").read_bytes())
        for number, command in enumerate(commands):
            for linked in [False, True]:
                with self.subTest(command=command[0], linked=linked):
                    pipe = self.directory / f"pipe{number}{linked}"
                    os.mkfifo(pipe)
                    out = pipe
                    if linked:
                        out = self.directory / f"link{number}"
                        os.symlink(pipe, out)
                    read = []
                    reader = threading.Thread(target=lambda: read.append(pipe.read_bytes()), daemon=True)
                    reader.start()
                    result = self.taro(*command, str(out))
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertNotIn("panic", result.stderr)
                    reader.join(30)
                    self.assertIn(b"return print(5)", read[0])
                    self.assertTrue(stat.S_ISFIFO(os.stat(out).st_mode))
                    self.assertEqual(out.is_symlink(), linked)

    def test_pending_work_of_the_tasks_file_and_of_a_dependency(self):
        self.write("tasks.taro", """; tasks.taro
(local t (require :@lune/task))
(var ran false)
(var printed false)
(t.spawn (fn [] (while (not printed) (t.wait 0.01)) (print "from the file")))
(task :first "First"
  (t.spawn (fn [] (while (not ran) (t.wait 0.01)) (print "from first") (set printed true)))
  nil)
(task :second {:depends [:first]} "Second" (print "second") (set ran true))
""")
        result = self.taro("task", "--quiet", "second")
        self.assertEqual(result.stdout.splitlines(), ["second", "from first", "from the file"])
        self.assertEqual(result.returncode, 0)

    def test_process_exit_ends_at_once(self):
        for form in ["(process.exit 3)", "(t.delay 0.05 (fn [] (process.exit 3)))\nnil"]:
            for mode, result in self.modes(FOREVER + form):
                with self.subTest(form=form, mode=mode):
                    self.assertEqual(result.stdout, "")
                    self.assertEqual(result.stderr, "")
                    self.assertEqual(result.returncode, 3)

    def test_error_of_the_program_ends_at_once(self):
        # Before and after the program has waited.
        for form in ['(error "boom")', '(t.wait 0.05)\n(error "boom")']:
            line = 2 + len(form.splitlines())
            for mode, result in self.modes(FOREVER + form):
                with self.subTest(form=form, mode=mode):
                    # In a task, the program starts on the third line of tasks.taro.
                    place = {"file": f"main.taro:{line}:", "-e": f"-e:{line}:",
                             "standard input": f"stdin:{line}:", "task": f"tasks.taro:{line + 2}:"}[mode]
                    self.assertIn(place, result.stderr)
                    self.assertIn("boom", result.stderr)
                    self.assertEqual(result.stdout, "")
                    self.assertEqual(result.returncode, 1)

    def files(self, files):
        for name, source in files.items():
            path = self.directory / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(source.encode())

    def fails(self, args, *lines, input=None):
        """Runs taro, and expects these lines on standard error and a failure."""
        result = self.taro(*args, input=input)
        self.assertEqual((result.returncode, result.stderr.splitlines()), (1, list(lines)))

    def output(self):
        out = self.directory / "out"
        return {path.relative_to(out).as_posix(): path.read_bytes() for path in sorted(out.rglob("*")) if path.is_file()}

    MISSING = ("(local a (require :./gone))\n"
               "(print a (require\n"
               '         "@taro/nope") (require :@lune/nope))\n'
               "(local b (require :@nowhere/x))\n"
               "(if b (print (require :@lib/gone) (require :lib/x)))\n")
    REPORTED = [
        "src/main.taro:1:19: cannot find module ./gone",
        "src/main.taro:3:10: cannot find module @taro/nope",
        "src/main.taro:3:33: cannot find module @lune/nope",
        "src/main.taro:4:19: cannot find module @nowhere/x",
        "src/main.taro:5:23: cannot find module @lib/gone",
        "src/main.taro:5:44: cannot find module lib/x",
    ]

    def test_build_refuses_missing_modules(self):
        self.files({".luaurc": '{"aliases": {"lib": "./lib"}}', "lib/there.taro": "1\n", "src/main.taro": "(print 1)\n"})
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        before = self.output()
        self.files({"src/main.taro": self.MISSING, "src/new.taro": "2\n"})
        self.fails(["build", "src", "-o", "out"], *self.REPORTED)
        self.assertEqual(self.output(), before)
        self.fails(["build", "src", "-o", "fresh"], *self.REPORTED)
        self.assertFalse((self.directory / "fresh").exists())

    def test_build_of_one_file_refuses_missing_modules(self):
        self.files({".luaurc": '{"aliases": {"lib": "./lib"}}', "src/main.taro": self.MISSING})
        self.fails(["build", "src/main.taro", "-o", "out.luau"], *self.REPORTED)
        self.assertFalse((self.directory / "out.luau").exists())

    def test_build_refuses_a_path_that_leaves_the_directory(self):
        self.files({
            "shared/x.taro": "1\n",
            "src/main.taro": "(print (require :../shared/x))\n",
            # Out and back in: the output has another name.
            "src/back.taro": "(print (require :../src/other))\n",
            "src/other.taro": "1\n",
            "src/.hidden/h.taro": "1\n",
            "src/sub/a.taro": "(print (require :./.b) (require :../other))\n",
            "src/sub/.b.taro": "1\n",
            "src/hid.taro": "(print (require :./.hidden/h))\n",
        })
        self.fails(["build", "src", "-o", "out"],
                   "src/back.taro:1:17: the path ../src/other leaves src",
                   "src/hid.taro:1:17: ./.hidden/h is not among the files that build compiles",
                   "src/main.taro:1:17: the path ../shared/x leaves src",
                   "src/sub/a.taro:1:17: ./.b is not among the files that build compiles")
        self.assertFalse((self.directory / "out").exists())

    def test_build_of_an_init_module_at_the_top(self):
        self.files({"shared.taro": "1\n", "src/init.taro": "(print (require :./shared))\n"})
        self.fails(["build", "src", "-o", "out"], "src/init.taro:1:17: the path ./shared leaves src")
        # Its siblings are beside its directory, and @self/ is in it.
        self.files({"src/init.taro": "(print (require :./src/a) (require :@self/b))\n",
                    "src/a.taro": "1\n", "src/b.taro": "2\n",
                    "src/sub/init.taro": "(require :./a)\n"})
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        self.assertEqual(self.lune("out/init").stdout, "1 2\n")

    def test_build_keeps_optional_requires(self):
        # Behind pcall, and from Luau code, a module may be missing.
        self.files({
            "src/main.taro": "(local name :./gone)\n(local (ok) (pcall require :./gone))\n(print ok (require :./old))\n"
                             "(if ok (print (require name)))\n",
            "src/old.luau": 'local ok = false\nif ok then require("./gone") require("@taro/nope") end\nreturn ok\n',
        })
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        self.assertEqual(self.lune("out/main").stdout, "false false\n")

    def test_check_names_missing_modules(self):
        self.files({".luaurc": '{"aliases": {"lib": "./lib"}}', "lib/there.taro": "1\n", "src/main.taro": self.MISSING})
        self.fails(["check", "src"], *self.REPORTED)
        result = self.taro("check", "--json", "src")
        found = json.loads(result.stdout)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(found["unchecked"], [])
        self.assertEqual([f'{d["file"]}:{d["line"]}:{d["column"]}: {d["message"]}' for d in found["diagnostics"]],
                         self.REPORTED)
        self.assertEqual({(d["kind"], d["severity"]) for d in found["diagnostics"]}, {("CompileError", "error")})

    def test_check_keeps_other_diagnostics(self):
        self.files({
            "src/main.taro": '(local a (require :./gone))\n(local n: number "one")\n'
                             "(local name :./x)\n(print a n (require name) (require :./other))\n",
            "src/other.taro": "(require :./gone)\n",
        })
        self.fails(["check", "src/main.taro"],
                   "src/main.taro:1:19: cannot find module ./gone",
                   "src/other.taro:1:10: cannot find module ./gone",
                   # A name that is not written out is left to luau-analyze.
                   "src/main.taro:4:12: TypeError: Unknown require: unsupported path",
                   "src/main.taro:2:18: TypeError: Expected this to be 'number', but got 'string'")

    def test_check_names_a_module_that_a_macro_requires(self):
        self.files({"main.taro": "(macro m [] `(require :./gone))\n(print (m))\n"})
        self.fails(["check", "main.taro"], "main.taro:2:8: cannot find module ./gone")

    def test_a_require_that_the_program_binds_is_not_an_import(self):
        programs = {
            "local": "(local require (fn [p: string] p))\n(print (require :./gone))\n",
            "parameter": "(fn f [require: (-> [string] string)] (require :./gone))\n(print (f (fn [p: string] p)))\n",
            "function": "(fn require [p: string] -> string p)\n(print (require :./gone))\n",
            "table pattern": "(local {: require} {:require (fn [p: string] p)})\n(print (require :./gone))\n",
            "one of several": "(fn two [] (values (fn [p: string] p) 1))\n(local (require _) (two))\n(print (require :./gone))\n",
            "case": "(fn the [] -> (-> [string] string) (fn [p] p))\n(print (case (the) require (require :./gone)))\n",
        }
        for name, program in programs.items():
            with self.subTest(name):
                self.files({"src/main.taro": program})
                self.assertEqual(self.taro("check", "src").stderr, "")
                self.assertEqual(self.taro("build", "src", "-o", "out").stderr, "compiled 1 .taro file to out\n")
                self.assertEqual(self.lune("out/main").stdout, "./gone\n")
                self.assertEqual(self.taro("build", "src/main.taro", "-o", "one.luau").returncode, 0)

    def test_a_require_after_a_local_is_still_an_import(self):
        # The Luau has the call on the line after a local, which reads as one of its names.
        programs = {
            "do": ("(print (do (require :./gone) 42))\n", "1:21"),
            "if": ("(print (if (< 0 1) (do (require :./gone) 1) 2))\n", "1:33"),
            "beside pcall": ("(local (ok _) (pcall require :./maybe))\n(print ok (require :./gone))\n", "2:20"),
        }
        for name, (program, place) in programs.items():
            with self.subTest(name):
                self.files({"src/main.taro": program})
                line = f"src/main.taro:{place}: cannot find module ./gone"
                self.fails(["build", "src", "-o", "out"], line)
                self.fails(["check", "src"], line)
                self.fails(["build", "src/main.taro", "-o", "one.luau"], line)

    def test_a_require_with_backslashes_names_the_same_module(self):
        self.files({
            ".luaurc": '{"aliases":{"lib":"./src/lib"}}\n',
            "src/lib/paths.taro": "42\n",
            "src/main.taro": r"""(print (require ".\\lib\\paths"))
""",
            "src/init.taro": r"""(print (require ".\\src\\lib\\paths") (require "@self\\lib\\paths"))
""",
        })
        self.assertEqual(self.taro("src/main.taro").stdout, "42\n")
        self.assertEqual(self.taro("check", "src").stderr, "")
        self.assertEqual(self.taro("build", "src", "-o", "out").stderr, "compiled 3 .taro files to out\n")
        self.assertEqual(self.lune("out/main").stdout, "42\n")
        self.write_and_run("use.luau", 'require("./out")\n', "42 42\n")
        self.assertEqual(self.taro("build", "src/main.taro", "-o", "src/one.luau").returncode, 0)

    def write_and_run(self, name, source, printed):
        self.files({name: source})
        self.assertEqual(self.lune(name).stdout, printed)

    def test_build_of_one_file_takes_each_file_that_lune_loads_beside_the_output(self):
        # A .taro file of the same name, which Lune does not load, is beside each.
        for number, name in enumerate(["dep.luau", "dep.lua", "dep/init.luau", "dep/init.lua"]):
            with self.subTest(name):
                out = f"dist{number}"
                self.files({"src/main.taro": "(print (require :./dep))\n", f"{out}/dep.taro": "1\n",
                            f"{out}/{name}": "return 42\n"})
                self.assertEqual(self.taro("build", "src/main.taro", "-o", f"{out}/main.luau").returncode, 0)
                self.assertEqual(self.lune(f"{out}/main").stdout, "42\n")

    def test_build_of_one_file_takes_no_taro_file_beside_the_output(self):
        self.files({"src/main.taro": "(print (require :./dep))\n", "dist/dep.taro": "42\n"})
        self.fails(["build", "src/main.taro", "-o", "dist/main.luau"], "src/main.taro:1:17: cannot find module ./dep")

    def test_a_name_with_an_escape_is_read(self):
        self.files({"src/main.taro": '(print (require "./miss\\"ing"))\n'})
        line = 'src/main.taro:1:17: cannot find module ./miss"ing'
        self.fails(["build", "src", "-o", "out"], line)
        self.fails(["check", "src"], line)

    def test_build_of_one_file_takes_a_module_beside_the_output(self):
        self.files({"src/main.taro": "(print (require :./dep))\n", "dist/dep.luau": "return 42\n"})
        self.assertEqual(self.taro("build", "src/main.taro", "-o", "dist/main.luau").returncode, 0)
        self.assertEqual(self.lune("dist/main").stdout, "42\n")
        self.fails(["build", "src/main.taro", "-o", "other/main.luau"], "src/main.taro:1:17: cannot find module ./dep")

    def test_build_takes_another_case_where_the_file_system_does(self):
        self.files({"src/Foo.taro": "1\n", "src/main.taro": "(print (require :./foo))\n"})
        if (self.directory / "src/foo.taro").exists():
            self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
            self.assertEqual(self.lune("out/main").stdout, "1\n")
        else:
            self.fails(["build", "src", "-o", "out"], "src/main.taro:1:17: cannot find module ./foo")

    def test_each_require_has_its_own_position(self):
        self.files({"main.taro": "(macro m [] `(require :./x))\n(print (m))\n(print (require :./x))\n"})
        lines = ["main.taro:2:8: cannot find module ./x", "main.taro:3:17: cannot find module ./x"]
        self.fails(["build", "main.taro", "-o", "main.luau"], *lines)
        self.fails(["check", "main.taro"], *lines)

    def test_check_keeps_a_report_about_a_require_around_a_missing_one(self):
        self.files({"main.taro": "(print (require (require :./gone)))\n"})
        self.fails(["check", "main.taro"],
                   "main.taro:1:26: cannot find module ./gone",
                   "main.taro:1:8: TypeError: Unknown require: unsupported path")

    def test_a_field_named_require_is_not_a_binding(self):
        self.files({"src/main.taro": "(fn _f [cfg: {:label string :require string}] cfg)\n(require :./gone)\n"})
        line = "src/main.taro:2:10: cannot find module ./gone"
        self.fails(["build", "src", "-o", "out"], line)
        self.fails(["check", "src"], line)

    def test_a_bound_require_of_an_alias_is_not_an_import(self):
        self.files({
            ".luaurc": '{"aliases": {"lib": "./vendor"}}',
            "vendor/there.taro": '"there"\n',
            "src/main.taro": '(local require (fn [p: string] p))\n(print (require "@lib/miss\\"ing"))\n',
        })
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        self.assertEqual(self.lune("out/main").stdout, '@lib/miss"ing\n')
        self.assertEqual(self.taro("build", "src/main.taro", "-o", "one.luau").returncode, 0)
        # An import beside a binding of require is still copied.
        self.files({"src/main.taro": "(fn f [require: number] require)\n(print (require :@lib/there) (f 1))\n"})
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        self.assertEqual(self.lune("out/main").stdout, "there 1\n")

    def ignores_case(self):
        self.files({"probe": ""})
        return (self.directory / "PROBE").exists()

    def test_build_keeps_files_that_differ_in_case_apart(self):
        if self.ignores_case():
            self.skipTest("the file system ignores case")
        self.files({"src/out/dep.taro": "1\n", "src/OUT/dep.taro": "2\n", "src/main.taro": "(print (require :./out/dep))\n"})
        self.fails(["build", "src", "-o", "src/out"], "src/main.taro:1:17: ./out/dep is not among the files that build compiles")

    def test_an_init_module_at_the_top_reaches_a_file_by_another_case(self):
        self.files({"src/Foo.taro": "42\n", "src/init.taro": "(print (require :./src/foo))\n"})
        if self.ignores_case():
            self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
            self.assertEqual(self.lune("out/init").stdout, "42\n")
        else:
            self.fails(["build", "src", "-o", "out"], "src/init.taro:1:17: cannot find module ./src/foo")

    def test_build_takes_a_name_in_another_unicode_form(self):
        # E and a combining accent in the file's name, one character in the require.
        self.files({"src/E\u0301tat.taro": "42\n"})
        if not (self.directory / "src" / "\u00c9tat.taro").exists():
            self.skipTest("the file system keeps the two forms apart")
        self.files({"src/main.taro": '(print (require "./\u00c9tat"))\n',
                    "src/init.taro": '(print (require "./src/\u00c9tat"))\n'})
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        for name in ["main", "init"]:
            self.assertEqual(self.lune("out/" + name).stdout, "42\n")

    def test_build_keeps_the_require_of_a_file_that_it_leaves_out(self):
        # The init module reaches a hidden file of the source directory from beside it.
        self.files({"src/.hidden/dep.luau": "return 42\n",
                    "src/init.luau": 'print(require("./src/.hidden/dep"))\nreturn nil\n'})
        self.assertEqual(self.taro("build", "src", "-o", "out").returncode, 0)
        built = (self.directory / "out" / "init.luau").read_text()
        self.assertIn('require("./src/.hidden/dep")', built)
        self.files({"use.luau": 'require("./out")\n'})
        self.assertEqual(self.lune("use").stdout, "42\n")

    def test_build_of_a_file_takes_an_alias_of_the_output(self):
        self.files({"src/main.taro": "(print (require :@settings))\n",
                    "dist/.luaurc": '{"aliases":{"settings":"./config"}}\n',
                    "dist/config.luau": "return 42\n"})
        self.assertEqual(self.taro("build", "src/main.taro", "-o", "dist/main.luau").returncode, 0)
        self.assertEqual(self.lune("dist/main").stdout, "42\n")

    def test_the_json_example_keeps_the_values_of_number_keys(self):
        source = (ROOT / "examples/json.taro").read_text(encoding="utf-8")
        encoder = source[:source.index("(print (encode")]
        tables = ['{3 "x" 7 "y"}', '{1 nil 2 "x" :a 2}', '{2 "b" 1 "a"}', '{:a {10 "j" 9 "i"}}', "{}", "[]"]
        self.write("main.taro", encoder + "".join(f"(print (encode {table}))\n" for table in tables))
        result = self.taro("main.taro")
        self.assertEqual((result.stderr, result.stdout.splitlines()), ("", [
            '{"3":"x","7":"y"}', '{"2":"x","a":2}', '["a","b"]', '{"a":{"10":"j","9":"i"}}', "[]", "[]"]))
        self.assertEqual(self.taro("check", "main.taro").stderr, "")

    # Enough of an MCP server for `add mcp`: the handshake, and the tools of tools.json.
    MCP_SERVER = """import json, sys
for line in sys.stdin:
    message = json.loads(line)
    if "id" in message:
        result = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "s", "version": "1"}}
        if message["method"] == "tools/list":
            with open("tools.json") as tools:
                result = {"tools": json.load(tools)}
        print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
"""

    BOM = "\ufeff"

    def description(self, *paths):
        return {"openapi": "3.0.0", "info": {"title": "T", "version": "1"},
                "paths": {path: {"get": {"summary": "Gets it.", "responses": {}}} for path in paths}}

    def test_add_reads_a_module_as_windows_writes_it(self):
        def tools(*names):
            self.write("tools.json", json.dumps([{"name": name, "description": "One.\nTwo.", "inputSchema": {"type": "object"}}
                                                 for name in names]))

        def api(*paths):
            self.write("api.json", json.dumps(self.description(*paths)))

        self.write("server.py", self.MCP_SERVER)
        tools("one")
        api("/pets")
        for given, again, path, change, changed, added in [
            (["api", "lib", "api.json"], ["api", "lib"], "lib/pets.taro",
             lambda: api("/pets", "/pets/{id}"), "lib: 1 module, 2 functions, 1 new, 0 gone, 0 changed", "new: get-pets-by-id"),
            (["mcp", "m.taro", sys.executable, "server.py"], ["mcp", "m.taro"], "m.taro",
             lambda: tools("one", "two"), "m.taro: 2 tools, 1 new, 0 gone, 0 changed", "new: two"),
        ]:
            module = self.directory / path
            self.assertEqual(self.taro("add", *given).stderr, "")
            text = module.read_bytes()
            crlf = text.replace(b"\n", b"\r\n")
            marked = self.BOM.encode()
            for written in [crlf, marked + text, marked + crlf]:
                with self.subTest(module=path, start=written[:4], crlf=b"\r" in written):
                    module.write_bytes(written)
                    result = self.taro("add", *again)
                    self.assertEqual((result.returncode, result.stderr), (0, ""))
                    self.assertIn(", no changes", result.stdout.splitlines()[0])
                    # add api leaves a file with the same text as it is, and add mcp writes it again.
                    self.assertEqual(module.read_bytes(), written if path.startswith("lib/") else text)
                    self.assertEqual(self.taro("check", path).stderr, "")
            with self.subTest(module=path, change=True):
                change()
                result = self.taro("add", *again)
                self.assertEqual(result.stderr, "")
                self.assertEqual(result.stdout.splitlines()[0], changed)
                self.assertEqual(result.stdout.splitlines()[-1], added)
                self.assertNotIn(b"\r", module.read_bytes())
                self.assertEqual(self.taro("check", path).stderr, "")
                self.assertIn(", no changes", self.taro("add", *again).stdout)

    def test_add_api_reads_a_description_with_a_byte_order_mark(self):
        texts = {"api.json": json.dumps(self.description("/pets")),
                 "api.yaml": "openapi: 3.0.0\ninfo: {title: T, version: '1'}\npaths:\n  /pets:\n    get: {responses: {}}\n"}
        self.files({name: self.BOM + text for name, text in texts.items()})

        class Handler(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), functools.partial(Handler, directory=str(self.directory)))
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_address[1]}/"
        for at, source in enumerate([*texts, *(url + name for name in texts)]):
            with self.subTest(source=source):
                result = self.taro("add", "api", f"out{at}", source)
                self.assertEqual((result.stderr, result.stdout), ("", f"out{at}: 1 module, 1 function\n"))

    def test_luaurc_with_a_byte_order_mark(self):
        self.files({".luaurc": self.BOM + '{"aliases": {"lib": "./lib"}}\r\n',
                    "lib/.luaurc": self.BOM + '{"aliases": {"deep": "./deep"}}',
                    "lib/there.taro": "(require :@deep/value)\n", "lib/deep/value.taro": "42\n",
                    "src/main.taro": "(print (require :@lib/there))\n"})
        self.assertEqual(self.taro("src/main.taro").stdout, "42\n")
        result = self.taro("check", "src")
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        for _ in range(2):
            result = self.taro("build", "src", "-o", "out")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.lune("out/main").stdout, "42\n")
            # A .luaurc that a build wrote is still its own with the mark.
            config = self.directory / "out/.luaurc"
            config.write_bytes(self.BOM.encode() + config.read_bytes())

    def test_build_replaces_its_old_luaurc_with_crlf(self):
        self.files({"src/main.taro": "(local s (require :@taro/schema))\n(print 1)\n",
                    # As Taro 0.2.0 wrote it, without a first line that says so.
                    "out/.luaurc": '{"aliases": {"taro": "./.taro"}}\r\n'})
        result = self.taro("build", "src", "-o", "out")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.lune("out/main").stdout, "1\n")

    def errors(self, *args):
        """The lines of `taro check` without the warnings for what is not used."""
        result = self.taro("check", *args)
        self.assertNotIn(".taro-check", result.stderr)
        return result.returncode, [line for line in result.stderr.splitlines() if "Unused" not in line]

    def test_check_names_the_files_of_a_require_cycle(self):
        def module(*required):
            return "".join(f"(local m{at} (require :{name}))\n" for at, name in enumerate(required)) + "{:a 1}\n"

        self.files({
            "two/x.taro": module("./y"), "two/y.taro": module("./x"),
            # Two cycles through a.taro: each require of one has its own line.
            "more/a.taro": module("./b", "./c"), "more/b.taro": module("./c"), "more/c.taro": module("./a"),
            "self/s.taro": module("./s"),
            "mixed/x.taro": module("./y"), "mixed/y.luau": 'local x = require("./x")\nreturn {}\n',
            "luau/main.taro": module("./y"), "luau/y.luau": 'local z = require("./z")\nreturn {}\n',
            "luau/z.luau": 'local y = require("./y")\nreturn {}\n',
            "proj/.luaurc": '{"aliases": {"dep": "../dep/src"}}', "proj/x.taro": module("@dep/y"),
            "dep/src/y.taro": module("./z"), "dep/src/z.taro": module("./y"),
            "init/main.taro": module("./pkg"), "init/pkg/init.taro": module("@self/a"), "init/pkg/a.taro": module("../pkg"),
            # A branch that does not lead back.
            "branch/a.taro": module("./b"), "branch/b.taro": module("./c", "./d"), "branch/c.taro": module(),
            "branch/d.taro": module("./a"),
            # Requires that check does not follow, which Luau does: it says less of these.
            "long/x.taro": module("./y"), "long/y.luau": "local x = require [[./x]]\nreturn {}\n",
            "noted/x.taro": module("./y"), "noted/y.luau": 'local x = require --[[why]] ("./x")\nreturn {}\n',
            # Beside a cycle, a module that exports a value and one that only says export.
            "value/x.taro": module("./y", "./z"), "value/y.taro": module("./x"), "value/z.luau": "export local v = 1\n",
            "word/x.taro": module("./y", "./z"), "word/y.taro": module("./x"), "word/z.luau": "-- export helpers\nreturn {}\n",
        })
        for given, lines in [
            ("two/x.taro", ["two/x.taro:1:11: two/x.taro and two/y.taro require each other",
                            "two/y.taro:1:11: two/y.taro and two/x.taro require each other"]),
            # A directory: one line for each require, in each module, that leads back to the module.
            ("more", ["more/a.taro:1:11: more/a.taro requires more/b.taro requires more/c.taro requires more/a.taro",
                      "more/a.taro:2:11: more/a.taro and more/c.taro require each other",
                      "more/b.taro:1:11: more/b.taro requires more/c.taro requires more/a.taro requires more/b.taro",
                      "more/c.taro:1:11: more/c.taro requires more/a.taro requires more/b.taro requires more/c.taro"]),
            ("self", ["self/s.taro:1:11: self/s.taro requires itself"]),
            ("mixed", ["mixed/x.taro:1:11: mixed/x.taro and mixed/y.luau require each other",
                       "mixed/y.luau:1:11: mixed/y.luau and mixed/x.taro require each other"]),
            ("luau", ["luau/y.luau:1:11: luau/y.luau and luau/z.luau require each other",
                      "luau/z.luau:1:11: luau/z.luau and luau/y.luau require each other"]),
            ("proj/x.taro", ["dep/src/y.taro:1:11: dep/src/y.taro and dep/src/z.taro require each other",
                             "dep/src/z.taro:1:11: dep/src/z.taro and dep/src/y.taro require each other"]),
            ("init", ["init/pkg/a.taro:1:11: init/pkg/a.taro and init/pkg/init.taro require each other",
                      "init/pkg/init.taro:1:11: init/pkg/init.taro and init/pkg/a.taro require each other"]),
            ("branch", ["branch/a.taro:1:11: branch/a.taro requires branch/b.taro requires branch/d.taro requires branch/a.taro",
                        "branch/b.taro:2:11: branch/b.taro requires branch/d.taro requires branch/a.taro requires branch/b.taro",
                        "branch/d.taro:1:11: branch/d.taro requires branch/a.taro requires branch/b.taro requires branch/d.taro"]),
            ("long", ["long/x.taro:1:11: long/x.taro is in a cycle of requires",
                      "long/y.luau:1:11: long/y.luau is in a cycle of requires"]),
            ("noted", ["noted/x.taro:1:11: noted/x.taro is in a cycle of requires",
                       "noted/y.luau:1:11: noted/y.luau is in a cycle of requires"]),
            *[(name, [f"{name}/x.taro:1:11: {name}/x.taro and {name}/y.taro require each other",
                      f"{name}/y.taro:1:11: {name}/y.taro and {name}/x.taro require each other"]) for name in ["value", "word"]],
        ]:
            with self.subTest(given=given):
                self.assertEqual(self.errors(given), (1, lines))
        found = json.loads(self.taro("check", "--json", "self").stdout)["diagnostics"]
        self.assertEqual([(one["severity"], one["kind"], one["message"]) for one in found if one["severity"] == "error"],
                         [("error", "TypeError", "self/s.taro requires itself")])

    def test_check_says_less_of_a_cycle_that_luau_does_not_list(self):
        self.files({
            # Luau leaves a module that exports a value out of its list.
            "kept/a.taro": "(local b (require :./b))\n{:a b}\n",
            "kept/b.luau": 'local c = require("./c")\nexport local v = 1\n',
            "kept/c.luau": 'local a = require("./a")\nreturn { a = a }\n',
            "noted/a.taro": "(local b (require :./b))\n{:a b}\n",
            "noted/b.luau": 'local c = require("./c")\nexport --[[why]] local v = 1\n',
            "noted/c.luau": 'local a = require("./a")\nreturn { a = a }\n',
            # The comma of a name parts the list of Luau too.
            "comma/x.taro": '(local y (require "./a, b"))\n{:a y}\n', "comma/a, b.taro": "(local x (require :./x))\n{:a x}\n",
        })
        for given, files in [("kept", ["kept/a.taro", "kept/c.luau"]), ("noted", ["noted/a.taro", "noted/c.luau"]),
                             ("comma", ["comma/a, b.taro", "comma/x.taro"])]:
            with self.subTest(given=given):
                code, lines = self.errors(given)
                self.assertEqual(code, 1)
                found = {line for line in lines if "cycle" in line or "require" in line}
                for file in files:
                    self.assertTrue(any(line.startswith(f"{file}:1:") and line.endswith(f": {file} is in a cycle of requires")
                                        for line in found), lines)
                self.assertEqual([line for line in found if "each other" in line or " requires " in line], [])

    def test_check_keeps_an_error_of_a_type_fn_that_speaks_of_a_cycle(self):
        self.write("custom.taro", '(type-fn Bad [t] (error "Cyclic dependencies between schema fields" 0) t)\n'
                                  "(local x: (of Bad number) 1)\n(print x)\n")
        code, lines = self.errors("custom.taro")
        self.assertEqual(code, 1)
        self.assertTrue(any("Cyclic dependencies between schema fields" in line for line in lines), lines)
        found = json.loads(self.taro("check", "--json", "custom.taro").stdout)["diagnostics"]
        messages = [one["message"] for one in found if one["severity"] == "error"]
        self.assertTrue(any("Cyclic dependencies between schema fields" in message for message in messages), messages)
        self.assertEqual([message for message in messages if "cycle of requires" in message], [])

    def test_check_names_a_cycle_only_at_a_require_that_the_list_starts_with(self):
        # Luau leaves b, which exports a value, out of its list, so the list is that of the require of c.
        self.files({
            "overlap/a.taro": "(local b (require :./b))\n(local c (require :./c))\n{:a b :c c}\n",
            "overlap/b.luau": 'local c = require("./c")\nexport local v = 1\n',
            "overlap/c.luau": 'local a = require("./a")\nreturn { a = a }\n',
        })
        code, lines = self.errors("overlap")
        self.assertEqual(code, 1)
        self.assertEqual([line for line in lines if line.startswith("overlap/a.taro:")],
                         ["overlap/a.taro:1:10: overlap/a.taro is in a cycle of requires",
                          "overlap/a.taro:2:10: overlap/a.taro and overlap/c.luau require each other"])

    def test_check_takes_modules_that_share_a_module(self):
        self.files({"a.taro": "(local b (require :./b))\n(local c (require :./c))\n(print b.a c.a)\n",
                    "b.taro": "(local c (require :./c))\n{:a c.a}\n", "c.taro": "{:a 1}\n"})
        result = self.taro("check", "a.taro")
        self.assertEqual((result.returncode, result.stderr), (0, ""))

    def test_check_finds_unsaved_modules(self):
        self.files({"main.taro": "(print (require :./new))\n"})
        result = self.taro("check", "--unsaved", "main.taro", input=json.dumps({"new.taro": "1\n"}))
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.fails(["check", "--unsaved", "main.taro"], "main.taro:1:17: cannot find module ./other",
                   input=json.dumps({"main.taro": "(print (require :./other))\n"}))

    def test_error_in_a_thread_is_as_under_lune(self):
        for thread in ['(t.spawn (fn [] (error "boom")))',
                       '(t.defer (fn [] (error "boom")))',
                       '(t.delay 0.05 (fn [] (error "boom")))',
                       '(t.spawn (fn [] (t.wait 0.05) (error "boom")))']:
            program = f"""(local t (require :@lune/task))
{thread}
(t.delay 0.2 (fn [] (print "still runs")))
(print "end of file")
"""
            self.write("built.taro", program)
            self.assertEqual(self.taro("build", "built.taro", "-o", "built.luau").returncode, 0)
            built = self.lune("built.luau")
            self.assertEqual(built.returncode, 1)
            self.assertIn("boom", built.stderr)
            for mode, result in self.modes(program):
                with self.subTest(thread=thread, mode=mode):
                    self.assertEqual(result.stdout.splitlines(), built.stdout.splitlines())
                    self.assertIn("boom", result.stderr)
                    self.assertEqual(result.returncode, built.returncode)

    def timed_out_mcp_call(self, late):
        """Runs a program whose MCP call times out and that then collects, against a server that holds the
        answer until the program has finished, and then sends `late`, or, for a stream, sends events until
        the program has ended. Gives what the program wrote before and after that, what it wrote to
        standard error, and its exit code."""
        release = threading.Event()
        called = threading.Event()
        self.addCleanup(release.set)

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(handler, *args):
                pass

            def answer(handler, status, body):
                handler.send_response(status)
                handler.send_header("Content-Type", "application/json")
                handler.send_header("Content-Length", str(len(body)))
                handler.end_headers()
                handler.wfile.write(body)

            def do_POST(handler):
                message = json.loads(handler.rfile.read(int(handler.headers["content-length"])))
                if "id" not in message:
                    return handler.answer(202, b"")
                reply = {"jsonrpc": "2.0", "id": message["id"]}
                if message["method"] == "server/discover":
                    return handler.answer(404, b"{}")
                if message["method"] == "initialize":
                    reply["result"] = {"protocolVersion": message["params"]["protocolVersion"], "capabilities": {},
                                       "serverInfo": {"name": "slow", "version": "1"}}
                    return handler.answer(200, json.dumps(reply).encode())
                called.set()
                if late == "a stream":
                    handler.close_connection = True
                    handler.send_response(200)
                    handler.send_header("Content-Type", "text/event-stream")
                    handler.send_header("Transfer-Encoding", "chunked")
                    handler.end_headers()
                    ends = time.monotonic() + 60
                    try:
                        while not release.is_set() and time.monotonic() < ends:
                            handler.wfile.write(b"3\r\n:\n\n\r\n")
                            handler.wfile.flush()
                            release.wait(0.05)
                    except OSError:
                        pass
                    return
                release.wait(60)
                handler.close_connection = True
                try:
                    if late == "an answer":
                        handler.answer(200, json.dumps({**reply, "result": {"content": []}}).encode())
                    elif late == "an error status":
                        handler.answer(500, b"it broke")
                    elif late == "garbage":
                        handler.wfile.write(b"not HTTP\r\n\r\n")
                except OSError:
                    pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.write("main.taro", f"""(local mcp (require :@taro/mcp))
(local url "http://127.0.0.1:{server.server_port}/mcp")
(print (pcall mcp.with-client {{: url :timeout 1}} (fn [client] (client.call-tool :slow))))
(for [i 1 400000] (local _ {{}}))
(print :done)
""")
        process = subprocess.Popen(["lune", "run", str(CLI), "main.taro"], cwd=self.directory, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        # Ends a program that stays, so that the test fails and does not hang.
        watchdog = threading.Timer(30, process.kill)
        watchdog.start()
        self.addCleanup(watchdog.cancel)
        before = [process.stdout.readline(), process.stdout.readline()]
        if late == "a stream":
            process.wait()
        release.set()
        after, errors = process.communicate()
        self.assertTrue(called.is_set(), "the timeout was not of the tool call")
        return "".join(before), after, errors, process.returncode

    def test_program_ends_when_the_server_answers_after_the_timeout(self):
        before, after, errors, code = self.timed_out_mcp_call("an answer")
        self.assertIn("did not answer in 1 seconds\ndone\n", before)
        self.assertEqual((after, errors, code), ("", "", 0))

    def test_error_after_the_timeout_is_not_reported(self):
        for late in ["an error status", "garbage", "a broken connection"]:
            with self.subTest(late):
                before, after, errors, code = self.timed_out_mcp_call(late)
                self.assertIn("did not answer in 1 seconds\ndone\n", before)
                self.assertEqual((after, errors, code), ("", "", 0))

    def test_program_ends_while_a_late_event_stream_goes_on(self):
        before, after, errors, code = self.timed_out_mcp_call("a stream")
        self.assertIn("did not answer in 1 seconds\ndone\n", before)
        self.assertEqual((after, errors, code), ("", "", 0))

    def test_answer_in_several_pieces_is_complete(self):
        text = "".join(f"line {number} " for number in range(2000))

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(handler, *args):
                pass

            def pieces(handler, kind, body, chunked):
                handler.send_response(200)
                handler.send_header("Content-Type", kind)
                if chunked:
                    handler.send_header("Transfer-Encoding", "chunked")
                else:
                    handler.send_header("Content-Length", str(len(body)))
                handler.end_headers()
                for start in range(0, len(body), 1000):
                    piece = body[start:start + 1000]
                    handler.wfile.write(b"%x\r\n%s\r\n" % (len(piece), piece) if chunked else piece)
                    handler.wfile.flush()
                    time.sleep(0.005)
                if chunked:
                    handler.wfile.write(b"0\r\n\r\n")

            def do_POST(handler):
                message = json.loads(handler.rfile.read(int(handler.headers["content-length"])))
                if "id" not in message:
                    return handler.pieces("application/json", b"", False)
                if message["method"] == "server/discover":
                    handler.send_response(404)
                    handler.send_header("Content-Length", "0")
                    return handler.end_headers()
                if message["method"] == "initialize":
                    result = {"protocolVersion": message["params"]["protocolVersion"], "capabilities": {},
                              "serverInfo": {"name": "pieces", "version": "1"}}
                else:
                    result = {"content": [{"type": "text", "text": text}]}
                body = json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}).encode()
                way = message.get("params", {}).get("name")
                if way == "events":
                    return handler.pieces("text/event-stream", b": ping\n\n" * 300 + b"data: " + body + b"\n\n", True)
                handler.pieces("application/json", body, way == "chunks")

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        self.write("main.taro", f"""(local mcp (require :@taro/mcp))
(mcp.with-client {{:url "http://127.0.0.1:{server.server_port}/mcp" :timeout 30}}
  (fn [client]
    (each [_ way (ipairs ["events" "chunks" "length"])]
      (print (. (client.call-tool way) :text)))))
""")
        result = self.taro("main.taro")
        self.assertEqual((result.stdout.split("\n"), result.stderr), ([text] * 3 + [""], ""))

    def test_server_answers(self):
        self.write("server.taro", """(var server nil)
(set server (net.serve (assert (tonumber ...))
  (fn [request]
    (when (= request.path "/stop")
      (server.stop))
    (.. "hello " request.path))))
""")
        with socket.socket() as free:
            free.bind(("127.0.0.1", 0))
            port = free.getsockname()[1]
        with open(self.directory / "output", "w+") as output:
            server = subprocess.Popen(["lune", "run", CLI, "server.taro", str(port)],
                                      cwd=self.directory, stdout=output, stderr=output)
            try:
                # Not through a proxy that the environment names.
                opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

                def get(path):
                    deadline = time.monotonic() + 60
                    while True:
                        try:
                            with opener.open(f"http://127.0.0.1:{port}{path}", timeout=30) as reply:
                                return reply.read().decode()
                        except (urllib.error.URLError, ConnectionError):
                            if server.poll() is not None or time.monotonic() > deadline:
                                output.seek(0)
                                self.fail(f"no reply, exit code {server.poll()}: {output.read()}")
                            time.sleep(0.05)

                self.assertEqual(get("/first"), "hello /first")
                self.assertEqual(get("/stop"), "hello /stop")
                self.assertEqual(server.wait(timeout=60), 0)
            finally:
                if server.poll() is None:
                    server.kill()
                    server.wait()

    def late_server(self):
        """An MCP server over HTTP that holds each call of a tool until the test releases it."""
        asked, release = threading.Event(), threading.Event()

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def do_POST(handler):
                message = json.loads(handler.rfile.read(int(handler.headers["content-length"])))
                if message["method"] == "server/discover":
                    result = {"resultType": "complete", "supportedVersions": ["2026-07-28"], "capabilities": {}}
                else:
                    asked.set()
                    release.wait(600)
                    result = {"content": [{"type": "text", "text": "late"}]}
                body = json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}).encode()
                try:
                    handler.send_response(200)
                    handler.send_header("Content-Type", "application/json")
                    handler.send_header("Content-Length", str(len(body)))
                    handler.end_headers()
                    handler.wfile.write(body)
                except ConnectionError:
                    pass  # The program has ended.

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        # Cleanups run from the last one.
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        self.addCleanup(release.set)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}/mcp"
        program = f"""(local mcp (require :@taro/mcp))
(fn use [f: any] (mcp.with-client {{:url "{url}" :timeout 3}} f))
"""
        return program, asked, release

    def auto(self, source):
        self.write("a.taro", source)
        return self.taro("test", "--auto", "a.taro")

    def test_a_case_that_no_clause_matches_is_a_failure(self):
        self.write("other.taro", "(fn pick [x: number] -> number (case x 1 2))\n{: pick}\n")
        result = self.auto("""(type-alias Shape (| {:tag "circle" :r number} {:tag "rect" :w number}))
(local other (require :./other))
(macro one [x] `(case ,x 1 2))
(fn area [s: Shape] -> number (case s {:tag :circle : r} r))
(fn matched [s: Shape] -> number (match s {:tag :circle : r} r))
(fn caught [x: number] -> number (case-try x 1 2 (catch 3 4)))
(fn from-macro [x: number] -> number (one x))
(fn several [x: number] -> (values number string) (case x 1 (values 1 :a)))
(fn shadowed [error: string x: number] -> number (case x 1 2))
(fn calls [x: number] -> number (area {:tag :rect :w x}))
(fn elsewhere [x: number] -> number (other.pick x))
(fn in-coroutine [x: number] -> number ((coroutine.wrap (fn [] -> number (case x 1 2)))))
{: area : matched : caught : from-macro : several : shadowed : calls : elsewhere : in-coroutine}
""")
        self.assertIn('FAIL a.taro: (area {:tag "rect" :w 0})\n  a.taro:4:', result.stdout)
        self.assertIn("FAIL a.taro: (elsewhere 0)\n  other.taro:1:", result.stdout)
        self.assertEqual(result.stdout.count("no case matched"), 9, result.stdout)
        self.assertIn("9 functions, 0 passed, 9 failed, 0 skipped", result.stdout)
        self.assertEqual(result.returncode, 1)

    def test_the_same_error_from_the_function_itself_refuses_the_argument(self):
        # Some of these compile to the line that a case without a match writes.
        result = self.auto("""(macro boom [] `(error "no case matched"))
(macro built [] (list (sym :error) "no case matched"))
(fn in-if [x: number] -> number (if (> x 0) x (error "no case matched")))
(fn in-when [x: number] -> number (when (< x 0) (error "no case matched")) x)
(fn in-arm [x: number] -> number (case x 1 2 _ (if (< x 0) (error "no case matched") 3)))
(fn from-macro [x: number] -> number (when (< x 0) (boom)) x)
(fn from-built [x: number] -> number (when (< x 0) (built)) x)
(fn spread [x: number] -> number
  (when (< x 0)
    (error
      "no case matched"))
  x)
(fn threaded [x: number] -> number (when (< x 0) (-> "no case matched" error)) x)
(fn as-value [x: number] -> number (local e error) (when (< x 0) (e "no case matched")) x)
(fn with-level [x: number] -> number (when (< x 0) (error "no case matched" 2)) x)
(fn rethrown [x: number] -> number
  (local (ok _) (pcall (fn [] -> number (case x 1 2))))
  (if (or ok (> x 0)) x (error "no case matched")))
(fn no-caller [x: number] -> number (when (< x 0) ((coroutine.wrap error) "no case matched")) x)
{: in-if : in-when : in-arm : from-macro : from-built : spread : threaded : as-value : with-level : rethrown
 : no-caller}
""")
        self.assertIn("11 functions, 11 passed, 0 failed, 0 skipped", result.stdout)
        self.assertEqual(result.returncode, 0)

    def test_timeout_that_is_not_caught_ends_at_once(self):
        for mode in ["file", "task"]:
            with self.subTest(mode=mode):
                # A server for each run, so that each has to have called the tool itself.
                program, asked, release = self.late_server()
                result = self.run_mode(mode, program + '(use (fn [client] (client.call-tool :late)))')
                self.assertTrue(asked.is_set())
                # The server has not answered, and does not until the test ends.
                self.assertFalse(release.is_set())
                self.assertIn("did not answer in 3 seconds", result.stderr)
                self.assertEqual(result.returncode, 1)

    def test_caught_timeout_is_reported_before_the_server_answers(self):
        program, asked, release = self.late_server()
        self.write("late.taro", program + """(use (fn [client] (print (pcall client.call-tool :late))))
(print "end of file")
""")
        with open(self.directory / "errors", "w+") as errors:
            child = subprocess.Popen(["lune", "run", CLI, "late.taro"], cwd=self.directory, text=True,
                                     stdout=subprocess.PIPE, stderr=errors)
            # Ends the reads below if the lines do not come.
            watchdog = threading.Timer(120, child.kill)
            watchdog.start()
            try:
                self.assertIn("did not answer in 3 seconds", child.stdout.readline())
                self.assertEqual(child.stdout.readline(), "end of file\n")
                # The tool call timed out, not the request before it.
                self.assertTrue(asked.is_set())
                # The request that timed out is still pending.
                with self.assertRaises(subprocess.TimeoutExpired):
                    child.wait(timeout=1)
                release.set()
                self.assertEqual(child.wait(timeout=60), 0)
            finally:
                watchdog.cancel()
                child.kill()
                child.wait()
                child.stdout.close()

    def test_process_exit_after_a_caught_timeout_ends_at_once(self):
        program, asked, release = self.late_server()
        self.write("late.taro", program + """(use (fn [client] (print (pcall client.call-tool :late))))
(process.exit 3)
""")
        result = self.taro("late.taro")
        self.assertTrue(asked.is_set())
        self.assertFalse(release.is_set())
        self.assertIn("did not answer in 3 seconds", result.stdout)
        self.assertEqual(result.returncode, 3)

    def test_other_commands_end_at_once(self):
        self.write("a_test.taro", FOREVER + "(print \"loaded\")\n"
                   '(import-macros :@taro/test)\n(deftest passes (assert-eq 1 1))\n')
        result = self.taro("test", "a_test.taro")
        self.assertIn("1 test, 1 passed, 0 failed", result.stdout)
        self.assertEqual(result.returncode, 0)
        self.write("tasks.taro", "; tasks.taro\n" + FOREVER + '(task :go "Go" nil)\n')
        result = self.taro("tasks")
        self.assertEqual(result.stdout.split(), ["go", "Go"])
        self.assertEqual(result.returncode, 0)


    # What the run says of a test or a file that stands in its own coroutine.yield.
    STUCK = "waits in coroutine.yield. Where nothing resumes it, the run ends here, and the tests after it do not run"

    def assert_stuck(self, result, where, what):
        self.assertIn(f"{where}: {what} {self.STUCK}\n", result.stderr)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertNotIn(" passed, ", result.stdout)
        self.assertNotIn("reached", result.stdout)

    def test_stuck_test_is_reported(self):
        head = "(import-macros :@taro/test)\n(local t (require :@lune/task))\n"
        fails, stuck = "(deftest fails (assert-eq 1 2))\n", "(deftest held (coroutine.yield))\n"
        late = "(deftest held (t.wait 0.1) (coroutine.yield))\n"
        after = '(deftest after (print "reached"))\n'
        for name, before, tests, where in [
                ("first", True, stuck + after, "z_test.taro:3:15"),
                ("middle", False, fails + stuck + after, "z_test.taro:4:15"),
                ("last, after a wait", False, fails + late, "z_test.taro:4:28"),
                ("a yield that pcall calls", False, fails + "(deftest held (pcall coroutine.yield))\n" + after, "z_test.taro:4:15")]:
            with self.subTest(name):
                self.write("a_test.taro", head + fails if before else head)
                self.write("z_test.taro", head + tests)
                result = self.taro("test")
                self.assert_stuck(result, where, "the test held")
                self.assertIn("FAIL fails\n", result.stdout)

    def test_stuck_loading_of_a_test_file_is_reported(self):
        head = '(import-macros :@taro/test)\n(deftest never (print "reached"))\n'
        self.write("a_test.taro", head + "(coroutine.yield)\n")
        self.assert_stuck(self.taro("test"), "a_test.taro:3:1", "loading a_test.taro")
        self.write("stuck.taro", "(coroutine.yield)\n")
        self.write("a_test.taro", head + "(require :./stuck)\n")
        self.assert_stuck(self.taro("test"), "stuck.taro:1:1", "loading a_test.taro")

    def test_stuck_function_is_reported_by_test_auto(self):
        self.write("a.taro", "(fn held [n: number] -> number (coroutine.yield) n)\n{: held}\n")
        result = self.taro("test", "--auto")
        self.assertIn(f"a.taro:1:32: a call of held {self.STUCK}\n", result.stderr)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.write("a.taro", "(coroutine.yield)\n(fn held [n: number] -> number n)\n{: held}\n")
        result = self.taro("test", "--auto")
        self.assertIn(f"a.taro:1:1: loading a.taro {self.STUCK}\n", result.stderr)
        self.assertEqual(result.returncode, 1, result.stderr)

    def test_resumed_test_goes_on(self):
        # Resumed long before the run would say anything, and long after.
        for seconds, said in [(0.1, False), (6, True)]:
            with self.subTest(seconds=seconds):
                self.write("a_test.taro", f"""(import-macros :@taro/test)
(local t (require :@lune/task))
(deftest resumed
  (local me (coroutine.running))
  (t.delay {seconds} (fn [] (t.spawn me)))
  (coroutine.yield))
(deftest after (assert-eq 1 1))
""")
                result = self.taro("test")
                self.assertEqual(self.STUCK in result.stderr, said, result.stderr)
                self.assertEqual(result.stdout, "2 tests, 2 passed, 0 failed\n")
                self.assertEqual(result.returncode, 0, result.stderr)

    def test_a_wait_that_is_not_the_tests_own_yield_is_not_reported(self):
        # Each takes longer than the time after which a yield is reported. The calls of Lune are
        # known by a mark of its own, and this fails where a later Lune has another.
        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(handler, *args):
                pass

            def answer(handler, status, body):
                handler.send_response(status)
                handler.send_header("Content-Type", "application/json")
                handler.send_header("Content-Length", str(len(body)))
                handler.end_headers()
                handler.wfile.write(body)

            def do_GET(handler):
                time.sleep(3)
                handler.answer(200, b"slow")

            def do_DELETE(handler):
                handler.answer(200, b"")

            def do_POST(handler):
                message = json.loads(handler.rfile.read(int(handler.headers["content-length"])))
                if "id" not in message:
                    return handler.answer(202, b"")
                if message["method"] == "server/discover":
                    return handler.answer(404, b"{}")
                if message["method"] == "initialize":
                    result = {"protocolVersion": message["params"]["protocolVersion"], "capabilities": {},
                              "serverInfo": {"name": "slow", "version": "1"}}
                else:
                    time.sleep(3)
                    result = {"content": [{"type": "text", "text": "called"}]}
                handler.answer(200, json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}).encode())

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        url = f"http://127.0.0.1:{server.server_port}"
        self.write("sleeps.luau", 'require("@lune/task").wait(3)\n')
        self.write("a_test.taro", f"""(import-macros :@taro/test)
(local t (require :@lune/task))
(local mcp (require :@taro/mcp))
(deftest waits (t.wait 3))
(deftest runs (assert-eq true (. (process.exec "lune" ["run" "sleeps.luau"]) :ok)))
(deftest asks (assert-eq "slow" (. (net.request "{url}/") :body)))
(deftest calls
  (mcp.with-client {{:url "{url}/mcp" :timeout 30}}
    (fn [client] (assert-eq "called" (. (client.call-tool :slow) :text)))))
(deftest generates
  (local next-one (coroutine.wrap (fn [] (coroutine.yield 1) (coroutine.yield 2))))
  (assert-eq 1 (next-one))
  (t.wait 3)
  (assert-eq 2 (next-one)))
""")
        result = self.taro("test")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("5 tests, 5 passed, 0 failed\n", "", 0))

    def test_a_yield_without_a_place_is_reported_by_its_name(self):
        head = "(import-macros :@taro/test)\n(local t (require :@taro/test))\n(local luau (require :@lune/luau))\n"
        # Called by the run itself, handed to a library, and called from a chunk with a name of its own.
        for name, source, where in [
                ("registered", '(t.register "held" coroutine.yield)\n', ""),
                ("in a library", '(t.register "held" (fn [] (t.run-testing "x" coroutine.yield)))\n', "a_test.taro:4:27: "),
                ("generated", '(t.register "held" (luau.load "coroutine.yield()" {:debugName "=generated"}))\n', "")]:
            with self.subTest(name):
                self.write("a_test.taro", head + source)
                result = self.taro("test")
                self.assertTrue(result.stderr.startswith(f"{where}the test held {self.STUCK}\n"), result.stderr)
                self.assertEqual(result.returncode, 1, result.stderr)

    def test_loading_and_tests_share_a_thread(self):
        self.write("a_test.taro", """(import-macros :@taro/test)
(local t (require :@lune/task))
(local here (coroutine.running))
(deftest same (assert-eq here (coroutine.running)))
(deftest waits (t.wait 0.1))
(deftest still (assert-eq here (coroutine.running)))
; A resume from a test that is over starts nothing and ends nothing.
(deftest resumes-late (t.delay 0.05 (fn [] (t.spawn here))))
(deftest waits-on (t.wait 0.2))
(deftest last (assert-eq here (coroutine.running)))
""")
        self.write("b_test.taro", "(import-macros :@taro/test)\n(deftest passes (assert-eq 1 1))\n")
        result = self.taro("test")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("7 tests, 7 passed, 0 failed\n", "", 0))
        self.write("a.taro", """(local here (coroutine.running))
; Not an assertion, which --auto takes for the function's refusal of its argument.
(fn same [n: number] -> number (local none: any nil) (if (= here (coroutine.running)) n (. none :x)))
{: same}
""")
        result = self.taro("test", "--auto")
        self.assertIn("1 function, 1 passed, 0 failed", result.stdout)
        self.assertEqual(result.returncode, 0, result.stdout)

    def test_cancelled_test_fails_and_the_run_goes_on(self):
        head = "(import-macros :@taro/test)\n(local t (require :@lune/task))\n"
        self.write("dep.taro", "(local t (require :@lune/task))\n(t.wait 0.2)\n{:value 1}\n")
        self.write("a_test.taro", head + """(deftest bad (assert-eq 1 2))
(deftest cancelled
  (local me (coroutine.running))
  (t.delay 0.05 (fn [] (t.cancel me)))
  (testing "a part"
    (local dep (require :./dep))))
(deftest after (assert-eq 1 (. (require :./dep) :value)))
(deftest last (assert-eq 2 3))
""")
        result = self.taro("test")
        self.assertEqual(result.stdout,
                         "FAIL bad\n  a_test.taro:3:14: 2: expected 1, got 2\n"
                         "FAIL cancelled\n  its thread was cancelled\n"
                         "FAIL last\n  a_test.taro:10:15: 3: expected 2, got 3\n"
                         "4 tests, 1 passed, 3 failed\n")
        self.assertEqual((result.stderr, result.returncode), ("", 1))

    def test_testing_descriptions_go_with_a_cancelled_thread_only(self):
        head = "(import-macros :@taro/test)\n(local t (require :@lune/task))\n"
        self.write("a_test.taro", head + """(local me (coroutine.running))
(t.delay 0.05 (fn [] (t.cancel me)))
(testing "unwound file" (t.wait 0.2))
""")
        self.write("b_test.taro", "(import-macros :@taro/test)\n(assert-eq 1 2)\n")
        result = self.taro("test")
        self.assertIn("ERROR b_test.taro\n  b_test.taro:2:1: 2: expected 1, got 2\n", result.stdout)
        self.assertNotIn("unwound", result.stdout)
        # One that another thread is still in stays when the next test starts. The flags order the two.
        (self.directory / "a_test.taro").unlink()
        self.write("b_test.taro", head + """(var inside false)
(var began false)
(deftest starts
  (t.spawn (fn [] (testing "elsewhere" (set inside true) (while (not began) (t.wait 0.01)) (assert-eq 1 2)) nil))
  (while (not inside) (t.wait 0.01)))
(deftest waits (set began true) (t.wait 0.3))
""")
        result = self.taro("test")
        self.assertIn("elsewhere: 2: expected 1, got 2", result.stderr)
        self.assertEqual(result.stdout, "2 tests, 2 passed, 0 failed\n")

    def test_cancelled_loading_of_a_test_file_fails_and_the_run_goes_on(self):
        head = "(import-macros :@taro/test)\n(local t (require :@lune/task))\n"
        self.write("a_test.taro", head + """(local me (coroutine.running))
(t.delay 0.05 (fn [] (t.cancel me)))
(t.wait 0.2)
(deftest never (assert-eq 1 2))
""")
        self.write("b_test.taro", "(import-macros :@taro/test)\n(deftest passes (assert-eq 1 1))\n")
        result = self.taro("test")
        self.assertEqual((result.stdout, result.stderr, result.returncode), (
            "ERROR a_test.taro\n  its thread was cancelled\n1 test, 1 passed, 0 failed, 1 file did not load\n", "", 1))

    def test_cancelled_waits_and_exits_in_tests_are_as_before(self):
        head = "(import-macros :@taro/test)\n(local t (require :@lune/task))\n"
        self.write("a_test.taro", head + """(deftest cancels
  (local worker (t.spawn (fn [] (t.wait 2) nil)))
  (t.wait 0.1)
  (t.cancel worker))
(deftest goes-on (t.wait 3) (assert-eq 1 1))
""")
        result = self.taro("test")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("2 tests, 2 passed, 0 failed\n", "", 0))
        self.write("a_test.taro", head + "(deftest leaves (t.wait 0.1) (process.exit 3))\n")
        result = self.taro("test")
        self.assertEqual((result.stdout, result.stderr, result.returncode), ("", "", 3))

    # Folders that make a path of more than 300 bytes, each short enough for a file system.
    DEEP = "/".join(["d" * 60] * 5)

    def long_files(self, files):
        try:
            self.files(files)
        except OSError as problem:
            self.skipTest(f"the system refuses to make the file: {problem}")

    def test_errors_in_a_file_with_a_long_path(self):
        path = f"{self.DEEP}/main.taro"
        raised = '(fn deep []\n  (print (debug.traceback))\n  (local (ok problem) (pcall (fn [] (error "caught"))))\n  (print problem)\n  (error "boom"))\n(deep)\n'
        self.long_files({path: raised, "short.taro": raised,
                         f"{self.DEEP}/dep.taro": '(error "in dep")\n',
                         f"{self.DEEP}/plain.luau": 'local one = 1\nerror("in luau")\n',
                         f"{self.DEEP}/uses.taro": "(require :./dep)\n",
                         f"{self.DEEP}/uses_luau.taro": "(require :./plain)\n"})
        short = self.taro("short.taro").stdout.splitlines()
        result = self.taro(path)
        self.assertEqual((result.returncode, result.stderr), (1, f"{path}:5:3: boom\n"))
        lines = result.stdout.splitlines()
        self.assertIn(f"{path}:3:37: caught", lines)
        # A traceback has the lines of the Luau, as for any file, after a name that ends as the path does.
        self.assertEqual(short[0], '[string "short.taro"]:3 function deep')
        self.assertRegex(lines[0], r'^\[string "\.\.\./[d/]*/main\.taro#1"\]:3 function deep$')
        for name, error in [("uses", "dep.taro:1:1: in dep"), ("uses_luau", "plain.luau:2: in luau")]:
            with self.subTest(required=name):
                self.assertEqual(self.taro(f"{self.DEEP}/{name}.taro").stderr, f"{self.DEEP}/{error}\n")

    def test_a_failing_test_and_a_limit_in_a_file_with_a_long_path(self):
        test, limit = f"{self.DEEP}/one_test.taro", f"{self.DEEP}/limit.taro"
        self.long_files({
            test: '(import-macros {: deftest} :@taro/test)\n(deftest one\n  (error "in a test"))\n',
            limit: "(fn f []\n" + "".join(f"  (local a{i} (math.random))\n" for i in range(201))
                   + "  [" + " ".join(f"a{i}" for i in range(201)) + "])\n(f)\n"})
        result = self.taro("test", test)
        self.assertEqual(result.stdout.splitlines()[:2], ["FAIL one", f"  {test}:3:3: in a test"])
        result = self.taro("check", limit)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{limit}:202:3: too many locals in one function", result.stderr)

    def test_the_longest_path_that_luau_keeps(self):
        # Luau keeps 255 bytes of [string "name"]: 244 of the name.
        for folder in ["d" * 60, "\u00e9" * 30]:
            for size in [244, 245]:
                with self.subTest(folder=folder[0], size=size):
                    folders = f"{folder}/" * 3
                    path = folders + "f" * (size - len(folders.encode()) - len(".taro")) + ".taro"
                    self.assertEqual(len(path.encode()), size)
                    self.long_files({path: '(print (debug.info 1 "s"))\n(error "boom")\n'})
                    result = self.taro(path)
                    self.assertEqual((result.returncode, result.stderr), (1, f"{path}:2:1: boom\n"))
                    # Only the longer one gets another chunk name.
                    self.assertEqual(result.stdout.startswith(f'[string "{path}"]'), size == 244, result.stdout)


if __name__ == "__main__":
    unittest.main()
