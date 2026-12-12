-- Checks the formatter:
--   * each case formats to its expected text;
--   * every .taro file under examples/, bench/, lib/ and tests/lib/, and tasks.taro, is
--     already formatted,
--     and formats back to itself with its indentation removed;
--   * formatting every Taro block in the docs keeps the forms the reader sees, and a
--     second pass changes nothing.
local fs = require("@lune/fs")
local process = require("@lune/process")
local Format = require("../src/format")
local Reader = require("../src/reader")

local failures: {string} = {}
local checked = 0

local function fail(name: string, message: string)
	table.insert(failures, name .. ": " .. message)
end

local function show(text: string): string
	return ("%q"):format(text)
end

-- Text input, expected output.
local cases: {{string}} = {
	{ "( print   \"a\"  )", "(print \"a\")\n" },
	{ "(fn f [x]\nx)", "(fn f [x]\n  x)\n" },
	{ "(fn map<T,U> [f xs]\nxs)", "(fn map<T,U> [f xs]\n  xs)\n" },
	{ "(deftest adds\n(assert-eq 2 (+ 1 1)))", "(deftest adds\n  (assert-eq 2 (+ 1 1)))\n" },
	{ "(fn @native f [x] -> number\n(+ x 1))", "(fn @native f [x] -> number\n  (+ x 1))\n" },
	{ "(foo a\nb)", "(foo a\n     b)\n" },
	{ "(foo\na\nb)", "(foo\n  a\n  b)\n" },
	{ "((f)\na)", "((f)\n a)\n" },
	{ "(\nfoo a)", "(\n foo a)\n" },
	{ "[1\n2]", "[1\n 2]\n" },
	{ "{:a 1\n:b 2}", "{:a 1\n :b 2}\n" },
	{ "(let [a 1\nb 2]\n(+ a b))", "(let [a 1\n      b 2]\n  (+ a b))\n" },
	{ "(if a\nb\nc)", "(if a\n    b\n    c)\n" },
	{ "(do (a)\n(b))", "(do (a)\n    (b))\n" },
	{ "(each [_ x (ipairs xs)]\n(print x))", "(each [_ x (ipairs xs)]\n  (print x))\n" },
	{ "(case x\n1 :one\n_ :other)", "(case x\n  1 :one\n  _ :other)\n" },
	{ "(case-try (f)\nx (g x)\n(catch\n_ nil))", "(case-try (f)\n  x (g x)\n  (catch\n    _ nil))\n" },
	{ "(local t\n{:a 1})", "(local t\n  {:a 1})\n" },
	{ "(: s :upper\n:x)", "(: s :upper\n   :x)\n" },
	{ "(-> x\n(f a)\ng)", "(-> x\n    (f a)\n    g)\n" },
	-- Closing brackets move up, except after a comment.
	{ "(foo\n  a\n)\n", "(foo\n  a)\n" },
	{ "(fn f []\n  (g\n  )\n)", "(fn f []\n  (g))\n" },
	{ "(foo\n  a ; note\n)", "(foo\n  a ; note\n  )\n" },
	{ "(foo a\n) (bar)", "(foo a) (bar)\n" },
	-- Comments.
	{ ";; top   \n(foo)   ;trailing   ", ";; top\n(foo) ;trailing\n" },
	{ "(do\n;c\na)", "(do\n  ;c\n  a)\n" },
	{ "(foo ; c\nb)", "(foo ; c\n  b)\n" },
	-- Blank lines.
	{ "\n\n(a)\n\n\n\n(b)\n\n\n", "(a)\n\n(b)\n" },
	{ "(fn f []\n  (a)\n\n\n  (b))", "(fn f []\n  (a)\n\n  (b))\n" },
	-- Strings are kept as written, including their line breaks and escapes.
	{ "(print \"a\n  b\"\n\"c\")", "(print \"a\n  b\"\n       \"c\")\n" },
	{ "(print \"\\\"x\\\\\" \"  two  spaces \")", "(print \"\\\"x\\\\\" \"  two  spaces \")\n" },
	{ "(print \"(\" \";\")\n(x)", "(print \"(\" \";\")\n(x)\n" },
	-- Quote prefixes attach to their form.
	{ "(macro m [x] ` (foo , x ,@ xs '  y))", "(macro m [x] `(foo ,x ,@xs 'y))\n" },
	{ "`(when ,c\n,@body)", "`(when ,c\n   ,@body)\n" },
	-- `#` before a form is a hash function; alone it is the length operator.
	{ "(map #( + $1 1 ) xs)", "(map #(+ $1 1) xs)\n" },
	{ "(#$ 1) (# [1]) (f # [1])", "(#$ 1) (# [1]) (f # [1])\n" },
	{ "(map #(foo $1\nbar) xs)", "(map #(foo $1\n           bar) xs)\n" },
	-- Whitespace.
	{ "(fn f []\n\tx)", "(fn f []\n  x)\n" },
	{ "(fn f []\r\n  x)\r\n", "(fn f []\n  x)\n" },
	{ "(a)(b)", "(a) (b)\n" },
	{ "", "" },
	{ "  \n ; only a comment", "; only a comment\n" },
	-- A `#!` first line stays as written.
	{ "#!/usr/bin/env -S taro run\n( print  1 )", "#!/usr/bin/env -S taro run\n(print 1)\n" },
	{ "#!/x\n\n\n(a)\n", "#!/x\n(a)\n" },
	{ "#!/x  ", "#!/x  \n" },
	{ "#!/x\r\n(a)", "#!/x\n(a)\n" },
}

for _, case in cases do
	local input, expected = case[1], case[2]
	checked += 1
	local ok, result = pcall(Format.format, input, "case.taro")
	if not ok then
		fail(show(input), tostring(result))
	elseif result ~= expected then
		fail(show(input), "gave " .. show(result) .. ", expected " .. show(expected))
	elseif Format.format(result, "case.taro") ~= result then
		fail(show(input), "a second pass changed " .. show(result))
	end
end

-- The formatter rejects what the reader rejects, at the reader's position.
for _, case in { { "(fn f [x]", "bad.taro:1:1: unclosed list, expected )" }, { "(a))", "bad.taro:1:4: unexpected )" }, { "#!/x\n(a", "bad.taro:2:1: unclosed list, expected )" } } do
	checked += 1
	local ok, message = pcall(Format.format, case[1], "bad.taro")
	if ok or tostring(message) ~= case[2] then
		fail(show(case[1]), "gave " .. tostring(message))
	end
end

-- Whether two read results hold the same forms, ignoring positions.
local function same(a: {Reader.Node}, b: {Reader.Node}): boolean
	if #a ~= #b then
		return false
	end
	for i, node in a do
		local other = b[i]
		if node.kind ~= other.kind or node.value ~= other.value or not same(node.items, other.items) then
			return false
		end
	end
	return true
end

local function keepsForms(name: string, source: string): string?
	local ok, formatted = pcall(Format.format, source, name)
	if not ok then
		fail(name, tostring(formatted))
		return nil
	elseif not same(Reader.read(source, name), Reader.read(formatted, name)) then
		fail(name, "formatting changed the forms")
		return nil
	elseif Format.format(formatted, name) ~= formatted then
		fail(name, "a second pass changed the result")
		return nil
	end
	return formatted
end

local function files(dir: string): {string}
	local found: {string} = {}
	for _, name in fs.readDir(dir) do
		local path = dir .. "/" .. name
		if fs.isDir(path) then
			for _, inner in files(path) do
				table.insert(found, inner)
			end
		elseif name:match("%.taro$") then
			table.insert(found, path)
		end
	end
	table.sort(found)
	return found
end

local programs = files("examples")
for _, dir in { "bench/taro", "lib", "tests/lib" } do
	for _, path in files(dir) do
		table.insert(programs, path)
	end
end
table.insert(programs, "tasks.taro")
for _, path in programs do
	checked += 1
	local source = fs.readFile(path)
	local formatted = keepsForms(path, source)
	if formatted and formatted ~= source then
		fail(path, "not formatted; run `lune run cli.luau fmt " .. path .. "`")
	elseif formatted then
		local dedented = source:gsub("\n[ \t]+", "\n")
		if Format.format(dedented, path) ~= source then
			fail(path, "did not format back to itself with its indentation removed")
		end
	end
end

for _, doc in { "README.md", "docs/reference.md", "docs/fennel.md", "AGENTS.md" } do
	local n = 0
	for code in fs.readFile(doc):gmatch("```taro\n(.-)```") do
		n += 1
		checked += 1
		keepsForms(("%s block %d"):format(doc, n), code)
	end
	for code in fs.readFile(doc):gmatch("```clojure\n(.-)```") do
		n += 1
		checked += 1
		keepsForms(("%s block %d"):format(doc, n), code)
	end
end

if #failures > 0 then
	for _, failure in failures do
		print("FAIL " .. failure)
	end
	print(("%d of %d formatter checks failed"):format(#failures, checked))
	process.exit(1)
end
print(("%d formatter checks passed"):format(checked))
