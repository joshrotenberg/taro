"""End-to-end checks against the Luau analyzer and native backend."""

from pathlib import Path
import base64
import email
import functools
import http.server
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import textwrap
import threading
import time
import unittest


ROOT = Path(__file__).resolve().parent.parent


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

    def test_values_in_branches(self):
        target = self.compile("""
            (fn two [] (values 1 2))
            (fn pair [x: boolean] (if x (values (two)) (values 0 0)))
            (fn rest [x: boolean ...: number] -> (values ...number)
              (if x (values ...) 0))
            (fn bound [x: boolean]
              (local (a b) (if x (values (two)) (values 5 6)))
              (var (c d) (when x (values (two))))
              (set (c d) (if x (values (two)) (error "no")))
              (values a b c d))
            (print (pair true))
            (print (rest true 3 4))
            (print (bound true))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target).stdout.split(), ["1", "2", "3", "4", "1", "2", "1", "2"])

    def test_values_before_a_nil_safe_thread(self):
        target = self.compile("""
            (fn pair [x: number] (values x 2))
            (fn returned [k: number?] (values 0 (-?> k (pair))))
            (fn bound [k: number?]
              (local (a b c) (if true (values 0 (-?> k (pair))) nil))
              (values a b c))
            (print (returned 1))
            (print (bound 1))
            (print (bound nil))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["0", "1", "2"] * 2 + ["0", "nil", "nil"])

    def test_a_stopped_thread_keeps_the_declared_result_checked(self):
        target = self.compile("""
            (fn f [n: number?] -> (values number number) (if true (values 0 (-?> n math.abs)) (values 0 0)))
            (print (f 1))
        """)
        result = run("luau-analyze", target, check=False)
        self.assertIn("Expected this to be 'number', but got 'nil'", result.stdout + result.stderr)

    def test_spread_values(self):
        target = self.compile("""
            (fn sum [...: number] -> number
              (accumulate [s 0 _ x (ipairs [...])] (+ s x)))
            (fn bounds [xs: [number]] -> (values number number)
              (values (math.min (table.unpack xs)) (math.max (table.unpack xs))))
            (local xs [3 9 4])
            (local both: [number] [0 (bounds xs)])
            (local one: number (math.abs (pick-values 1 (bounds xs))))
            (local picked: [number] [(pick-values 2 (bounds xs))])
            (fn spans? [ys: [number]] -> boolean
              (case ys (where [a] (< (sum (pick-values 2 (bounds ys))) a)) true _ false))
            (print (sum (table.unpack xs)) (# both) one (string.format "%d-%d" (bounds xs)))
            (print (sum (pick-values 0 (bounds xs))) (sum (table.unpack picked)) (spans? xs))
        """)
        code = target.read_text()
        self.assertIn("sum(table.unpack(xs))", code)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["16", "3", "3", "3-9", "0", "12", "false"])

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

    def test_case_binds_the_name_of_its_value(self):
        # The types come from the value, not from the name that hides it (#200).
        target = self.compile("""
            (fn total [xs: [number]] -> number (case xs [xs y] (+ xs y) _ 0))
            (fn first [xs: [number]] -> number
              (case xs (where [x _] (= 3 ((fn [xs: number] (+ x xs)) 2))) x _ 0))
            (print (total [4 5]) (first [1 9]))
        """)
        errors = subprocess.run(["luau-analyze", target], capture_output=True, text=True).stderr
        self.assertNotIn("TypeError", errors)
        self.assertEqual(run("luau", target).stdout.split(), ["9", "1"])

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

    def test_case_with_a_catch_all_as_a_value(self):
        # The clause after a tagged one that binds a field is an if of its own, and the result
        # still has no nil that Luau adds for the case where none runs (#202).
        shape = '(type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number}))'
        target = self.compile(shape + """
            (fn area [s: Shape] -> number
              (local a (case s {:kind :circle : r} (* 3 r) {:kind :rect : w : h} (do (local n (* w h)) n) _ 0))
              (+ a 1))
            (fn sum [shapes: [Shape]] -> number
              (local (a b) (accumulate [(a b) (values 0 0) _ s (ipairs shapes)]
                (case s {:kind :circle : r} (values (+ a r) b) _ (values a (+ b 1)))))
              (+ a b))
            (fn totals [shapes: [Shape]] -> [number]
              (icollect [_ s (ipairs shapes)] (+ 1 (case s {:kind :circle : r} r _ 0))))
            (local circle: Shape {:kind :circle :r 2})
            (local rect: Shape {:kind :rect :w 2 :h 4})
            (print (area circle) (area rect) (sum [circle rect]) (table.concat (totals [circle rect]) ":"))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["7", "9", "3", "3:1"])
        # A clause that can end without a value still gives nil, in the type too.
        for body in ["(if (> r 1) r)", "(when (> r 1) r)", "(when (> r 1) (print r) r)", "(case r 2 (do (print r) 5))",
                     "nil", "(do (print r) nil)", "(do)"]:
            with self.subTest(body=body):
                program = shape + f"""
                    (fn area [s: Shape] -> number
                      (local a (case s {{:kind :circle : r}} {body} _ 0))
                      (%s))
                    (print (area {{:kind :circle :r 1}}))"""
                target = self.compile(program % "or a -1")
                run("luau-analyze", target)
                self.assertEqual(run("luau", target).stdout.split()[-1], "-1")
                target = self.compile(program % "+ a 1")
                errors = subprocess.run(["luau-analyze", target], capture_output=True, text=True).stderr
                self.assertIn("TypeError", errors)

    def test_case_that_ends_with_a_name(self):
        # A name matches every value but nil, so where the type rules out nil, one always does
        # (#279).
        target = self.compile("""
            (type-alias S (| {:kind :a :r number} {:kind :b}))
            (fn bare [s: string] -> number (local x (case s :one 1 other (# other))) (+ x 1))
            (fn tagged [s: S] -> number (local x (case s {:kind :a : r} r other (# other.kind))) (+ x 1))
            (fn result [s: string] (case s :one 1 other (# other)))
            (fn called [n: number] -> number (+ 1 (case (tostring n) :1 10 other (# other))))
            (print (bare "one") (bare "three") (tagged {:kind :a :r 4}) (tagged {:kind :b}) (+ (result "two") 1)
              (called 1) (called 234))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["2", "6", "5", "2", "4", "11", "4"])
        # Where the value can be nil, so can the result.
        for value, body in [("string?", "(# other)"), ("string", "(when (= other :two) 2)")]:
            with self.subTest(value=value, body=body):
                program = f"(fn f [s: {value}] -> number (local x (case s :one 1 other {body})) (%s)) (print (f :three))"
                target = self.compile(program % "or x -1")
                run("luau-analyze", target)
                target = self.compile(program % "+ x 1")
                errors = subprocess.run(["luau-analyze", target], capture_output=True, text=True).stderr
                self.assertIn("TypeError", errors)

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

    def test_case_with_a_clause_that_cannot_run(self):
        # [y 2] matches only what [a] matched before it, so its code is left out. It would read the
        # value where the name a hides it (#281).
        target = self.compile("""
            (fn f [a: [number]] -> number (local z (case a [a] a (or [y 2] [_ y]) y _ 0)) z)
            (print (f [3 2]) (f []))
        """)
        self.assertNotIn("== 2", target.read_text())
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["3", "0"])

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

    def test_nested_values(self):
        # (values ...) as the last item of values gives all its values to the type checker too (#341).
        target = self.compile("""
            (fn three [] -> (values number number number) (values 0 (values 1 (values 2))))
            (fn packed<T...> [f: (-> [] T...)] -> (values number T...) (values 0 (values (f))))
            (fn pick [x: boolean] -> (values number number number)
              (if x (values 0 (values (values 1 2))) (values 3 (-> 4 (values 5)))))
            (var a: number? 0)
            (var b: number? 0)
            (set (a b) (if (> (math.random) 2) (values 1 (values)) (values 2 3)))
            (fn pair [] -> (values number number) (values 1 2))
            ;; An empty nested values does not make the other branch give both of its values.
            (fn one [q: boolean] -> number (if q (values 3 (values)) (pair)))
            (print (select :# (one false)))
            (fn inner [q: boolean] -> number (if q (values (if true (values (pair)) 0) (values)) (pair)))
            (print (select :# (inner true)) (select :# (inner false)))
            (print (three))
            (print (packed three))
            (print (pick true))
            (print (pick false))
            (print a b)
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", "--codegen", target.name, cwd=target.parent).stdout,
                         "1\n1\t1\n0\t1\t2\n0\t0\t1\t2\n0\t1\t2\n3\t4\t5\n2\t3\n")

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

    def test_function_literals(self):
        # A function literal passed to a generic function takes its parameters' types from the
        # other arguments (#194).
        library = """
            (fn pick<T> [pred: (-> [T] any) xs: [T]] -> [T]
              (icollect [_ x (ipairs xs)] (when (pred x) x)))
            (fn over<T,U> [f: (-> [T number] U) xs: [T]] -> [U]
              (icollect [i x (ipairs xs)] (f x i)))
            {: pick :map-with-index over}
        """
        source = """
            (local lib (require "./lib"))
            (local {: pick} (require "./lib"))
            (type-alias Item {:name string :price number})
            (local items: [Item] [{:name "pen" :price 2} {:name "ink" :price 5}])
            (fn fold<T,A> [f: (-> [A T] A) init: A xs: [T]] -> A
              (accumulate [acc init _ x (ipairs xs)] (f acc x)))
            (local M {})
            (fn M.twice<T,U> [f: (-> [T] U) x: T] -> [U] [(f x) (f x)])
            (fn load [] -> [Item] items)
            (print (fold #(+ $1 $2.price) 0 items) (fold #(.. $1 $2.name) "" (load)))
            (print (# (lib.pick #(> $.price 3) items)) (# (pick #(> $.price 9) items)))
            (print (. (lib.map-with-index #(.. $1 ":" (+ $2 1)) ["a"]) 1))
            (print (. (M.twice #(+ $ 1) (# items)) 2))
            (print (fold (fn [a x: Item] (+ a x.price)) 0 (lib.pick #(= $.name "ink") items)))
            (print (fold (fn [a [x y]] (+ a (* x y))) 0 [[1 2] [3 4]]))
            (var some items)
            (print (# (lib.pick #(< $.price 3) some)))
            (local grown (icollect [_ item (ipairs items)] item))
            (print (# (lib.pick #$.name grown)))
            ; Nothing changes where a type would be a guess: an accumulator that changes its type,
            ; items that differ, and a call that gives more values than the function's array.
            (print (fold #(if (> $2.price 3) $2.name $1) false items) (fold #(tostring $1) 0 items))
            (print (fold (fn [a x] (or a x.name)) nil items))
            (print (# (lib.pick #$.done [{:x 1 :done true} {:x 2}])))
            (fn both<T> [f: (-> [T] any) xs: [T] n: number?] (print (# xs) (tostring n) (f (. xs 1))))
            (fn load-both [] -> (values [string] number) (values ["a"] 7))
            (both #(= $ "a") (load-both))
            (local start: number 0)
            (print (fold #(tostring $1) start items))
            (print (. (fold (fn [_ x] {:id x.price :note (when (> x.price 9) x.name)}) {:id 0 :note ""} items) :id))
            (local found [])
            (fn all [] found)
            (table.insert found 1)
            (print (# (lib.pick #(tostring $) (all))))
            (local state {:n 0})
            (set state.items [])
            (table.insert state.items 1)
            (print (# (lib.pick #(tostring $) state.items)))
            (type-alias Tagged {:name string :tag string?})
            (local tagged: [Tagged] [{:name "a"}])
            (fn has<T> [same: (-> [T T] any) xs: [T] x: T] (same (. xs 1) x))
            (type-alias Light (| :red :green))
            (fn seconds [light: Light] -> number (case light :red 20 :green 30))
            (print (. (lib.map-with-index #(+ (seconds $1) $2) [:red :green]) 2))
            (print (has #(= $1.name $2.name) tagged {:name "a" :tag "new"}))
            (fn any-of [xs] (lib.pick #$ xs))
            (print (# (any-of [1 false 2])))
            ; Where nothing says what a parameter is, it is any.
            (print (. (lib.map-with-index #(* $.price $2) grown) 2))
            (fn total [xs] (fold #(+ $1 $2.price) 0 xs))
            (print (total items))
        """
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        for name, text in (("lib", library), ("main", source)):
            Path(folder.name, name + ".taro").write_text(text)
        result = run("lune", "run", str(ROOT / "cli.luau"), "check", folder.name, check=False)
        self.assertEqual((result.returncode, result.stdout + result.stderr), (0, ""))
        self.assertEqual(run("lune", "run", str(ROOT / "cli.luau"), str(Path(folder.name, "main.taro"))).stdout.split(),
                         ["7", "penink", "1", "0", "a:2", "3", "5", "14", "1", "2", "ink", "0", "pen", "1", "1", "7", "true", "0", "5", "1", "1", "32", "true", "2", "10", "7"])
        # An argument saved to a name for its type does not add a local to a long body.
        long = Path(folder.name, "long.taro")
        long.write_text('(local lib (require "./lib"))\n(fn load [] [1])\n'
                        + '(print (# (lib.pick #(> $ 1) (lib.map-with-index #(+ $1 $2) [1 2]))))\n' * 210)
        self.assertEqual(run("lune", "run", str(ROOT / "cli.luau"), str(long)).stdout.split(), ["2"] * 210)
        wrong = Path(folder.name, "wrong.taro")
        wrong.write_text("""(local lib (require "./lib"))
(local items: [{:price number}] [{:price 2}])
(print (lib.pick #(> $.prize 3) items))
""")
        result = run("lune", "run", str(ROOT / "cli.luau"), "check", str(wrong), check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("wrong.taro:3:19: TypeError: Key 'prize' not found", result.stdout + result.stderr)

    def test_type_functions(self):
        # A type-fn computes a type, also for modules that require this one (#222).
        library = """
            (export-type-fn Field [t key]
              (if (t:is :table)
                  (or (t:readproperty key) (error (.. "no field " (show key) "; the record has " (names t)) 0))
                  types.any))
            (type-fn show [key] -> string (.. ":" (tostring (key:value))))
            (type-fn names [t] -> string
              (local found: [string] (icollect [key _ (pairs (t:properties))] (show key)))
              (table.sort found)
              (table.concat found " "))
            (fn pick<T,K> [t: T key: (| K "")] -> (of Field T K) (. (:: t any) key))
            {: pick}
        """
        source = """
            (local lib (require "./lib"))
            (local point {:x 1 :label "a"})
            (local x: number (lib.pick point :x))
            (fn label<T> [t: T] -> (of lib.Field T "label") (. (:: t any) :label))
            (print x (string.upper (lib.pick point :label)) (label point))
        """
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        for name, text in (("lib", library), ("main", source), ("wrong", source + "(print (lib.pick point :z))\n")):
            Path(folder.name, name + ".taro").write_text(textwrap.dedent(text))
        def taro(*args):
            return run("lune", "run", str(ROOT / "cli.luau"), *args, check=False, cwd=folder.name)
        self.assertEqual(taro("check", "main.taro").stderr, "")
        self.assertEqual(taro("main.taro").stdout.split(), ["1", "A", "a"])
        self.assertEqual(taro("check", "wrong.taro").stderr.strip(),
                         "wrong.taro:7:8: TypeError: no field :z; the record has :label :x")

    def test_narrowed_any_in_type_functions(self):
        # Luau gives a value of type any that a test has narrowed a type that no type function takes (#262).
        source = """
            (local c (require :@taro/core))
            (local s (require :@taro/schema))
            (type-alias Options {:path string :limit number?})
            (type-alias Box<T> {:value T})
            (fn files<A> [given: (| A Options)] -> (of s.Exact Options A [string]) (:: [] any))
            (fn box<T> [value: T] -> (of Box T) {: value})
            (local config: any {})
            (local plain (c.assoc {:id 1} :path (or config.path "a")))
            (print plain.id (# (files {:path (or config.path "src")})))
            (when config.limit
              (each [_ name (ipairs (files {:path "src" :limit config.limit}))] (print name)))
            (each [_ item (ipairs config)] (print (c.merge {:id 1} {: item}) box))
        """
        target = self.directory / "main.taro"
        target.write_text(source)
        self.assertEqual(self.check(target), [])
        result = run("lune", "run", ROOT / "cli.luau", "check", "main.taro", check=False, cwd=self.directory)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        for line, message in [
            ('(files {:path "a" :limt 1})', "unknown field :limt; did you mean :limit?"),
            ('(local n: number (or config.a "x")) (print n)', "Expected this to be 'number'"),
            ("(local n: number (box (or config.a 1))) (print n)", "Expected this to be 'number'"),
        ]:
            with self.subTest(line=line):
                target.write_text(source + line)
                self.assertIn(message, " ".join(self.check(target)))
        # Also where the type has the name of a type function, here or in another module.
        (self.directory / "other.taro").write_text("(export-type Assoc<T> {:value T})\n(fn box<T> [value: T] -> (of Assoc T) {: value})\n{: box}\n")
        for lines in [
            "(type-alias Assoc<T> {:value T})\n(fn box<T> [value: T] -> (of Assoc T) {: value})",
            "(local {: box} (require :./other))\n(print :two)",
        ]:
            with self.subTest(lines=lines):
                target.write_text(f"(local c (require :@taro/core))\n{lines}\n(local config: any {{}})\n(local n: number (box (or config.a 1)))\n(print (+ n 1) c)\n")
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn("5:", found[0])
                self.assertIn("Expected this to be 'number'", found[0])

    def test_core_records(self):
        # assoc, merge and the paths keep a record's type (#224).
        types = """
            (local c (require :@taro/core))
            (local {: update-in} (require :@taro/core))
            (type-alias Item {:sku string :qty number})
            (type-alias Order {:id number :status (| :open :paid) :items [Item] :note string?})
            (local order: Order {:id 1 :status :open :items [{:sku "pen" :qty 2}]})
        """
        good = types + """
            (fn pay [o: Order] -> Order (c.assoc o :status :paid))
            (local gift: Order (c.merge order {:note "gift"} {:id 2}))
            (local more: Order (update-in order [:items 1 :qty] #(+ $ 1)))
            (local again: Order (c.update-in more [:items 1 :qty] c.inc))
            (local renamed: Order (c.assoc-in order [:items 1 :sku] "ink"))
            (local priced (c.assoc order :total 12))
            (local sku: string (c.get-in order [:items 1 :sku]))
            (print (. (pay order) :status) gift.note gift.id (. again.items 1 :qty) (. renamed.items 1 :sku)
                   (+ priced.total 1) (string.upper sku) (c.count order.items) (c.empty? order.items))
            (local ages: {[string] number} {:ann 3})
            (local older: {[string] number} (c.assoc ages :bo 4))
            (print (. older :bo) (c.get-in ages [:cy] 0))
            (local data: any {:a {:b 1}})
            (print (c.get-in data [:a :c] "none") (. (c.assoc-in data [:a :b] "x") :a :b))
            (local totals (c.reduce #(c.update-in $1 [$2.sku] (fn [n] (+ (or n 0) $2.qty))) {} order.items))
            (print totals.pen)
            (print (. (c.update-in data [:a :c] #(or $ 5)) :a :c) (. (c.update (:: nil any) :n (fn [n: any] (or n 6))) :n))
            (local index (collect [_ i (ipairs order.items)] i.sku i))
            (print (c.get-in index [:pen :qty]))
            (type-alias Light (| :red :green))
            (fn seconds [light: Light] -> number (case light :red 20 :green 30))
            (print (. (c.map seconds [:red :green]) 2))
            (each [_ name (ipairs (c.sort-by c.identity (c.keys ages)))] (print (string.upper name)))
            (each [_ age (ipairs (c.distinct (c.vals ages)))] (print (+ age 1)))
            (local five (c.merge {:x 1} {:b 1} {:c 1} {:d 1} {:x "last"}))
            (print (string.upper five.x))
            (local bare: {:id number :status (| :open :paid) :items [Item]} (c.dissoc order :note))
            (local short: {:id number :note string?} (c.select-keys order [:id :note]))
            (local next: Order (c.update order :id #(+ $ 1)))
            (local dear (c.max-by #$.qty (c.concat order.items [{:sku "ink" :qty 5}])))
            (print bare.id short.id next.id (if dear dear.sku ""))
            (local skus: [string] (c.sort (c.mapcat #(c.map #$.sku $.items) [order])))
            (print (string.upper (or (c.first skus) "")) (c.sum (c.map #$.qty order.items)))
            (each [_ e (ipairs (c.entries (c.update-vals ages c.inc)))]
              (print (string.upper e.key) (+ e.value 1)))
            (local none (c.dissoc {:a 1 :b 2 :c 3 :d 4 :e 5} :a :b :c :d :e))
            (print (or none.e "gone"))
            (type-alias Tree {:value number :kids [Tree]})
            (local tree: Tree {:value 1 :kids []})
            (local grown: Tree (c.assoc tree :kids [tree {:value 2 :kids [tree]}]))
            (print (# grown.kids))
        """
        target = self.directory / "good.taro"
        target.write_text(textwrap.dedent(good))
        self.assertEqual(self.check(target), [])
        self.assertEqual(run("lune", "run", str(ROOT / "cli.luau"), str(target)).stdout.split(),
                         ["paid", "gift", "2", "4", "ink", "13", "PEN", "1", "false", "4", "0", "none", "x", "2", "5", "6", "2", "30", "ANN", "4", "LAST",
                          "1", "1", "2", "ink", "PEN", "2", "ANN", "5", "gone", "2"])
        for call, message in [
            ("(c.dissoc order :nte)", "dissoc: no field :nte; the table has :id :items :note :status"),
            ("(. (c.dissoc order :note :id) :id)", "Key 'id' not found in table '{ items: {{ qty: number, sku: string }}, status: \"open\" | \"paid\" }'"),
            ("(c.select-keys order [:id :nte])", "select-keys: no field :nte; the table has :id :items :note :status"),
            ("(c.update order :id tostring)", "update: field :id is number, got string"),
            ("(c.assoc order :status :payd)", "assoc: field :status is (| :open :paid), got :payd"),
            ("(c.merge order {:note 1})", "merge: field :note is (| string nil), got number"),
            # The same number of fields, with the same types (#256).
            ("(c.assoc order :items [{:skew \"ink\" :qty 1}])", "assoc: field :items is a table, got a table"),
            ("(c.merge order {:items [{:sku \"ink\" :qyt 1}]})", "merge: field :items is a table, got a table"),
            ("(string.upper (. (c.merge order {:total 1}) :id))", "Expected this to be 'string', but got 'number'"),
            ("(string.upper (. (c.merge order {:a 1} {:b 1} {:c 1}) :c))", "Expected this to be 'string', but got 'number'"),
            ("(update-in order [:items 1 :qty] tostring)", "update-in: field :qty is number, got string"),
            ("(c.assoc-in order [:items 1 :qty] :two)", "assoc-in: field :qty is number, got :two"),
            ("(c.get-in order [:itms 1] 0)", "get-in: no field :itms; the table has :id :items :note :status"),
            ("(c.get-in order [:id :x])", "get-in: :x is looked up in number, not in a table"),
        ]:
            target.write_text(textwrap.dedent(types) + f"(print {call})\n")
            self.assertEqual([re.sub(r"^7:\d+: TypeError: ", "", line) for line in self.check(target)], [message], call)

    def check(self, path):
        lines = run("lune", "run", ROOT / "cli.luau", "check", path.name, check=False, cwd=path.parent).stderr.splitlines()
        return sorted({line.removeprefix(path.name + ":") for line in lines if "Unused: " not in line})

    def test_locals_named_as_globals(self):
        # Generated code uses some of Luau's globals by name, and a local with the same name does
        # not change what it does (#201). Each global is a parameter of functions of its own.
        source = (ROOT / "src/taro.luau").read_text()
        names = re.findall(r'"(\w+)"', re.search(r"luauGlobals: .*?\nfor _, name in {(.*?)} do", source, re.S)[1])
        self.assertGreater(len(names), 30)
        functions, calls = "", ""
        for name in names:
            functions += f"""
                (fn strict-{name} [{name}: any n: number] -> number (case n 1 2))
                (fn forms-{name} [{name}: any xs: [number] n: number] -> string
                  (local [first & others] xs)
                  (var total 0)
                  (each [_ x (items xs)] (set total (+ total x)))
                  (for [k 1 2] (when (not= k 1) (set total (+ total k))))
                  (local doubled: [number] (icollect [_ x (items xs)] (* 2 x)))
                  (local keyed: [number] (collect [i x (items xs)] (values i x)))
                  (local sum (accumulate [a 0 _ x (items doubled)] (+ a x)))
                  (local evens: [number] (fcollect [k 2 4 2] k))
                  (local rest (.. "n" (case xs [a & more] (.. a (# more)) _ "none")))
                  (local tried (case-try xs [a & [b]] b 2 "two" (catch _ "other")))
                  (local tagged (doto {{:n 1}} (tset :n 2)))
                  (local maybe: (| {{:n number}} nil) (if (> n 5) nil tagged))
                  (local limits (if (and (< n .inf) (> n -.inf)) "in" "out"))
                  (local small (match n (or 1 2) "small" (where k (> k 9)) "large" _ "other"))
                  (local ends (let [{{: x :y [y & z]}} {{:x 1 :y [2 3 4]}}] (+ x y (# z))))
                  (join [first (# others) total sum (# keyed) (. evens 2) rest tried (?. maybe :n) limits small ends
                         (if (= {name} nil) "none" "given")]))"""
            calls += f"""
                (do (local (ok message) (pcall strict-{name} "x" 3))
                    (print ok (string.match (tostring message) "no case matched") (forms-{name} "x" [1 2 3] 2)))"""
        target = self.compile("""
            (local items ipairs)
            (fn join [parts: [any]] -> string
              (table.concat (icollect [_ part (ipairs parts)] (tostring part)) ","))""" + functions + calls)
        report = subprocess.run(["luau-analyze", target], capture_output=True, text=True).stderr
        self.assertNotIn("TypeError", report)
        lines = run("luau", target).stdout.splitlines()
        self.assertEqual(set(lines), {"false\tno case matched\t1,2,8,12,3,4,n12,two,2,in,small,5,given"})
        self.assertEqual(len(lines), len(names))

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

    def test_added_results_of_a_pack(self):
        # Where the compiler adds the result, it writes what the declared pack has (#294, #299).
        target = self.compile("""
            (local seen: [number] [])
            (fn show [xs: [number]] -> (values) (each [_ x (ipairs xs)] (table.insert seen x)))
            (fn count-down [x: number] -> (values) (var n x) (while (> n 0) (set n (- n 1))))
            (fn store [x: number] -> (values) (set (. seen 1) x))
            (fn match-one [x: number] -> (values) (case x 1 (print :one)))
            (fn either [x: number] -> (values) (if (> x 1) (print :a) (print :b)))
            (fn try-two [x: number] -> (values) (match-try x 1 2 2 (print :two)))
            (fn outer [x: number] -> (values number? string?)
              (fn strict [] -> number (case x 1 2))
              (fn loose [] (when (> x 1) 1))
              (strict)
              (loose)
              (when (> x 1) (values 1 "a")))
            (fn branch [x: number] -> (values number? string?) (if (> x 1) (values 1 "a")))
            (fn each-two [xs: [number]] -> (values number? string?) (each [_ x (ipairs xs)] (print x)))
            (fn thread [x: number?] -> (values number? string?) (-?> x (outer)))
            (fn many [x: number] -> (values ...number) (when (> x 1) (values x x)))
            (fn mixed [x: number] -> (values number? ...string) (when (> x 1) (values 1 "a")))
            (fn pair [] -> (values number number) (values 1 2))
            (fn one-each [x: boolean] -> (values ...number) (if x (pair) 0))
            (fn one-or-none [x: boolean] -> (values ...number) (when x (pair)))
            (fn quiet [x: boolean] -> (values number? string?) (if x (comment :quiet) (values 1 "a")))
            (print (select :# (one-each true)) (select :# (one-or-none true)) (select :# (quiet true)))
            (local t {})
            (fn t:method [x: number] -> (values) (when (> x 1) (print x)))
            (local anon (fn [x: number] -> (values) (for [i 1 x] (table.insert seen i))))
            (print (select :# (show [1])) (select :# (count-down 1)) (select :# (store 1)) (select :# (match-one 3)))
            (either 0)
            (print (select :# (try-two 3)) (select :# (t:method 0)) (select :# (anon 1)))
            (print (select :# (outer 1)) (select :# (branch 0)) (select :# (each-two [])) (select :# (thread nil)))
            (print (select :# (many 0)) (select :# (mixed 0)))
        """)
        run("luau-analyze", target)
        self.assertEqual(
            run("luau", target).stdout.split(),
            ["1", "1", "2", "0", "0", "0", "0", "b", "0", "0", "0", "2", "2", "2", "2", "0", "1"])
        # Only mixed, whose pack has one fixed type, takes one nil.
        self.assertEqual(target.read_text().count("return nil\n"), 1)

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
        say = "(fn say [x: string] (print x))\n"
        optional = "(type-alias T {:a number :b (| string nil)})\n"
        rows = [
            ('(fn f [x: string] (case x :a "one" _ nil))\n(f :a)\n',
             "Expected this to be 'string', but got 'nil'",
             '(fn f [x: string] -> string? (case x :a "one" _ nil))\n(f :a)\n'),
            ('(fn f [x: string] (when (= x :a) (print x) "one"))\n(f :a)\n',
             "Expected this to be 'string', but got 'nil'",
             '(fn f [x: string] -> string? (when (= x :a) (print x) "one"))\n(f :a)\n'),
            (say + '(fn f [x: number] (case x 1 (say "one") 2 (say "two")))\n(f 1)\n',
             "Expected this to be '()', but got 'nil'",
             say + '(fn f [x: number] (case x 1 (say "one") 2 (say "two")) nil)\n(f 1)\n'),
            ('(fn add [op: string text: string] (print op text))\n(each [op text (string.gmatch "+a-b" "([+-])(%w*)")] (add op text))\n',
             "Expected this to be 'string', but got 'string?'",
             '(fn add [op: string text: string] (print op text))\n(each [op text (string.gmatch "+a-b" "([+-])(%w*)")] (add op (or text "")))\n'),
            ('(fn say [x: string] (print x))\n(local (from _ name) (string.find "a=1" "(%w+)="))\n(when from (say name))\n',
             "Expected this to be 'string', but got 'string?'",
             '(fn say [x: string] (print x))\n(local (_ _ name) (string.find "a=1" "(%w+)="))\n(when name (say name))\n'),
            ('(local items: [number] [])\n(local push: (-> [number] nil) (fn [x: number] (table.insert items x)))\n(push 1)\n',
             "Expected this to be 'nil', but got '()'",
             '(local items: [number] [])\n(local push: (-> [number] (values)) (fn [x: number] (table.insert items x)))\n(push 1)\n'),
            ('(fn f [x: number] -> nil (print x))\n(f 1)\n',
             "Expected this to be 'nil', but got '()'",
             '(fn f [x: number] -> (values) (print x))\n(fn g [x: number] -> nil (print x) nil)\n(f 1)\n(g 1)\n'),
            (say + '(local f: (-> [string] (values)) (fn [x: string] (when (> x "a") (say "b") (say x))))\n(f "b")\n',
             "Expected this to be '()', but got 'nil'",
             say + '(local f: (-> [string] (values)) (fn [x: string] -> (values) (when (> x "a") (say "b") (say x))))\n(f "b")\n'),
            ('(local names ["a" "b"])\n(local name #(. names $))\n(print (name 1))\n',
             "Expected this to be 'number', but got 'unknown'",
             '(local names ["a" "b"])\n(local name #(. names (:: $ number)))\n(print (name 1))\n'),
            (token + "(table.insert toks {:kind :num :value 1})\ntoks\n",
             "Expected the indexer result to be exactly `{ kind: string, value: number }`",
             token + "(local t: Token {:kind :num :value 1})\n(table.insert toks t)\n"
             "(fn push [t: Token] (table.insert toks t))\n(push {:kind :op :op :+})\ntoks\n"),
            ("(local empty? #(= 0 (# $)))\n(print (empty? []))\n",
             "Operator '#' could not be applied to operand of type unknown",
             "(local empty?: (-> [[any]] boolean) #(= 0 (# $)))\n(print (empty? []))\n"),
            ('(local names ["a" "b"])\n(local t {:name #(. names $)})\n(print (t.name 1))\n',
             "Expected this to be 'number', but got 'unknown'",
             '(local names ["a" "b"])\n(local t {:name #(. names (:: $ number)) :at (fn [i: number] (. names i))})\n'
             '(print (t.name 1) (t.at 2))\n'),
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

    # Runs `check` on `program` and returns its exit code and what it reports, without the path.
    def check_lines(self, program):
        source = self.directory / "main.taro"
        source.write_text(program, newline="\n")
        result = run("lune", "run", "cli.luau", "check", source, check=False)
        return result.returncode, result.stderr.replace(source.as_posix() + ":", "").splitlines()

    CASE_TYPES = """(type-alias Key (| :a :b :c))
(type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number} {:kind :dot}))
(type-alias Reply (| {:ok true :key Key} {:ok false :error string}))
(type-alias Expr (| {:op :num :value number} {:op :add :left Expr :right Expr}
                    {:op :mul :left Expr :right Expr :unit string} {:op :text :left string}))
"""

    def test_check_script_that_ends_by_printing(self):
        # The branches of a last form that print give no value, so `check` does not compare them (#232).
        source = self.directory / "main.taro"
        for last in [
            '(case (two 1) (nil found) (print found) n (print n))',
            '(if (two 1) (print "a") (let [x 1] (print x)))',
            '(when (two 2) (print "b") (print "c"))',
            '(local f: (-> [number] (values)) (fn [x: number] (if (two x) (print x) (> x 9) nil (> x 8) (if (two x) nil (print x))))) (f 1)',
            '(fn f [b: boolean] (if b (print 1) 2)) (print (or (f false) 0) (two 1))',
            '(case (two 2) nil nil n (print n))',
            '(fn show [k: number] (case (two k) (nil found) (print found) n (print n))) (show 1)',
            '(fn add [xs: [number] n: number] (case (two n) m (table.insert xs m))) (add [] 1)',
            '(local f: (-> [number] (values)) (fn [x: number] (when (two x) (print x)))) (f 1)',
        ]:
            source.write_text('(fn two [n: number] -> (values number? (| string nil)) (if (> n 1) (values n nil) (values nil "x")))\n' + last)
            result = run("lune", "run", "cli.luau", "check", source, check=False)
            self.assertEqual((result.returncode, result.stderr), (0, ""), last)
        # A name that hides the function gives a value, whose type stays (#232).
        for last in [
            '(fn f [b: boolean] (let [print (fn [x: number] x)] (if b (print 1) 2))) (+ (f true) 1)',
            '(fn f [b: boolean] (do (fn print [x: number] x) (if b (print 1) 2))) (+ (f true) 1)',
            '(fn f [b: boolean] (local print (fn [x: number] x)) (if b (print 1) 2)) (+ (f true) 1)',
            '(fn f [b: boolean] (local print: (-> [number] number) (fn [x: number] x)) (if b (print 1) 2)) (+ (f true) 1)',
            '(fn f [b: boolean] (let [print: (-> [number] number) #(+ $ 1)] (if b (print 1) 2))) (+ (f true) 1)',
            '(fn f [b: boolean] (fn print<T> [x: T] -> T x) (if b (print 1) 2)) (+ (f true) 1)',
            '(fn f [b: boolean] (local (print _) (values (fn [x: number] x) 0)) (if b (print 1) 2)) (+ (f true) 1)',
            '(fn f [b: boolean] (let [(_ print) (values 0 (fn [x: number] x))] (if b (print 1) 2))) (+ (f true) 1)',
            '(fn f [b: boolean t: {:print (-> [number] number)}] (let [{: print} t] (when b (print 0)) (if b (print 1) 2)))\n'
            '(+ (f true {:print #(+ $ 1)}) 1)',
            # The function that prints is inside another, whose result stays.
            '(fn f [b: boolean] (if b (do (fn g [k: number] (case k 1 (print "a") _ nil)) (g 1) 1) 2)) (+ (f true) 1)',
            '(fn f [b: {:print (-> [number] number)}] (case b {: print} (print 1) _ 2)) (+ (f {:print #(+ $ 1)}) 1)',
            '(fn f [b: boolean print: (-> [number] number)] (if b (print 1) 2)) (+ (f true #(+ $ 1)) 1)',
        ]:
            source.write_text(last)
            result = run("lune", "run", "cli.luau", "check", source, check=False)
            self.assertEqual((result.returncode, result.stderr), (0, ""), last)
        # Where another branch gives a value, its type stays, so that a wrong use of it is reported.
        for branch in ['_ 2', '_ (do (local n 2) n)', '_ (if b nil 2)', '_ (case b 1 nil _ 2)', '_ (when (not b) 2)', '_ (tonumber "2")', '_ (-> 1 (+ 1))']:
            source.write_text(f'(fn f [b: any] (case b true (print 1) {branch}))\n(local x: (| {{:name string}} nil) (f false))\n(when x (print x.name))')
            result = run("lune", "run", "cli.luau", "check", source, check=False)
            self.assertEqual(result.returncode, 1, branch)
        source.write_text('(case (tostring 1) "1" (print (+ 1 "a")) _ (print 2))')
        self.assertIn("main.taro:1:", run("lune", "run", "cli.luau", "check", source, check=False).stderr)

    def test_check_branch_that_exits(self):
        # A branch that ends in process.exit or error returns nothing to compare with the others (#278).
        usage = '(fn usage [] (print "usage") (process.exit 2)) '
        say = "(fn say [] (print 1)) "
        for program in [
            '(if (fs.isDir "x") (print "a") (do (print "b") (process.exit 1)))',
            '(when (fs.isDir "x") (print "a") (process.exit 1))',
            '(fn main [n: number] (when (= n 0) (print "a") (process.exit 1))) (main 1)',
            '(if (fs.isDir "x") (do (print "a") (process.exit 1)) (each [_ x (ipairs [1])] (print x)))',
            '(if (fs.isDir "x") (do (stdio.write "a") (process.exit 1)) (stdio.write "b"))',
            '(if (fs.isDir "x") (do (print "a") (fs.removeDir "x")) (when (fs.isFile "x") (print "b") (fs.removeFile "x")))',
            say + '(if (fs.isDir "x") (say) (do (print "a") (process.exit 1)))',
            say + '(if (fs.isDir "x") (do (print "a") (process.exit 1)) (say))',
            '(fn f [x: number] (if (= x 1) (do (print 1) (process.exit 1)) 5)) (print (+ 1 (f 2)))',
            '(fn f [x: number] (if (= x 1) (do (print 1) (error "a")) 5)) (print (+ 1 (f 2)))',
            '(fn f [x: number] (case x 1 (do (print 1) (process.exit 1)) 2 "b" _ "a")) (print (.. "x" (f 2)))',
            # A function that always exits still has the type never.
            usage + '(fn f [x: number] (if (= x 1) (usage) 5)) (print (+ 1 (f 2)))',
            '(fn usage [n: number] (if (= n 1) (do (print 1) (process.exit 2)) (let [x 1] (process.exit x)))) '
            '(fn f [x: number] -> number (if (= x 1) (usage 1) 5)) (print (+ 1 (f 2)))',
            '(fn usage [n: number] (case n 1 (do (print 1) (process.exit 2)) _ (error "a"))) '
            '(fn f [x: number] -> number (if (= x 1) (usage 1) 5)) (print (+ 1 (f 2)))',
            # A name that hides the module gives a value.
            '(fn f [b: boolean process: {:exit (-> [number] number)}] (if b (do (print 1) (process.exit 1)) 2))\n'
            '(print (+ 1 (f true {:exit #(+ $ 1)})))',
        ]:
            with self.subTest(program=program):
                self.assertEqual(self.check_lines(program + "\n"), (0, []))
        # The type of the other branches stays.
        code, lines = self.check_lines('(fn f [x: number] (if (= x 1) (do (print 1) (process.exit 1)) 5))\n(print (.. "a" (f 2) {}))\n')
        self.assertEqual((code, lines[0][:13]), (1, "2:16: TypeErr"), lines)
        # Only check compiles it so.
        source = self.directory / "main.taro"
        source.write_text('(when true (print "a") (process.exit 3))\n', newline="\n")
        self.assertIn("return process.exit(3)", run("lune", "run", "cli.luau", "-c", source).stdout)
        result = run("lune", "run", "cli.luau", source, check=False)
        self.assertEqual((result.returncode, result.stdout), (3, "a\n"))

    def test_check_case_tags(self):
        # check compares the tags of a case with the type of its value (#197).
        tags, missing = "TypeError: no value here is ", "TypeError: case does not handle "
        for program, reports in [
            ("(fn f [s: Shape] -> number\n  (case s\n    {:kind :circle : r} r\n    {:kind :rct : w} 1\n    {:kind :dot} 0))",
             ["2:3: " + missing + "{:kind :rect}", "4:12: " + tags + ":rct; the type has :circle :dot :rect"]),
            ("(fn f [k: Key]\n  (case k (or :a :e) (print 1)) nil)", ["2:18: " + tags + ":e; the type has :a :b :c"]),
            ("(fn f [k: Key?] -> number?\n  (case k :a 1 :b 2))", ["2:3: " + missing + ":c"]),
            ("(fn f [k: Key]\n  (local n (case k :a 1))\n  n)", ["2:12: " + missing + ":b, :c"]),
            ("(fn f [r: Reply] -> number?\n  (case r {:ok true} 1))", ["2:3: " + missing + "{:ok false}"]),
            ("(fn f [r: Reply] -> number?\n  (case r {:ok true :key (or :a :d)} 1 _ 2))",
             ["2:33: " + tags + ":d; the type has :a :b :c"]),
            # A guard, or a test of another field, leaves some values of the tag.
            ("(fn f [k: Key n: number] -> number?\n  (case k :a 1 :b 2 (where :c (> n 1)) 3))", ["2:3: " + missing + ":c"]),
            ("(fn f [r: Reply] -> number?\n  (case r {:ok true :key :a} 1 {:ok true :key :b} 2 {:ok false} 3))",
             ["2:3: " + missing + "{:ok true}"]),
            ("(fn f [k: Key other: Key] -> number?\n  (match k other 1 :a 2 :b 3))", ["2:3: " + missing + ":c"]),
            ("(fn f [k: Key s: Shape] -> number?\n  (case (values k s) (:d _) 1 (_ {:kind :dto}) 2))",
             ["2:23: " + tags + ":d; the type has :a :b :c", "2:41: " + tags + ":dto; the type has :circle :dot :rect"]),
            # The catch clauses of case-try are for the values of every step.
            ("(fn f [k: Key next: (-> [Key] Key)] -> number?\n  (case-try k :d (next k) :a 1 (catch :e 2)))",
             ["2:15: " + tags + ":d; the type has :a :b :c"]),
            # A var has the types of all its values, also in a loop after it is set.
            ("(var k: Key :a)\n(set k :b)\n(for [_ 1 3]\n  (case k\n    :a (set k :b)\n    :b (set k :c)\n    :d (set k :a)))\n",
             ["7:5: " + tags + ":d; the type has :a :b :c"]),
        ]:
            with self.subTest(program=program):
                lines = self.CASE_TYPES.count("\n")
                expected = [f"{int(line) + lines}:{rest}" for line, rest in (r.split(":", 1) for r in reports)]
                use = "\n(print f)\n" if "(fn f" in program else ""
                self.assertEqual(self.check_lines(self.CASE_TYPES + program + use), (1, expected))

    def test_functions_with_several_results_that_end_in_error(self):
        # check accepts them (#332), and they raise and exit as before.
        program = """
(fn none [] -> (values) (error "none" 0))
(fn two [x: number] -> (values number string) (if (> x 0) (values x "a") (error "two" 0)))
(fn forms [x: number] -> (values number number)
  (if (= x 1) (error "a" 0) (= x 2) (-> "b" error) (error "c" 0)))
(fn cases [x: number] -> (values number number)
  (case x 1 (values 1 2) 2 (do (print x) (error "d" 0)) _ (let [m "e"] (error m 0))))
(fn clauses [x: number] -> (values number number) (match x 1 (error "f" 0) _ (error "g" 0)))
(fn threads [x: string?] -> (values) (-?> x error))
(fn spread [x: number] -> (values number string) (if (> x 0) (values (two x)) (error "h" 0)))
(fn nested [] -> (values number number)
  (local g (fn [y: string] -> number (error y 0)))
  (local h #(error $1 0))
  (print (pcall g "i"))
  (print (pcall h "j"))
  (error "k" 0))
(fn generic<T...> [...: T...] -> (values T...) (error "l" 0))
(fn bare<T...> [...: T...] -> T... (error "m" 0))
(fn branches<T...> [x: boolean ...: T...] -> T... (if x (error "n" 0) (error "o" 0)))
(fn quit [] -> (values) (process.exit 4))
(fn stop [x: number] -> (values number number) (if (> x 0) (values x x) (process.exit 3)))
(print (pcall none))
(print (pcall two 0))
(print (pcall forms 1))
(print (pcall forms 2))
(print (pcall cases 2))
(print (pcall clauses 1))
(print (pcall threads "m"))
(print (select :# (threads nil)))
(print (pcall spread 0))
(print (pcall nested))
(print (pcall generic 1))
(print (pcall bare 1))
(print (pcall branches true 1))
(print quit)
(print (stop 1))
(stop 0)
(print "not reached")
"""
        # check runs luau-analyze, which would also report a function without a last return.
        self.assertEqual(self.check_lines(program), (0, []))
        result = run("lune", "run", "cli.luau", self.directory / "main.taro", check=False)
        self.assertEqual(result.returncode, 3)
        words = result.stdout.split()
        self.assertEqual(words[-2:], ["1", "1"])
        for message in ["none", "two", "a", "d", "f", "h", "i", "j", "k", "l", "m", "n"]:
            self.assertIn(message, words)

    def test_generic_results_that_can_be_missing_or_that_raise(self):
        # T... may stand for values, so check reports a path without them, and none that raises.
        for result in ["T...", "(values T...)"]:
            with self.subTest(result=result):
                code, lines = self.check_lines(f"""(fn maybe<T...> [x: boolean ...: T...] -> {result} (when x (values ...)))
(local a: number (maybe false 1))
(print (+ a 1))
""")
                errors = [line for line in lines if "TypeError" in line]
                self.assertEqual((code, [line.split(":")[0] for line in errors]), (1, ["1"]), lines)
                self.assertIn("but got 'nil'", errors[0])
                program = f"""(fn abort<T...> [] -> {result} (error "stop" 0))
(print (pcall abort))
"""
                self.assertEqual(self.check_lines(program), (0, []))
                self.assertEqual(run("luau", self.compile(program)).stdout.split(), ["false", "stop"])

    def test_check_reports_a_fixed_result_missing_before_a_generic_pack(self):
        # Every fixed type takes a nil, so an any first does not hide a number that is missing.
        code, lines = self.check_lines("""(fn f<T...> [...: T...] -> (values any number T...) (while false (print 1)))
(local (_ b) (f 1))
(print (+ b 1))
""")
        errors = [line for line in lines if "TypeError" in line]
        self.assertEqual((code, [line.split(":")[0] for line in errors]), (1, ["1"]), lines)
        self.assertIn("but got 'nil'", errors[0])

    def test_case_with_an_optional_declared_pack(self):
        target = self.compile("""
            (fn one [x: number] -> (values number?) (case x 1 2))
            (fn either [x: number] -> (values (| nil number)) (case x 1 2))
            (fn both [x: number] -> (values number? string?) (case x 1 (values 1 "a")))
            (fn rest [x: number] -> (values ...number) (case x 1 2))
            (fn nothing [x: number] -> (values) (case x 1 (print x)))
            (print (one 0) (either 0) (one 1))
            (print (select :# (both 0)) (select :# (rest 0)) (select :# (nothing 0)))
        """)
        run("luau-analyze", target)
        self.assertEqual(run("luau", target).stdout.split(), ["nil", "nil", "2", "2", "0", "0"])

    def test_check_accepts_cases(self):
        # Cases that check has no ground to report, for their values or their types.
        program = self.CASE_TYPES + """
(fn shapes [s: Shape] -> number (case s {:kind :circle : r} r {:kind (or :rect :dot)} 1))
(fn keys [k: Key] -> number (case k :a 1 (or :b :c) 2))
(fn replies [r: Reply] -> number
  (case r {:ok true :key :a} 1 {:ok true :key (or :b :c)} 2 {:ok false :error ?e} 3))
(fn nested [s: Shape k: Key] -> number
  (case s
    {:kind (or :circle :dot)} 1
    _ (case s {:kind :rect : w} (case k :a w _ (case k :b 1 :c 2)))))
(type-fn Item [t] (case (. t :tag) "table" (. (assert (t:readindexer)) :result) _ t))
(fn head [xs: [number]] -> (of Item [number]) (. xs 1))
(print (head [1]))
(fn statements [s: Shape k: Key]
  (case s {:kind :dot} (print "dot"))
  (case k :a (print "a"))
  nil)
(fn effects [k: Key] -> (values) (case k :a (print "a")))
(var last "")
(fn assigns [k: Key] (case k :a (set last "a") :b (set last "b")))
(fn finish [] (print last))
(fn optional [k: Key ks: [Key]]
  (local n (or (case k :a 1) 0))
  (local ones (icollect [_ k (ipairs ks)] (case k :a 1)))
  (if (case k :b true) n (# ones)))
(fn untyped [x] (case x :a 1 :b 2 _ 3))
(fn others [x: any s: string b: boolean n: (| number :a)] -> number
  (+ (case x {:kind :a} 1 :b 2 _ 0) (case s :a 1 _ 0) (case b true 1 _ 0) (case n :z 1 _ 0)))
(fn generic<T> [x: T d: number] -> number (case (:: x any) :a 1 _ d))
(macro size [x] `(case ,x :a 1 :huge 2 _ 3))
(fn sized [k: Key] -> number (size k))
; Luau takes the type of k for "b" in this loop, and of door.state for "a" after the call.
(fn loop [ks: [Key]]
  (var k: Key :a)
  (var todo: [Shape] [])
  (set k :b)
  (set todo [{:kind :dot}])
  (each [_ next (ipairs ks)]
    (let [now k] (case now :a (print "a") :b (print "b") :c (print "c")))
    (each [_ s (ipairs todo)] (case s {:kind :rect} (print "rect") _ nil))
    (set todo [{:kind :rect :w 1 :h 2}])
    (set k next)))
(fn door [door: {:state Key :go (-> [] (values))}]
  (when (= door.state :a)
    (door.go)
    (case door.state :b (print "b") _ nil)
    (case door {:state :c} (print "c") _ nil))
  nil)
(print shapes keys replies nested statements finish effects assigns optional untyped others generic sized loop door)
"""
        self.assertEqual(self.check_lines(program), (0, []))

    def test_check_case_that_handles_every_tag(self):
        # The value is never nil where the clauses handle every value of the type (#284).
        program = self.CASE_TYPES + """(fn area [s: Shape] -> number
  (local a (case s {:kind :circle : r} (* 3 r r) {:kind (or :rect :dot)} 1))
  (+ a 1))
(fn key [k: Key] -> number (+ 1 (match k :a 1 :b 2 :c 3)))
(fn reply [r: Reply] -> number (+ 1 (case r {:ok true :key :a} 1 {:ok true :key (or :b :c)} 2 {:ok false} 3)))
(fn inferred [k: Key] (case k :a 1 (or :b :c) 2))
(fn names [p: (| {:kind :a :x number :y number?} {:kind :b})] -> number
  (+ (case p {:kind :a : x : ?y} 1 {:kind :b} 2) (case p {:kind :a :x ?v :y ?w &as p} 1 {:kind :b} 2)))
(print (area {:kind :dot}) (key :c) (reply {:ok true :key :b}) (+ 1 (inferred :b)) (names {:kind :b}))
"""
        self.assertEqual(self.check_lines(program), (0, []))
        self.assertEqual(run("luau", self.compile(program)).stdout.split(), ["2", "4", "3", "3", "4"])
        # A name that a pattern repeats is an equality test, also with ? before it.
        for pattern in ["{:kind :a :x v :y v}", "{:kind :a :x ?v :y v}", "{:kind :a :x v :y ?v}", "{:kind :a :x ?v :y ?v}",
                        "{:kind :a :x (or ?v [v]) :y ?v}", "{:kind :a :x v &as v}", "{:kind :a &as ?v :x ?v}",
                        # A literal is a test too.
                        "{:kind :a &as nil}", "{:kind :a &as :b}", "{:kind :a :x nil}", "{:kind :a :x (or 1 nil)}"]:
            with self.subTest(pattern=pattern):
                code, lines = self.check_lines("(fn f [p: (| {:kind :a :x number :y number} {:kind :b})] -> number\n"
                                               f"  (+ 1 (case p {pattern} 1 {{:kind :b}} 2)))\n(print f)\n")
                self.assertEqual(code, 1)
                self.assertIn("2:8: TypeError: case does not handle {:kind :a}", lines)
                self.assertTrue(any("number?" in line for line in lines), lines)
        # Elsewhere the value can be nil.
        for case in [
            "(fn f [k: Key? n: number] -> number (+ n (case k :a 1 :b 2 :c 3)))",
            "(fn f [o: (| {:kind :a :n number?} {:kind :b}) n: number] -> number (+ n (case o {:kind :a : n} 1 {:kind :b} 2)))",
            "(fn f [k: Key n: number] -> number (+ n (case k :a 1 :b 2 :c (when (> n 1) 3))))",
            "(fn f [s: string n: number] -> number (+ n (case s :a 1 :b 2)))",
            "(fn f [x: any n: number] -> number (+ n (case x :a 1 {:kind :b} 2)))",
        ]:
            with self.subTest(case=case):
                code, lines = self.check_lines(self.CASE_TYPES + case + "\n(print f)\n")
                self.assertEqual((code, len(lines)), (1, 1), lines)
                self.assertIn("number?", lines[0])

    def test_check_narrows_or_patterns(self):
        # Fields bound beside an `or` of tags had `~nil`, and the types of other members.
        program = self.CASE_TYPES + """(fn total [e: Expr] -> number
  (case e
    (where {:op (or :add :mul) : left : right} (= left right)) (* 2 (total left))
    {:op (or :add :mul) : left : right} (+ (total left) (total right))
    {:op :num : value} value
    {:op :text : left} (# left)))
(print (total {:op :add :left {:op :num :value 1} :right {:op :text :left "ab"}}))
"""
        self.assertEqual(self.check_lines(program), (0, []))
        self.assertEqual(run("luau", self.compile(program)).stdout.strip(), "3")

    def test_check_large_module(self):
        # Luau gives up on a module of this size with what check adds to it, but not without.
        # Each function is in a block of its own, since Luau allows 200 locals in one.
        program = self.CASE_TYPES + "".join(
            f"(do (fn f{i} [s: Shape] -> number (case s {{:kind :circle : r}} r {{:kind :rect : w}} w {{:kind :dot}} 0))\n(print f{i}))\n"
            for i in range(500))
        self.assertEqual(self.check_lines(program), (0, []))

        # The other files of the same command keep their reports.
        (self.directory / "large.taro").write_text(program)
        (self.directory / "key.taro").write_text(
            "(type-alias Key (| :a :b))\n(fn check [k: Key] -> number (case k :a 1))\n(print check)\n")
        result = run("lune", "run", ROOT / "cli.luau", "check", "key.taro", "large.taro", check=False, cwd=self.directory)
        self.assertEqual((result.returncode, result.stderr.splitlines()),
                         (1, ["key.taro:2:30: TypeError: case does not handle :b"]))

    def test_check_wrong_guesses(self):
        # Two guesses that run with another meaning are reports of check, and nothing else changes (#205).
        def index(name, over="xs"):
            return (f"TypeError: {name} is each index of the array, not each item; bind _ {name} (ipairs {over}) for the items, "
                    f"or {name} _ (ipairs {over}) for the indexes")
        def parameter(name, before):
            return f"TypeError: {name} is a parameter of its own here, not the type of {before}; write {before}: {name}"
        xs = "(local xs: [string] [\"a\"])\n"
        for source, expected in [
            (xs + "(each [x xs] (print x))", ["2:8: " + index("x")]),
            (xs + "(each [x xs &until (= x 2)] (print x))", ["2:8: " + index("x")]),
            (xs + "(print (# (icollect [x xs] x)))", ["2:22: " + index("x")]),
            (xs + "(print (accumulate [n 0 x xs] (+ n x)))", ["2:25: " + index("x")]),
            ("(local t {:xs [1]})\n(each [i t.xs] (print i))", ["2:8: " + index("i", "t.xs")]),
            ("(fn get [] -> [number] [1])\n(each [n (get)] (print n))", ["2:8: " + index("n", "xs")]),
            ("(fn f [xs: (| [number] nil)]\n  (when xs (each [x xs] (print x)))\n  nil)\n(f)", ["2:19: " + index("x")]),
            (xs + "(each [[a] xs] (print a))",
             ["2:8: TypeError: the pattern gets each index of the array, not each item; bind _ before it, over (ipairs xs)"]),
            ("(fn f [x number] x)\n(print f)", ["1:10: " + parameter("number", "x")]),
            ("(fn f [x string y any] (string.upper (.. x y)))\n(print f)",
             ["1:10: " + parameter("string", "x"), "1:19: " + parameter("any", "y")]),
            ("(fn f [x string] (string.len x))\n(print f)", ["1:10: " + parameter("string", "x")]),
            ("(print (fn [ok boolean] ok))", ["1:16: " + parameter("boolean", "ok")]),
        ]:
            with self.subTest(source=source):
                returncode, lines = self.check_lines(source + "\n")
                self.assertEqual(returncode, 1)
                for line in expected:
                    self.assertEqual(lines.count(line), 1, lines)
        for source in [
            xs + "(each [x (pairs xs)] (print x))\n(each [_ x (ipairs xs)] (print x))\n(each [i _ (ipairs xs)] (print i))",
            xs + "(each [_ xs] (print 1))\n(each [i x xs] (print i x))",
            "(local tags: {[string] boolean} {:a true})\n(each [k tags] (print k))",
            '(each [w (string.gmatch "a b" "%a")] (print w))',
            "(fn f [xs: any] (each [x xs] (print x)) nil)\n(f [1])",
            "(fn f [name string] (.. name string))\n(print f)",
            "(fn f [x string] (+ x string.value))\n(print f)",
            "(fn f [x string] (string:upper x))\n(print f)",
            "(fn f [x string] (+ x string.len))\n(print (f 1 {:len 2}))",
            "(fn f [x string] (print x [string.len x]) nil)\n(f 1 {:len 2})",
            "(fn f [x string] (+ x (string.len)))\n(print (f 1 {:len (fn [] 2)}))",
            "(fn f [x string] (string.format x string))\n(print f)",
            "(fn f [x any] (set any.count x) nil)\n(print f)",
            "(fn f [x any] (print x (. any :count)) nil)\n(print f)",
            "(fn f [number] number)\n(print f)",
            "(fn f [x: number any] x)\n(print f)",
        ]:
            with self.subTest(source=source):
                self.assertEqual(self.check_lines(source + "\n"), (0, []))

    def test_luau_limits(self):
        # Code that passes one of Luau's limits is an error at its Taro position, also in check,
        # for which luau-analyze alone does not compile the code (#204).
        def taro(*args, input=None):
            return run("lune", "run", ROOT / "cli.luau", *args, check=False, cwd=self.directory, input=input)
        locals_ = "too many locals in one function"
        for name, program, expected in [
            ("locals", "".join(f"(local a{i} (tostring {i}))\n" for i in range(201)), f"201:1: {locals_} (Luau's limit is 200)"),
            ("forms", "(fn f [v: number]\n  [" + "\n".join("(case v 1 2 _ 3)" for _ in range(201)) + "])\n(print (# (f 1)))\n",
             f"101:1: {locals_}, with those that forms such as case and let add inside an expression (Luau's limit is 200)"),
            ("arguments", "(fn f [...: number] (select :# ...))\n\n(print (f " + "1 " * 300 + "))\n",
             "3:1: too many values at once in one function, such as the arguments of a call (Luau's limit is 255)"),
            ("outer", "(fn f []\n" + "".join(f"(local a{i} (tostring {i}))\n" for i in range(120)) + "(fn []\n"
             + "".join(f"(local b{i} (tostring {i}))\n" for i in range(120))
             + "(fn [] (.. " + " ".join(f"a{i} b{i}" for i in range(120)) + "))))\n(print (f))\n",
             "too many names from outside in one function (Luau's limit is 200)"),
        ]:
            with self.subTest(name=name):
                (self.directory / f"{name}.taro").write_text(program, newline="\n")
                (self.directory / f"{name}_test.taro").write_text(f"(require :./{name})\n", newline="\n")
                for args in ([f"{name}.taro"], ["check", f"{name}.taro"], ["check", f"{name}_test.taro"]):
                    result = taro(*args)
                    self.assertEqual((result.returncode, result.stdout), (1, ""), args)
                    line = result.stderr.strip()
                    self.assertTrue(line.startswith(f"{name}.taro:") and line.endswith(expected), (args, line))
                self.assertIn(f"{name}.taro:", taro("test", f"{name}_test.taro").stdout)
                result = taro("-", input=program)
                self.assertEqual((result.returncode, len(result.stderr.strip().splitlines())), (1, 1))
                self.assertTrue(result.stderr.startswith("stdin:"), result.stderr)
        # The code that check analyzes has more locals than the code that runs, which is what counts.
        program = self.CASE_TYPES + "(fn f [s: (| {:kind :a} {:kind :b :w number} {:kind :c :w number})]\n" + "".join(
            f"(local a{i} (tostring {i}))\n(case s {{:kind (or :b :c) : w}} (print w a{i}))\n" for i in range(150)) + "nil)\n(f {:kind :a})\n"
        returncode, lines = self.check_lines(program)
        self.assertEqual((returncode, [line for line in lines if "Unused" not in line]), (0, []))

    def test_check_reports_a_type_error_that_names_the_check(self):
        self.assertEqual(self.check_lines("(local x: :__taro_case :other)\n(print x)\n"),
                         (1, ["1:1: TypeError: Expected this to be '\"__taro_case\"', but got '\"other\"'"]))

    def test_check_maps_lines_in_messages(self):
        program = "; a comment\n\n(fn f [x: number]\n  (let [x (+ x 1)] (print x))\n  nil)\n(f 1)\n"
        self.assertEqual(self.check_lines(program),
                         (0, ["4:11: LocalShadow: Variable 'x' shadows previous declaration at line 3"]))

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

        (project / "shapes" / "init.taro").write_text('(print [)\n')
        broken = self.directory / "broken"
        result = run("lune", "run", "cli.luau", "build", project, "-o", broken, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("shapes/init.taro:1:9:", result.stderr)
        self.assertFalse(broken.exists())

    def test_script_arguments(self):
        src = self.directory / "src"
        src.mkdir()
        main = src / "main.taro"
        main.write_text(
            '(local {: script-args} (require :@taro/script))\n'
            '(local lib (require :./lib))\n'
            '(print (serde.encode :json (script-args)))\n'
            '(print (= (# (script-args)) (lib.count)))\n', newline="\n")
        # A required module sees the script's arguments, and `...` of a function is not the script's.
        (src / "lib.taro").write_text(
            '(local {: script-args} (require :@taro/script))\n'
            '(fn size [...: string] (select "#" ...))\n'
            '{:count (fn [] (size (table.unpack (script-args))))}\n', newline="\n")
        out = self.directory / "out"
        result = run("lune", "run", "cli.luau", "build", src, "-o", out)
        self.assertEqual(result.stderr, f"compiled 2 .taro files to {out.as_posix()}\n")
        for args in [[], ["x", "y z"], ["", "--verbose", "-n=3", "-5"], ["--", "--help", "--version"],
                     ["--native", "x", "--", "y"], ["build", "-o"], ["\u00e9", "*", "$HOME", "%PATH%", "a\\b"]]:
            with self.subTest(args=args):
                expected = [args or {}, True]  # serde writes an empty table as {}
                for command in [("cli.luau", main), ("cli.luau", "run", main), ("cli.luau", out / "main.luau"),
                                (out / "main.luau",)]:
                    result = subprocess.run(["lune", "run", *command, *args], cwd=ROOT, capture_output=True)
                    self.assertEqual([json.loads(line) for line in result.stdout.splitlines()], expected,
                                     (command, result.stderr))
        run("lune", "run", "cli.luau", "check", src)
        (self.directory / "tasks.taro").write_text(
            '(local {: script-args} (require :@taro/script))\n'
            '(task :first (print (# [...]) (table.concat (script-args) ",")))\n'
            '(task :last {:depends [:first]} (print (# [...]) (table.concat (script-args) ",")))\n', newline="\n")
        result = run("lune", "run", ROOT / "cli.luau", "task", "--quiet", "last", "x", "-y", cwd=self.directory)
        self.assertEqual(result.stdout, "0 x,-y\n2 x,-y\n")
        code = "((. (require :@taro/script) :script-args))"
        self.assertIn('"-x"', run("lune", "run", "cli.luau", "-e", code, "-x").stdout)
        # In the REPL there are none, also from a library loaded again.
        count = f"(# {code})\n"
        result = run("lune", "run", "cli.luau", "repl", input=count + ",reload @taro/script\n" + count)
        self.assertEqual(result.stdout.count("taro> 0\n"), 2, result.stdout + result.stderr)

    def test_build_warns_about_script_varargs(self):
        warning = "warning: ... is empty when Lune runs the built file; use (script-args) from @taro/script"
        for code, position in [
            ("(print ...)", "1:8"),
            ("(local x 1)\n(when x\n  (print [...]))", "3:11"),
            ("(macro show [] `(print ...))\n(show)", "2:1"),
            ("(fn f [...] (print ...))\n(f 1)", None),
            ("(macro show [...] `(print ,...))\n(show 1)", None),
            ("(comment (print ...))\n(print :...)", None),
        ]:
            with self.subTest(code=code):
                source = self.directory / "main.taro"
                source.write_text(code + "\n", newline="\n")
                out = self.directory / "main.luau"
                result = run("lune", "run", "cli.luau", "build", source, "-o", out)
                self.assertEqual(result.stderr,
                                 (f"{source.as_posix()}:{position}: {warning} and build the file's directory\n"
                                  if position else "")
                                 + f"compiled 1 .taro file to {out.as_posix()}\n")
                self.assertTrue(out.exists())
                self.assertEqual(run("lune", "run", "cli.luau", "-c", source).stderr, "")
        source = self.directory / "src" / "main.taro"
        source.parent.mkdir()
        source.write_text("(print ...)\n", newline="\n")
        out = self.directory / "out"
        result = run("lune", "run", "cli.luau", "build", source.parent, "-o", out)
        self.assertEqual(result.stderr,
                         f"{source.as_posix()}:1:8: {warning}\ncompiled 1 .taro file to {out.as_posix()}\n")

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

        # A type on a fresh name is checked where the function is called.
        main.write_text('(macro add [by] `(fn [n#: number] (+ n# ,by)))\n(print ((add 1) 2))\n(print ((add 1) "a"))\n')
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertIn(f"{main.as_posix()}:3:", result.stderr)
        self.assertNotIn(f"{main.as_posix()}:2:", result.stderr)

    def test_splice(self):
        (self.directory / "points.taro").write_text(
            "(macro defpoint [name]\n"
            "  `(splice\n"
            "     (export-type ,name {:x number :y number})\n"
            '     (fn ,(sym (.. "make-" name.value)) [x#: number y#: number] -> ,name\n'
            "       {:x x# :y y#})))\n")
        shapes = self.directory / "shapes.taro"
        shapes.write_text("(import-macros :./points)\n(defpoint Point)\n{: make-Point}\n")
        main = self.directory / "main.taro"
        program = "(local s (require :./shapes))\n(local p: s.Point (s.make-Point 1 2))\n(print (+ p.x p.y))\n"
        main.write_text(program)
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertEqual((result.returncode, result.stderr), (0, ""))
        self.assertEqual(run("lune", "run", "cli.luau", main).stdout, "3\n")

        # The type and the function are checked where they are used.
        main.write_text(program + "(print (s.make-Point 1 :b) p.z)\n")
        result = run("lune", "run", "cli.luau", "check", main, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn(f"{main.as_posix()}:4:", result.stderr)
        self.assertNotIn(shapes.as_posix(), result.stderr)

        # Each form's names persist between REPL entries.
        session = (
            "(macro defs [a f] `(splice (var ,a 1) (fn ,f [] (set ,a (+ ,a 1)) ,a)))\n"
            "(defs n inc)\n"
            "(inc)\n"
            "n\n"
            "(splice (macro two [] 2) (local b (two)))\n"
            "(+ b (two))\n"
        )
        result = run("lune", "run", "cli.luau", "repl", input=session)
        values = [line.removeprefix("taro> ") for line in result.stdout.splitlines()[1:]]
        self.assertEqual([values[2], values[3], values[5]], ["2", "2", "4"])
        self.assertEqual(run("lune", "run", "cli.luau", "-e", "(splice (local a 1) (values a 2))").stdout, "1\t2\n")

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

    def test_guide(self):
        """The program of docs/guide.md runs as the page says, passes check and is formatted."""
        text = (ROOT / "docs/guide.md").read_text()
        program, data = self.directory / "means.taro", self.directory / "data.txt"
        program.write_bytes(text.split("```clojure\n")[1].split("```")[0].encode())
        taro = lambda *args, check=True: run("lune", "run", "cli.luau", *args, check=check)
        self.assertEqual(taro("check", program).stdout, "")
        taro("fmt", "--check", program)
        data.write_bytes(b"south 3\nnorth 12.5\r\nnorth 2\n")
        self.assertEqual(taro(program, data).stdout, "north    7.2\nsouth    3.0\n")
        data.write_bytes(b"north 1\nsouth x\n")
        for args, message in (([data], "line 2: expected a name and a number\n"), ([], "usage: means.taro FILE\n")):
            result = taro(program, *args, check=False)
            self.assertEqual((result.returncode, result.stdout, result.stderr), (1, "", message))
        printed = taro("guide").stdout
        self.assertEqual(printed.split("```clojure\n")[1].split("```")[0], program.read_text())
        self.assertNotIn("<!--", printed)
        version = taro("--version").stdout.split()[1]
        links = re.findall(r"\]\(([^)#]+)", printed)
        self.assertEqual(set(links) - {"https://luau.org"}, {f"https://github.com/fino-run/taro/blob/v{version}/docs/reference.md"})
        for args in (["guide", "x"], ["guide", "--native"]):
            self.assertEqual(taro(*args, check=False).returncode, 2, args)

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
        # @self alone names no module.
        result = run("lune", "run", "cli.luau", "-e", "(require :@self)", check=False)
        self.assertEqual((result.returncode, result.stderr), (1, "-e:1:1: -e: cannot find module @self\n"))

    def test_unknown_name_in_core(self):
        # The hint reads the names from the library itself (#206).
        for name in ["map", "assoc-in", "blank?"]:
            result = run("lune", "run", "cli.luau", "-e", f"({name})", check=False)
            self.assertEqual((result.returncode, result.stderr.strip()),
                             (1, f"-e:1:2: unknown name {name}; it is in @taro/core: (local {{: {name}}} (require :@taro/core))"))

    def test_library_errors(self):
        # Luau shows a chunk name that starts with @ or = without the [string "..."] around it.
        # An error in a library, or in a module under a directory named so, still names its .taro line.
        lines = (ROOT / "lib/core.taro").read_text(encoding="utf-8").splitlines()
        row = next(at for at, line in enumerate(lines, 1) if "(tset result i (f x))" in line)
        column = lines[row - 1].index("(tset") + 1
        message = f"@taro/core:{row}:{column}: attempt to call a number value\n"
        main = self.directory / "main.taro"
        main.write_bytes(b"(local c (require :@taro/core))\n(print (pcall c.map 5 [1]))\n(c.map 5 [1])\n")
        result = run("lune", "run", "cli.luau", main, check=False)
        self.assertEqual((result.returncode, result.stdout, result.stderr), (1, f"false {message}", message))
        result = run("lune", "run", "cli.luau", "repl", input="((. (require :@taro/core) :map) 5 [1])\n")
        self.assertEqual(result.stderr, message)
        # Each REPL input has its own lines: an error in a function from an earlier input names
        # its line there, uncaught or caught by pcall.
        session = '(fn g []\n (local a 1)\n (error "gg"))\n(do (print 1)\n (print 2)\n (print (pcall g))\n (g))\n'
        result = run("lune", "run", "cli.luau", "repl", input=session)
        self.assertIn("false repl:3:2: gg\n", result.stdout)
        self.assertEqual(result.stderr, "repl:3:2: gg\n")
        for name in ("@lib", "=lib"):
            (self.directory / name).mkdir()
            (self.directory / name / "a.taro").write_bytes(b'(local M {})\n(fn M.boom []\n\n  (error "x"))\nM\n')
            main.write_bytes(f"(local a (require :./{name}/a))\n(a.boom)\n".encode())
            result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "main.taro"],
                                    cwd=self.directory, text=True, capture_output=True)
            self.assertEqual((result.returncode, result.stderr), (1, f"{name}/a.taro:4:3: x\n"))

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

    def repl(self, setup, expected):
        """Runs the `setup` entries in self.directory, then checks what each entry of `expected`,
        a list of (entry, output) pairs, prints on standard output or standard error."""
        entries = [*setup, *(entry for entry, _ in expected)]
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "repl"], cwd=self.directory, text=True, check=True,
                                input="".join(entry + "\n" for entry in entries), stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        shown = result.stdout.replace("  ... ", "").split("taro> ")[1:-1]
        self.assertEqual(len(shown), len(entries), result.stdout)
        for (entry, output), actual in zip(expected, shown[len(setup):]):
            with self.subTest(entry):
                self.assertEqual(actual.rstrip("\n"), output)

    def test_repl_doc_and_find(self):
        (self.directory / "calc.taro").write_bytes(
            b'(local M {})\n(fn M.double [x: number] -> number\n  "Twice x.\n   Always."\n  (* 2 x))\nM\n')
        (self.directory / "m.taro").write_bytes(b'(macro a [x] "Adds one." `(+ ,x 1))\n(macro b [x] x)\n(fn helper [] 5)\n')
        (self.directory / "plain.luau").write_bytes(b"return {\n\tup = function(s) return s:upper() end,\n}\n")
        (self.directory / "table.taro").write_bytes(
            b'{:first (fn [a] "First." a)\n :other (fn [y] "Other." (* 2 y)) :hash #(+ $ 1)}\n')
        inc = '(fn inc [x] "Adds one." (+ x 1))'
        self.repl([
            "(local calc (require :./calc)) (local c (require :@taro/core)) (local plain (require :./plain))"
            " (local t (require :./table))",
            inc,
            "(local twice #(* $ 2))",
            "(import-macros {: a :a plus} :./m)",
            '(macros {:q (fn [y] "Q." y)})',
            "(macro define [name] `(fn ,name [] 1))",
            "(define made)",
        ], [
            # Each function in a table has its own position, also when it does not start a line.
            (",doc t.first", "(fn [a])\n  First."),
            (",doc t.other", "(fn [y])\n  Other."),
            (",find t.other", 'table.taro:2:9: :other (fn [y] "Other." (* 2 y)) :hash #(+ $ 1)}'),
            (",doc t.hash", "#(+ $ 1)"),
            (",doc made", "made is a function"),
            (",find made", "repl:1:1: (define made)"),
            (",doc if", "(if test yes no), (if a x b y z)\n  Evaluates the branch after the first truthy test, "
                        "or the last one. Without an else, nil."),
            (",find if", "if is a form of the language; ,doc if describes it"),
            (",doc calc.double", "(fn M.double [x: number] -> number)\n  Twice x.\n  Always."),
            (",find calc.double", "calc.taro:2:1: (fn M.double [x: number] -> number"),
            (",doc c.inc", "(fn inc [x: number] -> number)\n  x plus 1."),
            (",doc inc", "(fn inc [x])\n  Adds one."),
            (",find inc", "repl:1:1: " + inc),
            (",doc twice", "#(* $ 2)"),
            (",doc plus", "(macro a [x])\n  Adds one."),
            (",find plus", 'm.taro:1:1: (macro a [x] "Adds one." `(+ ,x 1))'),
            (",doc q", "(macro q [y])\n  Q."),
            (",doc plain.up", "plain.up is a function"),
            (",find plain.up", "plain.luau:2:1: up = function(s) return s:upper() end,"),
            (",doc string.upper", "string.upper is a built-in function"),
            (",find fs.readFile", "no definition found for fs.readFile"),
            (",doc calc", "calc is a table"),
            (",doc nope", "repl:1:1: unknown name nope"),
            (",doc", ",doc expects a name; ,help lists the commands"),
            (",doc (f)", ",doc expects a name; ,help lists the commands"),
            (",nope", "unknown command ,nope; ,help lists the commands"),
            # Only the macros an import names, and none of the module's other names, are in scope.
            ("(b 1)", "repl:1:2: unknown name b"),
            ("(helper)", "repl:1:2: unknown name helper"),
            # A macro can be defined again, as a function can.
            ("(macro a [x] x)", "nil"),
            ("(a 5)", "5"),
            (",compile (macro a [x] x)", "return nil"),
            # An entry that fails to compile defines nothing.
            ("(macro a [x] 0) (nope)", "repl:1:18: unknown name nope"),
            ("(a 5)", "5"),
            # A macro from an earlier entry reports the position of its call.
            ("(macro bad [x] `(nope ,x))", "nil"),
            ("(do (bad 1))", "repl:1:5: unknown name nope"),
        ])

    def test_repl_complete_and_compile(self):
        self.repl(["(local t {:name 1 :next-one (fn [] 1) :other 2 5 5})", '(local my-text "abc")', "(var n 1)",
                   "(macro nope [x] x)",
                   "(local object (setmetatable {:own 1 :hidden 2} {:__index {:inherited (fn [] 1) :hidden (fn [] 1)}}))"], [
            (",complete object:", "object:inherited"),
            (",complete object.", "object.hidden object.inherited object.own"),
            (",complete t.n", "t.name t.next-one"),
            (",complete t:n", "t:next-one"),
            (",complete my-text:up", "my-text:upper"),
            (",complete my", "my-text"),
            (",complete math.f", "math.floor math.fmod math.frexp"),
            (",complete no", "nope not not="),
            (",complete datet", "datetime"),
            (",complete zzz", ""),
            (",complete zzz.a", ""),
            (",compile (set n (+ n 1))", "n = (n + 1)\nreturn nil"),
            ("n", "1"),
        ])
        # A form can take several lines, and errors keep the columns of the input.
        result = run("lune", "run", "cli.luau", "repl", input=",compile (+ 1\n2)\n,compile (foo)\n(+ 1 2)\n")
        self.assertIn("taro>   ... return (1 + 2)\n", result.stdout)
        self.assertIn("taro> 3\n", result.stdout)
        self.assertEqual(result.stderr, "repl:1:11: unknown name foo\n")

    def test_repl_reload_and_reset(self):
        # The program rewrites its own modules, so one session sees each version.
        write = "(fn write [name text] (fs.writeFile name text))"
        first = '(write "m.taro" "(local M {}) (fn M.f [] 1) (fn M.old [] 0) M")'
        self.repl([write, first, "(local m (require :./m))", "(local same m)",
                   '(write "m.taro" "(local M {})\\n(fn M.f [] (error :two))\\nM")'], [
            ("(m.f)", "1"),
            (",reload m", "reloaded m.taro"),
            ("(= m same)", "true"),
            ("m.old", "nil"),
            ("(m.f)", "m.taro:2:12: two"),
            # A module that fails to load again stays as it was, with its own positions.
            ('(write "m.taro" "\\n\\n(error :three)")', ""),
            (",reload ./m", "m.taro:3:1: three"),
            ("(m.f)", "m.taro:2:12: two"),
            ('(write "m.taro" "(+ 1")', ""),
            (",reload m", "m.taro:1:1: unclosed list, expected )"),
            ('(write "m.taro" "5")', ""),
            (",reload m", "reloaded m.taro; require it again to use the new value"),
            ("(require :./m)", "5"),
            (",reload ./other", "./other is not a loaded module"),
            (",reload write", "write is not a loaded module"),
            # A module that failed to load can be required again once it is fixed.
            ('(write "n.taro" "(error :broken)")', ""),
            ("(require :./n)", "n.taro:1:1: broken"),
            ('(write "n.taro" "6")', ""),
            ("(require :./n)", "6"),
            # A function from before a reload keeps its own positions.
            ('(write "f.taro" "(local M {})\\n(fn M.g [] (error :old))\\nM")', ""),
            ("(local {: g} (require :./f))", "nil"),
            ('(write "f.taro" "(local M {})\\n(fn M.h [] 1)\\n\\n(fn M.g [] 2)\\nM")', ""),
            (",reload ./f", "reloaded f.taro"),
            ("(g)", "f.taro:2:12: old"),
            (",find g", "f.taro:2:1: (fn M.g [] (error :old))"),
            # Two modules can give the same table.
            ('(write "again.taro" "(require :./f)")', ""),
            ("(local again (require :./again))", "nil"),
            (",reload ./again", "reloaded again.taro"),
            ("(again.g)", "2"),
            (",reload again", "reloaded f.taro"),
            ("(again.g)", "2"),
            ('(write "again.taro" "{:mine 1}")', ""),
            (",reload ./again", "reloaded again.taro; require it again to use the new value"),
            ("(. (require :./again) :mine)", "1"),
            ("((. (require :./f) :g))", "2"),
            # A module's metatable goes with its contents.
            ('(write "s.taro" "(setmetatable {:a 1} {:__newindex (fn [] (error :readonly)) :__index (fn [] :v1)})")', ""),
            ("(local s (require :./s))", "nil"),
            ('(write "s.taro" "(setmetatable {:a 2} {:__newindex (fn [] (error :readonly)) :__index (fn [] :v2)})")', ""),
            (",reload s", "reloaded s.taro"),
            ("(.. s.a s.other)", '"2v2"'),
            (",reload true", "true is not a loaded module"),
            ("(macro w [x] x)", "nil"),
            (",reset now", ",reset takes nothing after it"),
            (",reset", ""),
            ("m", "repl:1:1: unknown name m"),
            ("(w 1)", "repl:1:2: unknown name w"),
        ])

    def protocol(self, *requests):
        """The replies of `taro repl --json`, run in self.directory, to requests given as objects or bytes."""
        lines = [request if isinstance(request, bytes) else json.dumps(request).encode() for request in requests]
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "repl", "--json"], cwd=self.directory, check=True,
                                input=b"\n".join(lines), capture_output=True)
        self.assertEqual(result.stderr, b"")
        return [json.loads(line) for line in result.stdout.decode().splitlines()]

    def test_protocol(self):
        def error(message, file="repl", line=1, column=1, **more):
            return {"error": {"message": message, "file": file, "line": line, "column": column, **more}}

        (self.directory / "src").mkdir()
        (self.directory / "src/dep.taro").write_text('(print "loading")\n{:v 5 :go (fn [] (error "deep"))}\n', newline="\n")
        (self.directory / "src/lu.luau").write_text('warn("careful")\nreturn { f = function()\n\terror("lu")\nend }\n')
        (self.directory / "src/open.taro").write_text("(macro m [x]")
        ops = ["eval", "doc", "find", "complete", "compile", "reload", "reset", "describe"]
        version = run("lune", "run", "cli.luau", "--version").stdout.split()[-1]
        at = {"file": "src/main.taro", "line": 10, "column": 3}
        cases = [
            ({"op": "describe"}, {"protocol": 1, "version": version, "ops": ops}),
            ({"op": "eval", "code": "(+ 1 2)"}, {"values": ["3"]}),
            ({"op": "eval", "code": '(print "hi" 1 nil) (stdio.write "w") (stdio.ewrite "e") (values "x\\n" nil)'},
             {"values": ['"x\\\n"', "nil"], "out": "hi 1 nil\nw", "err": "e"}),
            # Code from a file: relative requires start there, and positions are in it.
            ({"op": "eval", "code": "(local d (require :./dep)) d.v", **at}, {"values": ["5"], "out": "loading\n"}),
            ({"op": "eval", "code": "(d.go)"}, error("deep", "src/dep.taro", 2, 18)),
            ({"op": "eval", "code": "(foo)", **at}, error("unknown name foo", "src/main.taro", 10, 4)),
            ({"op": "eval", "code": '\n(error "e")', **at}, error("e", "src/main.taro", 11, 1)),
            ({"op": "eval", "code": '(fn sq [x] "Squares." (* x x)) (sq :a)', **at},
             error("attempt to perform arithmetic (mul) on string", "src/main.taro", 10, 25)),
            ({"op": "doc", "code": "sq"}, {"doc": "(fn sq [x])\n  Squares."}),
            ({"op": "find", "code": "sq"}, at),
            ({"op": "complete", "code": "sq"}, {"names": ["sq"]}),
            ({"op": "complete", "code": "zzz"}, {"names": []}),
            ({"op": "compile", "code": "(sq 2)"}, {"luau": "return sq(2)"}),
            ({"op": "compile", "code": "(sq", **at}, error("unclosed list, expected )", "src/main.taro", 10, 3, incomplete=True)),
            ({"op": "reload", "code": "d"}, {"result": "reloaded src/dep.taro", "out": "loading\n"}),
            ({"op": "eval", "code": "(+ 1"}, error("unclosed list, expected )", incomplete=True)),
            # What a program prints stays out of the replies, and it cannot read the requests.
            ({"op": "eval", "code": '(process.exec "lune" ["--version"] {:stdio "inherit"}) (stdio.readLine)'},
             {**error("standard input holds the editor's requests", column=56), "out": run("lune", "--version").stdout}),
            ({"op": "eval", "code": '(stdio.write "\\xff\\0é")'}, {"values": [], "out": "\ufffd\0é"}),
            ({"op": "eval", "code": "(error (setmetatable {} {:__tostring (fn [] (error :no))}))"},
             {"error": {"message": "an error value that cannot be shown"}}),
            ({"op": "eval", "code": "(stdio.write true)"}, error("expected a string, got boolean")),
            ({"op": "eval", "code": "(process.exit 1)"}, error("process.exit would end the editor's session")),
            ({"op": "eval", "code": '(macro m [x] (print "expanding") x) (m 1)'}, {"values": ["1"], "out": "expanding\n"}),
            # An error from Lune names the call, one from Luau code has no column.
            ({"op": "eval", "code": '(serde.decode :json "{")', **at},
             error("EOF while parsing an object at line 1 column 1", "src/main.taro", 10, 3)),
            ({"op": "eval", "code": '(error "a\nb:3:4: c" 0)'}, {"error": {"message": "a\nb:3:4: c"}}),
            ({"op": "eval", "code": "(local l (require :./src/lu)) (l.f)"},
             {"error": {"message": "lu", "file": "src/lu.luau", "line": 3}, "err": "careful\n"}),
            # Only the request's own code can be incomplete.
            ({"op": "eval", "code": "(import-macros :./open)", **at}, error("unclosed list, expected )", "src/open.taro")),
            ({"op": "reset"}, {}),
            ({"op": "eval", "code": "d"}, error("unknown name d")),
            ({"op": "nope"}, {"error": {"message": "op must be one of " + ", ".join(ops)}}),
            ({"op": "eval"}, {"error": {"message": "eval takes a string, code"}}),
            ({"op": "doc", "code": "(f)"}, {"error": {"message": "doc takes a name as code"}}),
            ({"op": "eval", "code": "1", "line": 0}, {"error": {"message": "line must be a whole number from 1 to 1000000"}}),
            ({"op": "eval", "code": "1", "file": 1}, {"error": {"message": "file must be a string"}}),
        ]
        requests = [{"id": number, **request} for number, (request, _) in enumerate(cases)]
        replies = self.protocol(*requests, b"not json", b'{"id":1,"code":"\xff"}', b"", b"[1]", {"id": "a", "op": "reset"}, {"id": [1], "op": "reset"})
        self.assertEqual(len(replies), len(cases) + 5)
        for number, (request, expected) in enumerate(cases):
            with self.subTest(request):
                self.assertEqual(replies[number], {"id": number, **expected})
        self.assertEqual(replies[-5:], [{"error": {"message": "a request is a JSON object on one line"}}] * 2
                         + [{"error": {"message": "op must be one of " + ", ".join(ops)}}, {"id": "a"}, {}])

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
            "repl:1:7: unexpected ); (oops) at 1:1 already ended at 1:6",
        ])

    def files(self, files):
        """Writes files under self.directory, from a dict of path to text."""
        for name, text in files.items():
            path = self.directory / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(text.encode())

    def taro(self, *args, check=True, cwd=None, **options):
        return subprocess.run(["lune", "run", str(ROOT / "cli.luau"), *args], cwd=cwd or self.directory, text=True,
                              capture_output=True, check=check, **options)

    def output(self, out="out"):
        root = self.directory / out
        return sorted(path.relative_to(root).as_posix() for path in root.rglob("*") if path.is_file())

    # A library in vendor/geo: an init module, a module it reaches with @self/, macros that use
    # the library through its alias, and a module nothing requires.
    library = {
        "vendor/geo/src/init.taro": "(local impl (require :@self/impl))\n{:double impl.double}\n",
        "vendor/geo/src/impl.taro": "(fn double [x: number] -> number (* 2 x))\n{: double}\n",
        "vendor/geo/src/macros.taro": "(macro twice [x] `((. (require :@geo) :double) ,x))\n",
        "vendor/geo/src/unused.taro": "1\n",
        "src/main.taro": "(import-macros :@geo/macros)\n(local geo (require :@geo))\n(local impl (require :@Geo/impl))\n"
                         "(print (geo.double 1) (impl.double 2) (twice 3))\n",
        # As Luau reads it: a comment, and commas before closing brackets.
        ".luaurc": '{\n  // "aliases": {},\n  "aliases": {"geo": "./vendor/geo/src",},\n}\n',
    }

    def test_new(self):
        def taro(*args, cwd=self.directory, check=True):
            return run("lune", "run", str(ROOT / "cli.luau"), *args, cwd=cwd, check=check)

        version = taro("--version").stdout.split()[-1]
        both = [".gitattributes", ".github/workflows/test.yml", ".gitignore", "AGENTS.md", "README.md", "rokit.toml", "tasks.taro"]
        for name, options, source, tests in (
            ("my-app", [], ["src/greeting.taro", "src/main.taro"], "tests/greeting_test.taro"),
            ("geo", ["--lib"], ["src/init.taro"], "tests/init_test.taro"),
        ):
            with self.subTest(name):
                root = self.directory / name
                files = sorted([*both, *source, tests])
                created = taro("new", *options, name).stdout
                self.assertEqual(created, "".join(f"created {name}/{file}\n" for file in files))
                self.assertEqual(sorted(path.relative_to(root).as_posix() for path in root.rglob("*") if path.is_file()), files)
                for file in files:
                    text = (root / file).read_bytes().decode()
                    # Each template is filled in, and has no blank line too many.
                    self.assertNotRegex(text, r"\{[a-z]+\}|\r|\n\n\n|\n\n\Z|[^\n]\Z", file)
                self.assertIn(f"# {name}\n", (root / "README.md").read_text())
                # The pinned tools are the ones this repository is tested with.
                pins = (root / "rokit.toml").read_text()
                self.assertIn(f'taro = "fino-run/taro@{version}"\n', pins)
                for line in (ROOT / "rokit.toml").read_text().splitlines():
                    if "@" in line:
                        self.assertIn(line + "\n", pins)
                # What `taro task check` and `taro task build` run.
                taro("check", "src", "tests", "tasks.taro", cwd=root)
                taro("fmt", "--check", "src", "tests", "tasks.taro", cwd=root)
                self.assertEqual(taro("test", cwd=root).stdout, "1 test, 1 passed, 0 failed\n")
                self.assertRegex(taro("tasks", cwd=root).stdout, "(?m)^check ")
                taro("build", "src", "-o", "out", cwd=root)
        app = self.directory / "my-app"
        self.assertEqual(taro("src/main.taro", cwd=app).stdout, "Hello, world!\n")
        self.assertEqual(run("lune", "run", "out/main.luau", cwd=app).stdout, "Hello, world!\n")
        # The use of a library that its README shows.
        shutil.copytree(self.directory / "geo", app / "vendor/geo")
        readme = (app / "vendor/geo/README.md").read_text()
        (app / ".luaurc").write_text(readme.split("```json\n")[1].split("```")[0])
        (app / "src/main.taro").write_text(readme.split("```clojure\n")[1].split("```")[0])
        self.assertEqual(taro("src/main.taro", cwd=app).stdout, "4\n")

        (self.directory / "empty/.git").mkdir(parents=True)
        self.assertIn("created README.md\n", taro("new", ".", cwd=self.directory / "empty").stdout)
        self.assertIn("# empty\n", (self.directory / "empty/README.md").read_text())
        (self.directory / "file").write_text("")
        for name, message in (("geo", "geo is not empty"), ("file", "file is a file"),
                              ("a b", "a b cannot name a project; use letters, digits, -, _ and ."),
                              ("file/x", "cannot write file/x")):
            result = taro("new", name, check=False)
            self.assertEqual((result.returncode, result.stdout), (1, ""))
            self.assertTrue(result.stderr.startswith(f"taro new: {message}") and result.stderr.count("\n") == 1, result.stderr)
        self.assertEqual(taro("new", "--lib", "Self", check=False).stderr, "taro new: Self cannot name a library\n")
        for args in (["new"], ["new", ""], ["new", "a", "b"], ["new", "--native", "a"]):
            self.assertEqual(taro(*args, check=False).returncode, 2, args)

    # Luau on Windows cannot resolve an alias for a file given by an absolute path, so these tests
    # give it relative ones.
    def test_alias_library(self):
        self.files(self.library)
        self.assertEqual(self.taro("src/main.taro").stdout, "2 4 6\n")
        # The alias is found from the module's directory, wherever taro runs.
        self.assertEqual(self.taro("main.taro", cwd=self.directory / "src").stdout, "2 4 6\n")
        self.assertEqual(self.taro(str(self.directory / "src/main.taro"), cwd=ROOT).stdout, "2 4 6\n")
        self.assertEqual(self.taro("-e", "((. (require :@geo) :double) 5)").stdout, "10\n")
        self.assertIn("taro> 10\n", self.taro("repl", input="(import-macros :@geo/macros)\n(twice 5)\n").stdout)

        self.taro("build", "src", "-o", "out")
        copy = ".taro/aliases/geo/src"
        self.assertEqual(self.output(), [".luaurc", f"{copy}/impl.luau", f"{copy}/init.luau", "main.luau"])
        self.assertEqual((self.directory / "out/.luaurc").read_text(), 
                         f'// Written by taro build.\n{{"aliases": {{"geo": "./{copy}"}}}}\n')
        # The output runs on its own.
        (self.directory / "out").rename(self.directory / "moved")
        shutil.rmtree(self.directory / "vendor")
        self.assertEqual(run("lune", "run", self.directory / "moved/main").stdout, "2 4 6\n")
        self.assertEqual(run("luau", "moved/main.luau", cwd=self.directory).stdout, "2\t4\t6\n")
        run("luau-analyze", "moved/main.luau", cwd=self.directory)

    def test_alias_check(self):
        self.files(self.library)
        for args in (["src"], ["."], ["vendor", "src"], ["src/main.taro"]):
            with self.subTest(args):
                self.assertEqual(self.taro("check", *args).stderr, "")
        self.files({"src/main.taro": '(local geo (require :@geo))\n(print (geo.double "a"))\n'})
        for args in (["src"], ["."]):
            with self.subTest(args):
                result = self.taro("check", *args, check=False)
                self.assertEqual((result.returncode, result.stderr),
                                 (1, "src/main.taro:2:20: TypeError: Expected this to be 'number', but got 'string'\n"))
        self.files({"vendor/geo/src/impl.taro": '(fn double [x: number] -> number (.. x "a"))\n{: double}\n'})
        result = self.taro("check", "src", check=False)
        self.assertIn("vendor/geo/src/impl.taro:1:", result.stderr)

    def test_alias_layouts(self):
        # A library in a checkout beside the project, whose init module names modules in its own
        # directory from the directory that holds it, as Luau does; one file; and a directory of
        # the program itself.
        self.files({
            "app/.luaurc": '{"aliases": {"kit": "../kit/src/kit", "one": "./vendor/one", "app": "./src"}}',
            "app/vendor/one.luau": 'return { name = require("./two").name }\n',
            "app/vendor/two.taro": '{:name "two"}\n',
            "app/vendor/three.taro": "3\n",
            "kit/src/kit/init.taro": "(local part (require :./kit/part))\n{:n part.n}\n",
            "kit/src/kit/part.taro": "(local helper (require :../helper))\n{:n helper.n}\n",
            "kit/src/helper.taro": "{:n 7}\n",
            "app/src/main.taro": "(local kit (require :@kit))\n(local one (require :@one))\n(local own (require :@app/lib/own))\n"
                                 "(print kit.n one.name own.v)\n",
            "app/src/lib/own.taro": "{:v :own}\n",
        })
        app = self.directory / "app"
        self.assertEqual(self.taro("src/main.taro", cwd=app).stdout, "7 two own\n")
        self.assertEqual(self.taro("check", "src", cwd=app).stderr, "")
        self.taro("build", "src", "-o", "out", cwd=app)
        self.assertEqual(self.output("app/out"), [
            ".luaurc", ".taro/aliases/src/helper.luau", ".taro/aliases/src/kit/init.luau", ".taro/aliases/src/kit/part.luau",
            ".taro/aliases/vendor/one.luau", ".taro/aliases/vendor/two.luau", "lib/own.luau", "main.luau"])
        self.assertEqual(run("lune", "run", app / "out/main").stdout, "7 two own\n")
        run("luau-analyze", "out/main.luau", cwd=app)

    def test_alias_scopes(self):
        # Each library has a .luaurc of its own, and gives one name another meaning. The Luau in
        # one requires in the other ways that Luau takes, and names modules only in comments.
        self.files({
            ".luaurc": '{"aliases": {"a": "./vendor/a/src", "b": "./vendor/b/src", "root": "."}}',
            "src/main.taro": "(local a (require :@a)) (local b (require :@b)) (print a.v b.v)\n",
            "vendor/a/.luaurc": '{"aliases": {"impl": "./src"}}',
            "vendor/a/src/init.taro": "(require :@impl/x)\n",
            "vendor/a/src/x.taro": "{:v :a}\n",
            "vendor/b/.luaurc": '{"aliases": {"impl": "./src/deep"}}',
            "vendor/b/src/init.luau": "-- usage: require(\"./gone\")\n--[[ require('@none/x') ]]\nlocal text = \"require('./gone')\"\n"
                                      "local x = require( '@impl/x' )\nassert(x.v and text)\nreturn require \"@self/y\"\n",
            "vendor/b/src/y.luau": "return require('@impl/x')\n",
            "vendor/b/src/deep/x.taro": "{:v :b}\n",
        })
        self.assertEqual(self.taro("src/main.taro").stdout, "a b\n")
        self.assertEqual(self.taro("check", "src").stderr, "")
        self.taro("build", "src", "-o", "out")
        self.assertEqual(run("lune", "run", self.directory / "out/main").stdout, "a b\n")
        self.assertEqual(run("luau", "out/main.luau", cwd=self.directory).stdout, "a\tb\n")
        run("luau-analyze", "out/main.luau", cwd=self.directory)
        # An alias for the project's directory widens what check copies.
        self.files({"src/other.taro": "(local a (require :@root/vendor/a/src)) (local m (require :@root/src/part)) (print a.v m)\n",
                    "src/part.taro": "1\n"})
        self.assertEqual(self.taro("check", "src").stderr, "")
        # A module has one path, however it is required and from wherever taro runs.
        self.files({"src/part.taro": '(print "load")\n{}\n',
                    "src/same.taro": "(print (= (require :./part) (require :@root/src/part)))\n"})
        self.files({"src/.luaurc": '{"aliases": {"up": "../.."}}',
                    "src/up.taro": f"(print (= (require :./part) (require :@up/{self.directory.name}/src/part)))\n"})
        self.assertEqual(self.taro("src/up.taro").stdout, "load\ntrue\n")
        for path, cwd in (("src/same.taro", None), (f"../{self.directory.name}/src/same.taro", None),
                          (str(self.directory / "src/same.taro"), "/")):
            with self.subTest(path):
                self.assertEqual(self.taro(path, cwd=cwd).stdout, "load\ntrue\n")

    def test_alias_init(self):
        # An init module looks for its .luaurc above its directory, as in Luau. One at the top of
        # the output reaches the output's modules through @self/.
        self.files({
            ".luaurc": '{"aliases": {"geo": "./vendor/geo/src", "impl": "./vendor/impl"}}',
            "vendor/impl.taro": '"project"\n',
            "vendor/geo/.luaurc": '{"aliases": {"impl": "./src/own"}}',
            "vendor/geo/src/.luaurc": '{"aliases": {"impl": "./nowhere"}}',
            "vendor/geo/src/init.taro": "(fn double [x: number] -> number (* 2 x))\n{:impl (require :@impl) : double}\n",
            "vendor/geo/src/own.taro": '"library"\n',
            "src/init.taro": "(local c (require :@taro/core))\n(local part (require :@self/part))\n"
                             "(print (. (require :@geo) :impl) (require :@impl) (c.inc part) ((. (require :@geo) :double) 4))\n",
            "src/part.taro": "1\n",
        })
        expected = "library project 2 8\n"
        self.assertEqual(self.taro("src/init.taro").stdout, expected)
        self.assertEqual(self.taro("check", "src").stderr, "")
        self.taro("build", "src", "-o", "out")
        self.assertEqual(run("lune", "run", self.directory / "out/init").stdout, expected)
        self.assertEqual(run("luau", "out/init.luau", cwd=self.directory).stdout, expected.replace(" ", "\t"))
        # The columns after a require are still right.
        self.files({"src/init.taro": '(print ((. (require :@geo) :double) "a"))\n'})
        self.assertEqual(self.taro("check", "src", check=False).stderr,
                         "src/init.taro:1:37: TypeError: Expected this to be 'number', but got 'string'\n")
        # A .luaurc from an earlier build goes when its directory no longer needs one.
        self.files({"src/init.taro": "1\n", "src/sub/.luaurc": '{"aliases": {"impl": "../../vendor/geo/src/own"}}',
                    "src/sub/a.taro": "(print (require :@impl))\n", "src/b.taro": "(print (require :@impl))\n"})
        self.taro("build", "src", "-o", "out")
        self.assertEqual(run("lune", "run", self.directory / "out/sub/a").stdout, "library\n")
        self.assertEqual(run("lune", "run", self.directory / "out/b").stdout, "project\n")
        (self.directory / "src/sub/.luaurc").unlink()
        self.taro("build", "src", "-o", "out")
        self.assertEqual(run("lune", "run", self.directory / "out/sub/a").stdout, "project\n")

    def test_build_keeps_luaurc(self):
        config = '{"languageMode": "strict", "aliases": {"geo": "./vendor/geo/src"}}'
        self.files({**self.library, ".luaurc": config})
        result = self.taro("build", "src", "-o", ".", check=False)
        self.assertEqual((result.returncode, result.stderr),
                         (1, ".luaurc: build would replace this file, which it did not write; choose another output directory\n"))
        self.assertEqual((self.directory / ".luaurc").read_text(), config)
        self.assertFalse((self.directory / "main.luau").exists())
        # It replaces its own, and the one that Taro 0.2.0 wrote.
        self.files({"out/.luaurc": '{"aliases": {"taro": "./.taro"}}\n'})
        self.taro("build", "src", "-o", "out")
        self.taro("build", "src", "-o", "out")

    def test_alias_errors(self):
        self.files({
            ".luaurc": '{"aliases": {"geo": "./vendor/geo/src", "root": "."}}',
            "vendor/geo/src/far.taro": "(require :../../shared)\n",
            "vendor/shared.taro": "1\n",
            "src/far.taro": "(require :@geo/far)\n",
            "none/none.taro": "(require :@geo/none)\n",
            "root/main.taro": "(require :@root/root/other)\n",
            "root/other.taro": "1\n",
            "bad/.luaurc": '{"aliases": ',
            "file/.luaurc": '{"aliases": {"x": "../vendor/shared.taro"}}',
            "file/main.taro": "(require :@x)\n",
            "bad/main.taro": "(require :@geo/far)\n",
        })
        for args, message in {
            ("src/far.taro",): "",
            ("build", "src", "-o", "out"): "vendor/geo/src/far.taro: requires ../../shared, which is outside the library's "
                                           "directory; point the alias at a directory that holds both\n",
            ("build", "none", "-o", "out"): "none/none.taro:1:10: cannot find module @geo/none\n",
            ("file/main.taro",): "file/main.taro:1:1: file/main.taro: cannot find module @x\n",
            ("none/none.taro",): "none/none.taro:1:1: none/none.taro: cannot find module @geo/none\n",
            ("build", "root", "-o", "out"): "root/main.taro: requires @root/root/other, but the output has no one directory "
                                            "that @root can stand for\n",
            ("build", "src/far.taro", "-o", "far.luau"): "src/far.taro: requires @geo/far; build its directory to include the library\n",
        }.items():
            with self.subTest(args):
                result = self.taro(*args, check=False)
                self.assertEqual((result.returncode, result.stderr), (1 if message else 0, message))
        self.assertFalse((self.directory / "out").exists())
        result = self.taro("bad/main.taro", check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("bad/.luaurc: ", result.stderr)

    def test_runs_with_fast_calls(self):
        # A chunk with its own environment calls built-in functions slowly and has no native code
        # (#177). Naming getfenv gives a chunk one, so the same loop shows the difference: about
        # 20 times on Linux, and nothing when both have an environment.
        loop = ('(local started (os.clock))\n(var sum 0)\n'
                '(for [i 1 3000000] (set sum (+ sum (% (math.floor (/ i 3)) 7))))\n'
                '(print (- (os.clock) started) LAST)\n')
        times = []
        for name, last in [("fast", '""'), ("slow", '"getfenv"')]:
            source = self.directory / f"{name}.taro"
            source.write_text(loop.replace("LAST", last))
            times.append(min(float(run("lune", "run", "cli.luau", source).stdout.split()[0]) for _ in range(3)))
        self.assertLess(times[0] * 2, times[1])

    def test_runs_in_scope(self):
        # The names that a program's code gets (#177) take no line, are not among its arguments, and
        # come after --!native, which has to be first. Code that has no room for them, with the
        # most locals that Luau allows, runs as well.
        source = self.directory / "scope.taro"
        source.write_text("(print (select :# ...) ...)\n"
                          + "".join(f"(local a{i} {i})\n" for i in range(200))
                          + "(print (pcall (fn [] (+ a199 {}))))\n(error :last)\n")
        for flags in [[], ["--native"]]:
            result = run("lune", "run", "cli.luau", *flags, source, "x", "y", check=False)
            self.assertEqual((result.returncode, result.stdout),
                             (1, f"2 x y\nfalse {source.as_posix()}:202:22: "
                                 "attempt to perform arithmetic (add) on number and table\n"))
            self.assertIn(f"{source.as_posix()}:203:1: last", result.stderr)

        # Luau shares the closures of a function literal that captures only top-level names, as it
        # does in the output of build, and _G holds only what the program puts there.
        source.write_text("(local log [])\n(local seen {})\n"
                          "(for [i 1 3] (tset seen (fn [] (pcall table.insert log 1)) true))\n"
                          "(each [f (pairs seen)] (f))\n(print (# log) (next _G))\n")
        self.assertEqual(run("lune", "run", "cli.luau", source).stdout, "1 nil\n")

        # A global that a Luau module sets stays in the module, and does not replace a built-in
        # function of the program. Code that uses getfenv has an environment of its own too.
        (self.directory / "helper.luau").write_text("print = 1\nshared = 2\nreturn { get = function() return shared end }\n")
        (self.directory / "env.taro").write_text("(tset (getfenv) :shared 3)\n(tset (getfenv) :type nil)\n"
                                                 "(fn get [] (. (getfenv 1) :shared))\n{: get}\n")
        source.write_text("(local helper (require :./helper))\n(local env (require :./env))\n"
                          "(print (helper.get) (env.get) (type 1) (. (getfenv) :shared))\n")
        self.assertEqual(run("lune", "run", "cli.luau", source).stdout, "2 3 number nil\n")
        source.write_text("(local helper (require :./helper))\n(local env (require :./env))\n"
                          "(print (helper.get) (env.get) (type 1))\n")
        self.assertEqual(run("lune", "run", "cli.luau", source).stdout, "2 3 number\n")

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

    @unittest.skipIf(os.name == "nt", "Windows has no signals")
    def test_sh_killed_wherever_found(self):
        # sh and sh! see a signal whatever PATH holds: empty, unset, or changed by the script (#178).
        script = self.directory / "main.taro"
        script.write_text('(local {: sh : sh!} (require :@taro/script))\n'
                          '(set process.env.PATH "/changed")\n'
                          '(each [_ run (ipairs [sh sh!])]\n'
                          '  (print (select 2 (pcall run ... "-c" "kill -9 $$"))))\n')
        lune = shutil.which("lune")
        base = {name: value for name, value in os.environ.items() if name != "PATH"}
        for program, env in [("/bin/sh", {**base, "PATH": ""}), ("/bin/sh", base), ("sh", base), ("sh", dict(os.environ))]:
            with self.subTest(program=program, path=env.get("PATH")):
                result = subprocess.run([lune, "run", str(ROOT / "cli.luau"), str(script), program], env=env,
                                        text=True, capture_output=True, timeout=60)
                self.assertEqual((result.returncode, result.stdout.count("exited with code 137")), (0, 2), result)
        # A file in PATH that may not be executed does not hide the program after it.
        (self.directory / "sub").mkdir()
        (self.directory / "sub" / "sh").write_text("text\n")
        script.write_text('(local {: sh : sh!} (require :@taro/script))\n'
                          '(each [_ run (ipairs [sh sh!])]\n'
                          '  (print (select 2 (pcall run "sh" "-c" "kill -9 $$" {:cwd "~/sub" :env {:PATH ".:/bin:/usr/bin"}}))))\n')
        home = {**os.environ, "HOME": str(self.directory)}
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), str(script)], text=True, capture_output=True,
                                env=home, check=True)
        self.assertEqual(result.stdout.count("exited with code 137"), 2, result)
        # A file becomes a program when chmod lets it be executed.
        killed = self.directory / "sub" / "killed"
        killed.write_text("#!/bin/sh\nkill -9 $$\n")
        script.write_text('(local {: sh} (require :@taro/script))\n'
                          '(fn killed [] (print (select 2 (pcall sh "./killed" {:cwd "~/sub"}))))\n'
                          '(killed)\n(sh "chmod" "+x" "killed" {:cwd "~/sub"})\n(killed)\n(killed)\n')
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), str(script)], text=True, capture_output=True,
                                env=home, check=True)
        self.assertEqual(result.stdout.count("sh: cannot run ./killed: Permission denied"), 1, result)
        self.assertEqual(result.stdout.count("exited with code 137"), 2, result)

    def test_check_dash_names(self):
        # luau-analyze must not read a file's name as an option (#180).
        (self.directory / "-d").mkdir()
        for name in ["--fflags=x.taro", "-d/y.taro"]:
            (self.directory / name).write_text("(local x: number :a)\n{: x}\n")
        (self.directory / "main.taro").write_text('(local {: x} (require "./--fflags=x"))\n(local n: string x)\n(print n)\n')
        result = run("lune", "run", ROOT / "cli.luau", "check", ".", check=False, cwd=self.directory)
        expected = "Expected this to be 'number', but got 'string'"
        self.assertEqual((result.returncode, sorted(result.stderr.splitlines())), (1, [
            f"--fflags=x.taro:1:1: TypeError: {expected}",
            f"-d/y.taro:1:1: TypeError: {expected}",
            "main.taro:2:1: TypeError: Expected this to be 'string', but got 'number'"]))

    def check_json(self, *args, texts=None, printed=""):
        """The exit code and the result of `taro check --json`, which leaves no file behind and writes
        `printed` to standard error."""
        temporary = self.directory / "temporary"
        temporary.mkdir(exist_ok=True)
        env = {**os.environ, "TMPDIR": str(temporary), "TEMP": str(temporary), "TMP": str(temporary)}
        result = subprocess.run(
            ["lune", "run", str(ROOT / "cli.luau"), "check", "--json", *(["--unsaved"] if texts is not None else []), *args],
            cwd=self.directory, env=env, encoding="utf-8", capture_output=True, input=json.dumps(texts))
        self.assertEqual(result.stderr, printed)
        self.assertEqual(result.stdout.count("\n"), 1)
        self.assertEqual(list(temporary.iterdir()), [])
        report = json.loads(result.stdout)
        self.assert_matches(report, self.schema)
        return result.returncode, report

    @functools.cached_property
    def schema(self):
        return json.loads(run("lune", "run", "cli.luau", "check", "--schema").stdout)

    def assert_matches(self, value, schema):
        """Checks the parts of JSON Schema that `taro check --schema` uses, and that no field is left out of it."""
        if "enum" in schema:
            self.assertIn(value, schema["enum"])
            return
        self.assertIsInstance(value, {"object": dict, "array": list, "string": str, "integer": int}[schema["type"]])
        if schema["type"] == "object":
            self.assertLessEqual(set(schema["required"]), set(value))
            for name, item in value.items():
                self.assert_matches(item, schema["properties"][name])
        elif schema["type"] == "array":
            for item in value:
                self.assert_matches(item, schema["items"])
        elif schema["type"] == "integer":
            self.assertGreaterEqual(value, schema["minimum"])

    def test_check_json(self):
        src = self.directory / "src"
        src.mkdir()
        (src / "calc.taro").write_bytes(b"(fn double [x: number] -> number (* x 2))\n{: double}\n")
        (src / "main.taro").write_bytes('(local calc (require :./calc))\n(print "é" (calc.double "a"))\n(local n 1)\n'.encode())
        wrong = {"file": "src/main.taro", "line": 2, "column": 26, "severity": "error", "kind": "TypeError",
                 "message": "Expected this to be 'number', but got 'string'"}
        unused = {"file": "src/main.taro", "line": 3, "column": 1, "severity": "warning", "kind": "LocalUnused",
                  "message": "Variable 'n' is never used; prefix with '_' to silence"}
        self.assertEqual(self.check_json("src"), (1, {"diagnostics": [wrong, unused], "unchecked": []}))
        self.assertEqual(self.check_json("src/calc.taro"), (0, {"diagnostics": [], "unchecked": []}))

        # Each file that does not compile is reported, and the others are checked. The text of a
        # compile error is not split at a colon.
        (src / "calc.taro").write_bytes(b"(fn double [x: number] -> number (* x 2)\n")
        (src / "macros.taro").write_bytes(b'(macro stop [] (error "bad: reason"))\n(stop)\n')
        (src / "other.taro").write_bytes(b"(print (+ 1 :a))\n")
        code, report = self.check_json("src")
        self.assertEqual((code, report["unchecked"]), (1, ["src/calc.taro", "src/macros.taro", "src/main.taro"]))
        self.assertEqual([(d["file"], d["line"], d["column"], d["kind"]) for d in report["diagnostics"]], [
            ("src/calc.taro", 1, 1, "CompileError"),
            ("src/macros.taro", 2, 1, "CompileError"),
            ("src/other.taro", 1, 11, "TypeError"),
        ])
        self.assertEqual(report["diagnostics"][0]["message"], "unclosed list, expected )")
        self.assertIn("bad: reason", report["diagnostics"][1]["message"])
        # The same as text.
        result = run("lune", "run", ROOT / "cli.luau", "check", "src", check=False, cwd=self.directory)
        self.assertEqual((result.returncode, result.stdout, [line.split(" ")[0] for line in result.stderr.splitlines()]),
                         (1, "", ["src/calc.taro:1:1:", "src/macros.taro:2:1:", "src/other.taro:1:11:"]))

        # A module that compiles, but that only a file which is not checked reaches.
        self.assertEqual(self.check_json("a.taro", "good.taro", texts={
            "a.taro": "(print (require :./b) (require :./c))", "b.taro": "(", "c.taro": "(print (require :./d))\n{:x 1}",
            "d.taro": "{:y 1}", "good.taro": "(print (+ 1 :a))",
        }), (1, {
            "diagnostics": [
                {"file": "b.taro", "line": 1, "column": 1, "severity": "error", "kind": "CompileError",
                 "message": "unclosed list, expected )"},
                {"file": "good.taro", "line": 1, "column": 11, "severity": "error", "kind": "TypeError",
                 "message": "Operator '+' could not be applied to operands of types number and string; "
                            "there is no corresponding overload for __add"},
            ],
            "unchecked": ["a.taro"],
        }))

        # What a macro prints is not part of the result.
        texts = {"say.taro": '(macro say [] (print "hello" 1) 1)\n(print (say))'}
        self.assertEqual(self.check_json("say.taro", texts=texts, printed="hello 1\n"),
                         (0, {"diagnostics": [], "unchecked": []}))

        # The given files come first, and then the others as they are found.
        names = [f"m{n}" for n in range(8)]
        for name in names:
            (src / f"{name}.taro").write_bytes(b"(print (+ 1 :a))\nnil\n")
        (src / "all.taro").write_bytes("".join(f"(require :./{name})\n" for name in names).encode() + b"(+ 1 :a)\n")
        for _ in range(3):
            report = self.check_json("src/all.taro")[1]
            files = [d["file"] for d in report["diagnostics"] if d["kind"] == "TypeError"]
            self.assertEqual(files, [f"src/{name}.taro" for name in ["all", *names]])

        self.assertEqual(self.check_json("missing"), (1, {
            "diagnostics": [], "unchecked": ["missing"], "failure": "missing: no such file or directory"}))

    def test_every_error(self):
        # All compile errors of a file at once, from each command that compiles (#214).
        self.files({
            "main.taro": "(macro say [] (print \"once\") 1)\n(print (say) foo)\n(fn f [x: {n: number}] x)\n(bar)\n",
            "user.taro": "(local m (require :./main))\n(print m)\n",
            "many.taro": "".join(f"(print n{n})\n" for n in range(1, 62)),
            "a_test.taro": "(print foo)\n(bar)\n",
        })
        places = ["2:14: unknown name foo", "3:12: expected a record field such as :name; a field is written :n number",
                  "4:2: unknown name bar"]
        wanted = [f"main.taro:{place}" for place in places]
        cli = ROOT / "cli.luau"
        for args in (["main.taro"], ["-c", "main.taro"], ["check", "main.taro"], ["user.taro"]):
            with self.subTest(args=args):
                result = run("lune", "run", cli, *args, check=False, cwd=self.directory)
                self.assertEqual((result.returncode, result.stderr.splitlines()), (1, wanted))
                # The macro ran once more for the other errors, and printed nothing then.
                self.assertEqual(result.stdout, "once\n")
        code, report = self.check_json("user.taro", printed="once\n")
        self.assertEqual((code, report["unchecked"]), (1, ["user.taro"]))
        self.assertEqual([f"{d['file']}:{d['line']}:{d['column']}: {d['message']}" for d in report["diagnostics"]], wanted)
        result = run("lune", "run", cli, "test", "a_test.taro", check=False, cwd=self.directory)
        self.assertEqual(result.stdout.splitlines()[:3],
                         ["ERROR a_test.taro", "  a_test.taro:1:8: unknown name foo", "  a_test.taro:2:2: unknown name bar"])

        # A terminal gets the first 50 of a file, and JSON all of them.
        for args in (["many.taro"], ["check", "many.taro", "main.taro"]):
            lines = run("lune", "run", cli, *args, check=False, cwd=self.directory).stderr.splitlines()
            self.assertEqual(lines[49:51], ["many.taro:50:8: unknown name n50", "many.taro: 11 more errors"])
            self.assertEqual(lines[51:], wanted if "check" in args else [])
        self.assertEqual(len(self.check_json("many.taro")[1]["diagnostics"]), 61)
        # The search stops at 1,000, for errors that the reader, the compiler and the types report.
        for line in ("(print n{})", "(print {}))", "(local n{}: {{n: number}} 1)"):
            for count in (999, 1000, 1002):
                with self.subTest(line=line, count=count):
                    self.files({"most.taro": "".join(line.format(n) + "\n" for n in range(count))})
                    found = self.check_json("most.taro")[1]["diagnostics"]
                    self.assertEqual([d["line"] for d in found], list(range(1, min(count, 1000) + 1)))

        # A reply of the editor protocol has the first. Code that stops early and has another error is
        # not incomplete.
        requests = [{"id": 1, "op": "eval", "code": "(print foo)\n(bar)"}, {"id": 2, "op": "eval", "code": "(print foo)\n(bar"},
                    {"id": 3, "op": "eval", "code": "(print 1)\n(print 2"}]
        result = run("lune", "run", cli, "repl", "--json", input="".join(json.dumps(r) + "\n" for r in requests))
        first, second, third = [json.loads(line)["error"] for line in result.stdout.splitlines()]
        self.assertEqual(first, {"message": "unknown name foo", "file": "repl", "line": 1, "column": 8})
        self.assertEqual(second, first)
        self.assertEqual(third, {"message": "unclosed list, expected )", "file": "repl", "line": 2, "column": 1, "incomplete": True})

    def test_check_unsaved(self):
        src = self.directory / "src"
        src.mkdir()
        calc = b"(fn double [x: number] -> number (* x 2))\n{: double}\n"
        (src / "calc.taro").write_bytes(calc)
        (src / "main.taro").write_bytes(b"(local calc (require :./calc))\n(print (calc.double 2))\n")

        def places(*args, texts):
            return [(d["file"], d["line"], d["column"]) for d in self.check_json(*args, texts=texts)[1]["diagnostics"]]

        self.assertEqual(places("src", texts={}), [])
        # The text of the file itself, and of a module that it requires, by any form of the path.
        self.assertEqual(places("src/main.taro", texts={"src/main.taro": "\n(print (+ 1 :a))"}), [("src/main.taro", 2, 11)])
        text = "(fn double [x: string] -> string x)\n{: double}\n"
        for path in ["src/calc.taro", "./src/../src/calc.taro", str(src / "calc.taro")]:
            with self.subTest(path=path):
                self.assertEqual(places("src/main.taro", texts={path: text}), [("src/main.taro", 2, 21)])
        # Files that are not there yet, one of them with a macro.
        self.assertEqual(places("src/new.taro", texts={
            "src/new.taro": "(import-macros {: twice} :./macros)\n(print (twice :a))",
            "src/macros.taro": "(macro twice [x] `(+ ,x ,x))",
        }), [("src/new.taro", 2, 8)])
        self.assertEqual((src / "calc.taro").read_bytes(), calc)
        self.assertEqual(sorted(path.name for path in src.iterdir()), ["calc.taro", "main.taro"])

        # As text too.
        result = run("lune", "run", ROOT / "cli.luau", "check", "--unsaved", "src/main.taro", check=False,
                     cwd=self.directory, input='{"src/main.taro": "(print"}')
        self.assertEqual((result.returncode, result.stderr), (1, "src/main.taro:1:1: unclosed list, expected )\n"))
        for given in ["", "[1]", "3", '{"src/main.taro": 1}']:
            with self.subTest(given=given):
                result = run("lune", "run", ROOT / "cli.luau", "check", "--unsaved", "src", check=False,
                             cwd=self.directory, input=given)
                self.assertEqual((result.returncode, result.stderr), (
                    2, "taro check --unsaved reads a JSON object of paths and texts from standard input\n"))

    def test_check_configuration_above(self):
        # `globals` of the closest .luaurc above the modules, as when the mirror was beside them.
        app = self.directory / "app"
        (app / "src").mkdir(parents=True)
        (self.directory / ".luaurc").write_bytes(b'{"globals": ["outer"]}\n')
        (app / ".luaurc").write_bytes(b'{"globals": ["inner"]}\n')
        (app / "src" / "names.luau").write_bytes(b"return { inner = inner, outer = outer, other = other }\n")
        (app / "src" / "main.taro").write_bytes(b"(local names (require :./names))\n(print names.inner)\n")
        result = run("lune", "run", ROOT / "cli.luau", "check", "app/src", check=False, cwd=self.directory)
        self.assertEqual([line for line in result.stderr.splitlines()],
                         ["app/src/names.luau:1:48: TypeError: Unknown global 'other'; consider assigning to it first"])

    @unittest.skipIf(os.name == "nt", "a shell script stands in for luau-analyze")
    def test_check_unfinished_analyzer(self):
        # A type error, so a pass is wrong even if the analyzer says nothing (#176).
        source = self.directory / "a.taro"
        source.write_bytes(b"(local x: number :a)\n(print x)\n")
        bin_dir = self.directory / "bin"
        bin_dir.mkdir()
        analyzer = bin_dir / "luau-analyze"
        env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}"}
        killed = "taro check: luau-analyze did not finish: it crashed, was killed or ran out of memory\n"
        for script, expected in [
            ("kill -KILL $$", (2, killed)),
            ("kill -SEGV $$", (2, killed)),
            # What it wrote before it ended is still reported.
            ("echo partial; kill -KILL $$", (2, "partial\n" + killed)),
            ("echo bad_alloc >&2; kill -ABRT $$", (2, "bad_alloc\n" + killed)),
            ("exit 1", (2, "taro check: luau-analyze did not finish: it exited with code 1 and reported nothing\n")),
            ("exit 3", (2, "taro check: luau-analyze did not finish: it exited with code 3\n")),
            ("echo problem; exit 1", (1, "problem\n")),
            ("exit 0", (0, "")),
            # More than a pipe holds, on both streams.
            ("i=0; while [ $i -lt 3000 ]; do echo 'a long line of output, repeated' >&2; echo 'a long line of output, repeated'; "
             "i=$((i + 1)); done; exit 1", (1, "a long line of output, repeated\n" * 6000)),
        ]:
            with self.subTest(script=script):
                analyzer.write_text(f"#!/bin/sh\n{script}\n")
                analyzer.chmod(0o755)
                result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "check", str(source)],
                                        cwd=self.directory, env=env, text=True, capture_output=True, timeout=60)
                self.assertEqual((result.returncode, result.stderr), expected)
                self.assertEqual(result.stdout, "")
        analyzer.write_text("#!/bin/sh\necho partial; kill -KILL $$\n")
        result = subprocess.run(["lune", "run", str(ROOT / "cli.luau"), "check", "--json", "a.taro"],
                                cwd=self.directory, env=env, text=True, capture_output=True, timeout=60)
        self.assertEqual((result.returncode, json.loads(result.stdout)), (2, {
            "diagnostics": [{"severity": "error", "kind": "AnalyzerError", "message": "partial"}],
            "unchecked": ["a.taro"], "failure": killed.strip()}))

    def test_check_missing_analyzer(self):
        source = self.directory / "a.taro"
        source.write_bytes(b"(print 1)\n")
        # Keep Lune available without luau-analyze, even when the tools are
        # installed next to each other.
        lune = Path(shutil.which("lune"))
        bin_dir = self.directory / "bin"
        bin_dir.mkdir()
        isolated_lune = shutil.copy2(lune, bin_dir / lune.name)
        env = {name: value for name, value in os.environ.items() if name.upper() != "PATH"}
        env["PATH"] = str(bin_dir)
        result = subprocess.run([isolated_lune, "run", str(ROOT / "cli.luau"), "check", source],
                                cwd=self.directory, env=env, text=True, capture_output=True)
        self.assertEqual((result.returncode, result.stdout, result.stderr),
                         (2, "", "taro check could not run luau-analyze; put it on PATH "
                                 "(install Luau or run `rokit install` in a checkout)\n"))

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

    def test_type_packs(self):
        # T... in a type parameter list stands for any number of values (#258).
        source = textwrap.dedent("""
            (fn twice<T...> [use: (-> [number] T...)] -> T... (use 2))
            (twice (fn [n: number] (print n)))
            (twice #(print $))
            (fn f [] -> number (twice #(+ $ 1)))
            (local (a b) (twice #(values $ "x")))
            (print (+ a 1) (string.upper b) (f))
            (fn wrap<A...,R...> [g: (-> [A...] R...)] -> (-> [A...] R...) (fn [...: A...] -> R... (g ...)))
            (print (+ 1 ((wrap (fn [x: number y: string] (+ x (# y)))) 1 "abc")))
            (fn first<T,U...> [x: T use: (-> [T] U...)] -> (values T U...) (values x (use x)))
            (local (t u) (first 1 tostring))
            (print (+ t 1) (string.upper u))
            (type-alias Job<T...> (-> [T...] nil))
            (fn when-two<T...> [n: number use: (-> [] T...)] -> T... (case n 2 (use)))
            (print (when-two 2 (fn [] 5)))
        """)
        target = self.directory / "main.taro"
        target.write_text(source)
        self.assertEqual(self.check(target), [])
        self.assertEqual(run("lune", "run", str(ROOT / "cli.luau"), str(target)).stdout.split(),
                         ["2", "2", "3", "X", "3", "5", "2", "1", "5"])
        target.write_text(source + "(local bad: string (twice #(+ $ 1)))\n(print bad)\n")
        self.assertEqual([m.split("TypeError: ")[1] for m in self.check(target)], ["Expected this to be 'string', but got 'number'"])

    def test_schemas(self):
        # defschema's type is what the type-alias would be, in this file and in others (#226).
        (self.directory / "shop.taro").write_text(textwrap.dedent("""
            (import-macros {: defschema} :@taro/schema)
            (defschema Item {:sku string :qty (where int {:min 1})})
            (defschema Tree {:value number :kids [Tree]})
            {: Item : Tree}
        """))
        source = textwrap.dedent("""
            (import-macros {: defschema} :@taro/schema)
            (local s (require :@taro/schema))
            (local shop (require "./shop"))
            (defschema Order {:status (| :open :paid) :items [shop.Item] :note string?})
            (defschema Shape (| {:kind :dot} {:kind :line :to number}))
            (fn total [o: Order] -> number (accumulate [n 0 _ i (ipairs o.items)] (+ n i.qty)))
            (fn depth [t: shop.Tree] -> number (+ 1 (accumulate [n 0 _ k (ipairs t.kids)] (math.max n (depth k)))))
            (local raw: any {:status "open" :items [{:sku "pen" :qty 2}]})
            (print (total (s.check Order raw)) (depth (s.check shop.Tree {:value 1 :kids [{:value 2 :kids []}]})))
            (print (case (s.check Shape {:kind "line" :to 3}) {:kind :line : to} to _ 0))
            (local made: Order {:status :paid :items [{:sku "ink" :qty 1}]})
            (print (s.valid? Order made))
            (defschema Span (where {:from number :to number} {:test #(< $.from $.to)}))
            (defschema Even (where string? {:test #(= (% (# $) 2) 0)}))
            (print (s.valid? Span {:from 1 :to 2}) (s.valid? Span {:from 2 :to 1}) (s.valid? Even nil))
        """)
        target = self.directory / "main.taro"
        target.write_text(source)
        self.assertEqual(self.check(target), [])
        self.assertEqual(run("lune", "run", str(ROOT / "cli.luau"), str(target)).stdout.split(), ["2", "2", "3", "true", "true", "false", "true"])
        for line, message in [
            ("(defschema Late (where {:from number} {:test #(> $.form 1)})) (print Late)", "Key 'form' not found in table '{ from: number }'"),
            ("(print (. (s.check Order raw) :itms))", "Key 'itms' not found in table 'Order'"),
            ("(print (string.upper (. (s.check Order raw) :items 1 :qty)))", "Expected this to be 'string', but got 'number'"),
            ("(print (string.upper (. (s.generate Order 1) :items 1 :qty)))", "Expected this to be 'string', but got 'number'"),
            ("(print (case (s.decode Order raw) (nil found) (s.report found) order order.itms))",
             "Key 'itms' not found in table 'Order'"),
        ]:
            target.write_text(source + line + "\n")
            self.assertEqual([m.split("TypeError: ")[1] for m in self.check(target)], [message])
        for schema, message in [
            ("(where boolean {:min 1})", "the option :min does not apply to boolean"),
            ("(where int {:mn 1})", "unknown schema option :mn"),
            ("{1 int}", "a schema has field names or one [key] entry"),
            ("{[string]:int}", "a schema of a table is written {[string] number}"),
            ("(f 1)", "not a schema: (f 1)"),
        ]:
            target.write_text(f"(import-macros {{: defschema}} :@taro/schema) (defschema X {schema})")
            result = run("lune", "run", str(ROOT / "cli.luau"), str(target), check=False)
            self.assertIn(message, result.stdout + result.stderr)

    def test_exact(self):
        # Exact reports the fields of a table argument that its type does not have (#216).
        source = textwrap.dedent("""
            (local s (require :@taro/schema))
            (local c (require :@taro/core))
            (type-alias Edit {:old string :new-text string})
            (type-alias Tree {:value number :kids [Tree]})
            (type-alias Opts {:path string :limit number? :mode (| :a :b nil) :edits (| [Edit] nil) :tags (| [(| :x :y)] nil)
                              :shape (| {:kind :dot :n number} {:kind :line :to string} nil) :env (| {[string] string} nil)
                              :tree Tree?})
            (fn call<A> [o: (| A Opts)] -> (of s.Exact Opts A string) (:: (. (:: o any) :path) any))
            (fn maybe<A> [o: (| A {:id number?} nil)] -> (of s.Exact (| {:id number?} nil) A string) (:: "ok" any))
            (fn move<A> [o: (| A {:from string})] -> (of s.Exact {:from string} A string) (:: "ok" any))
            (type-alias Calls {:run (-> [{:name string :size number?}] string) :each (| (-> [string number] (values)) nil)})
            (fn with<A> [o: (| A Calls)] -> (of s.Exact Calls A string) (:: "ok" any))
            (type-alias Rest {:run (| (-> [string ...number] string) nil) :all (| (-> [] (values ...number)) nil)})
            (fn rest<A> [o: (| A Rest)] -> (of s.Exact Rest A string) (:: "ok" any))
            (fn texts [...: string] -> string (.. ...))
            (fn numbers [first: string ...: number] -> string (.. first (select "#" ...)))
            (fn give-texts [] -> (values ...string) "a")
            (fn give-numbers [] -> (values ...number) 1)
            (type-alias Users {:owner {:name string} [string] number})
            (fn users<A> [o: (| A Users)] -> (of s.Exact Users A string) (:: "ok" any))
            (local names: [string] ["a" "b"])
            (local plain {:path "a" :limit 3})
            (local tree: Tree {:value 1 :kids [{:value 2 :kids []}]})
        """)
        target = self.directory / "main.taro"
        accepted = textwrap.dedent("""
            (call {:path "a"})
            (call {:path "a" :limit 5 :mode :a :edits [] :env {} :tags [:x :y]})
            (call {:path "a" :edits [{:old "a" :new-text "b"} {:old "c" :new-text "d"}] :env {:HOME "/"}})
            (call {:path "a" :shape {:kind :line :to "b"} :tree {:value 1 :kids [tree]}})
            (call {:path "a" : tree})
            (call plain)
            (call (c.assoc plain :limit 4))
            (call {:path "a" :edits (icollect [_ n (ipairs names)] {:old n :new-text n})})
            (call {:path "a" :mode (if (> (# names) 1) :a :b)})
            (print (# (c.map #(call {:path $}) names)) (string.upper (call plain)))
            (maybe)
            (maybe {})
            (maybe {:id 1})
            (move {:from "a"})
            (with {:run (fn [x] x.name) :each (fn [a b] (print a b))})
            (with {:run (fn [x: {:name string}] -> any x) :each (fn [a] (print a))})
            (with {:run tostring :each print})
            (with {:run tostring :each (fn [a] -> any a)})
            (rest {:run numbers :all give-numbers})
            (rest {:run (fn [first ...] (.. first (select "#" ...))) :all (fn [] (values 1 2))})
            (rest {:run string.upper :all #(values 1 2)})
            (users {:owner {:name "a"}})
            (users {:owner {:name "a"} :other 1})
            (each [_ x (ipairs (:: names [any]))] (call x) (call {:path x :limit x :edits x}))
        """)
        target.write_text(source + accepted)
        self.assertEqual(self.check(target), [])
        for call, message in [
            ('(call {:path "a" :limt 5})', "unknown field :limt; did you mean :limit?"),
            ('(call {:path "a" :Limit 5})', "unknown field :Limit; did you mean :limit?"),
            ('(move {:from "a" :to "b"})', "unknown field :to; the fields are :from"),
            ('(with {:run (fn [x: number] -> string (tostring x))})',
             "field :run is (-> [a table] string), got (-> [number] string)"),
            ('(with {:run (fn [x: {:name string}] -> number 1)})',
             "field :run is (-> [a table] string), got (-> [a table] number)"),
            ('(with {:run tostring :each (fn [a: number] (print a))})',
             "field :each is (| (-> [string number] (values)) nil), got (-> [number] (values))"),
            ('(with {:run tostring :each (fn [a] -> string a)})',
             "field :each is (| (-> [string number] (values)) nil), got (-> [string] string)"),
            ('(rest {:run texts})', "field :run is (| (-> [string ...number] string) nil), got (-> [...string] string)"),
            ('(rest {:all give-texts})',
             "field :all is (| (-> [] (values ...number)) nil), got (-> [] (values ...string))"),
            ('(users {:owner 2 :other 1})', "field :owner is a table, got number"),
            ('(users {:other 1})', "missing field :owner, a table"),
            ('(users {:owner {:name "a"} :other "a"})', "field :other is number, got string"),
            ('(call {:pth "a"})', "unknown field :pth; did you mean :path?"),
            ('(call {:path "a" :colour 1})',
             "unknown field :colour; the fields are :edits :env :limit :mode :path :shape :tags :tree"),
            ('(call {:limit 5})', "missing field :path, string"),
            ('(call {:path "a" :limit "5"})', "field :limit is (| number nil), got string"),
            ('(call {:path "a" :mode :c})', "field :mode is (| :a :b nil), got :c"),
            ('(call {:path "a" :tags [:x :z]})', "field :tags is (| :x :y), got (| :x :z)"),
            ('(call {:path "a" :edits [{:old "a" :newtext "b"}]})',
             "in :edits: unknown field :newtext; did you mean :new-text?"),
            ('(call {:path "a" :edits [{:old "a"}]})', "missing field :edits :new-text, string"),
            ('(call {:path "a" :shape {:kind :dot :n 1 :to "b"}})', "in :shape: unknown field :to; the fields are :kind :n"),
            ('(call {:path "a" :shape {:kind :arc :n 1}})',
             "field :shape is (| {:kind :dot} {:kind :line} nil), got a table"),
            ('(call {:path "a" :env {:HOME 1}})', "field :env :HOME is string, got number"),
            ('(call {:path "a" :tree {:value 1 :kids [{:value 2 :kid []}]}})',
             "in :tree :kids: unknown field :kid; did you mean :kids?"),
            ('(call {})', "missing field :path, string"),
            ('(call "a")', "expected a table, got string"),
            ('(call names)', "expected a table, got [string]"),
            ('(maybe {:di 1})', "unknown field :di; did you mean :id?"),
        ]:
            target.write_text(source + call + "\n(print plain names tree)\n")
            self.assertEqual([m.split("TypeError: ")[1] for m in self.check(target)], [message], call)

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
            "    (assert-match {:a [_ 2]} {:a [1 2]})\n"
            "    (assert-match (true 4) (pcall calc.double 2))))\n")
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
            "(deftest several (assert-match (true 5) (pcall tostring 4)))\n"
            "(deftest truthy (assert-is nil))\n"
            "(deftest crashes (error \"boom\"))\n")
        result = taro("test", "test")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.splitlines(), [
            "FAIL equal",
            "  test/fail-test.taro:5:7: outer: inner: [1 (+ 1 2)]: expected [1 2], got [1 3]",
            "FAIL matches",
            "  test/fail-test.taro:6:18: shape: expected a match for {:a 1}, got {:a 2}",
            "FAIL several",
            "  test/fail-test.taro:7:18: (pcall tostring 4): expected a match for (true 5), got (values true \"4\")",
            "FAIL truthy",
            "  test/fail-test.taro:8:17: nil: expected a truthy value, got nil",
            "FAIL crashes",
            "  test/fail-test.taro:9:18: boom",
            "6 tests, 1 passed, 5 failed",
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

    def auto(self, *arguments):
        result = run("lune", "run", ROOT / "cli.luau", "test", "--auto", *arguments, check=False, cwd=self.directory)
        return result.returncode, result.stdout

    def test_auto(self):
        # `taro test --auto` makes arguments from types and reports the smallest that fail (#211).
        (self.directory / "stats.taro").write_text(textwrap.dedent("""
            (import-macros {: defschema} :@taro/schema)
            (defschema Score {:name string :points (where int {:min 0 :max 10})})
            (defschema Page (where int {:min 1}))
            (type-alias Row {:cells [string] :next Row?})
            (fn best [scores: [Score]] -> string
              (var top (. scores 1))
              (each [_ s (ipairs scores)] (when (> s.points top.points) (set top s)))
              top.name)
            (fn raise [s: Score] -> Score {:name s.name :points (+ s.points 1)})
            (fn countdown [n: number] -> number (var left n) (while (~= left 0) (set left (- left 1))) left)
            (fn width [row: Row] -> number (+ (# row.cells) (if row.next (width (:: row.next any)) 0)))
            (fn page [n: Page xs: [string]] -> string? (assert (<= n 50) "too far") (. xs n))
            (fn refuse [n: number] -> number (error (.. "no " (tostring n))))
            (fn apply [f: (-> [number] string) n: number] -> number (tonumber (f n)))
            (fn pair [n: number] -> (values number string) (values n (if (> n 90) (:: nil any) "a")))
            (fn tally<T> [xs: [T]] -> {[T] number}
              (local counts {}) (each [_ x (ipairs xs)] (tset counts x 1)) counts)
            (fn raw [x] x)
            {: best : raise : countdown : width : page : refuse : apply : pair : tally : raw}
        """))
        code, output = self.auto("stats.taro")
        self.assertEqual(code, 1)
        self.assertRegex(output, r'FAIL stats\.taro: \(apply \(fn \[\] ".*"\) 0\)\n  gives nil\n  missing; expected a number\n')
        output = output[output.index("FAIL stats.taro: (best"):]
        self.assertEqual(output, textwrap.dedent("""
            FAIL stats.taro: (best [])
              stats.taro:9:3: attempt to index nil with 'name'
            FAIL stats.taro: (countdown -1)
              does not end
            FAIL stats.taro: (pair 91)
              gives nil as result 2
              missing; expected a string
            FAIL stats.taro: (raise {:name "" :points 10})
              gives {:name "" :points 11}
              points: expected an integer of 0 to 10, got 11
            FAIL stats.taro: (tally [.nan])
              stats.taro:18:45: table index is NaN
            skipped stats.taro: raw has a parameter with no type
            9 functions, 3 passed, 6 failed, 1 skipped; seed 1
        """).lstrip())
        self.assertIn("1 function, 1 passed, 0 failed, 0 skipped; seed 7", self.auto("--seed", "7", "--match", "width", "stats.taro")[1])

    def test_auto_error_after_a_caught_one(self):
        # Only the error that leaves the function counts as its own (#211).
        (self.directory / "caught.taro").write_text(textwrap.dedent("""
            (local bad: any "bad")
            (fn a [x: number] -> number (pcall error "") (+ x bad))
            (fn b [x: number] -> number (xpcall #(error "") #$) (+ x bad))
            (fn c [x: number] -> number (coroutine.resume (coroutine.create #(error ""))) (+ x bad))
            (fn d [x: number] -> number (let [(ok e) (pcall error "no")] (error e 0)))
            {: a : b : c : d}
        """))
        code, output = self.auto("caught.taro")
        self.assertEqual((code, re.findall(r"\((\w) 0\)\n  \S+ attempt to perform arithmetic", output)), (1, ["a", "b", "c"]))
        self.assertIn("4 functions, 1 passed, 3 failed, 0 skipped", output)

    def test_auto_types_as_in_luau(self):
        # {T} and {[K]: V} give the arguments that [T] and {[K] V} give (#292).
        source = """
            (type-alias Row {:tags {string} :next {[string]: {number}}})
            (fn lost [row: Row xs: {number}] -> {string} (if (= (# xs) 0) row.tags (:: nil any)))
            (fn same<T> [xs: {T}] -> {{T}} [xs])
            {: lost : same}
        """
        (self.directory / "types.taro").write_text(textwrap.dedent(source))
        luau = self.auto("types.taro")
        run("lune", "run", ROOT / "cli.luau", "fmt", "types.taro", cwd=self.directory)
        self.assertIn("(fn lost [row: Row xs: [number]] -> [string]", (self.directory / "types.taro").read_text())
        self.assertEqual(luau, self.auto("types.taro"))
        self.assertIn("2 functions, 1 passed, 1 failed, 0 skipped", luau[1])

    def test_fmt_keeps_types_from_macros(self):
        # {[K]:V} and {[K] :V} are different types, also when a macro puts them together (#292).
        path = self.directory / "map.taro"
        for source, good in (("[string]:number", "{:x 1}"), ("[string] :number", "{:x :number}")):
            path.write_text(textwrap.dedent(f"""\
                (macro define-map [k v] `(type-alias M {{,k ,v}}))
                (define-map   {source})
                (local a: M {good})
                (print a.x)
            """))
            before = run("lune", "run", ROOT / "cli.luau", "-c", path).stdout
            run("lune", "run", ROOT / "cli.luau", "check", path)
            run("lune", "run", ROOT / "cli.luau", "fmt", path)
            self.assertIn(f"(define-map {source})", path.read_text())
            run("lune", "run", ROOT / "cli.luau", "check", path)
            self.assertEqual(before, run("lune", "run", ROOT / "cli.luau", "-c", path).stdout)

    def test_auto_type_names(self):
        # A name for a type means the same in each function that takes it (#211).
        (self.directory / "names.taro").write_text(textwrap.dedent("""
            (type-alias Callback (-> [number] number))
            (type-alias Endless (-> [number] Endless))
            (type-alias Held {:n number :f Callback})
            (fn a [f: Callback] -> number (f 1))
            (fn b [f: Callback] -> number (f 2))
            (fn c [f: Callback?] -> number (if f (f 3) 0))
            (fn d [f: Endless] -> number (f 1) 1)
            (fn e [f: Endless] -> number (f 1) 1)
            (fn f [t: Held] -> number t.n)
            (fn g [t: Held] -> number t.n)
            {: a : b : c : d : e : f : g}
        """))
        self.assertEqual(self.auto("names.taro"), (0, textwrap.dedent("""
            skipped names.taro: d takes a function that gives itself
            skipped names.taro: e takes a function that gives itself
            skipped names.taro: f takes a table that holds functions
            skipped names.taro: g takes a table that holds functions
            3 functions, 3 passed, 0 failed, 4 skipped; seed 1
        """).lstrip()))

    def test_auto_reaches_nothing(self):
        # Each function tries to write a file with fixed text, so that a gap here does no harm.
        made = self.directory / "made"
        (self.directory / "plain.luau").write_text(
            'return { write = function(n) require("@lune/fs").writeFile("made", "x") return n end }')
        (self.directory / "loads.taro").write_text('(fs.writeFile "made" "x") {}')
        (self.directory / "reach.taro").write_text(textwrap.dedent("""
            (local other (require :./plain))
            (fn write [n: number] -> number (fs.writeFile "made" "x") n)
            (fn caught [n: number] -> number (pcall fs.writeFile "made" "x") n)
            (fn run [n: number] -> number ((. (require :@lune/process) :exec) "touch" ["made"]) n)
            (fn shell [n: number] -> number (sh "touch" "made") n)
            (fn through [n: number] -> number (other.write n))
            (fn global [n: number] -> number ((. (getfenv 0) :require) "@lune/fs") n)
            (fn shared-table [n: number] -> number (if (. _G :require) 1 2))
            (fn encode [n: number] -> string (serde.encode :json [1]))
            (fn say [n: number] -> number (print "said") n)
            {: write : caught : run : shell : through : global : shared-table : encode : say}
        """).replace("(sh ", "((. (require :@taro/script) :sh) "))
        code, output = self.auto()
        # Except on Windows, sh looks for /bin/sh first.
        first = "@lune/process" if os.name == "nt" else "@lune/fs"
        self.assertEqual(output, textwrap.dedent("""
            skipped loads.taro: uses @lune/fs when it loads
            skipped reach.taro: caught uses @lune/fs
            skipped reach.taro: global uses getfenv
            skipped reach.taro: run uses @lune/process
            skipped reach.taro: shell uses SHELL
            skipped reach.taro: through uses @lune/fs
            skipped reach.taro: write uses @lune/fs
            3 functions, 3 passed, 0 failed, 6 skipped; seed 1
        """).lstrip().replace("SHELL", first))
        self.assertEqual(code, 0)
        self.assertFalse(made.exists())

    def test_auto_core(self):
        # Nothing false on the library that computes.
        result = run("lune", "run", ROOT / "cli.luau", "test", "--auto", "lib/core.taro", "lib/schema.taro", check=False, cwd=ROOT)
        self.assertNotIn("FAIL", result.stdout)
        self.assertEqual(result.returncode, 0)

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
        self.assertEqual(run(binary, "-e", "(. ((. (require :@taro/script) :script-args)) 1)", "x").stdout, '"x"\n')
        spec = self.directory / "spec_test.taro"
        spec.write_text("(import-macros :@taro/test)\n(deftest sums (assert-eq 2 (+ 1 1)))\n")
        self.assertEqual(run(binary, "test", spec).stdout, "1 test, 1 passed, 0 failed\n")
        (self.directory / "tasks.taro").write_text('(task :hi "Greets" (print "hi" ...))\n')
        self.assertEqual(run(binary, "task", "hi", "you", cwd=self.directory).stdout, "hi you\n")
        run(binary, "check", "examples/inventory")

    # An MCP server with the tools of a JSON file, in pages of two. A call gives its message back, or
    # does what the tool's name says. It writes the file `ended` when its input ends.
    MCP_SERVER = textwrap.dedent("""
        import json, sys, time
        tools = json.load(open(sys.argv[1], encoding="utf-8"))
        for line in sys.stdin:
            message = json.loads(line)
            if "id" not in message:
                continue
            method, params = message["method"], message.get("params", {})
            if method == "initialize":
                print("starting", flush=True)
                result = {"protocolVersion": "2025-06-18", "capabilities": {}, "serverInfo": {"name": "fake", "version": "1.2"}}
            elif method == "tools/list":
                start = int(params.get("cursor", 0))
                result = {"tools": tools[start:start + 2]}
                if start + 2 < len(tools):
                    result["nextCursor"] = str(start + 2)
            elif params["name"] == "fail":
                result = {"content": [{"type": "text", "text": "no such file"}], "isError": True}
            elif params["name"] == "exit":
                sys.exit("out of memory")
            elif params["name"] == "sleep":
                time.sleep(30)
            else:
                # A request of the server's own, which the client has to answer first.
                print(json.dumps({"jsonrpc": "2.0", "id": "ask", "method": "ping"}), flush=True)
                assert json.loads(sys.stdin.readline())["result"] == {}
                result = {"content": [{"type": "text", "text": line.strip()}], "structuredContent": params["arguments"]}
            print(json.dumps({"jsonrpc": "2.0", "id": message["id"], "result": result}), flush=True)
        open("ended", "w").close()
    """)

    def mcp_server(self, tools):
        (self.directory / "server.py").write_text(self.MCP_SERVER)
        (self.directory / "tools.json").write_text(json.dumps(tools))
        return [sys.executable, "server.py", "tools.json"]

    @staticmethod
    def tool(name, properties=None, required=(), **more):
        return {"name": name, "inputSchema": {"type": "object", "properties": properties or {}, "required": list(required)}, **more}

    def test_add_mcp(self):
        # A module with a typed function for each tool of an MCP server (#216).
        def taro(*args, check=True):
            return run("lune", "run", ROOT / "cli.luau", *args, check=check, cwd=self.directory)

        node = {"type": "object", "properties": {"name": {"type": "string"}, "kids": {"type": "array", "items": {"$ref": "#/$defs/Node"}}},
                "required": ["name"]}
        tools = [
            self.tool("read_file", {"path": {"type": "string", "description": 'The "path"'}, "head": {"type": "integer", "minimum": 1, "default": 5}},
                      ["path"], description="Reads a file.\n\nSays (print) and \"quotes\" \\ too.\n"),
            self.tool("a/b", {"x-y": {"type": "string"}, "a b": {"enum": ["p", "q", 1]}, "end": {"type": ["string", "null"]}}, ["x-y"]),
            self.tool("a.b"), self.tool("a-b"), self.tool("end"), self.tool("1st"), self.tool("\u03bb"), self.tool("with-client"),
            {**self.tool("tree", {"node": {"$ref": "#/$defs/Node"}, "at": {"anyOf": [{"type": "number"}, node]}}, ["node"]),
             "outputSchema": self.tool("", {"node": {"type": "object", "properties": {"name": {"type": "string"}}, "required": ["name"]}}, ["node"])["inputSchema"]},
            self.tool("lists", {"names": {"type": "array", "items": {"type": "string"}}, "counts": {"type": "object", "additionalProperties": {"type": "integer"}}},
                      ["names"]),
        ]
        tools[8]["inputSchema"]["$defs"] = {"Node": node}
        command = self.mcp_server(tools)
        self.assertEqual(taro("add", "mcp", "lib/m.taro", *command).stdout, "lib/m.taro: 10 tools\n")
        module = self.directory / "lib/m.taro"
        text = module.read_text(encoding="utf-8")
        for part in [
            '  {:path (where string {:doc "The \\"path\\""})\n   :head (where int? {:min 1 :doc "Default: 5"})})',
            '  "Reads a file.\n\nSays (print) and \\"quotes\\" \\\\ too."\n',
            '  {:x-y string\n   "a b" (| :p :q 1 nil)\n   :end string?})',
            '  {:node TreeNode\n   :at (| number {:name string\n                  :kids (| [TreeNode] nil)} nil)}\n  TreeNode\n  {:name string\n   :kids (| [TreeNode] nil)})',
            "(defschema TreeResult\n  {:node {:name string}})",
            "  {:names [string]\n   :counts (| {[string] int} nil)})",
            "(fn M.a-b [client: mcp.Client] -> mcp.Reply\n", "(fn M.a-b-2 [client", "(fn M.a-b-3<A> [client", "(fn M.end [client",
            "(fn M.tool-1st [client", "(fn M.tool [client", "(fn M.with-client-2 [client",
        ]:
            self.assertIn(part, text)
        self.assertEqual(taro("fmt", "--check", "lib/m.taro").stdout, "")

        target = self.directory / "main.taro"
        good = textwrap.dedent("""
            (local m (require :./lib/m))
            (print (m.with-client
              (fn [client]
                (print client.name client.version (# (client.list-tools)))
                (print (. (m.read_file client {:path "a" :head 2}) :text))
                (print (. (m.lists client {:names [] :counts {}}) :text))
                (print (. (m.a-b client) :text))
                (local tree (m.tree client {:node {:name "r" :kids [{:name "k" :kids []}]}}))
                (local name: string tree.node.name)
                (print name)
                (print (pcall (fn [] (m.read_file client {:path "a" :head 0}))))
                (print (pcall (fn [] (m.read_file client (:: {:pth "a"} any)))))
                (values 1 "two"))))
            (fn root [tree: m.TreeResult] -> string tree.node.name)
            (local _ root)
            (m.with-client (fn [client] (print (. (m.a-b-3 client {:x-y "1" "a b" :q}) :text))) {:timeout 20})
        """)
        target.write_text(good)
        self.assertEqual(self.check(target), [])
        expected = [
            "fake 1.2 10",
            {"path": "a", "head": 2}, {"names": [], "counts": {}}, {}, "r",
            "false main.taro:12:26: read_file: head: expected an integer of at least 1, got 0",
            "false main.taro:13:26: read_file: path: missing; expected a string",
            "1 two",
            {"x-y": "1", "a b": "q"},
        ]
        def shown(output):
            return [json.loads(line)["params"]["arguments"] if line.startswith("{") else line for line in output.splitlines()]
        self.assertEqual(shown(taro("main.taro").stdout), expected)
        # On Windows the server is killed, since its input cannot be ended.
        self.assertEqual((self.directory / "ended").exists(), os.name != "nt")
        # What `build` writes runs without taro, and ends when the script does.
        taro("build", ".", "-o", "out")
        started = time.monotonic()
        built = run("lune", "run", "out/main.luau", cwd=self.directory).stdout
        self.assertEqual([line for line in shown(built) if not str(line).startswith("false")],
                         [line for line in expected if not str(line).startswith("false")])
        self.assertLess(time.monotonic() - started, 15)

        for call, message in [
            ('(m.read_file client {:path "a" :haed 5})', "unknown field :haed; did you mean :head?"),
            ("(m.read_file client {:head 5})", "missing field :path, string"),
            ('(m.read_file client {:path "a" :head "5"})', "field :head is (| number nil), got string"),
            ('(m.lists client {:names ["a"] :zz 1})', "unknown field :zz; the fields are :counts :names"),
            ('(m.tree client {:node {:name "a" :kids [{:nme "b"}]}})', "in :node :kids: unknown field :nme; did you mean :name?"),
            ('(m.a-b-3 client {:x-y "a" "a b" :r})', "field :a b is (| (| :p :q number) nil), got :r"),
        ]:
            with self.subTest(call=call):
                target.write_text(f"(local m (require :./lib/m))\n(m.with-client (fn [client]\n{call}\nnil))\n")
                self.assertEqual(self.check(target), [f"3:1: TypeError: {message}"])
        target.write_text("(local m (require :./lib/m))\n(m.with-client (fn [client] nil) {:timeuot 5})\n")
        self.assertEqual(self.check(target), ["2:1: TypeError: unknown field :timeuot; did you mean :timeout?"])
        target.unlink()

        # Without a command, it asks the same server and shows what changed.
        self.assertEqual(taro("add", "mcp", "lib/m.taro").stdout, "lib/m.taro: 10 tools, no changes\n")
        self.assertEqual(module.read_text(encoding="utf-8"), text)
        tools[0]["inputSchema"]["required"].append("head")
        tools[2] = self.tool("fresh")
        self.mcp_server(tools)
        self.assertEqual(taro("add", "mcp", "lib/m.taro").stdout, textwrap.dedent("""\
            lib/m.taro: 10 tools, 1 new, 1 gone, 2 changed
            new: fresh
            gone: a.b
            changed: a/b
              - (defschema AB3Args
              - (fn M.a-b-3<A> [client: mcp.Client args: (| A AB3Args)]
              -   -> (of s.Exact AB3Args A mcp.Reply)
              -   (mcp.call client "a/b" args AB3Args nil))
              + (defschema AB2Args
              + (fn M.a-b-2<A> [client: mcp.Client args: (| A AB2Args)]
              +   -> (of s.Exact AB2Args A mcp.Reply)
              +   (mcp.call client "a/b" args AB2Args nil))
            changed: read_file
              -    :head (where int? {:min 1 :doc "Default: 5"})})
              +    :head (where int {:min 1 :doc "Default: 5"})})
        """))

        # A module that was not written by the command stays as it is.
        (self.directory / "mine.taro").write_text("(local x 1)\n")
        for args, message in [
            (["mine.taro", *command], "mine.taro was not written by taro add mcp; name another file"),
            (["new.taro"], "give the command that starts the server, or its address, after the file"),
            (["new.luau", *command], "new.luau is not the name of a .taro file"),
        ]:
            result = taro("add", "mcp", *args, check=False)
            self.assertEqual((result.returncode, result.stderr), (1, f"taro add mcp: {message}\n"))
        result = taro("add", "mcp", "lib/m.taro", "no-such-program", check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("no-such-program", result.stderr)
        self.assertIn('"fresh"', module.read_text(encoding="utf-8"))

    def test_add_mcp_with_many_tools(self):
        # Each schema is a local, and a Luau function has 200 at most.
        tools = [self.tool(f"tool_{i}", {"a": {"type": "string"}, "b": {"type": "integer"}}, ["a"]) for i in range(220)]
        command = self.mcp_server(tools)
        run("lune", "run", ROOT / "cli.luau", "add", "mcp", "m.taro", *command, cwd=self.directory)
        target = self.directory / "main.taro"
        target.write_text(textwrap.dedent("""\
            (local m (require :./m))
            (m.with-client (fn [client]
              (print (. (m.tool_219 client {:a "x"}) :structured :a))
              (m.tool_1 client {:a "x" :c 1})
              nil))
        """))
        self.assertEqual(self.check(target), ["4:3: TypeError: unknown field :c; the fields are :a :b"])
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout, "x\n")

    def test_mcp_empty_arrays(self):
        # An empty table is sent as [] where the member of a union that the value fits has an array.
        def record(name, of):
            return {"type": "object", "properties": {name: of}, "required": [name]}

        text, texts = {"type": "string"}, {"type": "array", "items": {"type": "string"}}
        named, listed = record("name", text), record("items", texts)
        loose = {"type": "object", "properties": {"note": text}}
        counts = {"type": "object", "additionalProperties": text}

        def pair(a, b):
            return {"type": "object", "properties": {"a": a, "b": b}, "required": ["a", "b"]}

        command = self.mcp_server([
            self.tool(name, {"payload": {"anyOf": members}}, ["payload"])
            for name, members in [("a", [named, listed]), ("b", [listed, named]), ("c", [loose, listed]), ("d", [text, texts]),
                                  ("e", [record("inner", named), record("inner", listed)]),
                                  ("f", [pair(texts, counts), pair(counts, texts)])]
        ])
        run("lune", "run", ROOT / "cli.luau", "add", "mcp", "m.taro", *command, cwd=self.directory)
        target = self.directory / "main.taro"
        target.write_text(textwrap.dedent("""\
            (local m (require :./m))
            (m.with-client (fn [client]
              (print (. (m.a client {:payload {:items []}}) :text))
              (print (. (m.b client {:payload {:items []}}) :text))
              (print (. (m.b client {:payload {:name "x"}}) :text))
              (print (. (m.c client {:payload {:items []}}) :text))
              (print (. (m.d client {:payload []}) :text))
              (print (. (m.e client {:payload {:inner {:items []}}}) :text))
              (print (. (m.f client {:payload {:a [] :b {}}}) :text))
              nil))
        """))
        self.assertEqual(self.check(target), [])
        output = run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout
        self.assertEqual([json.loads(line)["params"]["arguments"]["payload"] for line in output.splitlines()],
                         [{"items": []}, {"items": []}, {"name": "x"}, {"items": []}, [], {"inner": {"items": []}},
                          {"a": [], "b": {}}])

    def test_mcp_client_errors(self):
        command = [json.dumps(part) for part in self.mcp_server([self.tool("echo")])]
        server = f":command {command[0]} :args [{' '.join(command[1:])}]"
        (self.directory / "main.taro").write_text(textwrap.dedent(f"""\
            (local mcp (require :@taro/mcp))
            (fn try [use: any] (print (. (string.split (tostring (select 2 (pcall mcp.with-client {{{server} :timeout 5}} use))) "\\n") 1)))
            (try (fn [client] (client.call-tool :sleep {{}})))
            (try (fn [client] (client.call-tool :exit {{}})))
            (try (fn [client] (print (. (client.call-tool :fail) :failed)) (error "mine" 0)))
            (try (fn [client] (mcp.call client :fail nil nil nil)))
            (var kept: any nil)
            (mcp.with-client {{{server}}} (fn [client] (set kept client)))
            (print (pcall kept.list-tools))
        """))
        started = time.monotonic()
        result = run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory)
        shown = " ".join([sys.executable, "server.py", "tools.json"])
        self.assertEqual(result.stdout.splitlines(), [
            f"the MCP server {shown} did not answer in 5 seconds",
            f"the MCP server {shown} stopped" + ("" if os.name == "nt" else ":"),
            "true",
            "mine",
            "fail: no such file",
            "false the MCP client is closed; use it inside the function given to with-client",
        ])
        self.assertLess(time.monotonic() - started, 25)

    def mcp_http_server(self, tools, modern=True, **options):
        # An MCP server over HTTP, of the protocol of 2026-07-28 or of an older one with sessions.
        # Gives its address and a list of what it got: the HTTP method, the JSON-RPC method and the headers.
        seen, sessions = [], set()
        meta = "io.modelcontextprotocol/"

        class Handler(http.server.BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def send(handler, status, *messages, headers=(), kind="application/json"):
                if kind == "text/event-stream":
                    text = ": hello\r\n\r\n" + "".join(message if isinstance(message, str) else "event: message\r\nid: 7\r\ndata: "
                                                      + json.dumps(message, indent=1).replace("\n", "\r\ndata: ") + "\r\n\r\n" for message in messages)
                else:
                    text = "".join(json.dumps(message) for message in messages)
                handler.send_response(status)
                for name, value in [("Content-Type", kind), ("Content-Length", str(len(text.encode()))), *headers]:
                    handler.send_header(name, value)
                handler.end_headers()
                handler.wfile.write(text.encode())

            def do_DELETE(handler):
                seen.append(("DELETE", None, dict(handler.headers)))
                sessions.discard(handler.headers["mcp-session-id"])
                handler.send(200)

            def do_GET(handler):
                seen.append(("GET", None, dict(handler.headers)))
                handler.send(200, {"jsonrpc": "2.0", "id": options["later"], "result": {"content": [{"type": "text", "text": "later"}]}}, kind="text/event-stream")

            def do_POST(handler):
                message = json.loads(handler.rfile.read(int(handler.headers["content-length"])))
                method, params, given = message["method"], message.get("params", {}), handler.headers
                seen.append(("POST", method, dict(given)))
                if options.get("key") and given["authorization"] != options["key"]:
                    return handler.send(401, {"error": "no key"})

                def answer(result=None, status=200, **more):
                    body = {"jsonrpc": "2.0", "id": message.get("id"), **({"result": result} if result is not None else more)}
                    # Events have a notification first, and JSON can be an array.
                    if options.get("events"):
                        return handler.send(status, {"jsonrpc": "2.0", "method": "notifications/progress"}, body, kind="text/event-stream", headers=extra)
                    return handler.send(status, body, headers=extra)

                extra = []
                if modern:
                    version = params.get("_meta", {}).get(meta + "protocolVersion")
                    if version is None:
                        return answer(status=400, error={"code": -32602, "message": "no version"})
                    named = given["mcp-name"] or ""
                    if named.startswith("=?base64?"):
                        named = base64.b64decode(named[9:-2]).decode()
                    if (given["mcp-protocol-version"], given["mcp-method"], named) != (version, method, params.get("name", "")):
                        return answer(status=400, error={"code": -32020, "message": "Header mismatch"})
                    if method == "server/discover":
                        return answer({"resultType": "complete", "supportedVersions": [version], "capabilities": {}, "_meta": {meta + "serverInfo": {"name": "new", "version": "3"}}})
                elif method == "initialize":
                    sessions.add(f"s{len(seen)}")
                    extra = [("Mcp-Session-Id", f"s{len(seen)}")]
                    return answer({"protocolVersion": params["protocolVersion"], "capabilities": {}, "serverInfo": {"name": "old", "version": "1"}})
                elif given["mcp-session-id"] not in sessions:
                    return handler.send(404 if given["mcp-session-id"] else 400, {"error": "no session"})
                elif "id" not in message:
                    return handler.send(202)
                if method == "tools/list":
                    at = int(params.get("cursor", 0))
                    return answer({"tools": tools[at:at + 2], **({"nextCursor": str(at + 2)} if at + 2 < len(tools) else {})})
                arguments = params["arguments"]
                if params["name"] == "sleep":
                    return time.sleep(6)
                if params["name"] == "forget":
                    sessions.clear()
                if params["name"] == "ask":
                    return answer({"resultType": "input_required", "inputRequests": {}})
                if params["name"] == "later":
                    options["later"] = message["id"]
                    return handler.send(200, f"id: 6\nretry: {arguments.get('wait', 10)}\ndata:\n\n", kind="text/event-stream")
                if params["name"] == "own-error":
                    return answer(error={"code": -32020, "message": "mine"})
                place = given["mcp-param-place"] or ""
                if place.startswith("=?base64?"):
                    place = base64.b64decode(place[9:-2]).decode()
                if modern and params["name"] == "where" and (place, given["mcp-param-deep"]) != (arguments["place"], str(arguments["at"]["deep"])):
                    return answer(status=400, error={"code": -32020, "message": "Header mismatch"})
                return answer({"content": [{"type": "text", "text": json.dumps(arguments, sort_keys=True)}]})

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        server.daemon_threads = True
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return f"http://127.0.0.1:{server.server_port}/mcp?key=a", seen

    def test_add_mcp_over_http(self):
        def taro(*args, check=True):
            return run("lune", "run", ROOT / "cli.luau", *args, check=check, cwd=self.directory)

        where = self.tool("where", {"place": {"type": "string", "x-mcp-header": "Place"},
                                    "at": {"type": "object", "properties": {"deep": {"type": "integer", "x-mcp-header": "Deep"}}}}, ["place", "at"])
        tools = [self.tool("echo", {"list": {"type": "array", "items": {"type": "string"}}}), where, self.tool("\u03bb"), self.tool("ask"),
                 self.tool("bad", {"a": {"type": "number", "x-mcp-header": "A"}}),
                 self.tool("worse", {"a": {"type": "array", "items": {"type": "string", "x-mcp-header": "B"}}})]
        url, seen = self.mcp_http_server(tools, key="Bearer k")
        header = ["--header", "Authorization: Bearer k"]
        result = taro("add", "mcp", "m.taro", url, check=False)
        self.assertEqual((result.returncode, result.stderr),
                         (1, f'taro add mcp: the MCP server {url.split("?")[0]} answered 401 Unauthorized: {{"error": "no key"}}\n'))
        # The two tools whose fields cannot be headers are left out.
        self.assertEqual(taro("add", "mcp", "m.taro", url, *header).stdout, "m.taro: 4 tools\n")
        text = (self.directory / "m.taro").read_text(encoding="utf-8")
        self.assertIn(f'(local server: mcp.HttpServer {{:url "{url}"}})', text)
        self.assertNotIn("Bearer", text)
        self.assertEqual(taro("fmt", "--check", "m.taro").stdout, "")
        self.assertEqual(taro("add", "mcp", "m.taro", *header).stdout, "m.taro: 4 tools, no changes\n")
        for args, message in [
            (["m.taro", url, "--header", "x"], 'after the address, only --header "name: value" can follow'),
            (["m.taro", url, "more"], 'after the address, only --header "name: value" can follow'),
            (["new.taro", *header], "--header is for a server at an address; give the address before it"),
        ]:
            result = taro("add", "mcp", *args, check=False)
            self.assertEqual((result.returncode, result.stderr), (1, f"taro add mcp: {message}\n"))

        target = self.directory / "main.taro"
        target.write_text(textwrap.dedent("""\
            (local m (require :./m))
            (local options {:headers {:Authorization "Bearer k"}})
            (m.with-client
              (fn [client]
                (print client.name client.version)
                (print (. (m.echo client {:list []}) :text))
                (print (. (m.where client {:place " \u00e9" :at {:deep 5}}) :text))
                (print (. (m.where client {:place "plain" :at {:deep 6}}) :text))
                (print (. (m.tool client) :text))
                (print (pcall m.ask client)))
              options)
        """), encoding="utf-8")
        self.assertEqual(self.check(target), [])
        seen.clear()
        self.assertEqual(taro("main.taro").stdout.splitlines(), [
            "new 3", '{"list": []}', '{"at": {"deep": 5}, "place": " \\u00e9"}', '{"at": {"deep": 6}, "place": "plain"}', "{}",
            "false the MCP server asks for more input before it answers tools/call, which is not supported",
        ])
        # The list is read once, when the server first wants a field in a header.
        self.assertEqual([method for _, method, _ in seen], ["server/discover", "tools/call", "tools/call", "tools/list", "tools/list", "tools/list",
                                                             "tools/call", "tools/call", "tools/call", "tools/call"])
        for line, message in [
            ("(m.with-client (fn [c] nil) {:header {}})", "unknown field :header; did you mean :headers?"),
            ('(mcp.with-client {:url "a" :env {}} (fn [c] nil))', "unknown field :env; the fields are :headers :timeout :url"),
            ('(mcp.with-client {:command "a" :arg []} (fn [c] nil))', "unknown field :arg; did you mean :args?"),
            ('(m.with-client (fn [c] (m.echo c {:lst []}) nil))', "unknown field :lst; did you mean :list?"),
        ]:
            with self.subTest(line=line):
                target.write_text(f"(local m (require :./m))\n(local mcp (require :@taro/mcp))\n{line}\n(print m mcp)\n")
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])

    def test_mcp_without_handshake(self):
        # A program that speaks only the protocol of 2026-07-28 refuses the handshake of the older ones.
        (self.directory / "server.py").write_text(textwrap.dedent("""\
            import json, sys
            for line in sys.stdin:
                message = json.loads(line)
                meta = message["params"].get("_meta", {})
                version = meta.get("io.modelcontextprotocol/protocolVersion")
                if version is None or meta["io.modelcontextprotocol/clientCapabilities"] != {}:
                    answer = {"error": {"code": -32602, "message": "no version"}}
                elif message["method"] == "server/discover":
                    answer = {"result": {"supportedVersions": [version] if len(sys.argv) < 2 else ["2027-01-01"]}}
                else:
                    answer = {"result": {"resultType": "complete", "content": [{"type": "text", "text": message["params"]["name"]}]}}
                print(json.dumps({"jsonrpc": "2.0", "id": message["id"], **answer}), flush=True)
        """))
        program = json.dumps(sys.executable)
        (self.directory / "main.taro").write_text(textwrap.dedent(f"""\
            (local mcp (require :@taro/mcp))
            (print (mcp.with-client {{:command {program} :args ["server.py"]}} (fn [client] (. (client.call-tool :one) :text))))
            (print (pcall mcp.with-client {{:command {program} :args ["server.py" "newer"]}} (fn [_] nil)))
        """))
        output = run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout
        self.assertEqual(output.splitlines(), ["one", "false the MCP server refused initialize: no version"])

    def test_mcp_over_older_http(self):
        for events in [False, True]:
            with self.subTest(events=events):
                url, seen = self.mcp_http_server([self.tool("echo")], modern=False, events=events)
                gone, _ = self.mcp_http_server([], modern=False, key="k")
                (self.directory / "main.taro").write_text(textwrap.dedent(f"""\
                    (local mcp (require :@taro/mcp))
                    (fn try [url: string use: any]
                      (print (pcall mcp.with-client {{: url :timeout 3}} use)))
                    (try "{url}"
                      (fn [client]
                        (print client.name (# (client.list-tools)))
                        (print (. (client.call-tool :echo {{:a 1}}) :text))
                        (print (. (client.call-tool :later) :text))
                        (client.call-tool :forget)
                        (print (. (client.call-tool :echo {{:a 2}}) :text))
                        (client.call-tool :sleep)))
                    (try "{gone}" (fn [_] nil))
                    (try "http://127.0.0.1:1/" (fn [_] nil))
                """))
                started = time.monotonic()
                lines = run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout.splitlines()
                shown = url.split("?")[0]
                self.assertEqual(lines[:6], ["old 1", '{"a": 1}', "later", '{"a": 2}', f"false the MCP server {shown} did not answer in 3 seconds",
                                             f'false the MCP server {gone.split("?")[0]} answered 401 Unauthorized: {{"error": "no key"}}'])
                self.assertIn("false cannot reach the MCP server http://127.0.0.1:1/: ", lines[6])
                self.assertLess(time.monotonic() - started, 15)
                self.assertEqual([method or http for http, method, _ in seen], [
                    "server/discover", "initialize", "notifications/initialized", "tools/list", "tools/call", "tools/call", "GET", "tools/call",
                    "tools/call", "server/discover", "initialize", "notifications/initialized", "tools/call", "tools/call", "DELETE",
                ])
                self.assertEqual({headers.get("mcp-protocol-version") for _, _, headers in seen[2:9]}, {"2025-06-18"})

                # An error of the tool's own with the number of a missing header does not call the tool again, and
                # the time that a server asks to wait is part of the time for the answer.
                (self.directory / "main.taro").write_text(textwrap.dedent(f"""\
                    (local mcp (require :@taro/mcp))
                    (mcp.with-client {{:url "{url}" :timeout 0.5}}
                      (fn [client]
                        (print (pcall client.call-tool :own-error))
                        (local started (os.clock))
                        (print (pcall client.call-tool :later {{:wait 4000}}))
                        (print (< (- (os.clock) started) 2))))
                """))
                seen.clear()
                self.assertEqual(run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout.splitlines(), [
                    "false the MCP server refused tools/call: mine",
                    f"false the MCP server {shown} did not answer in 0.5 seconds",
                    "true",
                ])
                self.assertEqual([method or http for http, method, _ in seen][3:], ["tools/call", "tools/call", "DELETE"])

    def api_server(self, answers, links={}):
        # An HTTP server that notes each request and gives the answer for its path: a status, a type and a text.
        # `links` has the link headers for a path with its query.
        seen = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def answer(handler):
                body = handler.rfile.read(int(handler.headers.get("content-length", 0))).decode(errors="surrogateescape")
                # The path alone: a whole address here is for a proxy, and servers in Python answer 404 to it.
                target = handler.path
                seen.append((handler.command, target, handler.headers.get("content-type"), body, handler.headers))
                status, kind, text = answers.get(target.split("?")[0], (200, "application/json; charset=utf-8", "{}"))
                handler.send_response(status)
                handler.send_header("Content-Type", kind)
                for link in links.get(target, []):
                    handler.send_header("Link", link)
                if status == 302:
                    handler.send_header("Location", "https://example.com/")
                if "chunks" not in target:
                    handler.send_header("Content-Length", str(len(text.encode())))
                    handler.end_headers()
                    handler.wfile.write(text.encode())
                    return
                handler.send_header("Transfer-Encoding", "chunked")
                handler.end_headers()
                for at in range(0, len(text), 5):
                    handler.wfile.write(b"5;x=y\r\n" + text[at:at + 5].encode() + b"\r\n")
                    handler.wfile.flush()
                handler.wfile.write(b"0\r\n\r\n")

            do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = answer

            def log_message(self, *args):
                pass

        server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return f"http://127.0.0.1:{server.server_port}", seen

    @staticmethod
    def api_description():
        def ref(name):
            return {"$ref": "#/components/schemas/" + name}

        def answer(schema):
            return {"200": {"description": "", "content": {"application/json": {"schema": schema}}}}

        def body(schema, kind="application/json", required=True):
            return {"required": required, "content": {kind: {"schema": schema}}}

        def param(name, place, schema, **more):
            return {"name": name, "in": place, "schema": schema, **more}

        text, number = {"type": "string"}, {"type": "integer"}
        texts = {"type": "array", "items": text}
        issue = {"type": "object", "required": ["id", "title"], "properties": {
            "id": {"type": "integer", "readOnly": True}, "title": text, "closed": {"type": "string", "nullable": True},
            "state": {"type": "string", "enum": ["open", "shut"]}, "labels": texts, "parent": ref("Issue"), "A": ref("A")}}
        return {
            "openapi": "3.0.3", "info": {"title": "Test\nAPI", "version": "1"}, "servers": [{"url": "https://api.example.com/v1"}],
            "paths": {
                "/v1/issues/{id}": {
                    "parameters": [param("id", "path", number, required=True)],
                    "get": {"tags": ["Issue Tracker"], "operationId": "issue-tracker/get", "summary": 'Gets an "issue".', "responses": answer(ref("Issue")),
                            "externalDocs": {"url": "https://example.com/docs"}},
                    "patch": {"tags": ["Issue Tracker"], "operationId": "issue-tracker/update", "deprecated": True,
                              "requestBody": body({"allOf": [ref("Issue"), {"type": "object", "properties": {"meta": {
                                  "type": "object", "additionalProperties": texts}}}]}),
                              "responses": {"200": answer(ref("Issue"))["200"], "204": {"description": ""}}},
                    "delete": {"tags": ["Issue Tracker"], "operationId": "issue-tracker/delete", "responses": {"204": {"description": ""}}},
                },
                "/v1/issues": {"get": {"tags": ["Issue Tracker"], "operationId": "issue-tracker/list", "responses": answer({"type": "array", "items": ref("Issue")}),
                                       "parameters": [
                    param("state", "query", {"type": "string", "enum": ["open", "all"]}), param("label", "query", texts),
                    param("ids", "query", {"type": "array", "items": number}, explode=False), param("X-Trace", "header", text),
                    param("filter", "query", {"type": "object", "properties": {"a b": text}}, style="deepObject"),
                    param("page", "query", {"type": "object", "properties": {"size": number}}), param("Accept", "header", text)]}},
                "/files/{path}/variables/{name}": {"put": {"requestBody": body({"type": "object", "required": ["name"], "properties": {"name": text, "lines": texts}}),
                                                           "parameters": [param("path", "path", text), param("name", "path", text)], "responses": answer({})}},
                "/files/{id}": {"get": {"operationId": "read_file_files__id__get", "parameters": [param("id", "path", number)], "responses": answer({})}},
                "/files/raw": {"post": {"requestBody": body(text, "text/plain"), "responses": {"200": {"description": "", "content": {"text/plain": {}}}}}},
                "/files/form": {"post": {"requestBody": body({"type": "object", "properties": {"a": text, "list": texts, "deep": {
                    "type": "object", "properties": {"b": number}}}}, "application/x-www-form-urlencoded"), "responses": answer({})}},
                "/files/upload": {"post": {"requestBody": body({"type": "object"}, "multipart/form-data"), "responses": answer({})}},
            },
            "components": {"schemas": {"Issue": issue, "A": {"type": "object", "additionalProperties": True, "properties": {"n": number}}}},
        }

    def test_add_api(self):
        # Typed modules from an OpenAPI description (#216).
        def taro(*args, check=True):
            return run("lune", "run", ROOT / "cli.luau", *args, check=check, cwd=self.directory)

        description = self.api_description()
        (self.directory / "api.json").write_text(json.dumps(description))
        self.assertEqual(taro("add", "api", "lib/test", "api.json").stdout,
                         "lib/test: 2 modules, 8 functions\nleft out: POST /files/upload: a form without named fields\n")
        module = self.directory / "lib/test/issue-tracker.taro"
        text = module.read_text()
        for part in [
            "; Written by `taro add api` from Test API 1. To update it, run\n; taro add api lib/test\n; Source: api.json\n"
            "; Servers: https://api.example.com/v1\n",
            "(export-type A2 {:n number?\n                 [string] any})",
            "(export-type Issue {:id number\n                    :title string\n                    :A A2?\n                    :closed string?\n"
            "                    :labels (| [string] nil)\n                    :parent Issue?\n                    :state (| :open :shut nil)})",
            '  "Gets an \\"issue\\".\nhttps://example.com/docs"\n',
            "(export-type UpdateArgs {:id number\n                         :title string\n",
            "-> (& (| Issue nil) (of s.Exact UpdateArgs A unknown))", ' :arrays [:labels "meta/*" "parent/labels" "parent/parent/labels"]',
            '  "Deprecated."\n', "-> (& nil (of s.Exact DeleteArgs A unknown))",
        ]:
            self.assertIn(part, text)
        self.assertIn("(fn M.read_file<A>", (self.directory / "lib/test/files.taro").read_text())
        self.assertEqual(taro("fmt", "--check", "lib/test").stdout, "")

        url, seen = self.api_server({
            "/v1/issues/1": (200, "application/json", '{"id": 1, "title": "a", "closed": null}'),
            "/v1/issues/2": (404, "application/json", '{"message": "No such issue"}'),
            "/v1/issues/3": (500, "text/html", "  <p>down</p>\n"),
            "/v1/issues/4": (204, "text/plain", ""),
            "/v1/issues": (200, "application/json", '[{"id": 7, "title": "b"}]'),
            "/files/raw": (200, "text/plain", "stored"),
        })
        target = self.directory / "main.taro"
        target.write_text(textwrap.dedent(f"""\
            (local api (require :@taro/api))
            (local files (require :./lib/test/files))
            (local issues (require :./lib/test/issue-tracker))
            (local site (api.client {{:url "{url}/" :headers {{:Authorization "Bearer x"}}}}))
            (fn title [issue: issues.Issue] -> string issue.title)
            (print (title (issues.get site {{:id 1}})))
            (print (. (issues.list site) 1 :id))
            (issues.list site {{:state :all :label ["a" "b&c"] :ids [1 2] :X-Trace "t" :filter {{"a b" "c"}} :page {{:size 2}}}})
            (issues.update site {{:id 5 :title "é" :labels [] :meta {{:k []}} :A {{}}}})
            (print (issues.delete site {{:id 4}}))
            (print (files.put-files-by-path-variables-by-name site {{:path "a/b.txt" :name "n" :body {{:name "m" :lines []}}}}))
            (print (files.post-files-raw site {{:body "text"}}))
            (files.post-files-form site {{:a "x y" :list ["1" "2"] :deep {{:b 3}}}})
            (print (pcall (fn [] (issues.get site {{:id 2}}))))
            (print (pcall (fn [] (issues.get site {{:id 3}}))))
            (print (pcall (fn [] (issues.get site (:: {{}} any)))))
            (print (string.match (tostring (select 2 (pcall (fn [] (issues.get (api.client {{:url "http://127.0.0.1:1"}}) {{:id 1}}))))) "^.-issue.tracker.get: "))
        """))
        self.assertEqual(self.check(target), [])
        self.assertEqual(taro("main.taro").stdout.splitlines(), [
            "a", "7", "nil", "{ }", "stored",
            "false main.taro:14:22: issue-tracker.get: 404 Not Found: No such issue",
            "false main.taro:15:22: issue-tracker.get: 500 Internal Server Error: <p>down</p>",
            "false main.taro:16:22: issue-tracker.get: missing id",
            "main.taro:17:56: issue-tracker.get: ",
        ])
        self.assertEqual([(method, path, kind, json.loads(body) if kind == "application/json" else body) for method, path, kind, body, _ in seen], [
            ("GET", "/v1/issues/1", None, ""),
            ("GET", "/v1/issues", None, ""),
            ("GET", "/v1/issues?state=all&label=a&label=b%26c&ids=1%2C2&filter%5Ba%20b%5D=c&size=2", None, ""),
            ("PATCH", "/v1/issues/5", "application/json", {"title": "é", "labels": [], "meta": {"k": []}, "A": {}}),
            ("DELETE", "/v1/issues/4", None, ""),
            ("PUT", "/files/a%2Fb.txt/variables/n", "application/json", {"name": "m", "lines": []}),
            ("POST", "/files/raw", "text/plain", "text"),
            ("POST", "/files/form", "application/x-www-form-urlencoded", "a=x%20y&deep%5Bb%5D=3&list=1&list=2"),
            ("GET", "/v1/issues/2", None, ""), ("GET", "/v1/issues/3", None, ""),
        ])
        self.assertEqual((seen[2][4]["x-trace"], seen[2][4]["authorization"]), ("t", "Bearer x"))

        for call, message in [
            ("(issues.list site {:state :shut})", "field :state is (| :open :all nil), got :shut"),
            ("(issues.list site {:stat :open})", "unknown field :stat; did you mean :state?"),
            ("(issues.get site {})", "missing field :id, number"),
            ('(issues.update site {:id 1 :title "a" :labels [1]})', "field :labels is string, got number"),
            ('(print (. (issues.get site {:id 1}) :titel))', "titel"),
            ('(api.client {:url "a" :header {}})', "unknown field :header; did you mean :headers?"),
        ]:
            with self.subTest(call=call):
                target.write_text("(local api (require :@taro/api))\n(local issues (require :./lib/test/issue-tracker))\n"
                                  f'(local site (api.client {{:url ""}}))\n{call}\n(print site)\n')
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])
        target.unlink()

        # Without a description, it reads the same one and shows what changed.
        self.assertEqual(taro("add", "api", "lib/test").stdout.splitlines()[0], "lib/test: 2 modules, 8 functions, no changes")
        description["components"]["schemas"]["Issue"]["properties"]["votes"] = {"type": "integer"}
        del description["paths"]["/files/form"], description["paths"]["/files/raw"], description["paths"]["/files/{path}/variables/{name}"], description["paths"]["/files/{id}"]
        description["paths"]["/people"] = {"get": {"responses": {}}}
        (self.directory / "api.json").write_text(json.dumps(description))
        lines = taro("add", "api", "lib/test").stdout.splitlines()
        self.assertEqual(lines[0], "lib/test: 2 modules, 5 functions, 0 new, 0 gone, 2 changed")
        for line in ["new: lib/test/people.taro", "changed: type Issue", "changed: update", "not in the description any more: lib/test/files.taro"]:
            self.assertIn(line, lines)
        self.assertTrue((self.directory / "lib/test/files.taro").exists())

    def test_add_api_sources(self):
        def taro(*args, check=True):
            return run("lune", "run", ROOT / "cli.luau", *args, check=check, cwd=self.directory)

        yaml = textwrap.dedent("""\
            openapi: 3.1.0
            info: {title: Yaml, version: 1.0.0}
            paths:
              /pets:
                get:
                  operationId: listPets
                  responses:
                    '200':
                      description: ok
                      content:
                        application/json:
                          schema: {type: [array, 'null'], items: {type: string, enum: ["1", 'true', '', a]}}
        """)
        url, _ = self.api_server({"/api.yaml": (200, "text/yaml", yaml), "/gone": (404, "text/plain", "")})
        self.assertEqual(taro("add", "api", "a", url + "/api.yaml").stdout, "a: 1 module, 1 function\n")
        text = (self.directory / "a/pets.taro").read_text()
        self.assertIn('(fn M.listPets [client: api.Client] -> (| [(| "1" :true "" :a)] nil)', text)
        self.assertNotIn("@taro/schema", text)
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "check", "a", cwd=self.directory).stderr, "")
        self.assertEqual(taro("add", "api", "a").stdout, "a: 1 module, 1 function, no changes\n")
        (self.directory / "old.json").write_text('{"swagger": "2.0", "paths": {}}')
        (self.directory / "none.json").write_text('{"openapi": "3.0.0", "paths": {}}')
        (self.directory / "bad.json").write_text("{")
        (self.directory / "good.yaml").write_text(yaml)
        (self.directory / "mine").mkdir()
        (self.directory / "mine/pets.taro").write_text("(local x 1)\n")
        for args, message in [
            (["b"], "give the OpenAPI description, a file or its address, after the directory"),
            (["b", "no.json"], "cannot read no.json"),
            (["b", url + "/gone"], f"cannot get {url}/gone: 404 Not Found"),
            (["b", "bad.json"], "bad.json is not JSON or YAML"),
            (["b", "old.json"], "old.json is a Swagger 2 description; convert it to OpenAPI 3 first"),
            (["b", "none.json"], "none.json has no endpoints"),
            (["old.json", "good.yaml"], "old.json is a file; name a directory"),
            (["mine", "good.yaml"], "mine/pets.taro was not written by taro add api; name another directory"),
        ]:
            with self.subTest(args=args):
                result = taro("add", "api", *args, check=False)
                self.assertEqual((result.returncode, result.stderr), (1, f"taro add api: {message}\n"))
        self.assertEqual((self.directory / "mine/pets.taro").read_text(), "(local x 1)\n")

    def test_api_bodies(self):
        # Bodies that can be left out, the declared type of a JSON body, and empty tables in a choice of schemas.
        def record(properties, *required):
            return {"type": "object", "properties": properties, "required": list(required)}

        def operation(name, schema, required=True, kind="application/json"):
            return {"operationId": name, "requestBody": {"required": required, "content": {kind: {"schema": schema}}}, "responses": {}}

        text, texts, words = {"type": "string"}, {"type": "array", "items": {"type": "string"}}, {"type": "object", "additionalProperties": {"type": "string"}}
        listed = record({"kind": {"enum": ["list"]}, "items": texts}, "kind", "items")
        mapped = record({"kind": {"enum": ["map"]}, "items": words}, "kind", "items")
        node = record({"data": {"oneOf": [{"$ref": "#/components/schemas/Listed"}, mapped]}, "kids": {"type": "array", "items": {"$ref": "#/components/schemas/Node"}}}, "data")
        description = {"openapi": "3.1.0", "info": {"title": "Jobs", "version": "1"}, "components": {"schemas": {"Listed": listed, "Node": node}}, "paths": {
            "/jobs": {"post": operation("start", record({"name": text}, "name"), required=False),
                      "put": operation("tune", record({"level": text}), required=False),
                      "patch": operation("merge", record({"name": text}), kind="application/merge-patch+json")},
            "/jobs/data": {"post": operation("send", record({"data": {"oneOf": [listed, mapped]}, "tags": texts}, "data"))},
            "/jobs/all": {"post": operation("send-all", {"type": "array", "items": {"anyOf": [mapped, listed]}})},
            "/jobs/one": {"post": operation("send-one", {"oneOf": [texts, words]})},
            "/jobs/nodes": {"post": operation("send-node", {"$ref": "#/components/schemas/Node"})},
            "/jobs/values": {"post": operation("send-value", record({"value": {"anyOf": [
                record({"of": {"type": "number"}, "items": words}, "of", "items"), record({"of": text, "items": texts}, "of", "items")]}}, "value"))},
        }}
        (self.directory / "jobs.json").write_text(json.dumps(description))
        run("lune", "run", ROOT / "cli.luau", "add", "api", "out", "jobs.json", cwd=self.directory)
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "fmt", "--check", "out", cwd=self.directory).stdout, "")
        url, seen = self.api_server({})
        calls = [
            ("(jobs.start client)", None, ""),
            ('(jobs.start client {:body {:name "a"}})', "application/json", {"name": "a"}),
            ("(jobs.tune client)", None, ""),
            ("(jobs.tune client {})", None, ""),
            ('(jobs.tune client {:level "b"})', "application/json", {"level": "b"}),
            ("(jobs.merge client)", "application/merge-patch+json", {}),
            ('(jobs.merge client {:name "n"})', "application/merge-patch+json", {"name": "n"}),
            ("(jobs.send client {:data {:kind :list :items []} :tags []})", "application/json", {"data": {"kind": "list", "items": []}, "tags": []}),
            ("(jobs.send client {:data {:kind :map :items {}}})", "application/json", {"data": {"kind": "map", "items": {}}}),
            ("(jobs.send-all client {:body [{:kind :list :items []} {:kind :map :items {}}]})", "application/json",
             [{"kind": "list", "items": []}, {"kind": "map", "items": {}}]),
            ('(jobs.send-one client {:body ["a"]})', "application/json", ["a"]),
            ("(jobs.send-node client {:data {:kind :map :items {}} :kids [{:data {:kind :list :items []} :kids []}]})", "application/json",
             {"data": {"kind": "map", "items": {}}, "kids": [{"data": {"kind": "list", "items": []}, "kids": []}]}),
            ('(jobs.send-value client {:value {:of "a" :items []}})', "application/json", {"value": {"of": "a", "items": []}}),
            ("(jobs.send-value client {:value {:of 1 :items {}}})", "application/json", {"value": {"of": 1, "items": {}}}),
        ]
        target = self.directory / "main.taro"
        head = f'(local api (require :@taro/api))\n(local jobs (require :./out/jobs))\n(local client (api.client {{:url "{url}"}}))\n'
        target.write_text(head + "\n".join(call for call, _, _ in calls))
        self.assertEqual(self.check(target), [])
        run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory)
        for (call, kind, body), (_, _, given, sent, _) in zip(calls, seen, strict=True):
            with self.subTest(call=call):
                self.assertEqual((given, json.loads(sent) if sent else sent), (kind, body))
        # The place can be further down, and the choices in either order.
        def deep(kind, of):
            return record({"kind": {"enum": [kind]}, "items": record({"values": of}, "values")}, "kind", "items")

        def rows(kind, of):
            return record({"kind": {"enum": [kind]}, "items": {"type": "array", "items": record({"cells": of}, "cells")}}, "kind", "items")

        operations = {}
        for shape in [deep, rows]:
            for name, options in [("list-first", [shape("list", texts), shape("map", words)]), ("map-first", [shape("map", words), shape("list", texts)])]:
                operations[f"/nested/{shape.__name__}/{name}"] = {"post": operation(f"{shape.__name__}-{name}", record({"data": {"oneOf": options}}, "data"))}
        (self.directory / "deep.json").write_text(json.dumps({"openapi": "3.1.0", "info": {}, "paths": operations}))
        run("lune", "run", ROOT / "cli.luau", "add", "api", "out", "deep.json", cwd=self.directory)
        head += "(local nested (require :./out/nested))\n"
        calls, wrong = [], []
        for order in ["list-first", "map-first"]:
            for kind, value in [("list", "[]"), ("map", "{}")]:
                calls.append((f"(nested.deep-{order} client {{:data {{:kind :{kind} :items {{:values {value}}}}}}})", {"kind": kind, "items": {"values": json.loads(value)}}))
                calls.append((f"(nested.rows-{order} client {{:data {{:kind :{kind} :items [{{:cells {value}}}]}}}})", {"kind": kind, "items": [{"cells": json.loads(value)}]}))
            for value in ['["x"]', "[42]"]:
                wrong.append((f"(nested.deep-{order} client {{:data {{:kind :map :items {{:values {value}}}}}}})", "field :data :items :values is a table, got ["))
                wrong.append((f"(nested.rows-{order} client {{:data {{:kind :map :items [{{:cells {value}}}]}}}})", "field :data :items :cells is a table, got ["))
        target.write_text(head + "\n".join(call for call, _ in calls))
        self.assertEqual(self.check(target), [])
        seen.clear()
        run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory)
        self.assertEqual([json.loads(sent)["data"] for _, _, _, sent, _ in seen], [body for _, body in calls])

        for call, message in [
            *wrong,
            ("(jobs.start client {:body {}})", "missing field :body :name, string"),
            ("(jobs.send client {:data {:kind :lst :items []}})", "field :data is"),
            ('(jobs.send client {:data {:kind :map :items ["x"]}})', "field :data :items is a table, got [string]"),
            ("(jobs.send client {:data {:kind :map :items [42]}})", "field :data :items is a table, got [number]"),
            ('(jobs.send client {:data {:kind :list :items {:a "x"}}})', "field :data :items"),
            ("(jobs.send client {:data {:kind :list :items [42]}})", "field :data :items is string, got number"),
            ('(jobs.send-all client {:body [{:kind :map :items ["x"]}]})', "field :body :items is a table, got [string]"),
        ]:
            with self.subTest(call=call):
                target.write_text(head + call)
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])

    def test_api_uploads(self):
        # Forms with files, files as bodies, and an endpoint on a server of its own.
        text, binary = {"type": "string"}, {"type": "string", "format": "binary"}

        def upload(name, content, **more):
            return {"post": {"tags": ["up"], "operationId": name, "requestBody": {"required": True, "content": content}, "responses": {}, **more}}

        def form(properties, *required, **more):
            return {"multipart/form-data": {"schema": {"type": "object", "properties": properties, "required": list(required)}, **more}}

        url, seen = self.api_server({})
        description = {
            "openapi": "3.1.0", "info": {"title": "Up", "version": "1"}, "servers": [{"url": "https://api.example.com"}],
            "components": {"schemas": {"Upload": {"type": "string", "contentMediaType": "application/octet-stream"}}},
            "paths": {
                "/form": upload("form", form(
                    {"file": binary, "more": {"type": "array", "items": {"$ref": "#/components/schemas/Upload"}}, "logo": {"anyOf": [binary, {"type": "null"}]},
                     "raw": {}, "docs": {"type": "array", "items": binary}, "note": text, "tags": {"type": "array", "items": text}, "meta": {"type": "object", "properties": {"n": {"type": "integer"}}},
                     "rows": {"type": "array", "items": {"type": "integer"}}, "encoded": {"type": "string", "contentMediaType": "image/png", "contentEncoding": "base64"}},
                    "file", encoding={"raw": {"contentType": "image/png"}, "logo": {"contentType": "image/png, image/jpeg"}, "rows": {"contentType": "application/json"},
                                              "docs": {"contentType": "application/json"}})),
                "/plain": upload("plain", form({"a": text})),
                "/both": upload("both", {**form({"a": text}), "application/x-www-form-urlencoded": {"schema": {"type": "object", "properties": {"a": text}}}}),
                "/bytes": upload("bytes", {"application/octet-stream": {"schema": binary}}),
                "/csv": upload("csv", {"text/csv": {"schema": binary}}),
                "/any": upload("any", {"*/*": {"schema": binary}}),
                "/elsewhere": upload("elsewhere", {"text/plain": {"schema": text}}, servers=[{"url": url + "/other/"}]),
            },
        }
        (self.directory / "up.json").write_text(json.dumps(description))
        added = run("lune", "run", ROOT / "cli.luau", "add", "api", "out", "up.json", cwd=self.directory)
        self.assertEqual(added.stdout, "out: 1 module, 7 functions\n")
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "fmt", "--check", "out", cwd=self.directory).stdout, "")
        data = bytes(range(256)) + b"\r\n--taro"
        (self.directory / "a b.PNG").write_bytes(data)
        head = f'(local api (require :@taro/api))\n(local up (require :./out/up))\n(local client (api.client {{:url "{url}"}}))\n'
        target = self.directory / "main.taro"
        target.write_text(head + textwrap.dedent("""\
            (local logo (api.file "a b.PNG"))
            (print logo.name logo.type (# logo.content) (. (api.file "up.json") :type))
            (up.form client {:file logo :more [{:name "x\\"" :content "1"} {:name "y.txt" :content "2" :type "text/plain"}]
                             :raw logo :note "é" :tags ["p" "q"] :meta {:n 1} :rows [1 2] :encoded "aGk="
                             :docs [{:name "a.json" :content "1"} {:name "b.json" :content "[2]" :type "application/x-b"}]})
            (up.form client {:file {:name "n" :content ""} :tags [] :rows [] :docs [] :logo nil})
            (up.plain client {:a "b"})
            (up.both client {:a "b"})
            (up.bytes client {:body logo})
            (up.bytes client {:body "raw"})
            (up.csv client {:body {:name "a.csv" :content "a,b"}})
            (up.csv client {:body "c,d"})
            (up.any client {:body {:name "z" :content "zz"}})
            (print (pcall (fn [] (up.plain client (:: {:a {:name "n"}} any)))))
            (print (pcall (fn [] (up.form client {:file {:name "n" :content "" :type "a\\r\\nb: c"}}))))
            (up.elsewhere (api.client {:url "https://api.example.com" :headers {:x-trace "t"}}) {:body "here"})
            (up.elsewhere client {:body "there"})
        """))
        self.assertEqual(self.check(target), [])
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout.splitlines(), [
            f'a b.PNG image/png {len(data)} application/json', "true { }",
            "false main.taro:18:22: up.form: a media type has a line break",
        ])

        def parts(kind, body):
            message = email.message_from_bytes(b"content-type: " + kind.encode() + b"\r\n\r\n" + body.encode(errors="surrogateescape"))
            return [(part.get_param("name", header="content-disposition"), part.get_filename(), part["content-type"], part.get_payload(decode=True))
                    for part in message.get_payload()]

        name = "a b.PNG"
        self.assertEqual(parts(seen[0][2], seen[0][3]), [
            ("docs", "a.json", "application/json", b"1"), ("docs", "b.json", "application/x-b", b"[2]"), ("encoded", None, None, b"aGk="), ("file", name, "image/png", data), ("meta", None, "application/json", b'{"n":1}'),
            ("more", "x%22", "application/octet-stream", b"1"), ("more", "y.txt", "text/plain", b"2"), ("note", None, None, "é".encode()),
            ("raw", name, "image/png", data), ("rows", None, "application/json", b"[1,2]"), ("tags", None, None, b"p"), ("tags", None, None, b"q"),
        ])
        self.assertEqual(parts(seen[1][2], seen[1][3]), [("file", "n", "application/octet-stream", b""), ("rows", None, "application/json", b"[]")])
        self.assertEqual(parts(seen[2][2], seen[2][3]), [("a", None, None, b"b")])
        self.assertEqual([(path, kind, body) for _, path, kind, body, _ in seen[3:9]], [
            ("/both", "application/x-www-form-urlencoded", "a=b"), ("/bytes", "image/png", data.decode(errors="surrogateescape")),
            ("/bytes", "application/octet-stream", "raw"), ("/csv", "text/csv", "a,b"), ("/csv", "text/csv", "c,d"), ("/any", "application/octet-stream", "zz"),
        ])
        self.assertEqual([(path, body, headers.get("x-trace")) for _, path, _, body, headers in seen[10:]], [("/other/elsewhere", "here", "t"), ("/elsewhere", "there", None)])

        for call, message in [
            ('(up.form client {:file "a.png"})', "field :file is"),
            ('(up.form client {:file {:name "a"}})', "field :file"),
            ("(up.form client {})", "missing field :file"),
            ("(up.bytes client {:body 1})", "field :body is"),
            ("(up.csv client {:body 1})", "field :body is"),
        ]:
            with self.subTest(call=call):
                target.write_text(head + call)
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])

    def test_api_pages(self):
        def listed(schema):
            return {"200": {"description": "", "content": {"application/json": {"schema": schema}}}}

        items = {"type": "array", "items": {"type": "object", "required": ["id"], "properties": {"id": {"type": "integer"}}}}
        query = [{"name": "q", "in": "query", "schema": {"type": "string"}}]
        (self.directory / "list.json").write_text(json.dumps({"openapi": "3.1.0", "info": {}, "paths": {
            "/things": {"get": {"operationId": "list", "parameters": query, "responses": listed(items)}},
            "/things/wrapped": {"get": {"operationId": "wrapped", "responses": listed({"type": "object", "required": ["rows"], "properties": {"rows": items}})}},
        }}))
        run("lune", "run", ROOT / "cli.luau", "add", "api", "out", "list.json", cwd=self.directory)
        links = {}
        url, seen = self.api_server({
            "/api/things": (200, "application/json", '[{"id": 1}, {"id": 2}]'), "/api/things/wrapped": (200, "application/json", '{"rows": [{"id": 3}]}'),
            "/last": (200, "application/json", "[]"),
            **{path: (200, "application/json", '[{"id": 1}, {"id": 2}]') for path in ["/two", "/right/", "/right/second"]},
        }, links)
        links.update({
            "/api/things?q=a": [f'<{url}/x?a=1,2>; rel="prev"', f'<{url}/api/things?page=2>; title="b"; REL="last next"'],
            "/api/things?page=2": ["<?page=3>; rel=next"], "/api/things?page=3": ['</last>; rel="next"'],
            "/api/things?q=far": ['<https://example.com/things>; rel="next"'], "/api/things?q=same": ['<?q=same>; rel="next"'],
            "/api/things?q=round": ['</two>; rel="next"'], "/two": ['</api/things?q=round>; rel="next"'],
            "/api/things?q=text": [r'</wrong>; title="\"tag\"; rel=next, </wrong>; \\"; rel="prev" x, </wrong>; title="\\"; rel="", <../right/./a/..?b=../c#d>; rel="next"; rel="prev"'],
            "/right/?b=../c": ['<second?page=2>; rel="next"'],
            "/api/things?q=odd": ['<//example.com/things>; rel="next"'], "/api/things/wrapped": ['<?page=2>; rel="nextish"'],
        })
        head = f'(local api (require :@taro/api))\n(local things (require :./out/things))\n(local client (api.client {{:url "{url}/api" :headers {{:x-key "k"}}}}))\n'
        target = self.directory / "main.taro"
        target.write_text(head + textwrap.dedent("""\
            (fn ids [items: [{:id number}]] -> string (table.concat (icollect [_ item (ipairs items)] (tostring item.id)) " "))
            (print (ids (api.all client #(things.list $ {:q "a"}))))
            (print (ids (api.all client #(things.list $ {:q "a"}) {:limit 3})))
            (print (ids (api.all client #(things.list $ {:q "a"}) {:limit 2})))
            (print (ids (api.all client #(things.list $ {:q "a"}) {:limit 0})))
            (print (ids (api.all client #(. (things.wrapped $) :rows))))
            (each [_ q (ipairs [:far :same :odd])]
              (print (pcall (fn [] (api.all client #(things.list $ {: q}))))))
            (print (# (api.all client #(things.list $ {:q "round"}) {:limit 4})))
            (print (pcall (fn [] (api.all client #(things.list $ {:q "round"})))))
            (print (# (api.all client #(things.list $ {:q "text"}))))
            (print (pcall (fn [] (api.all client (fn [_] (things.list client))))))
            (print (# (things.list client {:q "a"})))
        """))
        self.assertEqual(self.check(target), [])
        self.assertEqual(run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout.splitlines(), [
            "1 2 1 2 1 2", "1 2 1", "1 2", "", "3",
            "false main.taro:11:41: things.list: the next page is at another address, https://example.com/things",
            "false main.taro:11:41: things.list: the next page is one that came before, " + url + "/api/things?q=same",
            "false main.taro:11:41: things.list: the next page is at another address, http://example.com/things",
            "4", "false main.taro:13:39: things.list: the next page is one that came before, " + url + "/api/things?q=round", "6",
            "false main.taro:15:22: api.all: the function has to make one request with the client that it gets", "2",
        ])
        self.assertEqual([path for _, path, *_ in seen], [
            "/api/things?q=a", "/api/things?page=2", "/api/things?page=3", "/last", "/api/things?q=a", "/api/things?page=2", "/api/things?q=a",
            "/api/things/wrapped", "/api/things?q=far", "/api/things?q=same", "/api/things?q=odd",
            "/api/things?q=round", "/two", "/api/things?q=round", "/two", "/api/things?q=text", "/right/?b=../c", "/right/second?page=2", "/api/things", "/api/things?q=a",
        ])
        self.assertEqual({headers["x-key"] for *_, headers in seen}, {"k"})

        for call, message in [
            ("(print (. (api.all client #(things.list $)) 1 :idd))", "Key 'idd' not found"),
            ("(api.all client #(things.wrapped $))", "Expected this to be '{T}'"),
        ]:
            with self.subTest(call=call):
                target.write_text(head + call)
                found = self.check(target)
                self.assertEqual(len(found), 1, found)
                self.assertIn(message, found[0])

    def test_http_answers(self):
        # Requests without TLS go over a socket.
        url, seen = self.api_server({
            "/chunks": (200, "text/plain", "0\r\n\r\n" * 4), "/long": (200, "text/plain", "é" * 200000),
            "/moved": (302, "text/plain", ""), "/none": (204, "text/plain", ""),
        })
        closed = http.server.HTTPServer(("127.0.0.1", 0), http.server.BaseHTTPRequestHandler)
        port = closed.server_port
        closed.server_close()
        cut = socket.create_server(("127.0.0.1", 0))
        self.addCleanup(cut.close)

        def end_early():
            for text in [b"", b"HTTP/1.1 200 OK\r\nContent-Length: 9\r\n\r\nabc", b"HTTP/1.1 100 Continue\r\n\r\nHTTP/1.0 200 OK\r\nA: b\r\n\r\nall"]:
                connection = cut.accept()[0]
                connection.recv(4096)
                connection.sendall(text)
                connection.close()

        threading.Thread(target=end_early, daemon=True).start()
        source = f"""
            (local http (require :@taro/http))
            (fn get [url: string]
              (local (ok answer: any) (pcall http.request (:: {{: url :method "GET" :headers {{:x-a "b"}}}} any)))
              (if ok (print answer.status answer.ok answer.message (# answer.body)) (print (. (string.split (tostring answer) "\\n") 1))))
            (get "{url}/chunks?a=b#c")
            (get "{url}/long")
            (get "{url}/moved")
            (get "{url}/none")
            (get "{url}")
            (get "http://127.0.0.1:{port}/")
            (for [_ 1 3] (get "http://127.0.0.1:{cut.getsockname()[1]}/"))
            (print (pcall http.request (:: {{:url "{url}" :method "GET" :headers {{:a "b\r\nc: d"}}}} any)))
        """
        target = self.directory / "main.taro"
        target.write_text(source)
        self.assertEqual(self.check(target), [])
        lines = run("lune", "run", ROOT / "cli.luau", "main.taro", cwd=self.directory).stdout.splitlines()
        self.assertEqual(lines[:5], ["200 true OK 20", "200 true OK 400000", "302 false Found to https://example.com/ 0", "204 true No Content 0", "200 true OK 2"])
        self.assertIn("refused", lines[5])
        self.assertEqual(lines[6:], ["the connection ended before the answer did"] * 2 + ["200 true OK 3", "false the header a has a line break"])
        self.assertEqual([path for _, path, *_ in seen], ["/chunks?a=b", "/long", "/moved", "/none", "/"])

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

    def test_generated_programs(self):
        # Small random programs with types have no type error (#268).
        output = run("luau", "tests/programs/run.luau", "-a", "print", "1", "400").stdout
        programs = dict(part.split("\n", 1) for part in output.split("; seed ")[1:])
        for seed, text in programs.items():
            (self.directory / f"seed-{seed}.taro").write_text(text)
        result = run("lune", "run", "cli.luau", "check", self.directory, check=False)
        errors = [line for line in (result.stdout + result.stderr).splitlines() if "Error" in line]
        failed = re.search(r"seed-(\d+)\.taro", "\n".join(errors))
        self.assertEqual(result.returncode, 0, "\n".join(errors[:5] + [programs[failed[1]] if failed else ""]))

    def test_generated_programs_report_an_error_while_checking_lines(self):
        # The smallest program has to fail with the error of the first one, not with another.
        for folder in ["src", "tests/programs"]:
            shutil.copytree(ROOT / folder, self.directory / folder)
        runner = self.directory / "tests/programs/run.luau"
        text = runner.read_text()
        fault = "if number then error('probe') end "
        line = "ran[number] = debug.info"
        self.assertIn(line, text)
        runner.write_text(text.replace(line, fault + line))
        # A relative path, since on Windows luau does not resolve a require from an absolute one.
        result = run("luau", "tests/programs/run.luau", "-a", "1", "1", check=False, cwd=self.directory)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertRegex(result.stdout, r"seed 1, error while checking lines\n[^\n]*: probe\n", result.stderr)
        self.assertRegex(result.stdout, r"\(t \d+")


if __name__ == "__main__":
    unittest.main()
