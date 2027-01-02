local taro = require("../src/taro")

local function evaluate(source)
	local chunk, err = loadstring(taro.compile(source, "case.taro"))
	assert(chunk, err)
	return chunk()
end

local function check(source, expected)
	local value = evaluate(source)
	assert(value == expected, ("%s: expected %s, got %s"):format(source, tostring(expected), tostring(value)))
end

-- Checks the errors of a source that does not compile, with positions but without the file's name.
local function reports(source, expected, options)
	local ok, err = pcall(taro.compile, source, "case.taro", options)
	assert(not ok, source .. ": compiled")
	local text = tostring(err):gsub("^case%.taro:", ""):gsub("\ncase%.taro:", "\n")
	assert(text == table.concat(expected, "\n"), ("%s: expected\n%s\ngot\n%s"):format(source, table.concat(expected, "\n"), text))
end

-- Checks a source with one mistake, which gives one error.
local function rejects(source, message)
	local ok, err = pcall(taro.compile, source, "case.taro")
	assert(not ok and tostring(err):find(message, 1, true), tostring(err))
	local _, more = tostring(err):gsub("\ncase%.taro:%d+:%d+: ", "")
	assert(more == 0, source .. ": more than one error\n" .. tostring(err))
end

check("(fn fact [n: number] (if (< n 2) 1 (* n (fact (- n 1))))) (fact 5)", 120)
check("(let [fact 9 f (fn fact [n] (if (< n 2) 1 (* n (fact (- n 1)))))] (+ fact (f 4)))", 33)
check("(local x 10) (local f (let [x (+ x 1) y (* x 2)] (fn [] (+ x y)))) (+ (f) x)", 43)
check("(if 0 false (error \"eager else\"))", false)
check("(if false 3)", nil)
check("(let [t []] (+ 1 (do 99 (table.insert t 4) (. t 1))))", 5)
check("(let [my-value 2 my_value 3] (- my-value my_value))", -1)
check("(. {:end [9 8]} :end 2)", 8)
check("(-> 2 (+ 3) (* 4))", 20)
check("(and false (error \"eager and\"))", false)
check("(or true (error \"eager or\"))", true)
check("(let [t []] (table.insert t 1) ((fn [x] (table.insert t x)) 2) (# t))", 2)
check("(+ -2.5e1 +.5 30)", 5.5)
check([[(.. "a\"b" "\n" "c\\d")]], 'a"b\nc\\d')
check("; empty program", nil)
check([[(let [s "a\nb"] ((fn [] s)))]], "a\nb")
check('(let [s "' .. string.char(0) .. '23"] s)', string.char(0) .. "23")
check("(^ -2 2)", 4)
-- The last argument of a call and the last item of an array keep every value of a call.
check("(# [(string.find :taro :ar)])", 2)
check("(# [(string.find :taro :ar) 0])", 2)
check("(# [(pick-values 1 (string.find :taro :ar))])", 1)
check("(math.max (table.unpack [3 9 4]))", 9)
check("(math.max (table.unpack [3 9 4]) 5)", 5)
check("(select :# 0 (values 1 2 3))", 4)
check("(select :# (-> [1 2] (table.unpack)))", 2)
check("(let [s :abc] (select :# (s:byte 1 -1)))", 3)
check("(let [s :abc] (select :# (: s :byte 1 (values 2 3))))", 2)
check("(let [k :byte s :abc] (select :# (: s k 1 -1)))", 3)
check("(select :# (do 1) (table.unpack [1 2]))", 3)
check("(let [t {:a (table.unpack [1 2])}] t.a)", 1)
check('(string.format "%d-%d" (table.unpack [1 2]))', "1-2")
check("(macro m [...] (local out [(sym :+)]) (each [_ x (ipairs [...])] (table.insert out x)) (list (table.unpack out))) (m 1 2 3)", 6)
rejects("(print 1)\n[x)", "case.taro:2:3: unexpected )")
rejects("(let [x] x)", "case.taro:1:1: let expects")
rejects("12no", "case.taro:1:1: invalid number")
rejects("(fn [x x] x)", "duplicate parameter")
rejects("{:a}", "map expects")
rejects('"unfinished', "unterminated string")
rejects("(fn [x: typeof] x)", "expected a Luau type name")
rejects("(let [if 1] if)", "cannot bind reserved form if")
assert(taro.compile("1"):match("^%-%-!strict\n"))
assert(taro.compile("(native) 1"):match("^%-%-!strict\n%-%-!native\n"))
assert(taro.compile("1", nil, {native = true}):match("^%-%-!strict\n%-%-!native\n"))
check("((fn @native [x: number] -> number (* x x)) 4)", 16)
check("(fn identity<T> [x: T] -> T x) (identity 7)", 7)
check("(local f: (-> [number] number) (fn @native sq [x: number] -> number (* x x))) (f 3)", 9)
check("(type-alias Box<T> {:value T}) (let [b: (of Box number) {:value 3}] (:: b.value number))", 3)
rejects("(fn f [x: []] x)", "array type expects")
rejects("(local x: (| number) 1)", "two or more member types")
rejects("(fn f [x] ->)", "expected a return type")
rejects("(native true)", "(native) takes no arguments")
rejects("(local x 1) (native)", "must be the first form")
-- Mutation and loops
check("(var x 1) (set x (+ x 1)) x", 2)
check("(var n 0) (for [i 1 10] (set n (+ n i))) n", 55)
check("(var n 0) (for [i 10 1 -3] (set n (+ n i))) n", 22)
check("(var n 0) (while (< n 5) (set n (+ n 1))) n", 5)
check("(var n 0) (each [_ x [1 2 3]] (set n (+ n x))) n", 6)
check("(var n 0) (each [k v (pairs {:a 1 :b 2})] (set n (+ n v))) n", 3)
check("(var s \"\") (each [i x (ipairs [:a :b])] (set s (.. s i x))) s", "1a2b")
check("(local t {:a {:b 1}}) (set t.a.b 5) t.a.b", 5)
check("(local t [1 2]) (set (. t 2) 9) (. t 2)", 9)
check("(var x 1) (local y (set x 4)) (+ x (if (= y nil) 0 1))", 4)
check("(local n (let [t []] (for [i 1 3] (table.insert t i)) (# t))) n", 3)
check("(var x 0) ((fn [] (set x 7))) x", 7)
check("(# [(while false 1)])", 0)
-- Modules
-- In these examples, the globals f, g and h stand for any function, and x and y for any value.
local function emits(source, expected)
	local code = taro.compile(source, "case.taro", { globals = { "f", "g", "h", "x", "y" } })
	assert(code:find(expected, 1, true), ("%s: expected %s in\n%s"):format(source, expected, code))
end
emits("(export-type Point {:x number :y number})", "export type Point = {x: number, y: number}")
emits("(export-type Box<T> {:value T})", "export type Box<T> = {value: T}")
emits("(type-alias Pair<A,B> {:a A :b B})", "type Pair<A, B> = {a: A, b: B}")
emits("(fn pair<A,B> [a: A b: B] -> (values A B) (values a b))", "local function pair<A, B>(a: A, b: B): (A, B)")
check("(fn pair<A,B> [a: A b: B] -> (values A B) (values a b)) (local (x y) (pair 1 :s)) (.. x y)", "1s")
-- An operator takes one value from each operand, so a call operand needs no parentheses, and
-- Luau refines x through type(x) == "string".
emits('(fn f [x: (| string number)] (if (= (type x) "string") (# x) x))', 'if (type(x) == "string")')
emits("(local t [1]) (print (+ (# t) (math.abs -1)))", "((# t) + math.abs((-1)))")
-- A field of any table can be set, including a global's through _G.
emits("(set _G.name 2) (set math.x 1)", "_G.name = 2\nmath.x = 1")
-- A name that is neither bound, a Luau global, nor a global the options name is an error.
rejects("(set unknown.x 1)", "case.taro:1:6: unknown name unknown")
rejects("(defn add [a b] (+ a b))", "case.taro:1:2: unknown name defn; define a function with (fn name [params] ...)")
rejects("(print (str 1))", "case.taro:1:9: unknown name str; join strings with (.. a (tostring b))")
rejects("(fn f [x] (when x (return 1)) 2)",
	"case.taro:1:20: unknown name return; a function gives its last form, so put the rest in the other branch of an if")
do
	-- A name that @taro/core has gets the form that brings it in, from the names that the source exports (#206).
	local options = {
		readModule = function(required, from)
			assert(required == "@taro/core", "cannot find " .. required)
			return "(fn map<T,U> [f: (-> [T] U) xs: [T]] -> [U] [])\n(fn count [xs: [any]] 0)\n(fn hidden [] 1)\n{: map : count}", required
		end,
	}
	for source, message in {
		["(print (map 1 [1]))"] = "case.taro:1:9: unknown name map; it is in @taro/core: (local {: map} (require :@taro/core))",
		["(print (count [1]))"] = "case.taro:1:9: unknown name count; take a length with (# xs)",
		["(print (hidden))"] = "case.taro:1:9: unknown name hidden",
		-- A macro and a type function cannot use the library.
		["(macro m [x] (map x)) (m 1)"] = "case.taro:1:15: unknown name map",
		["(type-fn F [t] (map t))"] = "case.taro:1:17: unknown name map",
	} do
		local ok, err = pcall(taro.compile, source, "case.taro", options)
		assert(not ok and err == message, err)
	end
	-- Without a host that reads modules, the name has no hint.
	local ok, err = pcall(taro.compile, "(map 1)", "case.taro")
	assert(not ok and err == "case.taro:1:2: unknown name map", err)
end
rejects("(print (nil? 1))", "case.taro:1:9: unknown name nil?")
rejects("(print (foo:bar))", "case.taro:1:9: unknown name foo")
rejects("(fn f [] (g)) (fn g [] 1)", "case.taro:1:11: unknown name g")
assert(taro.compile("(print game.PlaceId)", "case.taro", { globals = { "game" } }):find("print(game.PlaceId)", 1, true))
emits("(local geo (require :./geo))", 'local geo = require("./geo")')
emits("(local geo (require :./geo)) (local p: geo.Point {:x 1})", "local p: geo.Point =")
emits("(local geo (require :./geo)) (local b: (of geo.Box number) {})", "local b: geo.Box<number> =")
emits("(local require (fn [x] x)) (print (require 1) 2)", "print((require(1)), 2)")
rejects("(local m 1) (local p: my-mod.Point 1)", "expected a Luau type name")
rejects("(local p: a.b.C 1)", "expected a Luau type name")
rejects("(export-type Point)", "export-type expects a name and a type")
rejects("(type-fn F [t])", "type-fn expects a name, a parameter vector and a body")
rejects("(type-fn fits? [t] t)", "invalid type function name")
rejects("(fn f [] (type-fn F [t] t) 1)", "type-fn must be at the top level of a file")
rejects("(local x 1) (type-fn F [t] (print x) t)", "unknown name x")
rejects("(print types.any)", "unknown name types")
rejects("(print (export-type T number))", "export-type requires a body position")
-- Macros
check("(macro unless [test ...] `(when (not ,test) ,@...)) (var n 0) (unless false (set n 5)) n", 5)
check("(macro swap! [a b] `(let [tmp# ,a] (set ,a ,b) (set ,b tmp#))) (var x 1) (var y 2) (local tmp 9) (swap! x y) (+ (* x 100) (* y 10) (- tmp 9))", 210)
check("(macro answer [] 42) (macro twice [x] `(* 2 ,x)) (twice (answer))", 84)
check("(macro m [] (list (sym :+) 1 2.5)) (m)", 3.5)
check("(macro with-it [v ...] `(let [,(sym :it) ,v] ,@...)) (with-it 4 (* it it))", 16)
check("(macro first [{:items [a]}] a) (first [7 8])", 7)
-- How source reaches a macro, as the table under "Source as forms" in docs/reference.md lists it.
local kinds = "(macro k [...] (let [out []] (each [_ x (ipairs [...])] (table.insert out (.. x.kind \":\" x.value \":\" (tostring (# x.items))))) (table.concat out \" \"))) "
check(kinds .. "(k name x.y obj:method ...)", "symbol:name:0 symbol:x.y:0 symbol:obj:method:0 symbol:...:0")
check(kinds .. "(k :name \"name\" true false nil)", "symbol::name:0 string:name:0 symbol:true:0 symbol:false:0 symbol:nil:0")
check(kinds .. "(k 1.5 1e3 0x10)", "number:1.5:0 number:1e3:0 number:0x10:0")
check(kinds .. "(k name: string number? [a: number b] [a:number b] {:x number} {: x})", "symbol:name::0 symbol:string:0 symbol:number?:0 vector::3 vector::2 map::2 map::2")
check("(macro m [...] (let [out []] (each [_ x (ipairs [...])] (table.insert out (view (. x.items 1)))) (table.concat out \" \"))) (m (| :a :b) #(+ $ 1) 'x `x ,x ,@x {: x} {:y number} [number])", "| hashfn quote quasiquote unquote unquote-splicing : :y number")
check("(macro m [x y] (.. (tostring (= x nil)) \" \" (tostring (= y nil)))) (m nil)", "false true")
check("(macro m [] (let [items [\"a\" 1 \"b\" 2]] `{,@items})) (. (m) :b)", 2)
check("(macro m [x] (if x :truthy :falsy)) (m false)", "truthy")
rejects("(macro m [] (let [xs [\"a\"]] `{:s ,xs})) (m)", "got table; insert the items of an array with ,@, as in [,@xs]")
rejects("(macro m [] `{:s ,{:a 1}}) (m)", "macro m failed: expected a form, number, string, boolean or nil, got table")
rejects("(macro m [] `[,(fn [] 1)]) (m)", "expected a form, number, string, boolean or nil, got function")
check("(macro count [...] (select \"#\" ...)) (count a b c)", 3)
check("(macro kind [x] (if (sym? x) :sym (list? x) :list (vector? x) :vector (map? x) :map :other)) (.. (kind a) (kind (b)) (kind [c]) (kind {}) (kind 1))", "symlistvectormapother")
check("(local nested 1) (macro q [] `[1 \"s\" :k [nested]]) (# (q))", 4)
check("(macro dbg [x] `(.. ,(tostring x.value) \"=\" ,x)) (local v 3) (dbg v)", "v=3")
check("(macro gen [] `(let [a# 1 b# 2] (+ a# b#))) (+ (gen) (gen))", 6)
check("(macro twice [v] (let [n (gensym :it)] `(let [,n ,v] (+ ,n ,n)))) (local it 5) (+ (twice 2) it)", 9)
emits("(macro m [] (let [a (gensym :it) b (gensym)] `(let [,a 1 ,b 2] (+ ,a ,b)))) (m)", "local __taro_g1_it = 1\nlocal __taro_g2 = 2")
check("(macro m []) (m)", nil)
check("(local a 1) (macro m [] 1)", nil)
emits("(macro m [] `(let [x# 1] x#)) (m)", "local __taro_g1_x = 1")
-- name#: takes a type (#169)
check("(macro m [] `(fn [n#: number] (+ n# 1))) ((m) 1)", 2)
emits("(macro m [] `(fn [n#: number ...: string] n#)) (m)", "function(__taro_g1_n: number, ...: string)")
emits("(macro m [] `(let [x#: number 1 (a# b#: string?) (print)] x#)) (m)", "local __taro_g1_x: number = 1\nlocal __taro_g2_a, __taro_g3_b: string? = print()")
emits("(macro m [] `(local x#: number 1)) (m)", "local __taro_g1_x: number = 1")
emits("(macro m [] `(do (var x#: (| number nil)) (set x# 1) x#)) (m)", "local __taro_g1_x: (number | nil)\n__taro_g1_x = 1")
emits("(macro m [] `(each [i#: number v#: string (ipairs [:a])] (print i# v#))) (m)", "for __taro_g1_i: number, __taro_g2_v: string in")
check("(macro m [] `(let [{:x x#: number} {:x 1} [y#: number] [2]] (+ x# y#))) (m)", 3)
rejects("(macro m [] `(fn [n: number] n)) (m)", "a macro template binds n; write n# for a fresh name")
rejects("(print `x)", "quasiquote is only available in a macro body")
rejects("(print ,x)", "unquote must be inside a quasiquote")
rejects("(macro bad [] `(let [x 1] x)) (bad)", "a macro template binds x; write x# for a fresh name")
rejects("(macro m [] 1) (local m 2)", "cannot bind m; it is a macro")
rejects("(macro m [n] (assert-compile (sym? n) \"m expects a name\" n) n) (m 3)", "case.taro:1:67: m expects a name")
rejects("(macro boom [] (error \"kaboom\")) (boom)", "macro boom failed: kaboom")
rejects("(do (macro x [] 1))", "macro must be at the top level of a file")
rejects("(macro loop [] `(loop)) (loop)", "macro expansion of loop does not terminate")
rejects("(macro if [] 1)", "cannot define a macro named if; it is a reserved form")
rejects("(macro m [] 1) (macro m [] 2)", "macro m is already defined")
rejects("(macro m [] (fn [] 1)) (m)", "macro m returned function; expected a form")
rejects("(macro m [] `(,@1)) (m)", "unquote-splicing expects an array of forms, got number")
rejects("(macro m [] `(f ``x)) (m)", "nested quasiquote is not supported")
rejects("(macro m)", "macro expects a name, a parameter vector and a body")
rejects("(import-macros :./m)", "import-macros needs a module reader")
rejects("(print '", "expected a form after '")
do
	local files = {
		["./control.taro"] = "(macro unless [test ...] `(when (not ,test) ,@...))",
		["./a.taro"] = "(import-macros :./b)",
		["./b.taro"] = "(import-macros :./a)",
		["./inner.taro"] = "(macro inner [x] `(+ ,x 100))",
		["./other-control.taro"] = "(macro unless [test ...] `(if ,test nil (do ,@...)))",
		["./uses-control.taro"] = "(import-macros :./control) (macro never [...] `(unless true ,@...))",
		["./outer.taro"] = "(import-macros :./inner) (macro outer [x] `(inner ,x)) (macro named [] `(,(sym :inner) 1))",
		["./aliased.taro"] = "(import-macros c :./control) (macro guard [x v] `(c.unless ,x ,v))",
		["./shared.taro"] = [[
(macros
  (let [wrap (fn [op x] `(,(sym op) ,x 1))]
    {:inc (fn [x] (wrap :+ x))
     :dec (fn [x] (wrap :- x))}))]],
	}
	local options = {
		readModule = function(required, from)
			local file = required .. ".taro"
			assert(files[file], "cannot find " .. file)
			return files[file], file
		end,
	}
	local code = taro.compile("(import-macros :./control) (var n 0) (unless false (set n 2)) n", "case.taro", options)
	local chunk = loadstring(code)
	assert(chunk and chunk() == 2, code)
	local ok, err = pcall(taro.compile, files["./a.taro"], "./a.taro", options)
	assert(not ok and tostring(err):find("import-macros cycle through ./a.taro", 1, true), tostring(err))
	ok, err = pcall(taro.compile, "(import-macros :./missing)", "case.taro", options)
	assert(not ok and tostring(err):find("cannot find ./missing.taro", 1, true), tostring(err))
	local function run(source)
		local compiled = taro.compile(source, "case.taro", options)
		local f = loadstring(compiled)
		assert(f, compiled)
		return f()
	end
	-- A template can name a macro that only the macro's own file imports (#41).
	assert(run("(import-macros :./outer) (outer 1)") == 101)
	assert(run("(import-macros :./outer) (local inner (fn [x] x)) (+ (outer 1) (inner 1))") == 102)
	-- A name made with sym means what it means where the macro is called.
	assert(run("(import-macros :./outer) (macro inner [x] x) (named)") == 1)
	-- Importing a module again, directly or through another module, adds the same macros (#60).
	assert(run("(import-macros :./control) (import-macros :./control) (var n 0) (unless false (set n 2)) n") == 2)
	assert(run("(import-macros :./control) (import-macros :./uses-control) (var n 0) (never (set n 9)) (unless false (set n (+ n 1))) n") == 1)
	assert(run("(import-macros :./uses-control) (import-macros :./control) (var n 0) (unless false (set n 3)) n") == 3)
	local conflict = { pcall(taro.compile, "(import-macros :./control) (import-macros :./other-control)", "case.taro", options) }
	assert(not conflict[1] and tostring(conflict[2]):find("macro unless is already defined", 1, true), tostring(conflict[2]))
	conflict = { pcall(taro.compile, "(macro unless [] 1) (import-macros :./control)", "case.taro", options) }
	assert(not conflict[1] and tostring(conflict[2]):find("macro unless is already defined", 1, true), tostring(conflict[2]))
	conflict = { pcall(taro.compile, "(import-macros :./control) (macro unless [] 1)", "case.taro", options) }
	assert(not conflict[1] and tostring(conflict[2]):find("macro unless is already defined", 1, true), tostring(conflict[2]))
	-- Macros defined with (macros ...) share helper functions and can be imported.
	assert(run("(import-macros :./shared) (+ (inc 1) (dec 10))") == 11)
	-- Fennel's binding/module pairs (#72).
	assert(run("(import-macros {: unless} :./control) (var n 0) (unless false (set n 4)) n") == 4)
	assert(run("(import-macros {:unless my-unless} :./control) (var n 0) (my-unless false (set n 5)) n") == 5)
	assert(run("(import-macros {: inc :dec down} :./shared {: unless} :./control) (var n (down (inc 7))) (unless false (set n (+ n 1))) n") == 8)
	assert(run("(import-macros c :./control) (var n 0) (c.unless false (set n 6)) n") == 6)
	assert(run("(import-macros {: guard} :./aliased) (guard false 7)") == 7)
	assert(run("(import-macros {: unless} :./control) (import-macros :./control) (var n 0) (unless false (set n 1)) n") == 1)
	-- Only the named macros are imported.
	local only = taro.compile("(import-macros {: never} :./uses-control) (local unless print) (never 1)", "case.taro", options)
	assert(only:find("local unless = print", 1, true), only)
	local renamed = taro.compile("(import-macros {:unless my-unless} :./control) (local unless 1)", "case.taro", options)
	assert(renamed:find("local unless = 1", 1, true), renamed)
	local function importRejects(source, message)
		local result = { pcall(taro.compile, source, "case.taro", options) }
		assert(not result[1] and tostring(result[2]):find(message, 1, true), tostring(result[2]))
	end
	-- A splice can import macros, and a macro module can define them in one.
	files["./pair.taro"] = "(splice (macro one [] 1) (macro both [a b] `(splice (local ,a (one)) (local ,b 2))))"
	assert(run("(splice (import-macros :./pair) (both a b)) (+ a b)") == 3)
	importRejects("(import-macros {: nope} :./control)", "case.taro:1:19: module ./control does not define macro nope")
	importRejects("(import-macros {:nope n} :./control)", "case.taro:1:17: module ./control does not define macro nope")
	importRejects("(import-macros {: unless} :./control :./shared)", "binding and module path pairs")
	importRejects("(import-macros [unless] :./control)", "case.taro:1:16: import-macros expects a {: name} table or a name before each module path")
	importRejects("(import-macros {:unless if} :./control)", "cannot define a macro named if; it is a reserved form")
	importRejects("(macro m [] 1) (import-macros {:unless m} :./control)", "macro m is already defined")
	importRejects("(import-macros {:unless 1} :./control)", "expected a name to bind the macro to")
	importRejects("(import-macros {1 x} :./control)", "expected a macro name, such as :unless")
	importRejects("(import-macros {} :./control)", "import-macros expects {: name} or {:name local-name} pairs")
	importRejects("(import-macros nil :./control)", "expected a name to bind the macro module to")
	importRejects("(import-macros {: unless} 3)", "import-macros expects a module path")
end
-- Macro conveniences (#41)
check("(macros {:double (fn [x] `(* 2 ,x)) :triple (fn [x] `(* 3 ,x))}) (+ (double 1) (triple 1))", 5)
check("(macros (let [t {}] (set t.one (fn [] 1)) t)) (one)", 1)
check("(macros {}) 1", 1)
check("(macros {:m (fn [] 1)}) (macro n [] `(m)) (n)", 1)
check("(macro m [x] `(+ ,x 1)) (macrodebug (m 2))", "(+ 2 1)")
check("(macro m [x] `(do ,x ,x)) (macro n [] `(m 1)) (macrodebug (n))", "(do 1 1)")
check([[(macrodebug #(.. $1 "a\n\"b\\"))]], [[(fn [$1] (.. $1 "a\n\"b\\"))]])
check([[(macrodebug [:k {:a "\1"}])]], "[:k {:a \"\\001\"}]")
check("(macrodebug (f x))", "(f x)")
check("(macro m [x] (view x)) (m (a [b] {:c 1.5}))", "(a [b] {:c 1.5})")
check("(macro m [] (view [1 :s true {:k [2]} {}])) (m)", '[1 "s" true {:k [2]} {}]')
check('(macro m [] (view {"two words" 1 :b false})) (m)', '{:b false "two words" 1}')
check("(macro m [] (let [t {}] (set t.self t) (view t))) (m)", "{:self #<cycle>}")
check("(macro m [] (view print)) (m)", "#<function>")
check("(macro m [x] (macroexpand x)) (macro two [] 2) (m (two))", 2)
check("(macro m [x] (view (macroexpand x))) (macro two [] 2) (m [(two) (f (two))])", "[2 (f 2)]")
check("(macro m [x] (view (macroexpand x))) (m 5)", "5")
check("(macro m [x] (if (table? x) :t :f)) (.. (m [1]) (m {}) (m (l)) (m s) (m 1))", "ttfff")
check("(macro m [x] (if (sequence? x) :t :f)) (.. (m [1]) (m {}) (m (l)))", "tff")
check("(macro m [] (if (and (table? {}) (not (table? 1))) :t :f)) (m)", "t")
check("(macro m [x] (if (varg? x) :t :f)) (fn f [...] (.. (m ...) (m x) (m []))) (f)", "tff")
check("(macro m [x] (let [parts (multi-sym? x)] (if parts (table.concat parts \",\") :no))) (.. (m a.b.c) (m o:m) (m a) (m :k.x) (m ..) (m ?.) (m a.) (m 1))", "a,b,co,mnononononono")
rejects("(macros)", "macros expects a table of macro functions, such as (macros {:name (fn [x] ...)})")
rejects("(macros {:a 1})", "macro a is number, not a function")
rejects("(macros [(fn [] 1)])", "macros expects string keys, got number")
rejects("(macros 5)", "macros expects a table of macro functions, got number")
rejects("(macros {:if (fn [] 1)})", "cannot define a macro named if; it is a reserved form")
rejects("(macros {:a-b! (fn [] 1) :bad.name (fn [] 1)})", "expected a macro name")
rejects("(macro m [] 1) (macros {:m (fn [] 2)})", "macro m is already defined")
rejects('(macros (error "nope"))', "macros failed: nope")
rejects("(do (macros {}))", "macros must be at the top level of a file")
rejects("(macro m [] (macroexpand 1)) (macros {:x (macroexpand 1)})", "macroexpand is only available while a macro call is expanded")
check("(macro m [x] `(+ ,x 1)) (macrodebug (m 2) true)", "(+ 2 1)")
emits("(macro m [x] `(+ ,x 1)) (macrodebug (m 2) false)", 'print("(+ 2 1)")')
emits("(macro m [x] `(+ ,x 1)) (local s (macrodebug (m 2) nil))", 'local s = (print("(+ 2 1)"))')
check("(macro m [x] `(+ ,x 1)) (macrodebug (m 2) false)", nil)
rejects("(macrodebug)", "macrodebug expects a form and an optional true or false")
rejects("(macrodebug a true b)", "macrodebug expects a form and an optional true or false")
rejects("(macrodebug a b)", "macrodebug expects true, false or nil after the form")
rejects("(macrodebug a 1)", "macrodebug expects true, false or nil after the form")
-- (splice form ...) compiles its forms in its place (#196)
emits([[
(macro defpoint [name]
  `(splice
     (export-type ,name {:x number})
     (fn ,(sym (.. "make-" name.value)) [x#: number] -> ,name {:x x#})))
(defpoint Point)
(defpoint Size)
(. (make-Size 2) :x)]], "export type Point = {x: number}\nlocal function make_Point(__taro_g1_x: number): Point\n\treturn {x = __taro_g1_x}\nend\nexport type Size =")
check("(splice (local a 1) (splice (splice) (local b 2)) (+ a b))", 3)
check("(macro one [n] `(splice (local ,n 1))) (macro two [a b] `(splice (one ,a) (one ,b))) (two a b) (+ a b)", 2)
-- The last form in a splice is the module's value; an empty splice stands for nothing.
check("1 (splice)", 1)
check("(splice)", nil)
check("1 (splice 2 (macro m [] 3))", nil)
check("1 (macro m [] 3) (splice)", nil)
-- A macro that a splice defines expands in the forms after it.
check("(splice (macro two [] 2) (local a (two))) (+ a (two))", 4)
check("(macro m [] '(splice (macros {:two (fn [] 2)}) (two))) (m)", 2)
assert(taro.compile("(splice (splice) (native)) 1"):match("^%-%-!strict\n%-%-!native\n"))
rejects("(splice 1 (native))", "case.taro:1:11: (native) must be the first form in the file")
rejects("(splice (native 1))", "case.taro:1:9: (native) takes no arguments")
-- Readable names take every form into account.
emits("(local my-x 1) (splice (local my_x 2) (local ok? 3))", "local __taro_6d792d78 = 1\nlocal my_x = 2\nlocal ok_p = 3")
-- In a body, its names stay bound for the rest of that body, and its last form can be the value.
check("(macro both [a b] `(splice (local ,a 1) (var ,b 2))) (fn f [] (both a b) (set b 5) (+ a b)) (f)", 6)
check("(let [a 1] (splice (local b 2) (+ a b)))", 3)
check("(+ 1 (do (splice (local a 1) (splice a)) (splice)))", 2)
check("(+ 1 (when true (splice (local a 1) a)))", 2)
check("(var n 0) (for [i 1 9] (splice (when (= i 3) (break)) (set n (+ n i)))) n", 3)
check("(fn f [] :kept (splice)) (f)", "kept")
emits('(fn f [] (splice "Doc." 1))', "--- Doc.\nlocal function f()\n\treturn 1\nend")
rejects("(while true (splice (break) (print 1)))", "case.taro:1:29: unreachable form after (break)")
rejects("(do (splice (macro m [] 1)))", "case.taro:1:13: macro must be at the top level of a file")
-- Where one form is expected, a splice is an error.
for source, column in {
	["(print (splice 1))"] = 8,
	["(local x (splice 1))"] = 10,
	["[(splice)]"] = 2,
	["(if true (splice 1) 2)"] = 10,
	["(print (if true 1 (splice 2)))"] = 19,
	["(when (splice true) 1)"] = 7,
	["(case 1 x (splice x))"] = 11,
	["(pick-values 0 (splice 1))"] = 16,
	["(icollect [_ x (ipairs [1])] (splice x))"] = 30,
	["(macro m [] `(splice 1 2)) (print (m))"] = 35,
} do
	rejects(source, "case.taro:1:" .. column .. ": splice must be at the top level of a file or in a body")
end
rejects("(splice (local a 1)\n  (local b (+ a nope)))", "case.taro:2:17: unknown name nope")
rejects("(macro m [] `(splice (m) (m))) (m)", "macro expansion of m does not terminate")
rejects("(macro m [] `(splice (m) (m))) (do (m))", "macro expansion of m does not terminate")
rejects("(fn splice [] 1)", "cannot bind reserved form splice")
rejects("(macro splice [] 1)", "cannot define a macro named splice; it is a reserved form")
check("(macro m [] `(splice 1 (n))) (macro n [] 2) (macrodebug (m))", "(splice 1 2)")
check("(macro m [x] (view (macroexpand x))) (macro n [] '(splice 1)) (m (n))", "(splice 1)")
rejects("(local macros 1)", "cannot bind reserved form macros")
rejects("(local macrodebug 1)", "cannot bind reserved form macrodebug")
-- Loop control
check("(var n 0) (while true (set n (+ n 1)) (when (= n 3) (break))) n", 3)
check("(var n 0) (for [i 1 10] (when (= (% i 2) 0) (continue)) (set n (+ n i))) n", 25)
check("(var n 0) (each [_ x [1 2 3 4]] (if (> x 2) (break) (set n (+ n x)))) n", 3)
check("(var n 0) (for [i 1 10 &until (> i 4)] (set n (+ n i))) n", 10)
check("(var n 0) (for [i 10 1 -1 &until (< i 8)] (set n (+ n i))) n", 27)
check("(var n 0) (each [_ [a b] [[1 2] [3 4] [5 6]] &until (= a 5)] (set n (+ n b))) n", 6)
check("(var n 0) (while true (case n 0 (set n 1) 1 (do (set n 2) (continue)) _ (break))) n", 2)
check("(var n 0) (for [i 1 3] (let [m (* i 2)] (when (= m 4) (break)) (set n m))) n", 2)
rejects("(break)", "(break) must be inside a while, for or each body")
rejects("(while true (fn [] (continue)))", "(continue) must be inside a while, for or each body")
rejects("(while true (print (do (break))))", "(break) must be a statement")
rejects("(while true (local x (if (= 1 1) (break) 1)))", "(break) must be a statement")
rejects("(while true (break) (print 1))", "unreachable form after (break)")
rejects("(while true (continue 1))", "(continue) takes no arguments")
rejects("(for [i 1 3 &until] i)", "&until expects one condition")
rejects("(each [x [1] &until a b] x)", "&until expects one condition")
rejects("(local break 1)", "cannot bind reserved form break")
-- Conditionals
check("(if false 1 false 2 3)", 3)
check("(if false 1 true 2 3)", 2)
check("(if false 1 false 2)", nil)
check("(fn f [n] (if (< n 0) :neg (= n 0) :zero :pos)) (.. (f -1) (f 0) (f 1))", "negzeropos")
check("(when true 1 2)", 2)
check("(when false 1)", nil)
check("(var x 0) (when true (set x 1) (set x (+ x 1))) x", 2)
check("(var x 0) (if true (do (set x 3) (set x (* x 2))) (set x 1)) x", 6)
check("(+ 1 (if true (do (local a 2) a) 0))", 3)
-- Statement forms in expressions
local function noWrapper(source)
	local out = taro.compile(source, "case.taro")
	assert(not out:find("(function(", 1, true), source .. " compiled to a wrapper:\n" .. out)
end
local logged = "(local log []) (fn note [x] (table.insert log (tostring x)) x) "
local function order(source, expected)
	noWrapper(logged .. source)
	check(logged .. source .. " (table.concat log \",\")", expected)
end
order("(+ (note 1) (do (note 2) 3) (note 4))", "1,2,4")
order("[(note 1) (let [z 2] (note z)) {:k (do (note 3) 3)}]", "1,2,3")
order("(var x 1) (local y (+ x (do (set x 10) (note x)))) (note y)", "10,11")
order("(and (note false) (do (note :no) 1))", "false")
order("(or (note 1) (do (note :no) 2))", "1")
order("(and (note 1) (do (note 2) false) (do (note :no) 3))", "1,2")
order("(note (or (note false) (do (note :b) nil) (let [c 3] (note c))))", "false,b,3,3")
order("(var i 0) (while (do (set i (+ i 1)) (< i 3)) (note i))", "1,2")
order("(each [_ x (ipairs [1 2 3 4]) &until (do (note :t) (> x 2))] (note x))", "t,1,t,2,t")
order("(note (if (do (note :c1) false) 1 (do (note :c2) true) 2 3))", "c1,c2,2")
order("(note (if (note false) 1 (do (note :c2) false) 2 3))", "false,c2,3")
order("(note (case [1 2] [a b] (do (note a) b) _ 0))", "1,2")
order("(local t {:k 1}) (note (. t (do (note :key) :k)))", "key,1")
order("(note (when (note true) (note 1) 2))", "true,1,2")
order("(local t {}) (set (. t (do (note :k) :a)) (do (note :v) 1)) (note t.a)", "k,v,1")
order("(local t {}) (fn obj [] (note :o) t) (set (. (obj) :a) (do (note :v) 1)) (note t.a)", "o,v,1")
order("(local t {:u {}}) (set (t.x (. t.u (note :k))) (values (do (note :v) 1) 2)) (note (+ t.x t.u.k))", "k,v,3")
-- Regressions found by replaying bugs from Fennel's history
check("(: \"x\" :upper) 1", 1)
check("(var n 0) (when true ((fn [] (set n 1))) n)", 1)
check("(var n 0) (each [_ x (ipairs [1 2])] ((fn [] (set n (+ n x))))) n", 3)
check("(case [1 2 3] [a & [b c]] (+ b c) _ 0)", 5)
check("(case [1 {:n 4}] [a & [{: n}]] n _ 0)", 4)
check("(local type :circle) (case [1] [a] a _ 0)", 1)
check("(fn f [error: string x: number] -> number (case x 1 2)) (local (_ message) (pcall f :bad 5)) (string.match message \"no case matched\")", "no case matched")
check("(fn f [math: number] -> number (+ math .inf)) (f 1)", math.huge)
check("(local table {}) (local [a & r] [1 2]) (# r)", 1)
check("(fn f [_ _ x] x) (f 1 2 3)", 3)
check("(var n 0) (each [_ _ (ipairs [[1 2]])] (set n (+ n 1))) n", 1)
check("(fn g [...] (select \"#\" ...)) (fn two [] (values 7 8)) (case 1 (where x (= 2 (g (do (two))))) :leaked _ :one)", "one")
rejects("(case 1 (where x (case x 1 (values 7 8))) :a _ :b)", "values with other than one value")
check("(macro addb [m] (table.insert m.items :b) (table.insert m.items 2) m) (. (addb {:a 1}) :b)", 2)
rejects("(macro bad [] {:kind :list :items [print]}) (bad)", "macro bad returned a form containing function")
-- Forms built by hand as tables (#104)
check('(macro one [] {:kind "number" :value 1 :items []}) (one)', 1)
check('(macro twice [x] {:kind "list" :items [(sym "+") x x]}) (twice 2)', 4)
check('(macro m [] {:kind :map :items ["a" 1]}) (. (m) :a)', 1)
check('(macro m [] {:kind :list :items [{:kind :symbol :value "+"} 1 2]}) (m)', 3)
check('(macro m [] {:kind :symbol :value "tostring"}) ((m) 5)', "5")
-- The same tables inside a template or list
check('(macro m [] `[,{:kind :string :value "a"}]) (. (m) 1)', "a")
check('(macro m [] `[,{:kind :vector :items ["a" 2]}]) (. (m) 1 2)', 2)
check('(macro m [x] `(+ ,{:kind :list :items [(sym "+") x 2]} (let [y# 1] y#))) (m 1)', 4)
check('(macro m [] (list (sym "+") {:kind :number :value 1} 2)) (m)', 3)
rejects('(macro m [] `[,{:kind :circle}]) (m)', "macro m returned a form of kind circle; expected list")
rejects('(macro m [] `[,@{:kind :string :value "a"}]) (m)', "unquote-splicing expects an array of forms, got a form")
-- And given to macroexpand
check("(macro m [] (macroexpand {:kind :vector :items [1 2]})) (. (m) 2)", 2)
check("(macro two [] 2) (macro m [] (macroexpand {:kind :list :items [(sym :two)]})) (m)", 2)
check('(macro m [] (let [x (macroexpand `[,{:kind :symbol :value "a"}])] (sym? (. x.items 1)))) (m)', true)
rejects("(macro m [] (macroexpand {:kind :circle})) (m)", "1:44: macro m gave macroexpand a form of kind circle; expected list")
rejects("(macro m [] (macroexpand {:kind :vector :items [1 nil 3]})) (m)", "1:61: macro m gave macroexpand a form whose item 2 is nil")
-- Items must be an array without gaps
rejects("(macro m [] {:kind :vector :items [1 nil 3]}) (m)", "1:47: macro m returned a form whose item 2 is nil; write (sym :nil) for a nil in the form")
rejects('(macro m [] {:kind :map :items ["a" 5 "b" nil "c" 1]}) (m)', "macro m returned a form whose item 4 is nil")
rejects("(macro m [] {:kind :vector :items {:a 1}}) (m)", 'macro m returned a form whose items have the key "a"; expected an array')
rejects("(macro m [] {:kind :vector :items {1 1 1.5 1}}) (m)", "macro m returned a form whose items have the key 1.5; expected an array")
check("(macro m [] {:kind :vector :items [1 (sym :nil) 3]}) (. (m) 3)", 3)
rejects("(macro m [] {:kind :foo}) (m)", "1:27: macro m returned a form of kind foo; expected list, vector, map, symbol, string or number")
rejects("(macro m [] {:kind :list :value true}) (m)", "macro m returned a form whose value is boolean; expected a string")
rejects("(macro m [] {:kind :list :items 3}) (m)", "macro m returned a form whose items are number; expected a table")
rejects("(macro m [] {:kind :number}) (+ 1 (m))", "macro m returned a number form whose value is nil; expected a number")
rejects('(macro m [] {:kind :number :value "abc"}) (m)', 'macro m returned a number form whose value is "abc"; expected a number')
check('(macro m [] {:kind :number :value "1e3"}) (m)', 1000)
check("(macro m [] {:kind :number :value (/ 1 0)}) (m)", math.huge)
check("(macro m [] {:kind :number :value (- (/ 1 0))}) (m)", -math.huge)
check("(macro m [] {:kind :number :value (/ 0 0)}) (let [n (m)] (~= n n))", true)
-- A table returned by two calls gets the position of each call, and is not changed.
rejects('(macros (let [f {:kind :symbol :value "x"} t {}] (set t.m (fn [] f)) t)) (let [x 1] (m)) (m)', "1:90: unknown name x")
check('(macros (let [f {:kind :list :items [{:kind :symbol :value "tostring"} 1]} t {}] (set t.n (fn [] f)) (set t.m (fn [] (type (. f :items 2)))) t)) (n) (m)', "number")
check("(local f (fn named [n] (if (< n 1) 0 (+ n (named (- n 1)))))) (f 3)", 6)
noWrapper("(local f (fn named [] 1))")
check("(fn f [...] (local t [(do (local n 1) n) ...]) (# t)) (f :a :b)", 3)
noWrapper("(fn f [x] (if x (+ 1 (do (print x) 2)) 0))")
-- A case guard runs only after the clauses before it fail, so it keeps the wrapper.
check("(case 2 (where a (do (local b 1) (> a b))) a _ 0)", 2)
-- REPL sessions: top-level names become fields of __taro_repl and persist between entries
do
	local state: taro.Repl = { bindings = {}, macros = {} }
	local fields = {}
	local function entry(source, expected)
		local code = taro.compile(source, "repl", { repl = state })
		local chunk, err = loadstring("local __taro_repl = ...\n" .. code)
		assert(chunk, err)
		local value = chunk(fields)
		assert(value == expected, ("%s: expected %s, got %s"):format(source, tostring(expected), tostring(value)))
	end
	entry("(var n 0)", nil)
	entry("(fn inc [] (set n (+ n 1)) n) nil", nil)
	assert(type(fields.inc) == "function")
	entry("(inc) (inc)", 2)
	entry("n", 2)
	entry("(local (a [b c]) (values 1 [2 3])) (local {: d} {:d 4}) (+ a b c d)", 10)
	entry("(local my-name: string :x) my-name", "x")
	entry("(local my_name :y) (.. my-name my_name)", "xy")
	entry("(macro twice [e] `(do ,e ,e)) (twice (inc))", 4)
	entry("(let [n 10] n)", 10)
	entry("n", 4)
	assert(taro.compile("(local a 1)", "repl", { repl = state }):find("__taro_repl.a = 1", 1, true))
	assert(not taro.compile("(local a 1)"):find("__taro_repl", 1, true))
	assert(taro.compile("(local my-x 1)", "repl", { repl = state }):find("__taro_repl.__taro_6d792d78 = 1", 1, true))
	assert(taro.compile("(fn f [] (local my-y 1) my-y)", "repl", { repl = state }):find("local my_y = 1", 1, true))
	entry("(macro twice [e] `(+ ,e ,e ,e)) (twice 1)", 3)
	-- A preview compiles against the session as a module does, and leaves it as it was.
	local function preview(source, expected)
		local code = taro.compile(source, "repl", { repl = { bindings = state.bindings, macros = state.macros, preview = true } })
		assert(code == "--!strict\n" .. expected .. "\n", ("%s: got %s"):format(source, code))
	end
	preview("(set n (+ n 1))", "n = (n + 1)\nreturn nil")
	preview("(local new-x my-name) (.. new-x my_name)", "local new_x = __taro_6d792d6e616d65\nreturn (new_x .. my_name)")
	preview("(macro once [e] e) (once (inc))", "return inc()")
	assert(not state.bindings["new-x"] and not state.macros.once)
end
-- The REPL describes every form and operator, and nothing else
do
	local described = {}
	for name, form in require("../src/forms") do
		described[name] = true
		assert(form.usage:find(name, 1, true) or form.usage:match("^[#'`,]"), name .. ": usage does not show the form")
		assert(form.doc:match("%.$"), name .. ": the description is not a sentence")
	end
	for _, name in taro.formNames() do
		assert(described[name], "src/forms.luau has no entry for " .. name)
		described[name] = nil
	end
	assert(next(described) == nil, "src/forms.luau describes something that is not a form")
end
-- Methods and module functions
check("(: \"taro\" :upper)", "TARO")
check("(local s \"ab\") (s:rep 2)", "abab")
check("(local M {}) (fn M.add [a b] (+ a b)) (M.add 2 3)", 5)
check("(local M {:n 4}) (fn M:get [k] (+ self.n k)) (M:get 1)", 5)
check("(local M {:inner {}}) (fn M.inner.f [] 9) (M.inner.f)", 9)
check("(local M {}) (local f (fn M.g [] 1)) (= f M.g)", true)
check("(local t []) (local u 1) ((fn [x] (table.insert t x)) u) (# t)", 1)
assert(taro.compile("(local u 1) ((fn [] u)) u"):find("\n;%(function"), "leading ( statement needs a separator")
check("(local t {:foo-bar (fn [self] 7)}) (: t :foo-bar)", 7)
rejects("(local x 1) (set x 2)", "cannot set x; declare it with var")
rejects("(fn f [x] (set x 2))", "cannot set x; declare it with var")
rejects("(set y 2)", "cannot set unbound name y")
rejects("(var x 1) (set :x 2)", "set expects a var")
rejects("(set)", "set expects a target and a value")
rejects("(for [i 1] i)", "for expects [name start stop step?]")
rejects("(each [x] x)", "each expects [name ... iterator]")
rejects("(each [x x [1]] x)", "duplicate binding x")
-- Shebang line (#88)
check("#!/usr/bin/env -S taro run\n(+ 1 2)", 3)
check("#!/x", nil)
rejects("#!/x\n(+ 1", "case.taro:2:1: unclosed list")
rejects("(+ 1 2)\n#!/x", "case.taro:2:2: invalid or unbound symbol !/x")
rejects(" #!/x\n1", "case.taro:1:3: invalid or unbound symbol !/x")
-- A case that no clause matches gives nil where every type of a declared pack allows it (#298)
local function unmatched(declared, x)
	return "(type-alias Found number?) (fn f [x: number] -> " .. declared .. " (case x 1 (values 1 2))) (f " .. x .. ")"
end
for _, declared in { "(values number? string?)", "(values number?)", "(values ...number)", "(values number? ...string)",
	"(values any unknown nil)", "(values (| number nil) (| nil string))", "(values Found? number?)" } do
	check(unmatched(declared, 0), nil)
end
for _, declared in { "(values number number?)", "(values number? number)", "(values number (| string nil))",
	"(values (| nil string) number)", '(values :ready? number?)', '(values "a?")', "(values Found number?)", "Found",
	":ready?", '"a?"' } do
	check(unmatched(declared, 1), 1)
	local ok, err = pcall(evaluate, unmatched(declared, 0))
	assert(not ok and tostring(err):find("no case matched", 1, true), declared .. ": " .. tostring(err))
end
rejects(unmatched("(values ...number string?)", 0), "only the last type can be variadic")
-- The case gives one nil for each fixed type of the pack, so nothing for (values)
for declared, expected in {
	["(values)"] = 0, ["(values ...number)"] = 0, ["(values number?)"] = 1, ["(values number? ...string)"] = 1,
	["(values number? string?)"] = 2,
} do
	local got = select("#", evaluate(unmatched(declared, 0)))
	assert(got == expected, ("%s: expected %d values, got %d"):format(declared, expected, got))
end

-- pick-values (#75)
local three = "(fn f [] (values 1 2 3)) "
check(three .. "(local (a b c) (pick-values 2 (f))) (.. a b (tostring c))", "12nil")
check(three .. "(local (a b) (pick-values 1 (f))) (.. a (tostring b))", "1nil")
local function count(source, expected)
	local n = select("#", evaluate(source))
	assert(n == expected, ("%s: expected %d values, got %d"):format(source, expected, n))
end
count(three .. "(pick-values 2 (f))", 2)
count(three .. "(pick-values 0 (f))", 0)
count(three .. "(pick-values 1 (f))", 1)
count(three .. "(pick-values 4 (f))", 4)
count(three .. "(values 0 (pick-values 2 (f)))", 3)
count(three .. "(fn g [] (pick-values 2 (f))) (g)", 2)
check(three .. "(fn g [] (pick-values 4 (f))) (local (a b c d) (g)) (.. c (tostring d))", "3nil")
check(three .. "(var (a b) (values 0 0)) (set (a b) (pick-values 2 (f))) (+ a b)", 3)
check(three .. "(+ 10 (pick-values 2 (f)))", 11)
count("(pick-values 2 (values 1 2 3))", 2)
check("(.. (tostring (pick-values 0 5) 1) :x)", "nilx")
check("(var n 0) (fn f [] (set n (+ n 1))) (pick-values 0 (f)) (pick-values 3 (f)) n", 2)
check("(. (collect [_ x (ipairs [:a])] (pick-values 2 (values x 1 2))) :a)", 1)
-- Last in a call, an array or (values ...), it gives exactly n values
check('(select "#" (pick-values 3 (values 1 2)))', 3)
check(three .. "(table.concat [0 (pick-values 2 (f))])", "012")
check(three .. '(+ (select "#" (pick-values 0 (f))) (# [(pick-values 0 (f))]))', 0)
count(three .. "(values 0 (pick-values 0 (f)))", 1)
check("(var n 0) (fn f [] (set n (+ n 1))) (select :# 1 (pick-values 0 (f))) n", 1)
check('(select "#" (values))', 0)
check(three .. "(select :# (->> (f) (pick-values 2)))", 2)
check("(let [s :abc] (select :# (s:byte (pick-values 2 (values 1 2 9)))))", 2)
check("(let [s :abc k :byte] (select :# (: s k (pick-values 2 (values 1 2 9)))))", 2)
check("(var x 1) (table.concat [x (do (set x 2) x) (pick-values 2 (values x 4 5))])", "1224")
-- Elsewhere it gives one
check(three .. "(select :# (pick-values 2 (f)) 0)", 2)
check(three .. "(# [(pick-values 2 (f)) 0])", 2)
check(three .. "(let [t {:a (pick-values 2 (f))}] t.a)", 1)
-- Where it runs conditionally
count(three .. "(fn g [c] (if c (pick-values 2 (f)) 0)) (g true)", 2)
check(three .. "(and true (select :# (pick-values 2 (f))))", 2)
check(three .. "(fn g [x] (case x (where y (= 2 (select :# (pick-values 2 (f)))) (= 0 (select :# (pick-values 0 (f))))) y)) (g 7)", 7)
rejects("(while true (print (pick-values 0 (do (break)))))", "(break) must be a statement")
emits(three .. "(fn g [] (pick-values 1 (f)))", "return (f())")
emits(three .. "(print (pick-values 1 (f)))", "print((f()))")
rejects("(pick-values -1 (f))", "pick-values expects a non-negative integer literal and an expression")
rejects("(pick-values n (f))", "pick-values expects a non-negative integer literal and an expression")
rejects("(pick-values 1.5 (f))", "pick-values expects a non-negative integer literal and an expression")
rejects("(pick-values 1)", "pick-values expects a non-negative integer literal and an expression")
rejects("(local pick-values 1)", "cannot bind reserved form pick-values")
-- values in a branch of if or when gives every value (#297)
local two = "(fn two [] (values 1 2)) "
count(two .. "(fn g [x] (if x (values (two)) :no)) (g true)", 2)
count(two .. "(fn g [x] (if x (do (values (two))) :no)) (g true)", 2)
count(two .. "(fn g [x] (when x (values (two)))) (g true)", 2)
count(two .. "(fn g [x] (when x (values (two)))) (g false)", 1)
count(two .. "(fn g [x y] (if x :first y (values (two)) :no)) (g false true)", 2)
count(two .. "(fn g [x] (if x (if x (values (two)) :inner) :outer)) (g true)", 2)
count(two .. "(fn g [x] (if x :first (if x :inner (values (two))))) (g false)", 2)
count(two .. "(fn g [x] (values (if x (values (two)) :no))) (g true)", 2)
count(two .. "(fn g [x] (if x (values (-> (two))) :no)) (g true)", 2)
count(two .. "(macro m [] `(values (two))) (fn g [x] (if x (m) :no)) (g true)", 2)
count(two .. "(if true (values (two)) :no)", 2)
count("(fn g [x ...] (if x (values ...) nil)) (g true 1 2 3)", 3)
count("(#(if true (values $...) nil) 1 2 3)", 3)
count(two .. "(fn g [x] (if x (values (pick-values 1 (two))) :no)) (g true)", 1)
count(two .. "(fn g [x] (if x (two) :no)) (g true)", 1)
check(two .. "(local (a b) (if true (values (two)) nil)) (+ a b)", 3)
check(two .. "(local (a b) (if true (do (values (two))) nil)) (+ a b)", 3)
check(two .. "(local (a b) (when true (values (two)))) (+ a b)", 3)
check(two .. "(local (a b) (values (if true (values (two)) nil))) (+ a b)", 3)
check("(local (a b) (if false nil (values 5 6))) (+ a b)", 11)
check("(local (a b) (if true (values 5) (values 6 7))) (.. a (tostring b))", "5nil")
check(two .. "(let [(a b) (if true (values (two)) nil)] (+ a b))", 3)
check(two .. "(var (a b) (if true (values (two)) nil)) (+ a b)", 3)
check(two .. "(var (a b) (values 0 0)) (set (a b) (if true (values (two)) nil)) (+ a b)", 3)
check(two .. "(local (a b) (pick-values 2 (if true (values (two)) nil))) (+ a b)", 3)
check(two .. "(case (if true (values (two)) nil) (a b) (+ a b))", 3)
count(two .. "(accumulate [(a b) (if true (values (two)) (values 0 0)) _ _v (ipairs [])] (values a b))", 2)
check(two .. "(. (collect [_ _v (ipairs [0])] (if true (values (two)) nil)) 1)", 2)
-- A dotted target of set is read before a value that runs statements
local logged = [[(var log "") (local t (setmetatable {} {:__index (fn [_ _] (set log (.. log "L")) {})}))
	(var b 0) (fn pair [] (set log (.. log "R")) (values 1 2)) ]]
check(logged .. "(set (t.child.x b) (if true (values (pair)) nil)) (.. log b)", "LR2")
check(logged .. "(set (t.child.x b) (do (local q 1) (pair))) log", "LR")
check(logged .. "(set t.child.x (do (set log (.. log :R)) 1)) log", "LR")
-- Threading forms and macros that stand for if or when (#297)
for _, value in { "(-> true (if (values (two)) nil))", "(->> (values (two)) (if true))", "(-> true (when (values (two))))",
	"(-?> true (if (values (two)) nil))", "(-?>> true (if true (values (two))))", "(if true (-> true (if (values (two)) nil)) nil)",
	"(if true (-?> true (if (values (two)) nil)) nil)", "(values (-> true (if (values (two)) nil)))", "(m)" } do
	local before = two .. "(macro m [] `(when true (values (two)))) "
	check(before .. "(local (a b) " .. value .. ") (+ a b)", 3)
	check(before .. "(let [(a b) " .. value .. "] (+ a b))", 3)
	check(before .. "(var (a b) " .. value .. ") (+ a b)", 3)
	check(before .. "(var (a b) (values 0 0)) (set (a b) " .. value .. ") (+ a b)", 3)
	check(before .. "(case " .. value .. " (a b) (+ a b))", 3)
end
count(two .. "(fn g [x] (if x (-> x (if (values (two)) nil)) nil)) (g true)", 2)
check(two .. "(local (a b) (-?> nil (if (values (two)) nil))) (.. (tostring a) (tostring b))", "nilnil")
-- A threading form is judged by the form that it stands for, however its steps nest
local paired = "(fn pair [x] (values x 2)) (macro via [f] `(,f)) (macro nest [f] `(-> ,f)) (macro chain [x f] `(-> ,x (-> ,f))) "
for _, value in { "(-> 1 (-> pair))", "(->> pair (->> 1))", "(-> 1 (->> pair))", "(-> 1 (via pair))", "(-> 1 (nest pair))",
	"(-?> 1 pair)", "(-?> 1 (-> pair))", "(-> 1 (-?> pair))", "(->> pair (-?>> 1))", "(chain 1 pair)" } do
	count(paired .. "(fn g [c] (if c (values " .. value .. ") nil)) (g true)", 2)
	check(paired .. "(local (a b) (if true (values " .. value .. ") nil)) (+ a b)", 3)
end
-- A nil-safe thread after other operands of values gives every result of its last step, and one
-- nil where a step stops it. The operands before it are evaluated first, each once.
local function gives(source, expected)
	local values = table.pack(evaluate(paired .. source))
	for i = 1, values.n do
		values[i] = tostring(values[i])
	end
	local got = table.concat(values, " ", 1, values.n)
	assert(got == expected, ("%s: expected %s, got %s"):format(source, expected, got))
end
for _, case in {
	{ "(-?> 1 pair)", "0 1 2", "0 nil nil" },
	{ "(-?>> 1 (math.max 0) pair)", "0 1 2", "0 nil nil" },
	{ "(-> 1 (-?> pair))", "0 1 2", "0 nil nil" },
	{ "(-?> 1 (-?> pair))", "0 1 2", "0 nil nil" },
} do
	for i, value in { case[1], (case[1]:gsub("1", "nil", 1)) } do
		local expected = case[i + 1]
		local values = "(values 0 " .. value .. ")"
		local arity = if i == 1 then expected else "0 nil"
		gives("(fn g [] " .. values .. ") (g)", arity)
		gives("(fn g [c] (if c " .. values .. " nil)) (g true)", arity)
		gives("(local (a b c) " .. values .. ") (values a b c)", expected)
		gives("(local (a b c) (if true " .. values .. " nil)) (values a b c)", expected)
		gives("(var (a b c) (values 7 8 9)) (set (a b c) " .. values .. ") (values a b c)", expected)
		gives("(local (a b c) (pick-values 3 " .. values .. ")) (values a b c)", expected)
		gives("(local (a b c) (-> 0 (values " .. value .. "))) (values a b c)", expected)
		if i == 1 then
			gives("(case " .. values .. " (a b c) (values a b c))", expected)
		end
	end
end
gives('(var seen "") (fn note [tag: string v: any] (set seen (.. seen tag)) v) '
	.. '(local (a b c d) (values (note :p :p) (note :q :q) (-?> (note :s 1) pair))) (values a b c d seen)', "p q 1 2 pqs")
gives('(var seen "") (fn note [tag: string v: any] (set seen (.. seen tag)) v) '
	.. '(local (a b c) (values (note :p :p) (-?> (note :s nil) pair))) (values a b c seen)', "p nil nil ps")
gives("(var n 1) (fn bump [x] (set n 9) (values x n)) (local (a b c) (values n (-?> 5 bump))) (values a b c)", "1 5 9")
gives("(local t {:x 1}) (fn change [x] (set t.x 9) (values x t.x)) (local (a b c) (values t.x (-?> 5 change))) (values a b c)",
	"1 5 9")
gives("(local (a b) (accumulate [(a b) (values 1 2) _ v (ipairs [1 2])] (values a (-?> (if (= v 2) nil v) pair)))) (values a b)",
	"1 nil")
gives("(local (a b c) (accumulate [(a b c) (values 1 2 3) _ _v (ipairs [1 2])] (values b (-?> a pair)))) (values a b c)",
	"1 2 2")

-- As the last item of values, (values ...) gives all its values, at any depth (#341)
do
	local functions = "(fn pair [x] (values x 2)) (fn show [...] (.. (select :# ...) \":\" (table.concat [...] \" \"))) "
	local function gives(value, expected)
		for _, source in {
			"((fn [f] (show (f 8 9))) (fn [...] " .. value .. "))",
			"((fn [f] (show (f 8 9))) (fn [...] (if true " .. value .. " 1)))",
			"((fn [f] (show (f 8 9))) (fn [...] (case 1 1 " .. value .. " _ 2)))",
			"((fn [f] (f 8 9)) (fn [...] (show " .. value .. ")))",
			"((fn [f] (f 8 9)) (fn [...] (show (table.unpack [" .. value .. "]))))",
		} do
			check(functions .. source, expected)
		end
	end
	gives("(values 0 (values 1 (values 2 3)))", "4:0 1 2 3")
	gives("(values (values 1 2))", "2:1 2")
	gives("(values 0 (values))", "1:0")
	gives("(values 0 (values (values)))", "1:0")
	gives("(values 0 (values (pair 1)))", "3:0 1 2")
	gives("(values 0 (values ...))", "3:0 8 9")
	-- An operand before an empty (values) still gives one value.
	gives("(values (pair 1) (values))", "1:1")
	gives("(values ... (values))", "1:8")
	gives("(values (-> 1 (pair)) (values))", "1:1")
	gives("(values 0 (pair 1) (values (values)))", "2:0 1")
	-- A thread that ends in values
	gives("(values :ok (-> 1 (math.abs) (values :ready)))", "3:ok 1 ready")
	gives("(values :ok (->> 1 (math.abs) (values :ready)))", "3:ok ready 1")
	gives("(values :ok (-> 1 (-> (values (values :a :b)))))", "4:ok 1 a b")
	-- A nil-safe thread gives them where its steps can run as statements.
	for _, source in {
		"(fn f [] (values :ok (-?> 1 (values :ready)))) (show (f))",
		"(fn f [] (values :ok (values (-?> 1 (values :ready))))) (show (f))",
		"(fn f [] (values :ok (-?> 1 (values (values :ready))))) (show (f))",
		"(local (a b c) (values :ok (-?> 1 (values :ready)))) (show a b c)",
		"(local (a b c) (values :ok (-> 1 (-?> (values :ready))))) (show a b c)",
	} do
		check(functions .. source, "3:ok 1 ready")
	end
	-- Several names and targets, and each operand once and in order
	check(functions .. "(local (a b c) (values 0 (values (pair 1)))) (show a b c)", "3:0 1 2")
	check(functions .. "(let [(a b c) (values 0 (values 1 (values 2)))] (show a b c))", "3:0 1 2")
	check(functions .. "(var a 9) (var b 9) (var c 9) (set (a b c) (if true (values 1 (values)) (values 2 3 4))) (show a b c)",
		"3:1")
	check(functions .. "(var seen \"\") (fn t [x] (set seen (.. seen x)) x) "
		.. "(show (values (t 1) (values (t 2) (values (t 3))))) seen", "123")
	check(functions .. "(var x 1) (show (values x (values (do (set x 2) x) (values (do (set x 3) x)))))", "3:1 2 3")
	-- Before another item, (values ...) is what it was.
	rejects("(print (values (values 1 2) 3))", "values with other than one value")
	rejects("(print (values 1 (values 2 3) (values)))", "values with other than one value")
	rejects("(print (+ (values (values 1 2)) 1))", "values with other than one value")
end

-- A branch with an empty nested values is lowered as the same values without it (#341)
do
	local pair = "(fn pair [] (values 1 2)) "
	for _, value in { "(values 3)", "(values 3 (values))", "(values 3 (values (values)))", "(values (values 3 (values)))" } do
		check(pair .. "(fn f [q] (if q " .. value .. " (pair))) (select :# (f false))", 1)
		check(pair .. "(fn f [q] (when q " .. value .. ")) (select :# (f true))", 1)
		check(pair .. "(local (a b) (if false " .. value .. " (pair))) (.. a (tostring b))", "1nil")
	end
	-- What macroexpand and macrodebug show keeps the values as written.
	local shown = "(macro shown [f] (view (macroexpand f))) "
	check(shown .. "(shown (print 1 (values 2 (values 3))))", "(print 1 (values 2 (values 3)))")
	check("(macrodebug (print 1 (values 2 (values))) true)", "(print 1 (values 2 (values)))")
	check("(macro same [f] (macroexpand f)) (select :# (same (values 3 (values))))", 1)
end

-- The operand before an empty last one gives one value, also a call or "..." (#341)
do
	local pair = "(fn pair [] (values 1 2)) "
	for _, empty in { "(values)", "(values (values))", "(pick-values 0 (pair))" } do
		check(pair .. "(fn n [...] (select :# ... " .. empty .. ")) (+ (n 7 8) (* 10 (n 7 8 9)))", 11)
		check(pair .. "(select :# (pair) " .. empty .. ")", 1)
		check(pair .. "(# [(pair) " .. empty .. "])", 1)
	end
end

-- values are joined only where they are judged or compiled: everything else is as it was (#341)
do
	check("(comment (values 1 (-> 0 ()))) 7", 7)
	rejects("(print (values (values 1 (values)) 2))", "values with other than one value")
	rejects("(local x: (values number (-> 0 ())) 1)", "a type pack (values ...) is only allowed as a result type")
	rejects("(local v (values 3 (values)))", "values with other than one value")
end

-- (values x (values)) is one value, and where x is an error before the last operand, so is this (#341)
do
	local pair = "(fn pair [] (values 1 2)) (local q (> (math.random) -1)) "
	-- How many values each branch of an if gives, with x in the one and (pair) in the other.
	local function counts(x: string, value: string, expected: string)
		for _, last in { value:format(x), ("(values %s)"):format(value:format(x)) } do
			check(pair .. "(fn f [p ...] (if p " .. last .. " (pair))) "
				.. "(.. (select :# (f true 8 7)) (select :# (f false 8 7)))", expected)
		end
	end
	local empty = "(values %s (values))"
	-- The other branch is cut to one value where the if is a Luau expression, and keeps both where
	-- x takes statements, as with any branch that does.
	for _, x in { "(pair)", "...", "(-> 1 (pair))", "(if q (values (pair)) 0)", "(-> 5 (values))", "(values (pair))",
		"(pick-values 1 (pair))", "7" } do
		counts(x, empty, "11")
	end
	for _, x in { "(-?> 1 (pair))", "(when q (values (pair)))", "(case q true (values (pair)) _ 0)", "(let [z 1] (pair))",
		"(do (values (pair)))", "(pick-values 2 (pair))", "(accumulate [(a b) (values 1 2) _ _v [1]] (values a b))" } do
		counts(x, empty, "12")
	end
	counts("(if true (values (pair)) 0)", "(values (values %s (values (values))))", "11")
	-- The same in a when, a case, a let and a do, and in an if that is an argument.
	local inner = "(values (if q (values (pair)) 0) (values))"
	for _, body in {
		"(when p " .. inner .. ")",
		"(case p true " .. inner .. " _ 0)",
		"(let [z 1] " .. inner .. ")",
		"(do " .. inner .. ")",
		"(+ 0 (if p " .. inner .. " 0))",
		"(if p (if p " .. inner .. " (pair)) (pair))",
		"(values (if p (values 1 (values)) (pair)))",
	} do
		check(pair .. "(fn f [p] " .. body .. ") (select :# (f true))", 1)
	end
	-- An operand that cannot stand before the last one.
	for _, x in { "(if q (values 5 6) 0)", "(if q (values) 0)", "(when q (values 5 6))", "(do (values 5 6))", "(-> 5 (values 6))",
		"(-?> 1 (values 5))", "(values (values 5 6))", "(values (values 3 (values)))", "(values)" } do
		local value = ("(values %s (values))"):format(x)
		for _, source in { "(print " .. value .. ")", "(fn f [p] (if p " .. value .. " 0))", "(fn f [p] (when p " .. value .. "))" } do
			rejects(pair .. source, "values with other than one value")
		end
	end
end

-- break and continue in a value inside a loop say what to change (#342)
for _, word in { "break", "continue" } do
	local leave = "(" .. word .. ")"
	local statement = leave .. " must be a statement, not part of an expression"
	local outside = leave .. " must be inside a while, for or each body in the same function"
	for _, form in {
		"(local (a b) (if true VALUE (values 1 2)))",
		"(let [(a b) (if true (values 1 2) VALUE)] a)",
		"(var a 0) (var b 0) (set (a b) (if true VALUE (values 1 2)))",
		"(var a 0) (var b 0) (set (a b) (case 1 1 VALUE _ 2))",
		"(local (a b) (-?> 1 (values (case 1 1 VALUE _ 2))))",
		"(local a (case 1 1 VALUE _ 2))",
		"(print (case 1 1 VALUE _ 2))",
	} do
		local value = form:gsub("VALUE", leave)
		rejects("(for [i 1 2] " .. value .. ")", statement)
		rejects(value, outside)
		rejects("(for [i 1 2] (fn f [] " .. value .. "))", outside)
	end
end

-- A set of several targets that takes temporaries keeps them in a do block, so that they do not
-- add up to Luau's limit of 200 locals
local many: {string} = {}
for i = 1, 12 do
	many[i] = "x" .. i
end
local twelve = "(" .. table.concat(many, " ") .. ")"
for _, case in {
	{ "(if false (values (pair 1)) 1)", "1 nil nil" },
	{ "(if true (values (pair 1)) 1)", "1 2 nil" },
	{ "(when true (values (pair 1)))", "1 2 nil" },
	{ "(-> true (if (values (pair 1)) 1))", "1 2 nil" },
	{ "(values 0 (-?> 1 pair))", "0 1 2" },
	{ "(pick-values 2 (if true (values (pair 1)) 1))", "1 2 nil" },
	{ "(values 0 (pick-values 2 (if true (values (pair 1)) 1)))", "0 1 2" },
} do
	local sets = string.rep("(set " .. twelve .. " " .. case[1] .. ") ", 20)
	gives("(fn f [] (var " .. twelve .. " (values 0 0)) " .. sets .. "(values x1 x2 x3)) (f)", case[2])
end
-- Dotted and indexed targets are read first and once, then the value, then all are assigned
local targeted = '(var seen "") (fn note [tag: string v: any] (set seen (.. seen tag)) v) (fn four [] (values 1 2 3 4)) '
	.. "(local t {:a 0 :b {:c 0}}) (local u [0 0]) (fn f [] "
	.. string.rep("(set (t.a t.b.c (. u (note :i 1)) (. u (note :j 2))) (if (note :v true) (values (four)) 0)) ", 40)
	.. "(values t.a t.b.c (. u 1) (. u 2) seen)) (f)"
gives(targeted, "1 2 3 4 " .. string.rep("ijv", 40))
-- As the last form of a function, the set gives what it gave before
local last = "(var (a b) (values 0 0)) (fn g [] (set (a b) (if true (values (pair 1)) 0))) "
gives(last .. "(local n (select :# (g))) (values n a b)", "1 1 2")
gives((last:gsub("%(fn g %[%]", "(fn g [] -> (values)")) .. "(local n (select :# (g))) (values n a b)", "0 1 2")
-- A set that takes no temporary of this kind has no block of its own
assert(not taro.compile("(var (a b) (values 0 0)) (set (a b) (if true 1 2)) a", "set"):find("\ndo\n", 1, true))
assert(not taro.compile(paired .. "(var (a b) (values 0 0)) (set (a b) (pair 1)) a", "set"):find("\ndo\n", 1, true))

-- One name takes no temporary, so the numbers of the ones that follow do not move
emits(paired .. "(local (a) (values 0 (-?> 1 pair))) a", "local __taro_tmp1\nlocal __taro_tmp2 = 1\n")
-- The stop path of a declared result is a plain nil, for Luau to judge
emits(paired .. "(fn g [n] -> (values number number) (values 0 (-?> n pair))) g", "return 0, nil\n")
emits(paired .. "(fn g [n] (values 0 (-?> n pair))) g", "return 0, (nil :: any)\n")
emits(paired .. "(fn g [n] -> (values number number) ((fn [] (values 0 (-?> n pair))))) g", "return 0, (nil :: any)\n")

-- Where one value is wanted, a branch gives the first
check(two .. "(+ 10 (if true (values (two)) 0))", 11)
count(two .. "(local a (if true (values (two)) nil)) a", 1)
emits("(fn g [c x] (if c (values x) nil))", "return (if c then x else nil)")
emits(two .. "(+ 10 (if true (values (two)) 0))", "(10 + (if true then (two()) else 0))")
-- Parenthesized loop bindings (#76)
check("(var s \"\") (each [(i v) (ipairs [:a :b])] (set s (.. s i v))) s", "1a2b")
check("(var s 0) (each [(i v) (ipairs [1 2 3]) &until (> i 2)] (set s (+ s v))) s", 3)
check("(var s 0) (each [(i: number [a b]) (ipairs [[1 2] [3 4]])] (set s (+ s i a b))) s", 13)
check("(. (icollect [(_ v) (ipairs [1 2])] (* v 2)) 2)", 4)
check("(. (collect [(k v) (pairs {:a :b})] (values v k)) :b)", "a")
check("(accumulate [s 0 (_ v) (ipairs [1 2 3])] (+ s v))", 6)
check("(local (lo hi) (accumulate [(lo hi) (values 9 0) (_ v) (ipairs [3 5])] (values (math.min lo v) (math.max hi v)))) (.. lo hi)", "35")
emits("(each [(k v) (pairs {})] (print k v))", "for k, v in pairs({}) do")
rejects("(each [() (pairs {})] 1)", "each expects names in its binding list")
rejects("(each [(k v)] 1)", "each expects [name ... iterator]")
rejects("(each [(k k) (pairs {})] 1)", "duplicate binding k")
rejects("(local s \"\") s:rep", "must be called")
check("(local t [(fn [self] 9)]) (: t 1)", 9)
-- The compiler adds as many nils as the declared pack has types, and none for (values) (#294, #299)
do
	local none = "-> (values)"
	local two = "-> (values number? string?)"
	for _, body in { "(each [_ v (ipairs [x])] v)", "(while (> n 9) (set n 0))", "(for [i 1 0] i)", "(local y x)",
		"(when (> x 9) nil)", "(if (> x 9) nil)", "(-?> (if (> x 9) x) (tostring))",
		"(comment :c)", "" } do
		count("(fn f [x: number] " .. none .. " (var n x) " .. body .. ") (f 1)", 0)
		count("(fn f [x: number] " .. two .. " (var n x) " .. body .. ") (f 1)", 2)
	end
	for _, source in {
		"(case x 9 nil)", "(match x 9 nil)",
		"(match-try x 1 2 2 nil)", "(case-try x 1 (values true 2) (true 3) nil)", "(case-try x 9 nil (catch 8 nil))",
		"(case x 9 nil) (local y 1)", "(case x y (if (> y 9) nil))", "(if (> x 9) nil (> x 0) (values) nil)",
	} do
		count("(fn f [x: number] " .. none .. " " .. source .. ") (f 3)", 0)
	end
	-- An inner function has its own declared result.
	local raises = "(fn f [] " .. none .. " (fn g [] -> number (case 0 1 2)) (g)) (f)"
	local ok, err = pcall(evaluate, raises)
	assert(not ok and tostring(err):find("no case matched", 1, true), tostring(err))
	count("(fn f [] -> number (fn g [] " .. none .. " (case 0 1 nil)) (g) 1) (f)", 1)
	count("(fn f [] " .. two .. " (fn g [] (when false 1)) (g)) (local a (f)) a", 1)
	-- A comment yields no value, also as a branch.
	for _, body in { "(if x (comment :c) (error :e))", "(if (not x) (error :e) (comment :c))", "(when x (comment :c))",
		"(if x (comment :c))", "(if x (if x (comment :c)) (error :e))", "(when x (if x (comment :c) (error :e)))",
		"(if x (do (comment :c)) (error :e))" } do
		count("(fn f [x] " .. none .. " " .. body .. ") (f true)", 0)
		count("(fn f [x] " .. two .. " " .. body .. ") (f true)", 2)
		count("(fn f [x] -> (values ...number) " .. body .. ") (f true)", 0)
	end
	-- Where a branch can lack a value, a variadic pack still takes one value from each other branch.
	local read = "(fn read [] -> (values number number) (values 1 2)) (local t {:read read}) "
	for _, body in { "(if x (read) 0)", "(if x (read))", "(when x (read))", "(if x (if x (read)) (read))",
		"(if x (comment :c) (read))", "(if (not x) (comment :c) (t.read))", "(if x (pick-values 2 (read)) 0)",
		"(if x ...)", "(when x ...)" } do
		local arity = if body:find("pick-values", 1, true) then 2 else 1
		local called = if body == "(if x (comment :c) (read))" then "(f false)" else "(f true 3 4)"
		count(read .. "(fn f [x ...] -> (values ...number) " .. body .. ") " .. called, arity)
	end
	-- Where a branch spreads, the form is no one expression, so a bare call beside it keeps every
	-- result, however the spreading branch is written.
	local spread = "(fn pair [] -> (values number number) (values 1 2)) (fn f [x y] -> (values ...number) "
	for _, first in { "(values (pair))", "(values 1 2)", "(-> (pair) values)" } do
		for _, case in {
			{ "(if x A y (pair))", "(f false true)" }, { "(if x A y (pair) 0)", "(f false true)" },
			{ "(if x (if y A) (pair))", "(f false)" }, { "(if x (pair) (when y A))", "(f true)" },
			{ "(if x (pair) y A)", "(f true)" }, { "(when x (if y A (pair)))", "(f true false)" },
			{ "(when x A)", "(f true)" }, { "(if x (when y A) y (pair))", "(f false true)" },
		} do
			count(spread .. (case[1]:gsub("A", first)) .. ") " .. case[2], 2)
		end
	end
	-- A threading form that is a branch counts as what it expands to, so the code is the same.
	local define = "(fn pair [] -> (values number number) (values 1 2)) (fn add [a b] (values a b)) "
	count(define .. "(fn f [x y] -> (values ...number?) (when x (-> y (if 42)))) (f true false)", 0)
	count(define .. "(fn f [x] -> (values ...number) (when x (-> (pair) values))) (f true)", 2)
	count(define .. "(fn f [x ...] -> (values ...number) (when x (-> ...))) (f true 1 2)", 1)
	count(define .. "(fn f [x ...] -> (values ...number) (when x (->> ...))) (f true)", 1)
	local spellings = {
		{ "(-> y (if 42))", "(if y 42)" }, { "(->> 42 (if y))", "(if y 42)" }, { "(-> y)", "y" },
		{ "(-> (pair) values)", "(values (pair))" }, { "(-> (pair) (values))", "(values (pair))" },
		{ "(-> (pair) (-> values))", "(values (pair))" }, { "(-> (-> (pair) values))", "(values (pair))" },
		{ "(-> 1 (values 2))", "(values 1 2)" }, { "(-> ...)", "..." }, { "(->> ...)", "..." },
		{ "(-> (pair))", "(pair)" }, { "(->> 2 (add 1))", "(add 1 2)" }, { "(-> :c (comment))", "(comment :c)" },
		{ "(-> y (when (pair)))", "(when y (pair))" }, { "(-> (if y 1))", "(if y 1)" },
		{ "(-> y (if (-> (pair) values)))", "(if y (values (pair)))" },
		{ "(-> y (if (-> ...) (-> (pair))))", "(if y ... (pair))" },
		{ "(-> 2 (pick-values (pair)))", "(pick-values 2 (pair))" },
	}
	for _, pack in { "(values)", "(values number? number?)", "(values ...number?)" } do
		for _, wrapper in { "(when x %s)", "(if x %s)", "(if x %s 0)", "(if (not x) 0 %s)", "(if x (if y %s) 0)",
			"(if x (if y %s 0))", "(if x (when y %s))", "(if x %s (pair))", "(when x (do %s))",
			"(if x (let [z 1] %s))", "(case x true %s _ 0)" } do
			for _, spelled in spellings do
				local function compiled(form)
					local source = define .. "(fn f [x y ...] -> " .. pack .. " " .. wrapper:format(form) .. ") f"
					return taro.compile(source, "case.taro")
				end
				assert(compiled(spelled[1]) == compiled(spelled[2]),
					pack .. " " .. wrapper:format(spelled[1]) .. " is not compiled as " .. spelled[2])
			end
		end
	end
	-- A variadic type is not counted, and what case-try gives back is a value of it.
	count("(fn f [x: number] -> (values ...number) (when (> x 9) x)) (f 1)", 0)
	count("(fn f [x: number] -> (values number? ...string) (when (> x 9) x)) (f 1)", 1)
	count("(fn f [x: number] -> (values ...number) (match-try x 1 2)) (f 3)", 1)
	emits("(fn f [x] -> number? (while x (g)))", "end\n\treturn nil")
	emits("(fn f [x] -> (values) (when x (g)))", "if x then\n\t\treturn g()\n\tend\nend")
end

-- Function field names that are not Luau identifiers (#107)
check("(local M {}) (fn M.my-f [x: number] (+ x 1)) (M.my-f 2)", 3)
check("(local M {}) (fn M.empty? [s: string] -> boolean (= s \"\")) (M.empty? \"\")", true)
check("(local M {:n 1}) (fn M:add! [by: number] (set self.n (+ self.n by)) self.n) (: M :add! 2)", 3)
check("(local t {:a-b {}}) (fn t.a-b.c [] 4) (t.a-b.c)", 4)
check("(local M {}) (fn M.id-of<T> [x: T] -> T x) (M.id-of 5)", 5)
emits("(local M {}) (fn M.my-f [] 1)", 'M["my-f"] = function()')
emits("(local M {}) (fn M:add! [by: number] by)", 'M["add!"] = function(self, by: number)')
emits("(local t {:a-b {}}) (fn t.a-b.c [] 4)", 't["a-b"].c = function()')
for _, name in { ":x.y", ":x:y", "nil.x", "true:x", "...:x" } do
	rejects("(fn " .. name .. " [] 1)", "case.taro:1:5: expected a binding name")
end
emits("(local M {}) (fn M.id-of<T> [x: T] -> T x)", 'M["id-of"] = function<T>(x: T): T')
rejects("(local M {}) (fn M.1x [] 1)", "invalid field in M.1x")
rejects("(local M {}) (fn M:f-x [self] 1)", "duplicate parameter self")
rejects("(local M {}) (fn M:f [self] 1)", "duplicate parameter self")
rejects("(var 1 2)", "expected a binding name")
-- A typed var with no value, for forward references (#123)
emits("(var f: number)", "local f: number")
emits("(var f: (-> [number] number))", "local f: ((number) -> number)")
check("(var f: number) (set f 2) (+ f 1)", 3)
check("(var g: (-> [number] number)) (fn h [n: number] -> number (if (> n 0) (g (- n 1)) 0)) (set g (fn [n: number] -> number (+ 1 (h n)))) (h 3)", 3)
rejects("(var f)", "var expects a name and a value")
rejects("(local f: number)", "local expects exactly one value")
rejects("(var [a b]: [number])", "var expects exactly one value")
-- Indexer types
assert(taro.compile("(local m: {[string] number :n number} {:n 1}) m"):find("local m: {[string]: number, n: number} = ", 1, true))
-- A string names a field that a keyword cannot (#229).
emits([[(type-alias R {"$ref" string "first name" string? "id" number})]],
	[[type R = {["$ref"]: string, ["first name"]: string?, id: number}]])
check([[(type-alias R {"$ref" string}) (local r: R {"$ref" "#"}) (. r "$ref")]], "#")
rejects([[(type-alias R {:a string "a" string})]], "duplicate record field a")
rejects("(local m: {[string] number [number] string} {}) m", "one indexer")
rejects("(local m: {[string number] number} {}) m", "one indexer")
-- Types written as in Luau point at Taro's spelling (#128).
-- Arrays and maps can be written as in Luau (#292).
emits("(fn walk [out: {number}] -> {number} out)", "local function walk(out: {number}): {number}")
emits("(type-alias Nums {{number}})", "type Nums = {{number}}")
emits("(type-alias T (| {number} {(-> [{any}] {geo.Point})} nil))", "type T = ({number} | {(({any}) -> {geo.Point})} | nil)")
emits("(local m: {[string]: number} {}) m", "local m: {[string]: number} = {}")
emits("(type-alias M {:n number [string]: {[number]: string?}})", "type M = {n: number, [string]: {[number]: string?}}")
emits("(type-alias M {[string]: number :n number})", "type M = {[string]: number, n: number}")
emits("(fn first<T> [xs: {T}] -> (values {T} number) (values xs 1))", "local function first<T>(xs: {T}): ({T}, number)")
emits("(print (:: [] {number}))", "{} :: {number}")
emits("(macro typed [x] `(:: ,x {number})) (print (typed []))", "{} :: {number}")
-- A colon that touches the bracket is Luau's, and one after a space starts a keyword.
emits("(type-alias M {[string]:number :n {[number]:geo.Point?}})", "type M = {[string]: number, n: {[number]: geo.Point?}}")
emits("(type-alias M {[string]::circle})", 'type M = {[string]: "circle"}')
emits("(type-alias M {[string] :circle})", 'type M = {[string]: "circle"}')
emits("(macro typed [x k] `(:: ,x {[,k]:number})) (print (typed {} string))", "{[string]: number}")
emits("(macro typed [x] `(:: ,x {[string] :number})) (print (typed {}))", '{[string]: "number"}')
emits("(macro same [x] x) (print (same (:: {} {[string]:number})))", "{[string]: number}")
check("(local k :a) (. {k :b [1]:c} k)", "b")
-- These meant something before, and still do.
emits("(type-alias M {})", "type M = {}")
check("(macro count [t] (# t.items)) (+ (count {a}) (count {[a]: b}))", 4)
rejects("(local x {a})", "map expects key/value pairs")
-- A field without its type, or an array of one string.
rejects("(type-alias T {:name})", "an array of :name is [:name]")
rejects("(type-alias T {\"name\"})", "an array of \"name\" is [\"name\"]")
rejects("(type-alias T {name: })", "expects field/type pairs")
rejects("(type-alias T {name:string})", "a field is written :name string")
rejects("(type-alias T {T...})", "stands for several values")
rejects("(type-alias T {[string number]: any})", "one indexer")
rejects("(type-alias T {[string]: number [number]: number})", "one indexer")
rejects("(type-alias T {[string]:})", "expects field/type pairs")
rejects("(local x: {n: number} 1)", "a field is written :n number")
rejects("(local x: number | string 1)", "a union is written (| number string)")
rejects("(fn f [x: number | string] x)", "a union is written (| number string)")
rejects("(fn f [] -> number | string 1)", "a union is written (| number string)")
rejects("(type-alias T number | string)", "a union is written (| number string)")
rejects("(local x: (number | string) 1)", "a union is written (| number string)")
rejects("(local x: {:v number | string} 1)", "a union is written (| number string)")
rejects("(local x: Left & Right 1)", "an intersection is written (& Left Right)")
rejects("(type-alias T Left & Right)", "an intersection is written (& Left Right)")
rejects("(fn f [x: Left & Right] x)", "an intersection is written (& Left Right)")
-- In a pattern, & after a type starts the rest, which can have a type too.
check("(let [[h: number & r: [number]] [1 2 3]] (+ (* 10 h) (length r)))", 12)
check("(let [[h: number & r: [number] &as all] [1 2 3]] (+ (* 10 h) (length r) (length all)))", 15)
check("(let [[h: number & [a b]: [number]] [1 2 3]] (+ (* 100 h) (* 10 a) b))", 123)
rejects("(accumulate [(a b) (values) _ v (ipairs [1])] (values v v))", "accumulate expects an initial value")
rejects("(local f: (number) -> string print)", "a function type is written (-> [number] string)")
rejects("(local f: ((number) -> string) print)", "a function type is written (-> [number] string)")
rejects("(local f: (-> (number) string) print)", "a function type is written (-> [number] string)")
rejects("(fn apply [f: (number) -> string] f)", "a function type is written (-> [number] string)")
rejects("(local x: Box<number> 1)", "a generic type is written (of Box number)")
rejects("(local x: Map<string, number> 1)", "a generic type is written (of Map string number)")
rejects("(local x: Box<number>? nil)", "expected a Luau type name")
check("(local x: (| number string) 1) x", 1)
check("(local m: {[string] number} {}) (# m)", 0)
check("(local f: (-> [number] string) tostring) (f 1)", "1")
-- Destructuring
check("(let [[a b] [1 2]] (+ a b))", 3)
check("(let [[a _ c] [1 2 3]] (+ a c))", 4)
check("(let [[a & rest] [1 2 3]] (+ a (# rest) (. rest 2)))", 6)
check("(let [[a b &as all] [1 2 3]] (+ a b (# all)))", 6)
check("(let [[a & [b c]] [1 2 3]] (+ a b c))", 6)
check("(local [a: number & rest] [1 2 3]) (+ a (# rest))", 3)
check("(let [[a: number & rest &as all] [1 2 3]] (+ a (# rest) (# all)))", 6)
check("(var n 0) (each [_ [a: number & r] (ipairs [[1 2]])] (set n (+ a (# r)))) n", 2)
check("(fn f [[a: number & rest]: [number]] (+ a (# rest))) (f [1 2])", 2)
check("(let [[[a b]: [number] & rest] [[1 2] 3]] (+ a b (# rest)))", 4)
check("(let [{:x x :y y} {:x 1 :y 2}] (- x y))", -1)
check("(let [{: x : my-y} {:x 1 :my-y 5}] (+ x my-y))", 6)
check("(let [{:x x &as p} {:x 1 :z 9}] (+ x p.z))", 10)
check("(let [{1 one \"k k\" kk} {1 10 \"k k\" 20}] (+ one kk))", 30)
check("(let [{:pos [x y]} {:pos [3 4]}] (* x y))", 12)
check("(let [[{:n a} {:n b}] [{:n 1} {:n 2}]] (+ a b))", 3)
check("(local [a b] [5 6]) (* a b)", 30)
check("(var [a b] [5 6]) (set a 1) (+ a b)", 7)
check("(fn f [[a b] {: c}] (+ a b c)) (f [1 2] {:c 3})", 6)
check("((fn [{:x x} y] (+ x y)) {:x 1} 2)", 3)
check("(var n 0) (each [_ [a b] (ipairs [[1 2] [3 4]])] (set n (+ n (* a b)))) n", 14)
check("(var n 0) (each [_ {:v v} [{:v 2} {:v 5}]] (set n (+ n v))) n", 7)
check("(let [x 1 [x y] [x 2]] (+ x y))", 3)
check("(let [[a] (string.split \"p,q\" \",\")] a)", "p")
rejects("(let [[a a] [1 2]] a)", "duplicate binding a")
rejects("(fn f [a [a]] a)", "duplicate binding a")
rejects("(let [[a &] [1]] a)", "& expects a rest pattern")
rejects("(let [[a & b c] [1]] a)", "& expects one rest pattern at the end")
rejects("(let [[a &as] [1]] a)", "&as expects one name")
rejects("(let [{:a} {}] 1)", "map pattern expects key/pattern pairs")
rejects("(let [{: [a]} {}] 1)", "shorthand expects a name")
rejects("(let [[1] [1]] 1)", "expected a binding name")
rejects("(local [a]: number) a", "expects exactly one value")
assert(not taro.compile("(let [[a b] [1 2]] (+ a b))"):find("function()", 1, true))
-- Varargs
check("(fn count [...] (select \"#\" ...)) (count 1 nil 3)", 3)
check("(fn second [_ ...] (. [...] 1)) (second 1 2 3)", 2)
check("(fn sum [...] (var n 0) (each [_ x (ipairs [...])] (set n (+ n x))) n) (sum 1 2 3)", 6)
check("(fn pass [...] (select \"#\" ...)) (fn outer [...] (pass 0 ...)) (outer 1 2)", 3)
check("(fn last [...] ...) (select \"#\" (last 1 2))", 2)
check("(fn last [...] ...) (select \"#\" (last 1 2) 0)", 2)
check("(fn f [...] (+ 1 (do (local t [...]) (# t)))) (f :a :b)", 3)
check("(fn f [...] (let [[a b] [...]] (.. a b))) (f :x :y)", "xy")
check("(fn f [a ...] (when a (select \"#\" ...))) (f true 1 2)", 2)
check("(local M {}) (fn M:f [...] (select \"#\" ...)) (M:f 1 2)", 2)
check("(select \"#\" ...)", 0)
assert(taro.compile("(fn f [...: number] ...)"):find("local function f(...: number)", 1, true))
check("(fn f [...] (+ 1 (do ...))) (f 2 3)", 3)
assert(not taro.compile("(fn f [...] (+ 1 (do ...)))"):find("(function(", 1, true), "no wrapper around ...")
rejects("(fn f [] ...)", "... is only available in a function that takes ...")
rejects("(fn f [...] (fn g [] ...))", "... is only available in a function that takes ...")
rejects("(fn f [... a] a)", "... must be the last parameter")
rejects("(fn f [... ...] 1)", "... must be the last parameter")
rejects("(let [... 1] 1)", "expected a binding name")
rejects("(fn f [...] (set ... 1))", "set expects a var")
-- Multiple values
check("(fn divmod [a b] (values (// a b) (% a b))) (local (q r) (divmod 7 2)) (.. q r)", "31")
check("(fn two [] (values 1 2)) (select \"#\" (two))", 2)
check("(fn two [] (values 1 2)) (select \"#\" (pick-values 1 (two)))", 1)
check("(fn two [] (values 1 2)) (+ (two) (two))", 2)
check("(fn two [] (values 1 2)) (# [(two)])", 2)
check("(fn two [] (values 1 2)) (# [(two) (two)])", 3)
check("(fn two [] (values 1 2)) (fn wrap [] (two)) (local (a b) (wrap)) (+ a b)", 3)
local function count(source: string): number
	local chunk = loadstring(taro.compile(source, "case.taro"))
	assert(chunk)
	return select("#", chunk())
end
assert(count("(fn none [] (values)) (none)") == 0, "tail call returns no values")
assert(count("(fn two [] (values 1 2)) (fn wrap [] (two)) (wrap)") == 2, "tail calls keep every value")
assert(count("(values 1 2 3)") == 3)
check("(fn f [] (values 1 (values 2))) (local (a b) (f)) (+ a b)", 3)
check("(local (ok err) (pcall error :boom)) (.. (tostring ok) err)", "falseboom")
check("(let [(ok n) (pcall (fn [] 4))] (if ok n 0))", 4)
check("(var (a b) (values 1 2)) (set (a b) (values b a)) (.. a b)", "21")
check("(local t {}) (set (t.x (. t :y)) (values 1 2)) (+ t.x t.y)", 3)
check("(local (_ second _) (values 1 2 3)) second", 2)
check("(local (ok [x y]) (pcall (fn [] [5 6]))) (* x y)", 30)
check("(fn f [...] (local (a b) ...) (.. a b)) (f :p :q :r)", "pq")
check("(+ 1 (values 2))", 3)
check("(local (a b) (values 1)) (= b nil)", true)
check("(fn f [] (if true (values 1 2) 0)) (local (a b) (f)) (+ a b)", 3)
assert(taro.compile("(fn f [] -> (values number string) (values 1 :a))"):find("local function f(): (number, string)", 1, true))
assert(taro.compile("(local g: (-> [number ...string] (values ...number)) print)"):find("((number, ...string) -> (...number))", 1, true))
assert(taro.compile("(fn f [] (values))"):find("\n\treturn\nend", 1, true))
rejects("(+ 1 (values 2 3))", "values with other than one value")
rejects("(local x (values 1 2)) x", "values with other than one value")
rejects("(local (a a) (values 1 2)) a", "duplicate binding a")
rejects("(local () 1) 1", "expected names and a value")
rejects("(local (a) (values)) a", "expected names and a value")
reports("(local (a b) (values 1 2)) (set (a b) 1)", {
	"1:34: cannot set a; declare it with var", "1:36: cannot set b; declare it with var",
})
rejects("(var a 1) (set (a) (values))", "set expects at least one value")
rejects("(local values 1) values", "cannot bind reserved form values")
rejects("(local x: (values number string) 1) x", "only allowed as a result type")
rejects("(fn f [] -> (values ...number string) 1)", "only the last type can be variadic")
-- Type parameters that stand for several values (#258)
check("(fn twice<T...> [use: (-> [number] T...)] -> T... (use 2)) (+ (select \"#\" (twice (fn [n: number] (values)))) (select \"#\" (twice #(values $ $))))", 2)
rejects("(fn f<T...,U> [] 1)", "generic parameter 'U' goes before those with ...")
rejects("(fn f<T,T...> [] 1)", "invalid or duplicate generic parameter 'T...'")
rejects("(fn f<...> [] 1)", "invalid or duplicate generic parameter '...'")
rejects("(fn f<T...> [x: T...] 1)", "T... stands for several values")
rejects("(fn f<T...> [x: (-> [T... number] nil)] 1)", "only the last type can stand for several values")
-- case and match
check("(case 2 1 :one 2 :two _ :many)", "two")
check("(case 9 1 :one 2 :two _ :many)", "many")
check("(case 9 1 :one)", nil)
check("(case :b :a 1 :b 2)", 2)
check("(case nil nil :nil _ :other)", "nil")
check("(case false true 1 false 2)", 2)
check("(case [1 2] [a b] (+ a b))", 3)
check("(case [1] [a b] :two [a] :one)", "one")
check("(case [1] [a ?b] (= b nil))", true)
check("(case [1 1] [x x] :same _ :different)", "same")
check("(case [1 2] [x x] :same _ :different)", "different")
-- A name as the last clause does not match nil, and the case gives nil then.
check("(fn f [x] (local y (case x 1 :one z z)) y) (f nil)", nil)
check("(fn f [x] (local y (case x {:a 1 : b} b z :z)) y) (f nil)", nil)
check("(fn f [x] (local y (case x {:a 1 : b} b z (when (= z 2) :two))) y) (.. (f 2) (tostring (f 3)) (f {:a 1 :b :b}))", "twonilb")
-- A name of the pattern can be the name of the value, or of a key in a later path (#200).
check("(local xs [[1 2] 9]) (case xs [xs y] (+ (* 10 (# xs)) y))", 29)
check("(local p {:a 1 :b 2}) (match p {:a ?p :b q} (+ (* 10 p) q))", 12)
check("(local xs [[1 2 3 4] 9]) (case xs [xs & r] (+ (* 10 (# xs)) (# r)))", 41)
check("(local k :z) (local t {:a :A :z :Z}) (case t {:a k k t} (.. k t))", "AZ")
check("(local x [[1 2] 9]) (case-try x [x y] [y x] [a x] (+ a (# x)))", 11)
assert(taro.compile("(local xs [1 2]) (case xs [y xs] (+ y xs))"):find("local y = xs%[1%]\n%s*local xs = xs%[2%]"))
-- A guard reads the value through its name, so a name bound in the guard cannot hide it.
check("(local xs [1 9]) (case xs (where [x _] (= 3 ((fn [xs] (+ x xs)) 2))) x)", 1)
check("(local xs [1 9]) (case xs (where [x _] (let [xs 2] (= 3 (+ x xs)))) x)", 1)
check("(local xs [1 9]) (case xs (where [x _] (case 2 xs (= 3 (+ x xs)))) x)", 1)
-- A method in a guard binds self, by its name in Luau or in a field that Luau cannot name.
check("(local self [1]) (local m [9]) (case self (where [x] (do (fn m:get [] (+ (* 10 x) (. self 1))) (= (m:get) 19))) :ok)", "ok")
check("(local self [1]) (local m [9]) (case self (where [x] (do (fn m:get-it [] (+ (* 10 x) (. self 1))) (= ((. m :get-it) m) 19))) :ok)", "ok")
rejects("(local self [1]) (case self (where [x] (do (fn self:get [self] x) true)) 1)", "duplicate parameter self")
check("(case [1 2 3] [a & rest] (+ a (# rest)))", 3)
check("(case [1 2] [a &as all] (# all))", 2)
-- The rest of the array is built once in a clause, and not to test a plain name (#203).
for source, copies in {
	["(fn f [xs] (case xs [x & more] (+ x (# more)) _ 0)) (f [1 2 3])"] = 1,
	["(fn f [xs] (case xs [x & [y z]] (+ x y z) _ 0)) (f [1 2 3])"] = 1,
	["(fn f [xs] (case xs [x & [y & more]] (+ x y (# more)) _ 0)) (f [1 2 3])"] = 2,
	["(fn f [xs] (case xs [x & [y &as more]] (+ x y (# more)) _ 0)) (f [1 2 3])"] = 1,
	["(fn f [xs] (case xs [x & more] x _ 0)) (f [1 2 3])"] = 0,
} do
	local _, found = taro.compile(source):gsub("table%.unpack", "")
	assert(found == copies, ("%s: expected %d copies, got %d"):format(source, copies, found))
end
check("(case [1 2 3 4] [a & [b & c &as d] &as e] (.. a b (# c) (# d) (# e)))", "12234")
check("(case [1 2] [a & [b c]] :three [a & [b]] :two)", "two")
check("(case [1] [a & []] :one)", "one")
check("(case [2 2] [a & [a]] :same _ :different)", "same")
check("(case [1 2] [a & {1 b}] b)", 2)
check("(case [] [& rest] (# rest))", 0)
-- Clauses that each build a rest, as a value and in tail position.
for source, expected in { ["[1 2 3]"] = 6, ["[1 2]"] = 13, ["[1]"] = 1, ["[]"] = 0 } do
	local clauses = " [x & [y z]] (+ x y z) [x & {1 y}] (+ x y 10) [x] x _ 0)"
	check("(case " .. source .. clauses, expected)
	check("(+ 0 (case " .. source .. clauses .. ")", expected)
end
check("(case [1 3 4] [1 & (or [2] [3 4])] :yes _ :no)", "yes")
check("(case [5 6] (or [5 & [6]] [7]) :yes _ :no)", "yes")
check("(case [1 2] (or (or [3] [4]) [1 & [2]]) :yes _ :no)", "yes")
check("(case [1 [3 4]] [1 (or (or [5] [6]) [3 & [4]])] :yes _ :no)", "yes")
check("(case [2 1] (where [a & [b]] (> b a)) :up (where [a & [b]] (< b a)) :down _ :none)", "down")
-- A case without clauses gives nil.
check("(= (case 1) nil)", true)
check("(do (local x (match 1)) (= x nil))", true)
check("(fn f [] (case 1)) (= (f) nil)", true)
check("(case [1 2 3] [& [& [a & [& [b c]]]]] (.. a b c))", "123")
-- A pattern after & sees the items that table.unpack gives, and no others.
check("(local xs (setmetatable [1] {:__index {2 9}})) (case xs [a & [b &as rest]] b _ :miss)", "miss")
check("(local xs [1]) (tset xs 3 9) (case xs [a & [_ c &as rest]] c _ :miss)", "miss")
-- A clause that only binds names can hold a test further in, and then the next clause counts.
check("(local z (case [] (where [& xs] (case xs [& [b]] nil _ true)) 1 _ 2)) z", 1)
rejects("(case [1] [a & [& b c]] 1)", "case.taro:1:17: & expects one rest pattern at the end")
check("(case {:kind :circle :r 2} {:kind :rect} :rect {:kind :circle : r} r)", 2)
check("(case {:p {:x 1}} {:p {:x x}} x)", 1)
check("(case 5 (where n (> n 3)) :big n :small)", "big")
check("(case 2 (where n (> n 3)) :big n :small)", "small")
check("(case [3 4] (where [a b] (< a b) (= b 4)) (+ a b) _ 0)", 7)
check("(local y 2) (case 2 (= y) :pinned _ :no)", "pinned")
check("(local y 2) (case 3 y y)", 3)
check("(local y 2) (match 3 y :same _ :other)", "other")
check("(local y 2) (match 2 y :same _ :other)", "same")
check("(local y 2) (match [2 5] [y z] z _ 0)", 5)
check("(case (pcall error :boom) (true v) v (false msg) msg)", "boom")
check("(case (pcall (fn [] 7)) (true v) v (_ ?e) 0)", 7)
check("(fn f [...] (case ... (a b) (+ a b))) (f 1 2)", 3)
check("(+ 1 (case 2 2 10 _ 0))", 11)
check("(var n 0) (case [1 2] [a b] (set n (+ a b))) n", 3)
check("(var n 0) (each [_ x (ipairs [1 :a [2]])] (case x (where v (= (type v) :number)) (set n (+ n v)) [v] (set n (+ n (* 10 v))))) n", 21)
check("(local t [1 2]) (case t [a b] (+ a b))", 3)
check("(case (values 1 2) (a b) (+ a b))", 3)
check("(fn f [x] (case x 1 :one _ :other)) (.. (f 1) (f 2))", "oneother")
assert(not taro.compile("(fn f [x] (case x [a] a _ 0))"):find("function()", 1, true))
assert(not taro.compile("(case 1 _ 1)"):find("if", 1, true))
assert(not taro.compile("(do (case 1 _ (print 1)) (print 2))"):find("do\n\tlocal __taro_tmp1 = 1\n\tdo", 1, true))
-- Clauses that share leading tests (#30, #32): fall-through to later clauses in each position.
local shared = "[[1] {:k 2} {:z 3} 4 [5 6] [7 5]]"
local clauses = "[a b] (if (> a b) :gt :lt) [a] (.. :v a) {:k k} (.. :k k) _ :none"
check("(fn f [x] (case x " .. clauses .. ")) (local out []) (each [_ x (ipairs " .. shared .. ")] (table.insert out (f x))) (table.concat out \" \")",
	"v1 k2 none none lt gt")
check("(local out []) (each [_ x (ipairs " .. shared .. ")] (table.insert out (case x " .. clauses .. "))) (table.concat out \" \")",
	"v1 k2 none none lt gt")
check("(local out []) (each [_ x (ipairs " .. shared .. ")] (case x [a b] (table.insert out :two) {:k k} (table.insert out k) _ (table.insert out :none))) (table.concat out \" \")",
	"none 2 none none two two")
local grouped = taro.compile("(fn f [x] (case x {:kind :a : r} r {:kind :b : w} w [p q] (+ p q) _ 0))")
assert(select(2, grouped:gsub("type%(x%) == \"table\"", "")) == 1)
-- A name used only by the guard is not bound to a local.
assert(not taro.compile("(fn f [x] (case x (where [a b] (= a b)) :same _ :other))"):find("local a", 1, true))
-- String keys that are identifiers use the name = v form (#31).
assert(taro.compile('(local t {:a 1 "b" 2 "c d" 3 :end 4 1 5})'):find('{a = 1, b = 2, ["c d"] = 3, ["end"] = 4, [1] = 5}', 1, true))
check('(local t {:a 1 "c d" 3 :end 4 1 5}) (.. t.a (. t "c d") (. t :end) (. t 1))', "1345")
-- {: x} in a table literal is {:x x} (#70).
check("(local x 1) (local my-name 2) (let [t {: x :y 3 : my-name}] (.. t.x t.y (. t :my-name)))", "132")
emits("(local x 1) (local end? 2) (local t {: x : end?})", '{x = x, ["end?"] = end_p}')
check("(macro pack [n] `{: ,n}) (local v 5) (. (pack v) :v)", 5)
check("(var n 0) (let [t {: n :m (do (set n 1) n)}] (.. t.n t.m))", "01")
rejects("(local t {: 1})", "case.taro:1:11: ':' shorthand expects a name")
rejects("(local t {:a 1 : t.a})", "case.taro:1:16: ':' shorthand expects a name")
rejects("(local t {: nil})", "':' shorthand expects a name")
rejects("(local t {: :k})", "':' shorthand expects a name")
rejects("(fn f [...] {: ...})", "':' shorthand expects a name")
rejects("(local x 1) (local t {: x :})", "map expects key/value pairs")
rejects("(case)", "case expects a value and pattern/body pairs")
rejects("(case 1 2)", "case expects a body after each pattern")
rejects("(case 1 [a & b c] 1)", "& expects one rest pattern at the end")
-- Comprehensions (#33)
local xs = "(local xs [1 2 3 4 5]) "
check(xs .. "(table.concat (icollect [_ v (ipairs xs)] (* v 2)) \" \")", "2 4 6 8 10")
check(xs .. "(table.concat (icollect [_ v (ipairs xs)] (when (= (% v 2) 1) v)) \" \")", "1 3 5")
check(xs .. "(table.concat (icollect [_ v (ipairs xs) &until (> v 2)] v) \" \")", "1 2")
check("(table.concat (icollect [_ v (ipairs [3 4]) &into [1 2]] v) \" \")", "1 2 3 4")
check("(table.concat (icollect [_ v (ipairs [3 4]) &until (= v 4) &into [1 2]] v) \" \")", "1 2 3")
check("(table.concat (fcollect [i 1 10 3] (* i i)) \" \")", "1 16 49 100")
check("(table.concat (fcollect [i 1 5 &until (> i 2)] i) \" \")", "1 2")
check("(let [t (collect [k v (pairs {:a 1 :b 2})] (values (.. k k) (* v 10)))] (.. t.aa t.bb))", "1020")
check("(let [t (collect [_ v (ipairs [:x :y])] v true)] (and t.x t.y))", true)
check("(let [t (collect [k v (pairs {:a 1 :b 2})] (if (= k :a) (values k v) nil))] (.. (tostring t.a) (tostring t.b)))", "1nil")
check("(let [t (collect [_ v (ipairs [1 2]) &into {:z 0}] (.. :k v) v)] (+ t.z t.k1 t.k2))", 3)
check(xs .. "(accumulate [sum 0 _ v (ipairs xs)] (+ sum v))", 15)
check(xs .. "(accumulate [sum: number 0 _ v (ipairs xs) &until (> v 3)] (+ sum v))", 6)
check("(faccumulate [p 1 i 1 5] (* p i))", 120)
check("(fn f [ys: [number]] -> number (accumulate [s 0 _ y (ipairs ys)] (+ s y))) (f [1 2 3])", 6)
check(xs .. "(+ 1 (accumulate [n 0 _ _ (ipairs xs)] (+ n 1)))", 6)
-- The accumulator and the result table are temporaries: an outer name of the same name survives.
check(xs .. "(local sum 99) (local r (accumulate [sum 0 _ v (ipairs xs)] (+ sum v))) (+ r sum)", 114)
-- Body forms may hoist statements, and the forms work where statements cannot be hoisted.
check(xs .. "(# (icollect [_ v (ipairs xs)] (if (> v 2) (do (local w (* v v)) w) nil)))", 3)
check(xs .. "(and true (accumulate [s 0 _ v (ipairs xs)] (+ s v)))", 15)
-- The setup runs before the iterator's hoisted statements.
check("(local log []) (icollect [_ v (ipairs (do (table.insert log :iter) [1])) &into (do (table.insert log :into) [])] v) (table.concat log \" \")",
	"into iter")
rejects("(icollect [_ v (ipairs [])] 1 2)", "icollect expects one body form; wrap several in do")
rejects("(collect [_ v (ipairs [])] 1 2 3)", "collect expects one body form giving a key and a value, or two forms")
-- Several accumulators (#71): every value in tail position and multiple bindings, one elsewhere.
check("(fn f [] (accumulate [(s p) (values 0 1) _ v (ipairs [1 2 3 4])] (values (+ s v) (* p v)))) (let [(s p) (f)] (.. s \"/\" p))", "10/24")
check("(local (s p) (faccumulate [(s p) (values 0 1) i 1 5] (values (+ s i) (* p i)))) (.. s \"/\" p)", "15/120")
check("(let [(lo hi) (accumulate [(lo hi) (values math.huge (- math.huge)) _ v (ipairs [3 9 1])] (values (math.min lo v) (math.max hi v)))] (.. lo \"/\" hi))", "1/9")
check("(var a 0) (var b 0) (set (a b) (accumulate [(x y) (values 1 2) _ v (ipairs [1])] (values y x))) (.. a \"/\" b)", "2/1")
check("(+ 1 (accumulate [(s p) (values 0 1) _ v (ipairs [2 3])] (values (+ s v) (* p v))))", 6)
check("(local x (accumulate [(s p) (values 0 1) _ v (ipairs [2 3])] (values (+ s v) (* p v)))) x", 5)
check("(fn f [] (accumulate [(e o) (values 0 0) _ v (ipairs [1 2 3 4 5])] (if (= 0 (% v 2)) (values (+ e 1) o) (values e (+ o 1))))) (let [(e o) (f)] (.. e \"/\" o))", "2/3")
check("(local (a b) (accumulate [(a b) (values 0 0) _ v (ipairs [1 2 3]) &until (> v 2)] (values (+ a v) (- b v)))) (.. a \"/\" b)", "3/-3")
-- Missing values are nil, as in a multiple binding.
check("(fn f [] (accumulate [(a b c) (values 1 2 3) _ v (ipairs [1])] (values b a))) (let [(a b c) (f)] (.. a b (tostring c)))", "21nil")
emits("(fn f [] (accumulate [(s: number p: number) (values 0 1) _ v (ipairs [1])] (values s p)))", "local __taro_tmp1: number, __taro_tmp2: number = 0, 1")
rejects("(accumulate [(a a) (values 1 2) _ v (ipairs [])] (values a a))", "case.taro:1:17: duplicate accumulator a")
rejects("(accumulate [() 0 _ v (ipairs [])] v)", "accumulate expects accumulator names")
rejects("(accumulate [(a [b]) 0 _ v (ipairs [])] v)", "expected a binding name")
rejects("(accumulate [a 0] a)", "accumulate expects [accumulator initial-value ...]")
rejects("(icollect [_ v (ipairs []) &into] v)", "&into expects a table")
rejects("(fcollect [i 1] i)", "fcollect expects [name start stop step?]")
rejects("(local icollect 1)", "cannot bind reserved form icollect")
-- Threading macros (#34)
check("(->> [1 2 3] (table.concat) (.. \"=\"))", "=123")
check("(->> 5 (- 10))", 5)
check("(-> 5 (- 10))", -5)
check("(local t {:a {:b {:c 5}}}) (-?> t (. :a) (. :b) (. :c))", 5)
check("(local t {:a {:b {:c 5}}}) (-?> t (. :x) (. :b) (. :c))", nil)
check("(local t {:a 1}) (-?>> :a (. t) (+ 1))", 2)
check("(local t {:a 1}) (-?>> :z (. t) (+ 1))", nil)
check("(-?> false (tostring))", "false")
check("(-?> 4)", 4)
check("(var n 0) (-?> nil ((fn [x] (set n 1) x))) n", 0)
check("(var n 0) (fn f [x] (set n (+ n 1)) x) (-?> 1 (f) (f) (f)) n", 3)
check("(fn find [t] (-?> t (. :a) (. :b))) (.. (tostring (find {:a {:b 2}})) (tostring (find {})))", "2nil")
check("(+ 1 (-?> {:a 2} (. :a)))", 3)
check("(and true (-?> {:a 2} (. :a)))", 2)
check("(table.concat (doto [] (table.insert :x) (table.insert :y)) \" \")", "x y")
check("(var n 0) (fn make [] (set n (+ n 1)) []) (doto (make) (table.insert 1) (table.insert 2)) n", 1)
check("(local o {:n 0}) (fn o.add [self by] (set self.n (+ self.n by))) (. (doto o (: :add 2) (o.add 3)) :n)", 5)
check("(# (doto [1]))", 1)
rejects("(->>)", "->> expects a starting value")
rejects("(-?>)", "-?> expects a starting value")
rejects("(doto)", "doto expects a value")
rejects("(local doto 1)", "cannot bind reserved form doto")
-- Nil-safe lookup (#35)
check("(local t {:a {:b {:c 5}}}) (?. t :a :b :c)", 5)
check("(local t {:a {:b {:c 5}}}) (?. t :x :b :c)", nil)
check("(?. nil :a)", nil)
check("(local t {:a false}) (?. t :a)", false)
check("(local t {\"c d\" [10 20]}) (?. t \"c d\" 2)", 20)
check("(var n 0) (fn k [] (set n (+ n 1)) :a) (local t {:a {:b 1}}) (?. t (k) :b) (?. t :z (k)) n", 1)
check("(var n 0) (fn make [] (set n (+ n 1)) {:a 1}) (?. (make) :a) n", 1)
check("(+ 1 (?. {:a 2} :a))", 3)
check("(and true (?. {:a 2} :a))", 2)
rejects("(?. t)", "?. expects a table and at least one key")
-- A local that cannot change is tested directly; a var or an expression is saved first.
assert(taro.compile("(fn f [t] (?. t :a))"):find("if t ~= nil then", 1, true))
assert(taro.compile("(var t {}) (?. t :a)"):find("local __taro_tmp", 1, true))
-- An identifier key compiles to a field.
assert(taro.compile("(fn f [t] (. t :a \"b\" \"c d\" 1))"):find('t.a.b["c d"][1]', 1, true))
-- Fennel aliases (#36)
check("(local t {}) (tset t :x 1) t.x", 1)
check("(local t {:a {}}) (tset t :a :b 2) t.a.b", 2)
check("(local t {}) (tset t \"c d\" 3) (. t \"c d\")", 3)
check("(local t {}) (+ 1 (do (tset t 1 5) (. t 1)))", 6)
check("(length [1 2 3])", 3)
check("(length \"abcd\")", 4)
check("(not= 1 2)", true)
check("(not= 1 1)", false)
check("(comment ignored (+ 1 2) \"text\") 7", 7)
check("(comment anything)", nil)
check("(local x (comment x)) x", nil)
check("(fn f [] (comment nothing)) (f)", nil)
rejects("(tset t 1)", "tset expects a table, at least one key and a value")
rejects("(length)", "wrong number of operands for length")
rejects("(not= 1)", "wrong number of operands for not=")
rejects("(local length 1)", "cannot bind reserved form length")
assert(taro.compile("(local t {}) (tset t :x 1) (tset t :a :b 2)"):find("t.x = 1\nt.a.b = 2", 1, true))
assert(not taro.compile("(comment (print 1))"):find("print", 1, true))
-- Docstrings (#37)
check('(fn f [x] "Doubles x." (* x 2)) (f 4)', 8)
check('(fn f [] "only a string") (f)', "only a string")
check('(fn f [] -> string "only a string") (f)', "only a string")
check('(fn f [x] -> number "Doc." (+ x 1)) (f 1)', 2)
check('((fn [x] "Anonymous." (* x 3)) 2)', 6)
check('(local M {}) (fn M.f [] "Doc." 5) (fn M:g [] "Doc." 6) (+ (M.f) (M:g))', 11)
check('(macro twice [x] "Doubles a form." `(* 2 ,x)) (twice 21)', 42)
check('(+ 1 (do (fn f [] "Doc." 2) (f)))', 3)
emits('(fn f [x] "Doubles x." (* x 2))', "--- Doubles x.\nlocal function f(x)")
emits('(fn f [x] -> number "Doc." x)', "--- Doc.\nlocal function f(x): number")
emits('(fn @native f [x] "Doc." x)', "--- Doc.\n@native local function f(x)")
emits('(local M {}) (fn M:g [] "Doc." 6)', "--- Doc.\nfunction M:g()")
emits('(fn f []\n  "First line.\n\n  Indented the same.\n    More."\n  1)',
	"--- First line.\n---\n--- Indented the same.\n---   More.\nlocal function f()")
emits('(fn f [] "a\\tb\\x01c" 1)', "--- a b c\nlocal function f()")
assert(not taro.compile('(fn f [] "Doc." 1)'):find("__taro_discard", 1, true))
assert(not taro.compile('(local g (fn [] "Doc." 1))'):find("Doc.", 1, true))
assert(taro.compile('(fn f [] "Body." 1 2)'):find("--- Body.", 1, true))
assert(not taro.compile('(fn f [] 1 "Not first." 2)'):find("--- Not first.", 1, true))
do
	local code, map = taro.compileWithMap('(fn f [x]\n  "Doc."\n  (+ x 1))', "doc.taro")
	local lines = code:split("\n")
	assert(lines[3] == "local function f(x)", lines[3])
	local line, column = taro.locate(map, 3, 1)
	assert(line == 1 and column == 1, ("function line maps to %s:%s"):format(tostring(line), tostring(column)))
	line = taro.locate(map, 4, 9)
	assert(line == 3, "body maps to line 3")
end
-- Hash functions (#38)
check("(#(+ $1 1) 2)", 3)
check("(#(+ $1 $2) 2 3)", 5)
check("(#(+ $2 1) :ignored 4)", 5)
check("(#$ 7)", 7)
check("(. (#[$1 $2] 1 2) 2)", 2)
check("(. (#{:k $} 3) :k)", 3)
check('(#(select "#" $...) 1 2 3)', 3)
check("(#(values $...) 4)", 4)
check('(#($:upper) "a")', "A")
check('(#$.name {:name "n"})', "n")
check("(#$1.a.b {:a {:b 4}})", 4)
check('(#"s")', "s")
check("(#5)", 5)
check("((hashfn (+ $1 1)) 1)", 2)
check("(# [1 2 3])", 3)
check("(local t [1 2]) (# t)", 2)
check("(# ;comment\n[1 2])", 2)
check('(local f #(icollect [_ x (ipairs $1)] (#(* $ 2) x))) (table.concat (f [1 2]) ",")', "2,4")
check("(local f #[$1 #(+ $1 1)]) ((. (f 1) 2) 5)", 6)
check("(local xs [3 1 2]) (table.sort xs #(> $1 $2)) (. xs 1)", 3)
check("(macro adder [n] `#(+ $1 ,n)) ((adder 2) 3)", 5)
check("(local __taro_arg1 10) (#(+ $1 __taro_arg1) 1)", 11)
emits("(local f #(+ $1 1))", "local f = (function(__taro_arg1)\n\treturn (__taro_arg1 + 1)\nend)")
emits('(local f #(print $...))', "local f = (function(...)")
rejects("(#(+ $1 $...) 1)", "#(...) cannot use both $... and numbered arguments")
rejects("(hashfn)", "hashfn expects one form")
rejects("(hashfn 1 2)", "hashfn expects one form")
rejects("(local hashfn 1)", "cannot bind reserved form hashfn")
rejects("(print $1)", "invalid or unbound symbol $1")
rejects("(#(+ $10 1) 1)", "invalid or unbound symbol $10")
rejects("(print #", "unclosed list, expected )")
-- Readable names (#39)
emits("(fn make-xs [n] [n])", "local function make_xs(n)")
emits("(local empty? true)", "local empty_p = true")
emits("(var count! 0) (set count! 1)", "local count_bang = 0\ncount_bang = 1")
emits("(fn f [first-arg] first-arg)", "local function f(first_arg)\n\treturn first_arg")
emits("(each [_ item-name (ipairs [])] (print item-name))", "for _, item_name in ipairs({}) do")
emits('(local {: first-name} {:first-name "Ada"})', 'local first_name = __taro_tmp1["first-name"]')
emits("(local t {:my-key 1}) (print t.my-key)", 'print(t["my-key"])')
emits("(local t {:empty? 1}) (set t.done! t.empty?)", 't["done!"] = t["empty?"]')
check("(local t {:empty? #(= nil (next $))}) (t.empty? {})", true)
emits("(case [1] [head-item] head-item)", "local head_item = ")
-- A readable name that the module writes, or that two names share, keeps the encoded form.
emits("(local my-value 1) (local my_value 2)", "local __taro_6d792d76616c7565 = 1\nlocal my_value = 2")
assert(taro.compile("(local my-print 1) (my_print my-print)", "case.taro", { globals = { "my_print" } })
	:find("local __taro_6d792d7072696e74 = 1", 1, true))
emits("(local x {}) (print x.my_key) (local my-key 2)", "local my_key = 2")
emits("(local a? 1) (local a-p 2)", "local __taro_613f = 1\nlocal __taro_612d70 = 2")
emits("(local __taro-x 1)", "local __taro_5f5f7461726f2d78 = 1")
-- A local can have the name of a temporary or of a fresh name.
check("(fn f [__taro_tmp1] (-?> 5 (+ __taro_tmp1))) (f 7)", 12)
check("(fn f [__taro_tmp1] (. (doto [] (table.insert __taro_tmp1)) 1)) (f 7)", 7)
check("(macro plus5 [a] `(let [x# 5] (+ x# ,a))) (local __taro_g1_x 1) (plus5 __taro_g1_x)", 6)
check("(local my-value 1) (local my_value 2) (local a? 3) (local a-p 4) (+ my-value my_value a? a-p)", 10)
check("(local my-print 5) (fn my_print [x] (* x 2)) (my_print my-print)", 10)
check("(macro m [] `(local ,(sym :helper-name) 7)) (m) helper-name", 7)
-- case-try and match-try (#40)
local pipeline = [[
(fn parse [text] (if (= text "") (values nil "empty") (.. "parsed:" text)))
(fn input [s] (if s s (values nil "no input")))
(fn load [s]
  (case-try (input s)
    text (parse text)
    result (.. result "!")
    (catch (nil err) (.. "error: " err))))
]]
check(pipeline .. '(load "abc")', "parsed:abc!")
check(pipeline .. '(load "")', "error: empty")
check(pipeline .. "(load nil)", "error: no input")
check("(case-try 1 1 2 2 :two)", "two")
check("(case-try 1 1 3 2 :two)", 3)
check("(case-try 5 1 2 2 :two)", 5)
check("(case-try 1 x (+ x 1) (where y (> y 5)) :big)", 2)
check("(case-try 1 1 3 2 :two (catch 3 :three))", "three")
check("(case-try 1 1 3 2 :two (catch 4 :four))", nil)
check("(case-try 1 1 3 2 :two (catch _ :any))", "any")
check("(fn f [] (values nil :why)) (fn g [] (case-try (f) (true v) v)) (local (a b) (g)) b", "why")
check("(fn f [] (values :ok 4)) (case-try (f) (:ok v) (* v 2))", 8)
check("(case-try [1 [2]] [a [b]] {:sum (+ a b)} {: sum} sum)", 3)
check("(case-try 1 a (case-try (+ a 1) b (+ a b)))", 3)
check("(local y 4) (match-try 4 y :pinned)", "pinned")
check("(local y 4) (match-try 5 y :pinned)", 5)
check("(local y 4) (case-try 5 y :bound)", "bound")
check("(local catch (fn [x] (* x 2))) (catch 3)", 6)
emits("(case-try (f) x (g x))", "local __taro_g1_unmatched = __taro_tmp1")
rejects("(case-try 1)", "case-try expects a value, then a pattern and a body for each step")
rejects("(case-try 1 x)", "case-try expects a value, then a pattern and a body for each step")
rejects("(match-try 1 x x y)", "match-try expects a value, then a pattern and a body for each step")
rejects("(case-try 1 x x (catch))", "catch expects a pattern and a body for each clause")
rejects("(case-try 1 x x (catch _))", "catch expects a pattern and a body for each clause")
rejects("(local case-try 1)", "cannot bind reserved form case-try")
-- Unmatched case in a typed function (#44)
emits("(fn f [x: number] -> number (case x 1 10))", 'error("no case matched")')
emits("(fn f [x: number] -> (values number string) (case x 1 (values 1 :a)))", 'error("no case matched")')
emits("(fn f [x: number] -> number (fn g [] (case x 1 10)) (g))", "return nil")
emits("(fn f [x: number] -> number? (case x 1 10))", "return nil")
emits("(fn f [x: number] -> (| number nil) (case x 1 10))", "return nil")
emits("(fn f [x: number] -> any (case x 1 10))", "return nil")
emits("(fn f [x] (case x 1 10))", "return nil")
emits("(fn f [x: number] -> number (match-try x 1 2 (catch 3 4)))", 'error("no case matched")')
check("(fn f [x: number] -> number (case x 1 10)) (f 1)", 10)
check("(fn f [x: number] -> number (case x 1 10)) (local (ok err) (pcall f 2)) (.. (tostring ok) (if (string.find err \"no case matched\") :! :?))", "false!")
check("(fn f [x: number] -> number (case x 1 10 _ 0)) (f 2)", 0)
-- Operators with fewer or more operands, and dynamic method names (#59)
check("(+)", 0)
check("(*)", 1)
check("(..)", "")
check("(and)", true)
check("(or)", false)
check("(+ 5)", 5)
check("(* 5)", 5)
check("(- 5)", -5)
check("(/ 4)", 0.25)
check('(.. "a")', "a")
check("(and 3)", 3)
check("(or nil)", nil)
check("(fn f [] (values 1 2)) (local t [(+ (f))]) (# t)", 1)
check("(< 1 2 3)", true)
check("(< 1 3 2)", false)
check("(<= 1 1 2)", true)
check("(> 3 2 1)", true)
check("(>= 3 3 4)", false)
check("(= 1 1 1)", true)
check("(= 1 1 2)", false)
check("(not= 1 2 1)", true)
check("(not= 1 1 2)", false)
check("(~= 1 2 3)", true)
check("(var n 0) (fn f [] (set n (+ n 1)) n) (and (< 0 (f) 5) n)", 1)
check("(var log \"\") (fn f [x] (set log (.. log x)) x) (< (f 1) (f 2) (f 3)) log", "123")
check("(var log \"\") (fn f [x] (set log (.. log x)) x) (< (f 1) (f 0) (f 3)) log", "10")
check("(var v 1) (fn f [] (set v 5) 2) (< v (f) 3)", true)
check("(case 3 (where x (< 0 (#(* $ 2) x) 10)) :in _ :out)", "in")
check("(var i 0) (fn next-i [] (set i (+ i 1)) i) (while (< 0 (next-i) 5) nil) i", 5)
check('(local s "ab") (local m :upper) (: s m)', "AB")
check('(local s "ab") (fn get [] s) (: (get) :upper)', "AB")
check('(local s "ab") (fn get [] s) (local m :rep) (: (get) m 2)', "abab")
check('(local t {"two words" (fn [self n] (* n 2))}) (: t "two words" 4)', 8)
check("(local t {:n 3 :get (fn [self] self.n)}) (local k :get) (: t k)", 3)
check("(local o {:n 0 :add (fn [self by] (set self.n (+ self.n by)))}) (local k :add) (. (doto o (: k 2) (: :add 3)) :n)", 5)
check('(local m :upper) (-> "ab" (: m))', "AB")
check('(fn f [] "ab") (local m :upper) (case 1 (where _ (= (: (f) m) "AB")) :yes _ :no)', "yes")
check('(var s "ab") (local m :rep) (: s m (do (set s "x") 2))', "abab")
emits("(local a 1) (local c 3) (fn f [] 2) (print (< a (f) c))", "local __taro_g1_operand = (f())")
emits("(print (< 1 2 3))", "print(((1 < 2) and (2 < 3)))")
emits('(local s "x") (local m :upper) (print (: s m))', "print(s[m](s))")
rejects("(-)", "wrong number of operands for -")
rejects("(/)", "wrong number of operands for /")
rejects("(< 1)", "wrong number of operands for <")
rejects("(%)", "wrong number of operands for %")
rejects("(: s)", "expected a method name such as :push")
-- A string followed directly by a form (#61)
rejects('(print "a"b)', 'case.taro:1:11: expected whitespace or a closing bracket after a string')
-- Luau's way to index, to write an array type and to take a length (#205)
rejects("(local xs [1]) (print xs[1])", "case.taro:1:23: unexpected [ after xs; write (. xs 1) for an item, or put a space before [")
rejects("(local t {:xs [1]}) (print t.xs[ i ])", "case.taro:1:28: unexpected [ after t.xs; write (. t.xs i) for an item, or put a space before [")
rejects("(print xs[(+ i 1)])", "case.taro:1:8: unexpected [ after xs; write (. xs key) for an item, or put a space before [")
rejects("(print #($[1]))", "case.taro:1:10: unexpected [ after $; write (. $ 1) for an item, or put a space before [")
rejects("(fn f [xs: number[]] xs)", "case.taro:1:12: unexpected [ after number; write [number] for the type of an array, or put a space before [")
rejects("(fn f[x] x)", "case.taro:1:5: unexpected [ after f; write (. f x) for an item, or put a space before [")
rejects("(print #xs)", "case.taro:1:8: #xs is a function that gives xs; write (# xs) for the length, or (fn [] xs) for the function")
rejects("(print (#t.xs))", "case.taro:1:9: #t.xs is a function that gives t.xs; write (# t.xs) for the length, or (fn [] t.xs) for the function")
check("(fn f [xs:[number]] (. xs 1)) (f [7])", 7)
check("(+ (#$ 1) (#3) (. (#[$ 2] 4) 1) (if (#true) 1 0) (# (#:ab)))", 11)
check("(macro later [x] `#,x) (local a 5) ((later a))", 5)
rejects('(print "a""b")', "expected whitespace or a closing bracket after a string")
rejects('(print "a"1)', "expected whitespace or a closing bracket after a string")
rejects('"a":k', "expected whitespace or a closing bracket after a string")
-- ? after a closing bracket is not an optional type (#108).
rejects("(local x: [string]? nil)", "case.taro:1:19: unexpected ? after ]; write an optional array, record or type form as (| T nil)")
rejects("(local x: {:a number}? nil)", "case.taro:1:22: unexpected ? after }")
rejects("(local x: (| string number)? nil)", "case.taro:1:28: unexpected ? after )")
rejects("(local x: {:a [string] ?} {:a []})", "case.taro:1:24: ? must follow a type name directly, as in string?")
emits("(local x: (| [string] nil) nil)", "local x: ({string} | nil) = nil")
check('(.. "a" "b")', "ab")
check('(. ["a"] 1)', "a")
check('(. {:k "v"} :k)', "v")
check('(do "a";comment\n)', "a")
check('(.. "a"(.. "b"))', "ab")
check('"a"', "a")
-- Or patterns
check("(case :b (or :a :b) :letter _ :other)", "letter")
check("(case :c (or :a :b) :letter _ :other)", "other")
check("(case [:done 3] (where (or [:ok v] [:done v]) (> v 0)) v _ 0)", 3)
check("(case [:ok -1] (where (or [:ok v] [:done v]) (> v 0)) v _ 0)", 0)
check("(case {:k 2 :v 9} {:k (or 1 2) :v v} v)", 9)
check("(case [2 4] [(or 1 2) (or 3 4)] :pair _ :no)", "pair")
check("(case [2 5] [(or 1 2) (or 3 4)] :pair _ :no)", "no")
check("(case [1 [2]] [(or 1 9) (or [x] {:x x})] x)", 2)
check("(case [1 {:x 7}] [(or 1 9) (or [x] {:x x})] x)", 7)
check("(case 5 (or 1 _) :any)", "any")
check("(fn f [...] (case (values ...) (or (true v) (:ok v)) v (or (false _) (nil _)) :failed)) (.. (f :ok 2) (f nil))", "2failed")
check("(local y 2) (match 2 (or y 3) :hit _ :miss)", "hit")
check("(local y 2) (match 4 (or y 3) :hit _ :miss)", "miss")
emits("(case x (or :a :b) 1)", '(__taro_tmp1 == "a" or __taro_tmp1 == "b")')
rejects("(case 1 (or a 2) a)", "every or alternative must bind the same names; this one does not bind a")
rejects("(case 1 (or [a] [b]) a)", "b is not bound by the first")
rejects("(case 1 [(or [a b] [a])] a)", "this one does not bind b")
rejects("(case 1 (or) 1)", "or expects at least one pattern")
rejects("(case 1 [(where a true)] 1)", "where must wrap a whole case clause pattern")
rejects("(case 1 (where) 1)", "where expects a pattern and guards")
rejects("(case 1 (= 1 2) 1)", "(= value) expects one value")
rejects("(case 1 [1 if] 1)", "cannot bind reserved form if")
rejects("(case 1 {:a} 1)", "map pattern expects key/pattern pairs")
rejects("(case 1 (+ 1) 2)", "expected a binding name")
rejects("(local case 1) case", "cannot bind reserved form case")
-- Singleton types
assert(taro.compile('(local k: (| "a" :b) "a") k'):find('local k: ("a" | "b") = ', 1, true))
-- Number literals
check("0xff", 255)
check("0XFF", 255)
check("0b1010", 10)
check("0B11", 3)
check("1_000", 1000)
check("0xff_ff", 65535)
check("0b1010_1010", 170)
check("1_000.5_0", 1000.5)
check("1e1_0", 1e10)
check("-0x10", -16)
check("+0b1", 1)
check("(+ 0x10 0b1 1_0)", 27)
check("00012", 12)
assert(taro.compile("1_000"):find("return 1_000", 1, true), "literal text is kept")
rejects("0x", "invalid number 0x")
rejects("0b", "invalid number 0b")
rejects("0b12", "invalid number 0b12")
rejects("0x1p4", "invalid number 0x1p4")
rejects("0x1.8", "invalid number 0x1.8")
rejects("1.5e", "invalid number 1.5e")
rejects("1..2", "invalid number 1..2")
rejects("(+ 1 2x)", "case.taro:1:6: invalid number 2x")
-- Infinity and NaN (#73).
check(".inf", math.huge)
check("-.inf", -math.huge)
check("(let [n .nan] (~= n n))", true)
check("(let [n -.nan] (~= n n))", true)
check("(- .inf)", -math.huge)
check("(fn f [x] (case x .inf :big -.inf :small _ :other)) (.. (f (/ 1 0)) (f (/ -1 0)) (f 1))", "bigsmallother")
check("(. {.inf :top} (/ 1 0))", "top")
emits("(local t [.inf -.inf .nan -.nan])", "{math.huge, (-math.huge), (0 / 0), (-(0 / 0))}")
-- A macro can give infinity and NaN, which become these literals.
check("(macro big [] (/ 1 0)) (macro none [] (/ 0 0)) (let [n (none)] (and (= (big) .inf) (~= n n)))", true)
check("(macro m [] (view [(/ 1 0) (/ -1 0)])) (m)", "[.inf -.inf]")
-- Other names that start with a dot are still names.
rejects("(local .infinity 1)", "expected a binding name")
-- String escapes
check([["\x41\x62"]], "Ab")
check([["\65\066\0671"]], "ABC1")
check([["\0"]], "\0")
check([["\255"]], "\255")
check([["\u{48}\u{49}"]], "HI")
check([["\u{1F600}"]], "\u{1F600}")
check([["\u{10FFFF}"]], "\u{10FFFF}")
check([["\a\b\f\v"]], "\a\b\f\v")
check([["it\'s"]], "it's")
check("\"a\\z   \n   b\"", "ab")
check("\"a\\\nb\"", "a\nb")
check([["héllo"]], "héllo")
check([[(# "\255\254")]], 2)
assert(taro.compile([["héllo"]]):find('"héllo"', 1, true), "UTF-8 text stays readable")
assert(taro.compile([["\255"]]):find([["\255"]], 1, true), "invalid UTF-8 is escaped")
rejects([["\x4"]], "case.taro:1:2: invalid string escape")
rejects([["\xZZ"]], "invalid string escape")
rejects([["\256"]], "invalid string escape")
rejects([["\u{110000}"]], "invalid string escape")
rejects([["\u{}"]], "invalid string escape")
rejects([["\u48"]], "invalid string escape")
rejects([["\u{48"]], "invalid string escape")
rejects([["\q"]], "invalid string escape")
rejects("(print 1)\n  \"ok\\q\"", "case.taro:2:6: invalid string escape")
-- Source maps
do
	local source = "(local x: number 1)\n(fn square [n: number] -> number\n  (* n n))\n\n(print (square\n         \"wrong\"))"
	local code, map = taro.compileWithMap(source, "map.taro")
	assert(code == taro.compile(source, "map.taro"), "compileWithMap returns the same code")
	assert(not code:find("\1", 1, true) and not code:find("\2", 1, true), "markers are stripped")
	local lines = code:split("\n")
	local function at(line: number, text: string): (number?, number?)
		local column = lines[line]:find(text, 1, true)
		assert(column, text)
		return taro.locate(map, line, column)
	end
	local function expect(line: number, text: string, sourceLine: number, sourceColumn: number)
		local l, c = at(line, text)
		assert(l == sourceLine and c == sourceColumn, ("%s: expected %d:%d, got %s:%s"):format(text, sourceLine, sourceColumn, tostring(l), tostring(c)))
	end
	expect(2, "local x", 1, 1)
	expect(2, "1", 1, 18)
	expect(3, "local function square", 2, 1)
	expect(4, "n * n", 3, 3)
	expect(5, "end", 3, 3)
	expect(6, "print", 5, 1)
	expect(6, "square", 5, 8)
	expect(6, '"wrong"', 6, 10)
	assert(taro.locate(map, 1, 1) == nil, "the header has no source position")
end
-- The requires option: a module that uses a listed name without binding it requires it.
do
	local options = { requires = { fs = "@lune/fs", net = "@lune/net", stdio = "@lune/stdio" } }
	local code = taro.compile("(print (fs.isFile :x) (net.request :u) (: stdio :write :s))", "case.taro", options)
	assert(code:find('^%-%-!strict\nlocal fs = require%("@lune/fs"%)\nlocal net = require%("@lune/net"%)\n'
		.. 'local stdio = require%("@lune/stdio"%)\n'), code)
	for _, source in { "(local fs {:x 1}) fs.x", "(fn f [fs] fs.x)", "(print :fs)", "(print 1)" } do
		code = taro.compile(source, "case.taro", options)
		assert(not code:find("require", 1, true), code)
	end
	-- Without the option, fs is an unknown name.
	rejects("(fs.x)", "case.taro:1:2: unknown name fs")
	-- A table names a field of a module, and the name need not be a Luau identifier.
	options = { requires = { fs = "@lune/fs", ["sh!"] = { module = "@taro/script", field = "sh!" } } }
	code = taro.compile('(sh! "ls")', "case.taro", options)
	assert(code:find('\nlocal sh_bang = require%("@taro/script"%)%["sh!"%]\nreturn sh_bang%("ls"%)'), code)
	-- After a require line, a statement that starts with ( keeps the ; that separates it.
	code = taro.compile("((fn [] (fs.x)))\n(print 1)", "case.taro", options)
	assert(code:find('local fs = require%("@lune/fs"%)\n;%(function'), code)
end
-- The macros option imports a macro module before the file's first form, but not into the
-- modules the file imports macros from: ./m importing itself would be a cycle.
do
	local modules = { ["./m"] = "(macro twice [x] `(do ,x ,x))" }
	local options = {
		readModule = function(path: string, _from: string): (string, string)
			return modules[path] or error("no module " .. path, 0), path
		end,
		macros = { "./m" },
	}
	assert(taro.compile("(twice (print 1))", "case.taro", options):find("print%(1%)\nreturn print%(1%)"))
end

-- With the check option, case also compares its tags with the type of its value.
do
	local source = "(fn f [k: (| :a :b)] -> number (case k :a 1 :b 2)) (print f)"
	local code = taro.compile(source, "case.taro", { check = true })
	assert(code:find('__taro_case<typeof(k), {["     1:    40"]: {"a"}', 1, true), code)
	assert(not taro.compile(source, "case.taro"):find("__taro_case", 1, true))
	-- A module without such a case has no type function.
	assert(taro.compile("(print 1)", "case.taro", { check = true }) == taro.compile("(print 1)", "case.taro"))
end

-- The module names that Luau code requires
do
	local requires = require("../src/aliases").requires
	local function finds(code: string, expected: string)
		local names = {}
		for _, entry in requires(code) do
			table.insert(names, entry.name)
			assert(code:sub(entry.first + 1, entry.last - 1) == entry.name)
		end
		local found = table.concat(names, " ")
		assert(found == expected, ("%s: found %s"):format(code, found))
	end
	finds('local a = require("./a") local b = require( \'b\' ) local c = require "c" require\'d\'', "./a b c d")
	finds('-- require("a")\n--[[ require("b")\n]] require("c") --[==[ ]] require("d") ]==]', "c")
	finds('local s = "require(\\"a\\")" .. [[require("b")]] .. `require("c")` .. \'\\\'require("d")\'', "")
	finds('t.require("a") t:require("b") my_require("c") requires("d") require(name) require("e" .. name)', "")
	finds('x = a[require("a")] - require("b") .. require("c")', "a b c")
end

-- Every error of a source, and none that follows from another. `rejects` checks the second for each
-- kind of error, and tests/programs/mistakes.luau both in random programs.
reports("(print (foo 1))\n(fn f [x: {n: number}] (bar x))\n(print 12x)", {
	"1:9: unknown name foo", "2:12: expected a record field such as :name; a field is written :n number",
	"2:25: unknown name bar", "3:8: invalid number 12x",
})
reports("(fn f [x: [string]? y: {:a number[] :b (| string)}] -> [string]? x)", {
	"1:19: unexpected ? after ]; write an optional array, record or type form as (| T nil)",
	"1:28: unexpected [ after number; write [number] for the type of an array, or put a space before [",
	"1:40: expected two or more member types",
	"1:64: unexpected ? after ]; write an optional array, record or type form as (| T nil)",
})
-- An unknown name once, and nothing in a call of one
reports("(print foo (+ foo 1))\n(fn f [] foo)\n(foo)", { "1:8: unknown name foo" })
reports("(defn add [a: number b] (+ a b))\n(print (add 1 2))", { "1:2: unknown name defn; define a function with (fn name [params] ...)" })
reports("(fn f [x] x)\n(pritn f)\n(f foo)", { "2:2: unknown name pritn", "3:4: unknown name foo" })
reports("(set n 1)\n(print n)", { "1:6: cannot set unbound name n" })
-- A definition with an error still defines its names.
reports("(local x 1 2)\n(local [a {:b c}] 1 2)\n(fn f 1)\n(f x a c)\n(set x 2)", {
	"1:1: local expects exactly one value", "2:1: local expects exactly one value", "3:1: fn expects a parameter vector",
})
reports("(local 1)\n(print whatever)", { "1:1: local expects a name and a value" })
-- Brackets: the form that has the mistake, and the next that starts in column 1
reports("(fn f [x]\n  (let [y 1]\n    (print y)\n\n(fn g [z]\n  (foo z))\n(f (g 1))", {
	"2:3: unclosed list, expected )", "6:4: unknown name foo",
})
reports("(fn f [x]\n  (print x]\n  (print x))\n(f foo)", { "2:11: unexpected ], expected )", "4:4: unknown name foo" })
reports("(fn f [x]\n  (print x))\n  (print x))\n(f foo)", {
	"3:12: unexpected ); (fn f ...) at 1:1 already ended at 2:12", "4:4: unknown name foo",
})
reports("(fn f [x]\n  (print x)))\n(f 1))", {
	"2:13: unexpected ); (fn f ...) at 1:1 already ended at 2:12", "3:6: unexpected ); (f ...) at 3:1 already ended at 3:5",
})
reports("local x (+ 1 2))\n(print x)", { "1:16: unexpected ); local at 1:1 has no ( before it" })
-- A form in column 1 that is not at the top level does not count where the lines are not indented.
reports("(fn f [x]\n(print x)\n(print x]", { "3:9: unexpected ], expected )" })
reports("(comment\n(foo)\n  (bar))\n(baz)", { "4:2: unknown name baz" })
-- Quotes
reports('(print "a)\n(print "b")\n(foo)', { "1:8: unterminated string", "3:2: unknown name foo" })
reports('(print "a"b)\n(foo)', { "1:11: expected whitespace or a closing bracket after a string", "2:2: unknown name foo" })
reports('(print "\\q \\u{48")', { "1:9: invalid string escape", "1:12: invalid string escape" })
-- Macros: nothing in a call of one that does not compile, and one error for a mistake in a template
reports("(macro m [x] (foo x))\n(m [a 1] (print a))\n(bar)", { "1:15: unknown name foo", "3:2: unknown name bar" })
reports("(macro m [x] `(foo ,x))\n(m 1)\n(m 2)", { "2:1: unknown name foo" })
reports("(macro m [x] `(if ,x))\n(m 1)\n(m 2)", { "2:1: if expects a condition and a value" })
reports("(macro m [x] (x.y.z))\n(print (m 1) (foo))", {
	"2:8: macro m failed: attempt to index nil with 'z'", "2:15: unknown name foo",
})
reports("(macro m [] `(splice (m) (m)))\n(m)\n(foo)", { "2:1: macro expansion of m does not terminate", "3:2: unknown name foo" })
do
	local options = {
		readModule = function(required: string, _from: string): (string, string)
			local modules = { ["./bad"] = "(macro each-one [x] (foo x))\n(macro two [x] (bar x))", ["./good"] = "(macro good [x] x)" }
			return modules[required] or error("no module " .. required, 0), required .. ".taro"
		end,
	}
	-- Any head that the file does not bind may be one of the missing macros.
	reports("(import-macros :./bad)\n(each-one [a] (print a))\n(print (+ nope 1))", {
		"./bad.taro:1:22: unknown name foo", "./bad.taro:2:17: unknown name bar", "3:11: unknown name nope",
	}, options)
	reports("(import-macros {: god} :./good)\n(good 1)\n(local x)", {
		"1:19: module ./good does not define macro god", "3:1: local expects a name and a value",
	}, options)
end
-- A REPL entry with errors changes nothing in the session.
do
	local session = { bindings = {}, macros = {} }
	reports("(macro m [] 1) (local x (foo)) (bar)", { "1:26: unknown name foo", "1:33: unknown name bar" }, { repl = session })
	assert(next(session.bindings) == nil and next(session.macros) == nil)
end
-- A call that never returns is a statement where a value of type never does not fit the declared
-- results, and only there (#332)
local function ending(result: string, form: string): string
	local source = ("(fn f<T...> [x ...: T...] %s %s) f"):format(result, form)
	return taro.compile(source, "case.taro", { requires = { process = "@lune/process" } })
end
local exiting = {
	'(error "x")', "(process.exit 1)", '(-> "x" error)', '(if x (error "a") (error "b"))',
	'(if x (-> "a" error) (->> "b" error))', '(if x (do (error "a")) (let [y "b"] (error y)))',
}
for _, result in {
	"-> (values)", "-> (values number number)", "-> (values number? string?)",
	"-> (values number number ...number)", "-> (values T...)", "-> (values number T...)", "-> T...",
} do
	for _, form in exiting do
		local code = ending(result, form)
		assert(not code:find("return error", 1, true) and not code:find("return process", 1, true)
			and not code:find("return (if", 1, true), result .. " " .. form .. ": " .. code)
	end
end
for _, result in {
	"", "-> number", "-> number?", "-> (values number)", "-> (values ...number)", "-> (values number ...number)",
} do
	assert(ending(result, '(error "x")'):find('return error("x")', 1, true), result)
	assert(ending(result, '(if x (error "a") (error "b"))'):find("return (if x", 1, true), result)
end
-- T... and (values T...) differ only in how the signature writes the pack
local generic = table.clone(exiting)
for _, form in {
	'(when x (error "a"))', "(when x (values ...))", "(when x (print x))", "(if x (print x))",
	"(var v 0) (set v x)", "(while false (print x))", "(-?> x print)", "(when x (print x) (print x))", "",
} do
	table.insert(generic, form)
end
for _, form in generic do
	local bare = ending("-> T...", form)
	local packed = ending("-> (values T...)", form):gsub("%(T%.%.%.%)", "T...")
	assert(bare == packed, form .. ":\n" .. bare .. "\n" .. packed)
end
-- A generic pack may stand for values, so a path without them gives a nil for each fixed type, or
-- one where there is none, for check to report
for _, result in { "-> T...", "-> (values T...)", "-> (values number? T...)" } do
	for _, form in { '(when x (error "a"))', "(when x (values ...))", "(while false (print x))", "" } do
		local code = ending(result, form)
		assert((code:find("return nil\n", 1, true) or code:find("else nil)", 1, true))
			and not code:find("return nil,", 1, true) and not code:find("return\n", 1, true), result .. " " .. form .. ": " .. code)
	end
end
assert(ending("-> (values any number T...)", "(while false (print x))"):find("return nil, nil\n", 1, true))
assert(ending("-> (values T...)", "(when x (print x))"):find("return (if x then (print(x)) else nil)\n", 1, true))
-- A local or a parameter with one of the names is a function like any other
for _, source in {
	'(fn f [error] -> (values) (error "x")) f', '(local error print) (fn f [] -> (values number number) (error "x")) f',
} do
	-- The name is encoded in the output.
	assert(taro.compile(source, "case.taro"):find('return __taro_%x+%("x"%)'), source)
end

print("Taro tests passed")
