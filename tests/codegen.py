"""End-to-end checks against the Luau analyzer and native backend."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parent.parent

# With TARO_BIN set to a taro executable, such as the one built from runner/, every
# `lune run cli.luau ...` in these tests runs that executable instead.
TARO_BIN = os.environ.get("TARO_BIN")
if TARO_BIN:
    _subprocess_run = subprocess.run

    def _run_taro_bin(args, *rest, **kwargs):
        if not isinstance(args, str):
            args = [str(arg) for arg in args]
            if args[:2] == ["lune", "run"] and len(args) > 2 and Path(args[2]).name == "cli.luau":
                args = [TARO_BIN, *args[3:]]
        return _subprocess_run(args, *rest, **kwargs)

    subprocess.run = _run_taro_bin


def run(*args, check=True, input=None, cwd=ROOT):
    result = subprocess.run(args, cwd=cwd, text=True, capture_output=True, input=input)
    if check and result.returncode != 0:
        raise AssertionError(f"{args} exited with {result.returncode}:\n{result.stdout}{result.stderr}")
    return result


class CodegenTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        # Resolved, so that Windows gives the long form of the path, not RUNNER~1.
        self.directory = Path(temp.name).resolve()

    def compile(self, program, *flags):
        source = self.directory / "case.taro"
        target = self.directory / "case.luau"
        source.write_text(program)
        target.write_text(run("lune", "run", "cli.luau", "-c", *flags, source).stdout)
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
            (local value 42)
            (let [nums: [number] [(unbox {: value})]]
              (print label (apply fallback (. nums 1))))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["ok", "42"])

    def test_imperative_forms(self):
        target = self.compile("""
            (type-alias Counter {:count number})
            (local Counter {})
            (fn Counter.new [] -> Counter {:count 0})
            (fn Counter.bump [c: Counter by: number] (set c.count (+ c.count by)))
            (fn @native total [xs: [number]] -> number
              (var sum 0)
              (each [_ x xs] (set sum (+ sum x)))
              (for [i: number 1 3] (set sum (* sum i)))
              (while (> sum 100) (set sum (- sum 100)))
              sum)
            (fn sign [n: number] -> string (if (< n 0) :neg (= n 0) :zero :pos))
            (let [c (Counter.new)]
              (each [k: string v: number (:: {:a 1 :b 2} {[string] number})] (Counter.bump c v))
              (when (> c.count 0) (print (sign c.count) (: "ok" :upper)))
              (print c.count (total [3 4 5])))
        """)
        code = target.read_text()
        self.assertNotIn("function()", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["pos", "OK", "3", "72"])

    def test_destructuring_types(self):
        target = self.compile("""
            (type-alias Point {:x number :y number})
            (fn @native dist2 [{: x : y}: Point] -> number (+ (* x x) (* y y)))
            (fn head [[first & rest]: [number]] -> number (+ first (# rest)))
            (let [[a: number b] [3 4]
                  {:x px &as p}: Point {:x 1 :y 2}]
              (each [_ {: x : y}: Point (ipairs [p {:x 5 :y 6}])] (print x y))
              (print (dist2 {:x a :y b}) (head [10 20 30]) px p.y))
        """)
        code = target.read_text()
        self.assertNotIn("function()", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["1", "2", "5", "6", "25", "12", "1", "2"])

    def test_varargs(self):
        target = self.compile("""
            (fn @native total [...: number] -> number
              (var sum 0)
              (each [_ x (ipairs [...])] (set sum (+ sum x)))
              sum)
            (fn log [label: string ...: number] (print label (select "#" ...) (total ...)))
            (log "n" 1 2 3)
        """)
        code = target.read_text()
        self.assertNotIn("function()", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["n", "3", "6"])

    def test_multiple_values(self):
        target = self.compile("""
            (fn @native divmod [a: number b: number] -> (values number number)
              (values (// a b) (% a b)))
            (fn safe-div [a: number b: number] -> (values boolean number)
              (if (= b 0) (values false 0) (values true (/ a b))))
            (fn wrap [a: number b: number] -> (values number number) (divmod a b))
            (local (q: number r) (wrap 17 5))
            (var (ok n) (safe-div 1 0))
            (set (ok n) (safe-div 9 3))
            (print q r ok n)
        """)
        code = target.read_text()
        self.assertIn("local function divmod(a: number, b: number): (number, number)", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["3", "2", "true", "3"])

    def test_spread_values(self):
        target = self.compile("""
            (fn sum [...: number] -> number
              (accumulate [s 0 _ x (ipairs [...])] (+ s x)))
            (fn bounds [xs: [number]] -> (values number number)
              (values (math.min (table.unpack xs)) (math.max (table.unpack xs))))
            (local xs [3 9 4])
            (local both: [number] [0 (bounds xs)])
            (local one: number (math.abs (pick-values 1 (bounds xs))))
            (print (sum (table.unpack xs)) (# both) one (string.format "%d-%d" (bounds xs)))
        """)
        code = target.read_text()
        self.assertIn("sum(table.unpack(xs))", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["16", "3", "3", "3-9"])

    def test_case(self):
        target = self.compile("""
            (type-alias Shape (| {:kind "circle" :r number} {:kind "rect" :w number :h number}))
            (fn @native area [shape: Shape] -> number
              (case shape
                {:kind :circle : r} (* 3 r r)
                {:kind :rect : w : h} (* w h)
                _ 0))
            (fn safe [n: number] -> string
              (case (pcall (fn [] (if (> n 0) n (error "neg"))))
                (true v) (.. "ok " v)
                (_ ?msg) "err"))
            (fn sum-two [xs: [number]] -> number
              (match xs
                (where [a b] (< a b)) (+ a b)
                [a] a
                _ 0))
            (fn label [x: (| string number)] -> string
              (case x
                (or :a :b) "letter"
                (or 1 2) "small"
                _ "other"))
            (fn positive [r: [any]] -> number
              (case r
                (where (or [:ok v] [:done v]) (> v 0)) v
                _ 0))
            (print (area {:kind :circle :r 1}) (area {:kind :rect :w 2 :h 3})
                   (safe 1) (safe -1) (sum-two [1 2]) (sum-two [5]) (sum-two [])
                   (label :b) (label 2) (label 9) (positive [:done 4]) (positive [:ok -1]))
        """)
        code = target.read_text()
        # Clauses share the table test, so strict Luau refines the union once (#30).
        self.assertIn('if type(shape) == "table" then\n\t\tif shape.kind == "circle" then\n\t\t\tif shape.r ~= nil then', code)
        self.assertEqual(code.count('type(shape) == "table"'), 1)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["3", "6", "ok", "1", "err", "3", "5", "0",
                          "letter", "small", "other", "4", "0"])

    def test_case_on_recursive_union(self):
        # A tag test and a presence test in one condition made later clauses fail (#120).
        target = self.compile("""
            (type-alias Expr (| {:kind :num :value number}
                                {:kind :var :name string}
                                {:kind :neg :arg Expr}
                                {:kind :bin :op string :lhs Expr :rhs Expr}
                                {:kind :call :name string :args [Expr]}
                                {:kind :assign :name string :value Expr}))
            (fn show [e: Expr] -> string
              (case e
                {:kind :num : value} (tostring value)
                {:kind :var : name} name
                {:kind :neg : arg} (.. "(- " (show arg) ")")
                {:kind :bin : op : lhs : rhs} (.. "(" op " " (show lhs) " " (show rhs) ")")
                {:kind :call : name : args} (.. "(" name " " (tostring (# args)) ")")
                {:kind :assign : name : value} (.. "(set " name " " (show value) ")")))
            (fn names [e: Expr out: [string]] -> [string]
              (case e
                {:kind :var : name} (table.insert out name)
                {:kind :neg : arg} (names arg out)
                {:kind :bin : lhs : rhs} (do (names lhs out) (names rhs out))
                {:kind :assign : name : value} (do (table.insert out name) (names value out))
                {:kind :call} (table.insert out "call"))
              out)
            (local e: Expr {:kind :assign :name :x
                            :value {:kind :bin :op :+ :lhs {:kind :var :name :y}
                                    :rhs {:kind :neg :arg {:kind :num :value 2}}}})
            (print (show e) (table.concat (names e []) ","))
            (print (case (:: {:kind :num} any) {:kind :num : value} value {:kind :num} :bare _ :none))
        """)
        code = target.read_text()
        self.assertNotIn('e.kind == "assign" and', code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.splitlines(), ["(set x (+ y (- 2)))\tx,y", "bare"])

    def test_case_in_typed_function(self):
        # Where the declared result type rules out nil, a case that matches nothing raises
        # instead of returning nil, so clauses that cover a union check strictly (#44).
        target = self.compile("""
            (type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number}))
            (fn area [shape: Shape] -> number
              (case shape
                {:kind :circle : r} (* 3 r r)
                {:kind :rect : w : h} (* w h)))
            (fn small [x: number] -> number?
              (case x 1 10))
            (local (ok err) (pcall area (:: {:kind :tri} any)))
            (print (area {:kind :circle :r 1}) (small 2) ok (string.match (tostring err) "no case matched"))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["3", "nil", "false", "no", "case", "matched"])

    def test_operator_arity(self):
        # Chained comparisons and one-operand arithmetic check strictly (#59).
        target = self.compile("""
            (fn between [lo: number x: number hi: number] -> boolean (< lo x hi))
            (fn next-n [n: number] -> number (+ n 1))
            (fn ordered [a: number b: number] -> boolean (<= a (next-n a) (next-n b)))
            (print (between 1 2 3) (between 1 5 3) (ordered 1 2) (+ 5) (/ 4) (+) (.. "x"))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["true", "false", "true", "5", "0.25", "0", "x"])

    def test_comprehensions(self):
        # Luau infers the collected types, so strict analysis checks their uses (#33).
        target = self.compile("""
            (local scores: {[string] number} {:ann 3 :bo 7 :cy 5})
            (fn passing [t: {[string] number}] -> {[string] number}
              (collect [name score (pairs t)] (when (> score 4) (values name score))))
            (fn squares [n: number] -> [number]
              (fcollect [i 1 n] (* i i)))
            (fn total [xs: [number]] -> number
              (accumulate [sum 0 _ x (ipairs xs)] (+ sum x)))
            (local names (icollect [name _ (pairs (passing scores))] name))
            (table.sort names)
            (local best: string (accumulate [best "" name score (pairs scores) &until (= best :bo)]
                                  (if (> score (or (. scores best) 0)) name best)))
            (fn range [xs: [number]] -> (values number number)
              (accumulate [(lo: number hi: number) (values math.huge (- math.huge)) _ x (ipairs xs)]
                (values (math.min lo x) (math.max hi x))))
            (local (lo hi) (range [4 1 8]))
            (print (table.concat names ",") (total (squares 3))
                   (faccumulate [n 1 i 1 5] (* n i)) (# best) (.. lo "-" hi))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["bo,cy", "14", "120", "2", "1-8"])
        wrong = self.compile("""
            (local xs [1 2 3])
            (local labels: [string] (icollect [_ x (ipairs xs)] (* x 2)))
            labels
        """)
        result = run("luau-analyze", wrong, check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("string", result.stdout + result.stderr)

    def test_threading(self):
        # Each -?> and ?. step is narrowed to a non-nil value, so strict analysis accepts it (#34, #35).
        target = self.compile("""
            (type-alias Inner {:b number})
            (type-alias Outer {:a (| Inner nil)})
            (fn find [x: (| Outer nil)] -> number?
              (-?> x (. :a) (. :b)))
            (fn find2 [x: (| Outer nil)] -> number?
              (?. x :a :b))
            (fn label [n: number] -> string
              (->> n (string.format "%03d") (.. "#")))
            (local log: [string] (doto [] (table.insert :x) (table.insert :y)))
            (print (find {:a {:b 7}}) (find {:a nil}) (find nil) (label 7) (table.concat log ",")
                   (find2 {:a {:b 8}}) (find2 nil))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["7", "nil", "nil", "#007", "x,y", "8", "nil"])

    def test_hash_functions(self):
        # A typed slot gives a hash function's arguments their types (#38).
        target = self.compile("""
            (local inc: (-> [number] number) #(+ $1 1))
            (fn apply [f: (-> [number] number) x: number] -> number (f x))
            (fn map [xs: [number] f: (-> [number] number)] -> [number]
              (icollect [_ x (ipairs xs)] (f x)))
            (print (inc 1) (apply #(* $ 2) 5) (table.concat (map [1 2 3] #(+ $1 10)) ","))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["2", "10", "11,12,13"])

    def test_case_try(self):
        # Each step's value is matched before the next runs; catch sees the first failure (#40).
        target = self.compile("""
            (fn half [n: number] -> (values number? string?)
              (if (= (% n 2) 0) (values (/ n 2) nil) (values nil (.. "odd: " n))))
            (fn quarter [n: number] -> (values number? string?)
              (case-try (half n)
                h (half h)
                q (values q nil)
                (catch (nil err) (values nil err) _ (values nil nil))))
            (fn eighth [n: number] -> number?
              (case-try (half n)
                h (half h)
                q (/ q 2)))
            (local (_ err) (quarter 6))
            (print (quarter 8) err (eighth 16) (eighth 4))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split("\t"),
                         ["2", "odd: 3", "2", "0.5\n"])

    def test_literals(self):
        target = self.compile(r"""
            (local mask: number 0xff_ff)
            (local flags: number 0b1010)
            (local big: number 1_000_000)
            (local text: string "\x41\66\u{48}\z
                                 é\255")
            (print mask flags big (# text) (text:sub 1 3))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(),
                         ["65535", "10", "1000000", "6", "ABH"])

    def test_loop_control(self):
        target = self.compile("""
            (fn first-even [xs: [number]] -> number?
              (var found: number? nil)
              (each [_ x (ipairs xs)]
                (when (= (% x 2) 0)
                  (set found x)
                  (break)))
              found)
            (fn odd-sum [n: number] -> number
              (var total 0)
              (for [i 1 n]
                (when (= (% i 2) 0) (continue))
                (set total (+ total i)))
              total)
            (fn prefix-sum [xs: [number] limit: number] -> number
              (var total 0)
              (each [_ x (ipairs xs) &until (> x limit)]
                (set total (+ total x)))
              total)
            (print (first-even [1 3 4 5]) (odd-sum 5) (prefix-sum [1 2 3 4 5] 3))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["4", "9", "6"])

    def test_statement_forms_in_expressions(self):
        target = self.compile("""
            (fn score [xs: [number] bonus: boolean] -> number
              (local total: number (do (var n 0) (each [_ x (ipairs xs)] (set n (+ n x))) n))
              (local extra (if bonus (do (print :bonus) 10) 0))
              (local label: string (.. "s" (case total 6 (let [s "six"] s) _ "other")))
              (+ total extra (# label)))
            (fn fallback [x: number?] -> number (or x (do (local d 5) d)))
            (fn next-of [x: number?] -> number? (and x (do (local y (+ x 1)) y)))
            (fn count [...: number] -> number
              (+ 0 (do (local t [...]) (# t))))
            (var i 0)
            (while (do (set i (+ i 1)) (< i 3)) (print i))
            (print (score [1 2 3] true) (count 1 2 3) (and (> i 0) (let [j (* i 2)] j)) (fallback nil) (next-of 1))
        """)
        self.assertNotIn("(function(", target.read_text())
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["1", "2", "bonus", "20", "3", "6", "5", "2"])

    def test_check_reports_source_positions(self):
        source = self.directory / "bad.taro"
        source.write_text(
            '(fn square [n: number] -> number\n'
            '  (* n n))\n'
            '(print (square\n'
            '         "wrong"))\n'
            '(local y: string\n'
            '  (square 2))\n'
            '(print y)\n'
        )
        result = run("lune", "run", "cli.luau", "check", source, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr.splitlines(), [
            f"{source.as_posix()}:4:10: TypeError: Expected this to be 'number', but got 'string'",
            f"{source.as_posix()}:6:3: TypeError: Expected this to be 'string', but got 'number'",
        ])
        self.assertEqual(sorted(p.name for p in self.directory.iterdir()), ["bad.taro"])

        source.write_text("(print (+ 1 2))\n")
        result = run("lune", "run", "cli.luau", "check", "--native", source, check=False)
        self.assertEqual((result.returncode, result.stderr), (0, ""))

    def test_check_workarounds(self):
        # The rows of "Writing code that passes `check`" in docs/reference.md: each program fails
        # `check` with the diagnostic, and its fix passes. When a Luau upgrade makes a program pass,
        # remove its row there and here.
        core = "(local c (require :@taro/core))\n(export-type Item {:n number})\n(local xs: [Item] [{:n 1} {:n 2}])\n"
        token = '(export-type Token (| {:kind "num" :value number} {:kind "op" :op string}))\n(local toks: [Token] [])\n'
        node = ('(export-type Node (| {:kind "num" :value number} {:kind "bin" :op string :left Node :right Node}))\n'
                '(fn parse [op: string] -> Node\n  (var lhs: Node {:kind :num :value 1})\n')
        stack = ('(export-type Stack<T> {:items [T]})\n(local Stack {})\n'
                 '(fn Stack.new<T> [] -> (of Stack T) {:items []})\n')
        optional = "(type-alias T {:a number :b (| string nil)})\n"
        rows = [
            ('(fn f [x: string] (case x :a "one" _ nil))\n(f :a)\n',
             "Expected this to be 'string', but got 'nil'",
             '(fn f [x: string] -> string? (case x :a "one" _ nil))\n(f :a)\n'),
            ('(fn f [x: string] (when (= x :a) (print x) "one"))\n(f :a)\n',
             "Expected this to be 'string', but got 'nil'",
             '(fn f [x: string] -> string? (when (= x :a) (print x) "one"))\n(f :a)\n'),
            ('(fn f [x: number] (case x 1 (print "one") 2 (print "two")))\n(f 1)\n',
             "Expected this to be '()', but got 'nil'",
             '(fn f [x: number] (case x 1 (print "one") 2 (print "two")) nil)\n(f 1)\n'),
            ('(fn f [x: number] (when (= x 1) (print "a") (print "one")))\n(f 1)\n',
             "Expected this to be '()', but got 'nil'",
             '(fn f [x: number] (when (= x 1) (print "a") (print "one")) nil)\n(f 1)\n'),
            (token + "(table.insert toks {:kind :num :value 1})\ntoks\n",
             "Expected the indexer result to be exactly `{ kind: string, value: number }`",
             token + "(local t: Token {:kind :num :value 1})\n(table.insert toks t)\n"
             "(fn push [t: Token] (table.insert toks t))\n(push {:kind :op :op :+})\ntoks\n"),
            (core + "(print (c.map #(* 2 $.n) xs))\n",
             "Consider annotating the return",
             core + "(print (c.map (fn [x: Item] (* 2 x.n)) xs))\n"),
            ("(local c (require :@taro/core))\n(print (c.map #(* 2 $) [1 2]))\n",
             "Consider placing the following annotations on the arguments",
             "(local c (require :@taro/core))\n(print (c.map (fn [x: number] (* 2 x)) [1 2]))\n"),
            (core + "(print (c.reduce #(+ $1 $2.n) 0 xs))\n",
             "Operator '+' could not be applied",
             core + "(print (c.reduce (fn [sum: number x: Item] (+ sum x.n)) 0 xs))\n"),
            (core + "(print (c.sort-by #(- $.n) xs))\n",
             "Operator '-' could not be applied to operand of type unknown",
             core + "(print (c.sort-by (fn [x: Item] (- x.n)) xs))\n"),
            ("(local empty? #(= 0 (# $)))\n(print (empty? []))\n",
             "Operator '#' could not be applied to operand of type unknown",
             "(local empty?: (-> [[any]] boolean) #(= 0 (# $)))\n(print (empty? []))\n"),
            ("(local m {})\n(set m.a 1)\n(each [k v (pairs m)] (print k (+ v 1)))\n",
             "Operator '+' could not be applied to operands of types unknown and number",
             "(local m: {[string] number} {})\n(set m.a 1)\n(each [k v (pairs m)] (print k (+ v 1)))\n"),
            ("(local m (doto {} (tset :a 1)))\n(each [k v (pairs m)] (print k (+ v 1)))\n",
             "Operator '+' could not be applied to operands of types unknown and number",
             "(local m: {[string] number} {})\n(tset m :a 1)\n(each [k v (pairs m)] (print k (+ v 1)))\n"),
            ("(each [k v {:a 1}] (print k v))\n",
             "Cannot iterate over a table without indexer",
             "(each [k v (pairs {:a 1})] (print k v))\n"),
            (node + "  (when (~= op :=)\n    (set lhs {:kind :bin : op :left lhs :right lhs}))\n  lhs)\nparse\n",
             'op: string & ~"="',
             node + "  (when (~= op :=)\n    (local next: Node {:kind :bin : op :left lhs :right lhs})\n"
             "    (set lhs next))\n  lhs)\nparse\n"),
            ('(fn f [s: {[string] any}] -> any\n  (if (= (type s.e) "table") (. s.e 1) nil))\n(print (f {:e [1]}))\n',
             "Cannot add indexer to table 'table'",
             '(fn f [s: {[string] any}] -> any\n  (local e s.e)\n  (if (= (type e) "table") (. e 1) nil))\n'
             '(fn g [s: {[string] any}] -> any\n  (if (= (type s.e) "table") (. (:: s.e [any]) 1) nil))\n'
             '(print (f {:e [1]}) (g {:e [1]}))\n'),
            ('(local c (require :@taro/core))\n(fn f [s: {[string] any}] -> [string]\n'
             '  (if (= (type s.e) "table") (c.map tostring s.e) []))\n(print (# (f {:e [1]})))\n',
             "Expected this to be '{unknown}', but got 'table'",
             '(local c (require :@taro/core))\n(fn f [s: {[string] any}] -> [string]\n'
             '  (local e s.e)\n  (if (= (type e) "table") (c.map tostring e) []))\n(print (# (f {:e [1]})))\n'),
            (optional + "(local t {:a 1})\n(local xs: [T] [t])\n(print (# xs))\n",
             "Expected this to be 'T', but got 't'",
             optional + "(local t: T {:a 1})\n(local u {:a 1 :b (:: nil (| string nil))})\n"
             "(local xs: [T] [t u {:a 1}])\n(print (# xs))\n"),
            (stack + "(local s: (of Stack number) (Stack.new))\n(table.insert s.items 1)\ns\n",
             "'Stack<unknown>'",
             stack + "(local s (:: (Stack.new) (of Stack number)))\n(table.insert s.items 1)\ns\n"),
        ]
        source = self.directory / "main.taro"
        for program, diagnostic, fix in rows:
            with self.subTest(program=program):
                source.write_text(program, newline="\n")
                result = run("lune", "run", "cli.luau", "check", source, check=False)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(diagnostic, result.stderr)
                source.write_text(fix, newline="\n")
                result = run("lune", "run", "cli.luau", "check", source, check=False)
                self.assertEqual((result.returncode, result.stderr), (0, ""))

    def test_check_maps_required_modules(self):
        # luau-analyze names a required module by its absolute path in the mirror (#121).
        project = self.directory / "req"
        project.mkdir()
        (project / "lib.taro").write_text("(fn f [x: number] -> string x)\n{: f}\n")
        (project / "main.taro").write_text("(local lib (require :./lib))\n(print (lib.f 1))\n")
        expected = ["lib.taro:1:29: TypeError: Expected this to be 'string', but got 'number'"]
        for paths in (["main.taro"], ["."], ["main.taro", "lib.taro"]):
            result = run("lune", "run", ROOT / "cli.luau", "check", *paths, check=False, cwd=project)
            self.assertEqual(result.returncode, 1)
            self.assertEqual(result.stderr.splitlines(), expected, paths)

    def test_multi_file_build_and_check(self):
        project = self.directory / "project"
        (project / "shapes").mkdir(parents=True)
        (project / "lib").mkdir()
        (project / "lib" / "scale.luau").write_text(
            '--!strict\nreturn { factor = 2 }\n')
        # In an init module, "./" names siblings of its directory and "@self/" files inside it.
        (project / "shapes" / "init.taro").write_text(
            '(export-type Square {:side number})\n'
            '(local scale (require :./lib/scale))\n'
            '(local corners (require :@self/corners))\n'
            '(fn area [s: Square] -> number (* s.side s.side scale.factor))\n'
            '{:area area :corners corners.square}\n')
        (project / "shapes" / "corners.taro").write_text('{:square 4}\n')
        main = project / "main.taro"
        main.write_text(
            '(local shapes (require :./shapes))\n'
            '(local s: shapes.Square {:side 3})\n'
            '(print (.. (shapes.area s) "/" shapes.corners))\n')

        out = self.directory / "out"
        result = run("lune", "run", "cli.luau", "build", project, "-o", out)
        self.assertEqual(result.stderr, f"compiled 3 .taro files to {out.as_posix()}\n")
        self.assertEqual(sorted(p.relative_to(out).as_posix() for p in out.rglob("*.luau")),
                         ["lib/scale.luau", "main.luau", "shapes/corners.luau", "shapes/init.luau"])
        # luau on Windows cannot resolve requires from a module given by an absolute path.
        self.assertEqual(run("luau", "--codegen", "main.luau", cwd=out).stdout, "18/4\n")
        self.assertEqual(run("lune", "run", "cli.luau", "run", main).stdout, "18/4\n")

        for target in [project, main]:
            with self.subTest(target=target.name):
                result = run("lune", "run", "cli.luau", "check", target, check=False)
                self.assertEqual((result.returncode, result.stderr), (0, ""))

        main.write_text(
            '(local shapes (require :./shapes))\n'
            '(local s: shapes.Square {:side "3"})\n'
            '(print (shapes.area s))\n')
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{main.as_posix()}:2:", result.stderr)
        self.assertIn("TypeError", result.stderr)
        self.assertFalse((project / ".taro-check").exists())

        (project / "shapes" / "init.taro").write_text('(print [)\n')
        broken = self.directory / "broken"
        result = run("lune", "run", "cli.luau", "build", project, "-o", broken, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("shapes/init.taro:1:9:", result.stderr)
        self.assertFalse(broken.exists())

    def test_macros(self):
        (self.directory / "control.taro").write_text(
            '(macro unless [test ...]\n'
            '  `(when (not ,test) ,@...))\n'
            '(macro swap! [a b]\n'
            '  `(let [tmp# ,a] (set ,a ,b) (set ,b tmp#)))\n')
        main = self.directory / "main.taro"
        main.write_text(
            '(import-macros {: swap!} :./control c :./control)\n'
            '(var x: number 1)\n'
            '(var y: number 2)\n'
            '(swap! x y)\n'
            '(c.unless (> x y) (print "unexpected"))\n'
            '(print x y)\n')
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        out = self.directory / "out"
        run("lune", "run", "cli.luau", "build", self.directory, "-o", out)
        run("luau-analyze", out / "main.luau")
        self.assertEqual(run("luau", "--codegen", "main.luau", cwd=out).stdout, "2\t1\n")

        # Diagnostics in expanded code point at the macro call.
        main.write_text('(import-macros :./control)\n(var s: string "a")\n(var n: number 1)\n(swap! s n)\n')
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{main.as_posix()}:4:", result.stderr)

    def test_examples(self):
        life = "........\n..#.....\n...#....\n.###....\n" + "........\n" * 4
        rpn = (
            "3 4 + 2 *      = 14\n"
            "2 dup * dup *  = 16\n"
            "1 2 3          ! expected one result, got 3\n"
            "5 +            ! stack underflow\n"
            "2 x            ! unknown token x\n"
        )
        json = ('{"name":"Taro","nested":{"empty":[],"n":-3},"note":"says \\"hi\\"\\n\\ttab",'
                '"stable":false,"tags":["lisp","luau"],"version":0.1}\n')
        shapes = ("circle   round     3.14\nrect     square    4.00\nrect     polygon  10.00\n"
                  "tri      polygon   6.00\ntotal 23.14\n")
        for name, expected in [("triangular", "total = 21\n"), ("words", "top = the (3)\n"),
                               ("life", life), ("rpn", rpn), ("json", json), ("shapes", shapes)]:
            with self.subTest(example=name):
                target = self.compile((ROOT / "examples" / f"{name}.taro").read_text())
                run("luau-analyze", target)
                self.assertEqual(run("luau", "--codegen", target).stdout, expected)
        out = self.directory / "inventory"
        run("lune", "run", "cli.luau", "check", "examples/inventory")
        run("lune", "run", "cli.luau", "build", "examples/inventory", "-o", out)
        self.assertEqual(run("luau", "--codegen", "main.luau", cwd=out).stdout, "stock = 35\n")

    def test_output_file(self):
        out = self.directory / "nested" / "triangular.luau"
        result = run("lune", "run", "cli.luau", "-c", "examples/triangular.taro", "-o", out)
        self.assertEqual(result.stdout, "")
        self.assertEqual(run("luau", out).stdout, "total = 21\n")

    def test_run(self):
        (self.directory / "lib.taro").write_text("(fn twice [x: number] (* x 2))\n{:twice twice}\n")
        (self.directory / "util.luau").write_text("return { name = 'util' }\n")
        main = self.directory / "main.taro"
        main.write_text(
            "(local lib (require :./lib))\n"
            "(local util (require :./util))\n"
            "(local fs (require :@lune/fs))\n"
            "(print (lib.twice 21) util.name (fs.isFile :main.taro) ...)\n"
        )
        result = run("lune", "run", "cli.luau", "run", main, "a", "-b")
        self.assertEqual(result.stdout.split(), ["42", "util", "false", "a", "-b"])

        main.write_text('(print :before)\n\n(error "boom")\n')
        result = run("lune", "run", "cli.luau", "run", main, check=False)
        self.assertEqual((result.returncode, result.stdout), (1, "before\n"))
        self.assertEqual(result.stderr, f"{main.as_posix()}:3:1: boom\n")

        # A name that is not bound is a compile error, so the program does not start (#126).
        main.write_text("(print :before)\n(defn add [a b] (+ a b))\n(print (add 1 2))\n")
        result = run("lune", "run", "cli.luau", "run", main, check=False)
        self.assertEqual((result.returncode, result.stdout), (1, ""))
        self.assertEqual(result.stderr,
                         f"{main.as_posix()}:2:2: unknown name defn; define a function with (fn name [params] ...)\n")

        main.write_text("(local lib (require :./missing))\n")
        result = run("lune", "run", "cli.luau", "run", main, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("cannot find module ./missing", result.stderr)

    def test_caught_errors(self):
        # pcall and xpcall see errors at .taro lines, in the program and in modules it requires.
        (self.directory / "lib.taro").write_text(
            '; a comment\n'
            '(fn boom [x] (.. "a" x))\n'
            '{: boom}\n')
        main = self.directory / "main.taro"
        main.write_text(
            '(local lib (require :./lib))\n'
            '\n'
            '(fn local-boom [] (error "local"))\n'
            '(print (pcall lib.boom nil))\n'
            '(print (pcall local-boom))\n'
            '(print (xpcall local-boom (fn [m] (.. "handled " m))))\n'
            '(print (pcall error "plain" 0))\n'
            '(local (ok e) (pcall error {:code 7}))\n'
            '(print ok e.code)\n')
        lib, path = (self.directory / "lib.taro").as_posix(), main.as_posix()
        self.assertEqual(run("lune", "run", "cli.luau", main).stdout.splitlines(), [
            f"false {lib}:2:14: attempt to concatenate string with nil",
            f"false {path}:3:19: local",
            f"false handled {path}:3:19: local",
            "false plain",
            "false 7",
        ])
        result = run("lune", "run", "cli.luau", "-e", '(pcall (fn [] (error "x")))')
        self.assertEqual(result.stdout, 'false\t"-e:1:15: x"\n')

    def test_default_command(self):
        def taro(*args, **kwargs):
            return run("lune", "run", str(ROOT / "cli.luau"), *args, check=False, **kwargs)

        main = self.directory / "main.taro"
        main.write_text("(print (+ 1 2) ...)\n")
        self.assertEqual(taro(main, "a", "-b").stdout, "3 a -b\n")
        self.assertEqual(taro("--native", main, "-o", "x").stdout, "3 -o x\n")
        for flag in ["-c", "--compile"]:
            with self.subTest(flag=flag):
                self.assertIn("print((1 + 2), ...)", taro(flag, main).stdout)
        out = self.directory / "main.luau"
        self.assertEqual(taro("-c", main, "-o", out).returncode, 0)
        self.assertIn("print((1 + 2), ...)", out.read_text())
        self.assertEqual(taro("-c").returncode, 2)

        result = taro("-", "x", input='(print :stdin ...)\n(+ 1 1)\n')
        self.assertEqual((result.returncode, result.stdout), (0, "stdin x\n"))
        result = taro("-", input='\n(error "bad")\n')
        self.assertEqual((result.returncode, result.stderr), (1, "stdin:2:1: bad\n"))
        self.assertEqual(taro("-e", "-", input="(+ 1 2)").stdout, "3\n")

        self.assertIn("taro> 3\n", taro(input="(+ 1 2)\n").stdout)

        # -i binds lines to the lines of standard input; -o prints values and array items one per line.
        # Bytes, so Windows text mode does not turn the \n into \r\n on the way in.
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "-i", "-o", "-e",
                                 "(icollect [_ l (ipairs lines)] (.. l :!))"],
                                cwd=ROOT, capture_output=True, input=b"a\r\nb\n")
        self.assertEqual(result.stdout.replace(b"\r\n", b"\n"), b"a!\nb!\n")
        self.assertEqual(taro("-i", "-e", "(# lines)", input="").stdout, "0\n")
        self.assertEqual(taro("-o", "-e", '(values 1 nil "s" [2 3])').stdout, "1\ns\n2\n3\n")
        main.write_text("(icollect [_ l (ipairs lines)] (string.upper l))\n")
        self.assertEqual(taro("-i", "-o", main, input="x\ny").stdout, "X\nY\n")
        self.assertEqual(taro("-o", "-", input="[1 2]").stdout, "1\n2\n")
        for args in [("-i",), ("-i", "-c", main), ("-o", "-c", main), ("-i", "-e", "-"), ("-i", "-")]:
            with self.subTest(args=args):
                self.assertEqual(taro(*args, input="").returncode, 2)
        # A command name wins over a file of the same name; ./ names the file.
        named = self.directory / "test"
        named.write_text("(print :file)\n")
        self.assertEqual(taro("./test", cwd=self.directory).stdout, "file\n")

    def test_lune_libraries(self):
        def taro(*args, **kwargs):
            return run("lune", "run", "cli.luau", *args, check=False, **kwargs)

        main = self.directory / "main.taro"
        main.write_text('(print (fs.isFile "cli.luau") (serde.encode :json [1]))\n')
        self.assertEqual(taro(main).stdout, "true [1]\n")
        self.assertIn('--!strict\nlocal fs = require("@lune/fs")\nlocal serde = require("@lune/serde")\n',
                      taro("-c", main).stdout)
        self.assertEqual(taro("check", main).returncode, 0)
        main.write_text('(local fs {:x 1})\n(print fs.x)\n')
        self.assertNotIn("require", taro("-c", main).stdout)
        main.write_text('(print (fs.isFil "x"))\n')
        result = taro("check", main)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{main.as_posix()}:1:8: TypeError", result.stderr)
        self.assertEqual(taro("-e", "(fs.isFile :cli.luau)").stdout, "true\n")
        self.assertIn("taro> true\n", taro("repl", input="(fs.isFile :cli.luau)\n").stdout)

    def test_repl(self):
        session = (
            "(var n 0)\n"
            "(fn inc []\n"
            "  (set n (+ n 1))\n"
            "  n)\n"
            "(inc)\n"
            "(inc)\n"
            "n\n"
            "(+ n :x)\n"
            "(macro twice [e] `(do ,e ,e))\n"
            "(twice (inc))\n"
            "(values :a 1)\n"
            "(oops))\n"
            "(local (x y) (values 3 4)) (+ x y)\n"
        )
        result = run("lune", "run", "cli.luau", "repl", input=session)
        output = result.stdout.replace("taro> ", "").replace("  ... ", "")
        values = output.splitlines()[1:-1]
        self.assertEqual(values, ["nil", "<function>", "1", "2", "2", "nil", "4", '"a"\t1', "7"])
        self.assertEqual(result.stderr.splitlines(), [
            "repl:1:1: attempt to perform arithmetic (add) on number and string",
            "repl:1:7: unexpected )",
        ])

    @unittest.skipUnless(TARO_BIN, "build --standalone needs the executable built from runner/")
    def test_build_standalone(self):
        (self.directory / "lib").mkdir()
        (self.directory / "lib" / "greet.taro").write_bytes(
            b'(local M {})\n'
            b'(fn M.greet [name: string] -> string\n'
            b'  (.. "hello, " name))\n'
            b'M\n')
        main = self.directory / "main.taro"
        main.write_bytes(
            b'(local greet (require :./lib/greet))\n'
            b'(local c (require :@taro/core))\n'
            b'(local host (require :@native/host))\n'
            b'(local names [...])\n'
            b'(each [_ line (ipairs (c.map greet.greet names))]\n'
            b'  (print line))\n'
            b'(print (# names) (# process.args) (serde.encode :json [1]) (fs.isFile :main.taro))\n'
            b'(host.chdir "lib")\n'
            b'(print (fs.isFile :greet.taro))\n'
            b'(when (= (. names 1) "fail")\n'
            b'  (process.exit 3))\n')
        app = self.directory / ("greeter.exe" if sys.platform == "win32" else "greeter")
        result = run(TARO_BIN, "build", "--standalone", main, "-o", app)
        self.assertEqual(result.stderr.replace("\r\n", "\n"), f"built {app.as_posix()} from 3 modules\n")

        # The program runs by itself, from another directory, without the sources.
        elsewhere = self.directory / "elsewhere"
        elsewhere.mkdir()
        (elsewhere / "lib").mkdir()
        result = run(app, "ada", "grace", cwd=elsewhere)
        self.assertEqual(result.stdout.replace("\r\n", "\n"),
                         "hello, ada\nhello, grace\n2 2 [1] false\nfalse\n")
        self.assertEqual(run(app, "fail", cwd=self.directory, check=False).returncode, 3)

        # A standalone program can build another: the copy carries only the new program.
        other = self.directory / "other.taro"
        other.write_bytes(b'(print "other" ...)\n')
        second = self.directory / ("second.exe" if sys.platform == "win32" else "second")
        run(TARO_BIN, "build", "--standalone", other, "-o", second)
        self.assertEqual(run(second, "x").stdout.replace("\r\n", "\n"), "other x\n")
        self.assertLess(abs(second.stat().st_size - app.stat().st_size), 100_000)

        result = run(TARO_BIN, "build", "--standalone", self.directory, "-o", app, check=False)
        self.assertEqual((result.returncode, result.stderr.replace("\r\n", "\n")),
                         (2, "build --standalone expects a file, not a directory\n"))

    @unittest.skipUnless(TARO_BIN, "native code needs the executable built from runner/")
    def test_native(self):
        work = (
            b'(local M {})\n'
            b'(fn M.floors [n: number] -> number\n'
            b'  (var total 0)\n'
            b'  (for [i 1 n] (set total (+ total (math.floor (/ i 3)) (math.abs (- i 5)))))\n'
            b'  total)\n'
            b'M\n')
        (self.directory / "work.taro").write_bytes(work)
        main = self.directory / "main.taro"
        main.write_bytes(
            b'(local work (require :./work))\n'
            b'(var best math.huge)\n'
            b'(for [_ 1 5]\n'
            b'  (local start (os.clock))\n'
            b'  (work.floors 400000)\n'
            b'  (set best (math.min best (- (os.clock) start))))\n'
            b'(set _G.runs (+ (or _G.runs 0) 1))\n'
            b'(set _G.runs (+ _G.runs 1))\n'
            b'(print (work.floors 10) _G.runs (pcall error "caught"))\n'
            b'(print best)\n')

        def best(*flags):
            # The program's globals stay its own under native code: the module comes through
            # the CLI's require, and a field of _G is read again after it changes.
            values, seconds = run(TARO_BIN, *flags, main).stdout.splitlines()
            self.assertEqual(values, "40 2 false caught")
            return float(seconds)

        plain = best()
        # Here --native makes the loop about seven times as fast; twice leaves room for a
        # busy machine.
        self.assertLess(best("--native") * 2, plain)
        # (native) in a module asks for the same without the flag.
        (self.directory / "work.taro").write_bytes(b'(native)\n' + work)
        self.assertLess(best() * 2, plain)

    @unittest.skipUnless(TARO_BIN and sys.platform != "win32",
                         "line editing needs the executable built from runner/ and a pty")
    def test_repl_line_editing(self):
        import pty
        import select
        import time

        home = self.directory / "home"
        home.mkdir()

        def session(*steps):
            # Each step is keys to type and the text that must appear after them: a result,
            # or a prompt, which ends in a space.
            master, slave = pty.openpty()
            process = subprocess.Popen(
                [TARO_BIN], stdin=slave, stdout=slave, stderr=slave, close_fds=True,
                env={**os.environ, "HOME": str(home), "TERM": "xterm-256color"})
            os.close(slave)
            output = b""
            try:
                def wait(expected, start):
                    nonlocal output
                    deadline = time.monotonic() + 20
                    while expected not in output[start:]:
                        if time.monotonic() > deadline:
                            self.fail(f"no {expected!r} after byte {start} of {output!r}")
                        if select.select([master], [], [], 1)[0]:
                            output += os.read(master, 4096)
                    return output.index(expected, start) + len(expected)

                # Keys go in only once a prompt is up: the editor reads them, not the
                # terminal, which would drop a Ctrl-D typed between two prompts.
                wait(b"taro> ", 0)
                for keys, expected in steps:
                    start = len(output)
                    os.write(master, keys)
                    end = wait(expected, start)
                    if not expected.endswith(b" "):
                        wait(b"taro> ", end)
                os.write(master, b"\x04")
                self.assertEqual(process.wait(timeout=20), 0, output)
            finally:
                process.kill()
                os.close(master)

        session(
            (b"(+ 1 2)\r", b"3\r\n"),
            # Up brings the last line back.
            (b"\x1b[A\r", b"3\r\n"),
            # Left, Left and a digit edit it into (+ 1 42): the cursor moved inside the line.
            (b"\x1b[A\x1b[D\x1b[D4\r", b"43\r\n"),
            # Ctrl-C drops an unfinished form, so the next line stands alone.
            (b"(oops\r", b"  ... "),
            (b"\x03", b"taro> "),
            (b"(* 6 7)\r", b"42\r\n"),
        )
        self.assertEqual((home / ".taro_history").read_text().splitlines()[1:],
                         ["(+ 1 2)", "(+ 1 42)", "(oops", "(* 6 7)"])
        # The history is there in the next session.
        session((b"\x1b[A\r", b"42\r\n"))

    def test_check_lune_requires(self):
        script = self.directory / "script.taro"
        script.write_text(
            '(local fs (require :@lune/fs))\n'
            '(local process (require :@lune/process))\n'
            '(local text: string (fs.readFile :notes.txt))\n'
            '(print text process.os)\n')
        result = run("lune", "run", "cli.luau", "check", script, check=False)
        self.assertEqual((result.returncode, result.stderr), (0, ""))

        script.write_text(
            '(local fs (require :@lune/fs))\n'
            '(local size: number (fs.readFile :notes.txt))\n'
            '(print size)\n')
        result = run("lune", "run", "cli.luau", "check", script, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stderr,
                         f"{script.as_posix()}:2:21: TypeError: Expected this to be 'number', but got 'string'\n")
        self.assertFalse((self.directory / ".taro-check").exists())

    def test_current_directory(self):
        # Bytes, so Windows does not write CRLF, which fmt --check would report.
        (self.directory / "a.taro").write_bytes(b"(print 1)\n")
        for command in [["check", "."], ["fmt", "--check", "."], ["build", ".", "-o", "out"]]:
            with self.subTest(command=command):
                result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), *command],
                                        cwd=self.directory, text=True, capture_output=True)
                self.assertEqual((result.returncode, result.stderr.split("\n")[0]),
                                 (0, "compiled 1 .taro file to out" if command[0] == "build" else ""))

    def test_several_paths(self):
        def taro(*args):
            return subprocess.run(["lune", "run", str(ROOT / "cli.luau"), *args],
                                  cwd=self.directory, text=True, capture_output=True)

        for name in ["src", "tests"]:
            (self.directory / name).mkdir()
        # Bytes, so Windows does not write CRLF, which fmt --check would report.
        (self.directory / "src" / "lib.taro").write_bytes(b"(fn double [x: number] -> number (* x 2))\n{: double}\n")
        (self.directory / "tests" / "use.taro").write_bytes(b'(local lib (require :../src/lib))\n(print (lib.double 2))\n')
        (self.directory / "main.taro").write_bytes(b"(print  1)\n")
        self.assertEqual(taro("check", "src", "tests", "main.taro").returncode, 0)
        result = taro("fmt", "--check", "src", "tests", "main.taro", "src/lib.taro")
        self.assertEqual((result.returncode, result.stdout), (1, "main.taro\n"))
        (self.directory / "tests" / "use.taro").write_bytes(b'(local lib (require :../src/lib))\n(print (lib.double "2"))\n')
        result = taro("check", "src", "tests", "main.taro")
        self.assertEqual(result.returncode, 1)
        self.assertIn("tests/use.taro:2:20: TypeError", result.stderr)
        self.assertFalse((self.directory / ".taro-check").exists())
        self.assertEqual(taro("fmt", "main.taro", "src").returncode, 0)
        self.assertEqual((self.directory / "main.taro").read_text(), "(print 1)\n")
        for args, code, error in [
            (("check", "src", "missing"), 1, "missing: no such file or directory\n"),
            (("fmt", "--check", "missing", "src"), 1, "missing: no such file or directory\n"),
            (("fmt", "-", "src"), 2, None),
            (("fmt", "src", "-"), 2, None),
        ]:
            with self.subTest(args=args):
                result = taro(*args)
                self.assertEqual(result.returncode, code)
                if error:
                    self.assertEqual(result.stderr, error)

    def test_libraries(self):
        def taro(*args):
            return run("lune", "run", "cli.luau", *args, check=False)

        prelude = "(local t (require :@taro/test)) "
        self.assertEqual(taro("-e", prelude + '(t.view {:b [1 "x"] :a true 3 4 "a b" {}})').stdout,
                         '"{3 4 :a true \\"a b\\" [] :b [1 \\"x\\"]}"\n')
        self.assertEqual(taro("-e", prelude + "(t.equal? [1 {:a [2]}] [1 {:a [2]}])").stdout, "true\n")
        self.assertEqual(taro("-e", prelude + "(t.equal? {:a 1} {:a 1 :b 2})").stdout, "false\n")
        for code, error in [
            ("(t.eq [1 2] [1 3])", "expected [1 2], got [1 3]"),
            ('(t.eq 1 2 "sum")', "sum: expected 1, got 2"),
            ("(t.ne {:a 1} {:a 1})", "expected a value other than {:a 1}"),
            ("(t.truthy nil)", "expected a truthy value, got nil"),
            ("(t.falsy 0)", "expected nil or false, got 0"),
        ]:
            with self.subTest(code=code):
                result = taro("-e", prelude + "\n" + code)
                self.assertEqual((result.returncode, result.stderr), (1, f"-e:2:1: {error}\n"))
        self.assertEqual(taro("-e", prelude + "(t.eq [1] [1]) (t.ne 1 2) (t.truthy 0) (t.falsy false)").stdout, "")
        self.assertEqual(taro("check", "lib").returncode, 0)
        result = taro("-e", "(require :@taro/missing)")
        self.assertEqual((result.returncode, result.stderr), (1, "-e:1:1: -e: cannot find module @taro/missing\n"))

        src = self.directory / "src"
        src.mkdir()
        main = src / "main.taro"
        main.write_text('(local t (require :@taro/test))\n(print (t.view [1 :a]))\n')
        self.assertEqual(taro("run", main).stdout, '[1 "a"]\n')
        self.assertEqual(taro("check", main).returncode, 0)
        out = self.directory / "out"
        self.assertEqual(taro("build", src, "-o", out).returncode, 0)
        self.assertEqual(sorted(p.relative_to(out).as_posix() for p in out.rglob("*") if p.is_file()),
                         [".luaurc", ".taro/test.luau", "main.luau"])
        self.assertEqual(run("lune", "run", "main.luau", cwd=out).stdout, '[1 "a"]\n')
        result = taro("build", main, "-o", self.directory / "main.luau")
        self.assertEqual((result.returncode, result.stderr),
                         (1, f"{main.as_posix()}: requires @taro/test; build its directory to include the library\n"))

        main.write_text('(local t (require :@taro/test))\n(local n: number (t.view 1))\n(print n)\n')
        result = taro("check", main)
        self.assertEqual((result.returncode, result.stderr),
                         (1, f"{main.as_posix()}:2:18: TypeError: Expected this to be 'number', but got 'string'\n"))

        main.write_text('(local c (require :@taro/core))\n(print (c.join " " (c.map c.inc [1 2])))\n')
        self.assertEqual(taro("run", main).stdout, "2 3\n")
        self.assertEqual(taro("check", main).returncode, 0)
        main.write_text('(local c (require :@taro/core))\n(local n: [string] (c.map c.inc [1 2]))\n(print n)\n')
        result = taro("check", main)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{main.as_posix()}:2:20: TypeError: Expected this to be '{{string}}', but got '{{number}}'",
                      result.stderr)

    def test_test_command(self):
        def taro(*args):
            return subprocess.run(["lune", "run", str(ROOT / "cli.luau"), *args],
                                  cwd=self.directory, text=True, capture_output=True)

        (self.directory / "src").mkdir()
        (self.directory / "src" / "calc.taro").write_text(
            "(fn double [x: number] -> number (* x 2))\n{: double}\n")
        tests = self.directory / "test"
        tests.mkdir()
        (tests / "calc_test.taro").write_text(
            "(import-macros :@taro/test)\n"
            "(local calc (require :../src/calc))\n"
            "(deftest doubles\n"
            "  (testing \"small numbers\"\n"
            "    (assert-eq 4 (calc.double 2))\n"
            "    (assert-ne 5 (calc.double 2))\n"
            "    (assert-is (> (calc.double 2) 3))\n"
            "    (assert-not (= 3 (calc.double 2)))\n"
            "    (assert-match {:a [_ 2]} {:a [1 2]})))\n")
        self.assertEqual(taro("check", "test").returncode, 0)
        result = taro("test")
        self.assertEqual((result.returncode, result.stdout), (0, "1 test, 1 passed, 0 failed\n"))
        self.assertEqual(taro("run", "test/calc_test.taro").stdout, "")

        (tests / "fail-test.taro").write_text(
            "(import-macros :@taro/test)\n"
            "(deftest equal\n"
            "  (testing \"outer\"\n"
            "    (testing \"inner\"\n"
            "      (assert-eq [1 2] [1 (+ 1 2)]))))\n"
            "(deftest matches (assert-match {:a 1} {:a 2} \"shape\"))\n"
            "(deftest truthy (assert-is nil))\n"
            "(deftest crashes (error \"boom\"))\n")
        result = taro("test", "test")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.splitlines(), [
            "FAIL equal",
            "  test/fail-test.taro:5:7: outer: inner: [1 (+ 1 2)]: expected [1 2], got [1 3]",
            "FAIL matches",
            "  test/fail-test.taro:6:18: shape: expected a match for {:a 1}, got {:a 2}",
            "FAIL truthy",
            "  test/fail-test.taro:7:17: nil: expected a truthy value, got nil",
            "FAIL crashes",
            "  test/fail-test.taro:8:18: boom",
            "5 tests, 1 passed, 4 failed",
        ])

        result = taro("test", "--match", "doub")
        self.assertEqual((result.returncode, result.stdout), (0, "1 test, 1 passed, 0 failed\n"))
        result = taro("test", "--match", "nothing")
        self.assertEqual((result.returncode, result.stdout), (1, "0 tests, 0 passed, 0 failed\n"))
        result = taro("test", "src")
        self.assertEqual((result.returncode, result.stderr),
                         (1, "no test files: their names end in _test.taro or -test.taro\n"))
        result = taro("test", "missing")
        self.assertEqual((result.returncode, result.stderr), (1, "missing: no such file or directory\n"))

        (tests / "fail-test.taro").write_text("(import-macros :@taro/test)\n(deftest broken\n")
        result = taro("test")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.splitlines(), [
            "ERROR test/fail-test.taro",
            "  test/fail-test.taro:2:1: unclosed list, expected )",
            "1 test, 1 passed, 0 failed, 1 file did not load",
        ])

    def test_task_command(self):
        def taro(*args, cwd=None):
            return subprocess.run(["lune", "run", str(ROOT / "cli.luau"), *args],
                                  cwd=cwd or self.directory, text=True, capture_output=True)

        self.assertEqual((taro("tasks").returncode, taro("tasks").stderr),
                         (1, "no tasks.taro in this directory or its parents\n"))
        (self.directory / "tasks.taro").write_text(
            '(task :clean "Remove build output"\n'
            '  (print "clean"))\n'
            '\n'
            '(task :build {:depends [:clean]} "Build, passing on arguments"\n'
            '  (print "build" ...))\n'
            '\n'
            '(task :tools\n'
            '  (local {: opts} (parse-args [...] {:flags [:quiet]}))\n'
            '  (when (not opts.quiet)\n'
            '    (print (string.match (sh "lune" "--version") "^lune")))\n'
            '  (sh! "lune" "--version")\n'
            '  (print (fs.isFile (.. (task-root) "/tasks.taro"))))\n'
            '\n'
            '(task :loop {:depends [:loop]} nil)\n'
            '(task :fail (error "broke"))\n', newline="\n")  # LF on Windows too, for fmt --check
        nested = self.directory / "a" / "b"
        nested.mkdir(parents=True)
        for cwd in [self.directory, nested]:
            with self.subTest(cwd=cwd):
                self.assertEqual(taro("tasks", cwd=cwd).stdout,
                                 "clean  Remove build output\nbuild  Build, passing on arguments\ntools\nloop\nfail\n")
                result = taro("task", "build", "-x", "y", cwd=cwd)
                self.assertEqual((result.stdout, result.stderr),
                                 ("clean\nbuild -x y\n", "task: clean\ntask: build\n"))
        result = taro("task", "tools", cwd=nested)
        self.assertEqual(result.stdout.replace("\r\n", "\n").splitlines()[0::2], ["lune", "true"])
        # sh! shows its command; sh does not.
        self.assertEqual(result.stderr, "task: tools\n$ lune --version\n")
        # --quiet before the task name is taro's; after it, the task's.
        result = taro("task", "--quiet", "tools", "--quiet")
        self.assertEqual((result.returncode, result.stdout.replace("\r\n", "\n").splitlines()[1:],
                          result.stderr), (0, ["true"], ""))
        for args, code, error in [
            (("task", "nope"), 1, "no task named nope\n"),
            (("task", "loop"), 1, "task cycle: loop -> loop\n"),
            (("task", "fail"), 1, "task: fail\ntask fail: tasks.taro:15:13: broke\n"),
            (("task", "--quiet", "fail"), 1, "task fail: tasks.taro:15:13: broke\n"),
            (("task", "--quiet"), 2, None),
            (("task",), 2, None),
            (("tasks", "x"), 2, None),
        ]:
            with self.subTest(args=args):
                result = taro(*args)
                self.assertEqual(result.returncode, code)
                if error:
                    self.assertEqual(result.stderr, error)
        self.assertEqual(taro("check", "tasks.taro").returncode, 0)
        self.assertEqual(taro("fmt", "--check", "tasks.taro").returncode, 0)

    def test_eval(self):
        def taro(*args):
            return run("lune", "run", "cli.luau", *args, check=False)

        self.assertEqual(taro("-e", "(+ 1 2)").stdout, "3\n")
        result = taro("-e", '(values 1 "s" nil)')
        self.assertEqual((result.stdout, result.stderr), ('1\t"s"\tnil\n', ""))
        self.assertEqual(taro("-e", "(print ...)", "a", "-b").stdout, "a -b\n")
        self.assertEqual(taro("-e", "nil").stdout, "")
        self.assertEqual(taro("--native", "-e", "(* 6 7)").stdout, "42\n")
        self.assertEqual(taro("-e", "(local fs (require :@lune/fs)) (fs.isFile :cli.luau)").stdout,
                         "true\n")

        result = taro("-e", "(a")
        self.assertEqual((result.returncode, result.stderr), (1, "-e:1:1: unclosed list, expected )\n"))
        result = taro("-e", '(print :before)\n(error "bad")')
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, "before\n", "-e:2:1: bad\n"))
        self.assertEqual(taro("-e").returncode, 2)

    def test_standalone_binary(self):
        bundle = self.directory / "taro.luau"
        binary = self.directory / "taro"
        run("lune", "run", "scripts/bundle.luau", bundle)
        run("lune", "build", bundle, "-o", binary)
        version = run("lune", "run", "cli.luau", "--version").stdout
        self.assertEqual(run(binary, "--version").stdout, version)
        self.assertEqual(run(binary, "run", "examples/inventory/main.taro").stdout, "stock = 35\n")
        self.assertIn("taro> 3\n", run(binary, "repl", input="(+ 1 2)\n").stdout)
        self.assertEqual(run(binary, "-e", "(local t (require :@taro/test)) (t.view [1])").stdout, '"[1]"\n')
        self.assertEqual(run(binary, "-e", "((. (require :@taro/core) :inc) 1)").stdout, "2\n")
        self.assertIn('"lune ', run(binary, "-e", "((. (require :@taro/script) :sh) :lune :--version)").stdout)
        spec = self.directory / "spec_test.taro"
        spec.write_text("(import-macros :@taro/test)\n(deftest sums (assert-eq 2 (+ 1 1)))\n")
        self.assertEqual(run(binary, "test", spec).stdout, "1 test, 1 passed, 0 failed\n")
        (self.directory / "tasks.taro").write_text('(task :hi "Greets" (print "hi" ...))\n')
        self.assertEqual(run(binary, "task", "hi", "you", cwd=self.directory).stdout, "hi you\n")
        run(binary, "check", "examples/inventory")

    def test_type_errors(self):
        for program in [
            '(local x: number "wrong") x',
            '(fn f [] -> number "wrong") (f)',
            '(fn square [x: number] -> number (* x x)) (square "wrong")',
            '(var n: number 0) (set n "wrong") n',
            '(each [i: string x (ipairs [1 2])] (print i x))',
            '(fn total [...: number] (select "#" ...)) (total 1 "wrong")',
            '(fn f [x: number] -> string? (case x 1 2)) (f 1)',
            '(fn f [] -> (values number string) (values 1 2)) (f)',
            '(fn f [] -> (values number number) (values 1 2)) (local (a: string b) (f)) a',
        ]:
            with self.subTest(program=program):
                target = self.compile(program)
                result = run("luau-analyze", target, check=False)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("TypeError", result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
