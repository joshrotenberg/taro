--!strict
local Reader = require("./reader")
local Types = require("./types")
local Macros = require("./macros")
local Tags = require("./tags")
local Signatures = require("./signatures")
local Recover = require("./recover")
type Node = Reader.Node
-- `used` is set when code refers to the name, so case can skip binding unused pattern names.
-- `signature` is the declared type of a function, and `module` those of a table's functions,
-- by name; `library` is set when the table is one of the modules that ship with Taro.
-- `external` is set for the value of a require. `settled` is set when Luau knows the value's
-- type where it is bound; see `settled` and `settle`. `types` is the name
-- that the types beside a module, or a function of one, are reached through. `declared` is the
-- type the name has, as Luau text. `loose` is set when Luau does not know the type until the
-- function ends; see `loose`.
type Binding = {
	target: string, mutable: boolean, used: boolean?,
	signature: Signatures.Signature?, module: {[string]: Signatures.Signature}?,
	library: boolean?, external: boolean?, settled: ("typed" | "open")?, types: string?,
	declared: string?, loose: boolean?,
}
type Env = {[string]: Binding}
-- `readModule` finds the file an `(import-macros :path)` names, relative to the importing file,
-- and returns its source and filename.
type Macro = (...any) -> ...any
-- State carried between REPL entries. Top-level names compile to fields of `__taro_repl`, a
-- table the host provides, so later entries and earlier functions share them.
-- With `preview`, an entry compiles as a module of its own that can use the session's names,
-- and changes nothing in the session. The compiler keeps in `session` what the macros of
-- earlier entries share with later ones.
export type Repl = {
	bindings: {[string]: Binding}, macros: {[string]: Macro}, preview: boolean?, session: Macros.Session?,
}
export type Options = {
	native: boolean?,
	readModule: ((path: string, from: string) -> (string, string))?,
	repl: Repl?,
	-- Modules a free name stands for, such as fs = "@lune/fs": a module that uses the name
	-- without binding it starts with `local fs = require("@lune/fs")`. A table names a field
	-- of a module: ["sh!"] = {module = "@taro/script", field = "sh!"} gives
	-- `local sh_bang = require("@taro/script")["sh!"]`.
	requires: {[string]: Required}?,
	-- Macro modules the file imports before its first form, as (import-macros :path) does.
	-- Modules the file reaches through import-macros do not import them.
	macros: {string}?,
	-- Globals the host provides beyond Luau's, such as game on Roblox. A module may use these
	-- and Luau's globals without binding them; any other unbound name is a compile error.
	globals: {string}?,
	-- A statement, such as do __taro_step() end, to run at the start of each function and of each turn of a
	-- loop, for a host that ends code which runs without end.
	step: string?,
	-- Emit code for the type checker alone, not to run: a case also compares its tags with the
	-- type of its value. See tags.luau.
	check: boolean?,
}
export type Required = string | { module: string, field: string }
-- The globals that every Luau host provides, as luau-analyze knows them.
local luauGlobals: {[string]: boolean} = {}
for _, name in {
	"_G", "_VERSION", "assert", "error", "gcinfo", "getfenv", "getmetatable", "ipairs", "newproxy",
	"next", "pairs", "pcall", "print", "rawequal", "rawget", "rawlen", "rawset", "require", "select",
	"setfenv", "setmetatable", "tonumber", "tostring", "type", "typeof", "unpack", "xpcall",
	"bit32", "buffer", "coroutine", "debug", "math", "os", "string", "table", "utf8", "vector",
} do
	luauGlobals[name] = true
end
-- The globals that generated code uses by name. A local with one of these names gets another in
-- Luau, so that it cannot capture that code.
local generatedGlobals: {[string]: boolean} = { type = true, table = true, error = true, math = true }
-- What to write instead of a form from another Lisp, for an unknown name that is one.
local unknownHints: {[string]: string} = {
	defn = "define a function with (fn name [params] ...)",
	def = "bind a name with (local name value)",
	lambda = "write (fn [params] ...)",
	["λ"] = "write (fn [params] ...)",
	str = "join strings with (.. a (tostring b))",
	global = "set a global with (set _G.name value)",
	count = "take a length with (# xs)",
	cond = "test several conditions with (if a x b y z)",
	first = "index with (. xs 1); arrays start at 1",
	nth = "index with (. xs i); arrays start at 1",
	doseq = "loop with (each [_ x (ipairs xs)] ...)",
	["return"] = "a function gives its last form, so put the rest in the other branch of an if",
}
for _, name in { "lshift", "rshift", "band", "bor", "bxor", "bnot" } do
	unknownHints[name] = "use bit32." .. name
end
-- Where a statement's value goes: false discards it, true returns it, and a string names the
-- local to assign it to, for a statement form hoisted out of an expression.
type Tail = boolean | string
-- Source positions for one generated line, ordered by generated column.
type Mark = { column: number, line: number, sourceColumn: number }
-- `arguments` is the first place the module's top level uses `...`, which holds a script's
-- arguments only when the host passes them to the module.
export type SourceMap = { lines: {{Mark}}, arguments: { line: number, column: number }? }

local infix: {[string]: string} = {
	["+"] = "+", ["-"] = "-", ["*"] = "*", ["/"] = "/", ["//"] = "//",
	["%"] = "%", ["^"] = "^", [".."] = "..", ["="] = "==", ["~="] = "~=",
	["<"] = "<", ["<="] = "<=", [">"] = ">", [">="] = ">=",
	["and"] = "and", ["or"] = "or",
}
local binaryOnly: {[string]: boolean} = { ["="] = true, ["~="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true, ["^"] = true }
local literals: {[string]: boolean} = { ["nil"] = true, ["true"] = true, ["false"] = true }
-- Number literals with no Luau spelling.
local specialNumbers: {[string]: string} = {
	[".inf"] = "math.huge", ["-.inf"] = "-math.huge", [".nan"] = "(0 / 0)", ["-.nan"] = "-(0 / 0)",
}
-- Heads with compiler meaning. Every other list is a call.
local special: {[string]: boolean} = {}
for name in ("if when fn do let local var set while for each icollect collect fcollect accumulate faccumulate break continue case match values pick-values native type-alias export-type type-fn export-type-fn macro macros macrodebug import-macros splice quote quasiquote unquote unquote-splicing hashfn case-try match-try not # . ?. :: -> ->> -?> -?>> doto tset length not= comment :"):gmatch("%S+") do
	special[name] = true
end
-- Functions of Luau and Lune that give no value.
local givesNothing: {[string]: boolean} = {
	print = true, warn = true, ["table.insert"] = true, ["table.sort"] = true, ["table.clear"] = true,
	["stdio.write"] = true, ["stdio.ewrite"] = true, ["fs.writeFile"] = true, ["fs.writeDir"] = true,
	["fs.removeFile"] = true, ["fs.removeDir"] = true, ["fs.move"] = true, ["fs.copy"] = true,
}
-- Forms whose value is nil, and forms that have the value of a form in them.
local givesNil: {[string]: boolean}, givesBranch: {[string]: boolean} = {}, {}
for name in ("local var set tset while for each comment type-alias export-type type-fn export-type-fn"):gmatch("%S+") do
	givesNil[name] = true
end
for name in ("if when do let case match -> ->>"):gmatch("%S+") do
	givesBranch[name] = true
end
-- Statement forms that need a function body when they appear inside an expression.
local blockForms: {[string]: boolean} = {}
local typeFunctionForms: {[string]: boolean} = { ["type-fn"] = true, ["export-type-fn"] = true }
-- Forms that also have a meaning in a type.
local typeForms: {[string]: boolean} = { ["->"] = true, values = true, unquote = true }
-- Types whose Taro and Luau spellings are the same.
local plainTypes: {[string]: boolean} = {
	string = true, number = true, boolean = true, any = true, unknown = true, thread = true, buffer = true,
}
for name in ("do let when while for each icollect collect fcollect accumulate faccumulate set tset case match ?. -?> -?>> doto"):gmatch("%S+") do
	blockForms[name] = true
end
local isIdentifier = Types.identifier
-- The binding for `...` in a vararg function.
local varargs: Binding = { target = "...", mutable = false }
-- An Env entry that no symbol can name, present while compiling a loop body in the same function.
local loopKey = "(loop)"
local inLoop: Binding = { target = "", mutable = false }
-- The entry instead of inLoop where a loop body is being compiled as part of an expression, which
-- break and continue cannot leave.
local inExpression: Binding = { target = "", mutable = false }
-- Present while compiling a macro body, where quasiquote is available.
local macroKey = "(macro)"
-- Present after a definition with an error that does not say what name it is for.
local anyKey = "(any)"
-- Present while compiling the body of a function whose declared result type does not allow nil.
local strictResultKey = "(strict result)"
-- Present while compiling the body of a function, unless its declared result type is nil or empty.
local resultKey = "(result)"
-- Present while compiling the body of a function that declares its result.
local declaredKey = "(declared result)"
-- Present while compiling the body of a function whose declared result is a pack without one fixed
-- type; its target is the statement that the compiler writes where it adds the result, and its
-- declared type is "()" for the empty pack.
local addedKey = "(added result)"
-- Present while compiling the body of a function whose declared result list a call that never
-- returns does not fit: Luau takes it as one value, so it is a statement there (#332).
local refusesNeverKey = "(refuses never)"

local escapes: {[string]: string} = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

-- The kinds of form the reader makes, which a macro may also build by hand.
local formKinds: {[string]: boolean} = {
	list = true, vector = true, map = true, symbol = true, string = true, number = true,
}

-- Where each macro was defined: the file, its text, and the (macro ...), (macros ...) or
-- (fn ...) form in it.
export type MacroOrigin = { path: string, source: string, form: Node }
local macroOrigins: {[Macro]: MacroOrigin} = setmetatable({}, { __mode = "k" }) :: any

-- The lines of a docstring. Lines after the first lose the indentation they share, as in
-- Python's cleandoc.
local function docLines(text: string): {string}
	local lines = text:gsub("[\0-\9\11-\31\127]", " "):split("\n")
	local shared: number? = nil
	for n = 2, #lines do
		local leading = #(lines[n]:match("^ *") :: string)
		if leading < #lines[n] then
			shared = math.min(shared or leading, leading)
		end
	end
	for n, line in lines do
		lines[n] = (if n > 1 and shared then line:sub(shared + 1) else line):gsub("%s+$", "")
	end
	return lines
end

local function quote(value: string): string
	-- Valid UTF-8 stays readable; other bytes above 127 are escaped so the output is UTF-8.
	local pattern = if utf8.len(value) then '[%c"\\]' else '[%c"\\\128-\255]'
	local escaped = value:gsub(pattern, function(ch)
		return escapes[ch] or ("\\%03d"):format(string.byte(ch))
	end)
	return '"' .. escaped .. '"'
end

local function token(node: Node?, value: string): boolean
	return node ~= nil and node.kind == "symbol" and node.value == value
end

local function isForm(node: Node, name: string): boolean
	return node.kind == "list" and token(node.items[1], name)
end

local function isCall(node: Node): boolean
	local head = if node.kind == "list" then node.items[1] else nil
	if not head then
		return false
	end
	return head.kind ~= "symbol" or head.value == ":" or not (special[head.value] or infix[head.value])
end

-- Whether the Luau spelling of a result type says that it allows nil.
local function nilableText(text: string): boolean
	return text:match("%?$") ~= nil or text == "any" or text == "unknown" or text == "nil"
		or text:match("|%s*nil%)?$") ~= nil or text:match("^%(?nil%s*|") ~= nil
end

-- Whether the declared result `node`, spelled `text` in Luau, allows nil. A pack does where each of
-- its types does. A variadic type may stand for no value, so it rules nothing out, and nor does the
-- empty pack: a case that matches nothing gives no results there. A type parameter T... rules nil
-- out, since it may stand for any values.
local function allowsNil(node: Node, text: string, path: string): boolean
	if not isForm(node, "values") then
		return nilableText(text)
	end
	for i = 2, #node.items do
		local item = node.items[i]
		if item.kind == "symbol" and item.value:sub(1, 3) == "..." then
			continue
		elseif Types.packName(item) or not nilableText(Types.emit(item, path, false, function() end)) then
			return false
		end
	end
	return true
end

local deepSimple: (Node) -> boolean

-- True when a form compiles to a Luau expression without hoisting statements, apart from
-- statements its first operand may hoist.
local function simple(node: Node): boolean
	local head = if node.kind == "list" then node.items[1] else nil
	if not head or head.kind ~= "symbol" then
		return true
	end
	local op = head.value
	if blockForms[op] or op == "splice" or op == "local" or op == "var" or op == "type-alias" or op == "export-type" or typeFunctionForms[op] then
		return false
	elseif op == "values" then
		return #node.items == 2
	elseif op == "fn" then
		local name = node.items[if token(node.items[2], "@native") then 3 else 2]
		return not (name and name.kind == "symbol")
	elseif op == "if" then
		-- Branches and later conditions run conditionally, so they cannot hoist statements.
		for i = 3, #node.items do
			if not deepSimple(node.items[i]) then
				return false
			end
		end
	end
	return true
end

-- True when a form contains no statement form outside function bodies, so evaluating it
-- never needs statements before it.
function deepSimple(node: Node): boolean
	if node.kind == "list" then
		local head = node.items[1]
		if head and head.kind == "symbol" then
			local op = head.value
			if blockForms[op] or op == "splice" or op == "local" or op == "var" or op == "type-alias" or op == "export-type" or typeFunctionForms[op] then
				return false
			elseif op == "fn" then
				return simple(node)
			elseif op == "values" and #node.items ~= 2 then
				return false
			elseif op == "pick-values" and not (node.items[2] and node.items[2].value == "1") then
				-- Any other count takes temporaries where several values count.
				return false
			elseif op == "quote" or op == "quasiquote" then
				return true
			end
		end
	elseif node.kind ~= "vector" and node.kind ~= "map" then
		return true
	end
	for _, item in node.items do
		if not deepSimple(item) then
			return false
		end
	end
	return true
end

-- (values a (values b c)) is (values a b c): as the last item, (values ...) gives all its values,
-- also where -> or ->> ends in it. Where that item is empty, the operand before it gives one value,
-- and is then (pick-values 1 operand), marked so that it compiles as an operand before the last one
-- does, with the same errors. Any other form is given back. `expand` gives the form that a
-- threading form stands for. Only what is judged or compiled as a value is joined.
local function flattened(node: Node, expand: (Node) -> Node): Node
	if not isForm(node, "values") then
		return node
	end
	local items: {Node}? = nil
	local current = node.items
	while #current > 1 do
		local last = current[#current]
		while (isForm(last, "->") or isForm(last, "->>")) and #last.items > 1 do
			last = expand(last)
		end
		if not isForm(last, "values") then
			break
		end
		local joined = items or table.clone(current)
		items, current = joined, joined
		table.remove(joined)
		if #last.items > 1 then
			table.move(last.items, 2, #last.items, #joined + 1, joined)
			continue
		end
		if #joined > 1 then
			local operand = joined[#joined]
			while (isForm(operand, "->") or isForm(operand, "->>")) and #operand.items > 1 do
				operand = expand(operand)
			end
			local function made(kind: "list" | "number" | "symbol", value: string, items: {Node}): Node
				return { kind = kind, value = value, items = items, line = operand.line, column = operand.column }
			end
			local one = made("list", "", { made("symbol", "pick-values", {}), made("number", "1", {}), operand })
			one.asOperand = true
			joined[#joined] = one
		end
		break
	end
	if not items then
		return node
	end
	local copy = table.clone(node)
	copy.items = items
	return copy
end

-- Whether `node`, as the one operand of values, can give other than one value: a call, "...", or
-- a form that gives several.
-- `expand` gives the form that a threading form stands for, which is judged in its place.
local function givesSeveral(node: Node, expand: (Node) -> Node): boolean
	if node.kind == "symbol" then
		return node.value == "..."
	elseif isForm(node, "->") or isForm(node, "->>") or isForm(node, "-?>") or isForm(node, "-?>>") then
		return #node.items > 1 and givesSeveral(if #node.items == 2 then node.items[2] else expand(node), expand)
	elseif isForm(node, "values") then
		local items = flattened(node, expand).items
		return #items ~= 2 or givesSeveral(items[2], expand)
	elseif isForm(node, "pick-values") then
		return not (node.items[2] and node.items[2].value == "1")
	elseif isForm(node, "accumulate") or isForm(node, "faccumulate") then
		local spec = node.items[2]
		return spec ~= nil and spec.items[1] ~= nil and spec.items[1].kind == "list"
	end
	return isCall(node)
end

local function isThreading(node: Node): boolean
	return isForm(node, "->") or isForm(node, "->>") or isForm(node, "-?>") or isForm(node, "-?>>")
end

-- Whether a branch of `node` gives several values with values or pick-values, so that one Luau
-- if expression or one temporary would drop all but the first. A call alone in a branch is one
-- value. `expand` gives the form that a threading form stands for.
local function spreads(node: Node, expand: (Node) -> Node): boolean
	local items = node.items
	if isThreading(node) then
		return #items > 1 and spreads(if #items == 2 then items[2] else expand(node), expand)
	elseif isForm(node, "values") then
		items = flattened(node, expand).items
		return #items ~= 2 or givesSeveral(items[2], expand) or spreads(items[2], expand)
	elseif isForm(node, "pick-values") then
		return givesSeveral(node, expand)
	elseif isForm(node, "if") then
		for i = 3, #items do
			if (i % 2 == 1 or i == #items) and spreads(items[i], expand) then
				return true
			end
		end
	elseif isForm(node, "do") and #items > 1 or (isForm(node, "when") or isForm(node, "let")) and #items > 2 then
		return spreads(items[#items], expand)
	end
	return false
end

-- The nil-safe thread that is the last of several operands of values, also through -> and ->>,
-- where it gives several values. Those follow the earlier ones only where it runs as statements.
-- Nil for any other form.
local function lastNilSafe(node: Node, expand: (Node) -> Node): Node?
	node = flattened(node, expand)
	if not isForm(node, "values") or #node.items < 3 then
		return nil
	end
	local last = node.items[#node.items]
	while (isForm(last, "->") or isForm(last, "->>")) and #last.items > 1 do
		last = expand(last)
	end
	if (isForm(last, "-?>") or isForm(last, "-?>>")) and givesSeveral(last, expand) then
		return last
	end
	return nil
end

-- The form that several values of `node` come through, where only statements that assign a
-- temporary for each keep them all: an if, a when or a thread that spreads, or values with a
-- nil-safe thread after other operands. Nil for any other node.
local function throughTemporaries(node: Node, expand: (Node) -> Node): Node?
	node = flattened(node, expand)
	while isForm(node, "values") and #node.items == 2 or isForm(node, "->") or isForm(node, "->>") do
		node = flattened(if isForm(node, "values") then node.items[2] else expand(node), expand)
	end
	if (isForm(node, "if") or isForm(node, "when") or isThreading(node)) and spreads(node, expand)
		or lastNilSafe(node, expand) then
		return node
	end
	return nil
end

-- Whether the value of several targets is compiled through such temporaries. pick-values passes
-- the number of values on to its operand, also where it is the last operand of values.
local function takesTemporaries(node: Node, expand: (Node) -> Node): boolean
	if throughTemporaries(node, expand) then
		return true
	end
	while isForm(node, "->") or isForm(node, "->>") or isForm(node, "values") and #node.items > 1 do
		node = if isForm(node, "values") then node.items[#node.items] else expand(node)
	end
	return isForm(node, "pick-values") and #node.items == 3 and (tonumber(node.items[2].value) or 0) > 1
		and takesTemporaries(node.items[3], expand)
end

local function withPrelude(prelude: {string}, code: string): string
	if #prelude == 0 then
		return code
	end
	return table.concat(prelude, "\n") .. (if code ~= "" then "\n" .. code else "")
end

-- Whether a Luau expression has `name` as a word outside strings and fields, so that it may
-- read a local of that name.
local function refersTo(code: string, name: string): boolean
	code = code:gsub("\1[^\2]*\2", ""):gsub("\\.", ""):gsub('"[^"]*"', '""')
	for before, word in code:gmatch("(%.?)([%a_][%w_]*)") do
		if before == "" and word == name then
			return true
		end
	end
	return false
end

-- Remove the ";" that statementText puts before the first statement of a block, where
-- nothing comes before it to be ambiguous with, and where Luau does not allow it.
local function opening(text: string): string
	local at = 1
	while text:sub(at, at) == "\1" do
		at = (text:find("\2", at, true) :: number) + 1
	end
	return if text:sub(at, at) == ";" then text:sub(1, at - 1) .. text:sub(at + 1) else text
end
local function indent(text: string): string
	return "\t" .. opening(text):gsub("\n", "\n\t")
end

-- Wrap a statement list in a Luau block such as `while c do ... end`.
local function block(opening: string, inner: string): string
	return opening .. (if inner ~= "" then "\n" .. indent(inner) else "") .. "\nend"
end

-- The statement that gives the result that the compiler adds to a function that declares
-- `declared`: a nil for each fixed type of a pack, so none for (values). Nil for a single type,
-- and for a pack with one fixed type, which take one nil. A generic pack may stand for values,
-- which the compiler cannot add: without a fixed type it takes one nil too, for check to report
-- (#332).
local function addedReturn(declared: Node?): string?
	if not declared or not isForm(declared, "values") then
		return nil
	end
	local nils: {string} = {}
	local generic = false
	for i = 2, #declared.items do
		local item = declared.items[i]
		if Types.packName(item) then
			generic = true
		elseif not (item.kind == "symbol" and item.value:sub(1, 3) == "...") then
			table.insert(nils, "nil")
		end
	end
	if #nils == 1 or generic and #nils == 0 then
		return nil
	end
	return if #nils == 0 then "return" else "return " .. table.concat(nils, ", ")
end

-- Whether a declared result is a generic pack T..., (values), or a pack with a generic pack or
-- two or more types that are not variadic. One type, also before or as a variadic one, takes a
-- value of type never.
local function refusesNever(declared: Node?): boolean
	if Types.packName(declared) then
		return true
	elseif not declared or not isForm(declared, "values") then
		return false
	end
	local fixed = 0
	for i = 2, #declared.items do
		local item = declared.items[i]
		if Types.packName(item) then
			return true
		elseif not (item.kind == "symbol" and item.value:sub(1, 3) == "...") then
			fixed += 1
		end
	end
	return fixed > 1 or #declared.items == 1
end

-- A when or an if as it is judged and compiled: the values in each branch joined, at every level
-- and also in a nested when or if, so that (values x (values)) counts as (values x). Without
-- `keepThreads`, each threading form that is the value of a branch is also replaced by what it
-- expands to. `node` itself where nothing changes.
-- The heads of the forms that `judged` can change. Any other form is left at once.
local judgedHeads: {[string]: boolean} =
	{ ["if"] = true, when = true, values = true, ["pick-values"] = true, ["->"] = true, ["->>"] = true }
local function judged(node: Node, expand: (Node) -> Node, keepThreads: boolean?): Node
	while not keepThreads and (isForm(node, "->") or isForm(node, "->>")) do
		node = expand(node)
	end
	local head = if node.kind == "list" then node.items[1] else nil
	if not (head and judgedHeads[head.value]) then
		return node
	end
	node = flattened(node, expand)
	-- The first and last places of `node` that can hold a value of it. Of an if they are the
	-- branches, of a when the last form, of one-operand values and of the marked operand, that one.
	local isIf = isForm(node, "if")
	local first, last = 3, #node.items
	if isForm(node, "values") and last == 2 then
		first = 2
	elseif node.asOperand and not isForm(node.items[3], "values") then
		-- A values there is an operand before the last one, which is not joined.
		last = 3
	elseif not isIf and not isForm(node, "when") then
		return node
	end
	local items: {Node}? = nil
	for i = first, last do
		-- Only a list can be joined or hold what can be.
		if node.items[i].kind == "list" and (i == last or (isIf and i % 2 == 1)) then
			local value = judged(node.items[i], expand, keepThreads)
			if value ~= node.items[i] then
				items = items or table.clone(node.items)
				assert(items)[i] = value
			end
		end
	end
	if not items then
		return node
	end
	local copy = table.clone(node)
	copy.items = items
	return copy
end

-- Whether a form can yield no value as a Luau expression: a comment, a when, or an if without
-- else or with such a form in a branch.
local function lacksValue(node: Node): boolean
	local items = node.items
	if isForm(node, "when") or isForm(node, "comment") then
		return true
	elseif not isForm(node, "if") then
		return false
	elseif #items % 2 == 1 then
		return true
	end
	for i = 3, #items do
		if (i % 2 == 1 or i == #items) and lacksValue(items[i]) then
			return true
		end
	end
	return false
end

-- `node` kept to one value where it can give more as a statement: a call or "...". Any other
-- form is given back.
local function oneValue(node: Node): Node
	local function made(kind: "list" | "number" | "symbol", value: string, items: {Node}): Node
		return { kind = kind, value = value, items = items, line = node.line, column = node.column }
	end
	local kept = node
	if node.kind == "symbol" and node.value == "..." then
		-- pick-values keeps a call to one value as it is, but not "...".
		kept = made("list", "", { made("symbol", "values", {}), node })
	elseif not isCall(node) then
		return node
	end
	return made("list", "", { made("symbol", "pick-values", {}), made("number", "1", {}), kept })
end

-- Whether a node is what case-try without catch gives back: the values that failed to match.
local function passesThrough(node: Node): boolean
	local first = if isForm(node, "values") then node.items[2] else node
	return first ~= nil and first.kind == "symbol" and first.gensym == true
		and first.value:match("^__taro_g%d+_unmatched$") ~= nil
end

-- A statement that starts with "(" would continue the previous line's expression.
local function statementText(code: string): string
	return if code:sub(1, 1) == "(" then ";" .. code else code
end

-- Luau allows a name or a parenthesized expression before a call or an index.
local function prefixExpression(text: string): string
	if text:match("^[A-Za-z_(]") and not literals[text] then
		return text
	end
	return "(" .. text .. ")"
end

-- Generated code carries "\1line:column\2" markers until `strip` turns them into a SourceMap.
-- `quote` escapes every control character, so string literals cannot contain a marker.
local function strip(raw: string, arguments: Node?): (string, SourceMap)
	local out: {string} = {}
	local map: SourceMap = {
		lines = {},
		arguments = if arguments then { line = arguments.line, column = arguments.column } else nil,
	}
	for index, text in raw:split("\n") do
		local marks: {Mark} = {}
		local parts: {string} = {}
		local width, position = 0, 1
		while true do
			local first, last, line, column = text:find("\1(%d+):(%d+)\2", position)
			if not first or not last or not line or not column then
				table.insert(parts, text:sub(position))
				break
			end
			local piece = text:sub(position, first - 1)
			table.insert(parts, piece)
			width += #piece
			table.insert(marks, { column = width + 1, line = tonumber(line) :: number, sourceColumn = tonumber(column) :: number })
			position = last + 1
		end
		out[index] = table.concat(parts)
		map.lines[index] = marks
	end
	return table.concat(out, "\n"), map
end

-- The source position for a generated line and column, or nil before the first mapped line.
local function locate(map: SourceMap, line: number, column: number): (number?, number?)
	local marks = map.lines[line]
	if marks and #marks > 0 then
		local best = marks[1]
		for _, mark in marks do
			if mark.column <= column then
				best = mark
			end
		end
		return best.line, best.sourceColumn
	end
	for previous = math.min(line - 1, #map.lines), 1, -1 do
		local before = map.lines[previous]
		if #before > 0 then
			local mark = before[#before]
			return mark.line, mark.sourceColumn
		end
	end
	return nil, nil
end

-- Stands in Luau for what a form with an error gives, and for a name that it would have bound.
local holeName = "__taro_hole"
-- Stands for a name that may also be a macro's.
local lostName = "__taro_lost"
local function isFormName(name: string): boolean
	return special[name] or infix[name] ~= nil
end

-- Compile a source, and raise its first error. With `recovery`, every error goes there, and what is
-- returned is not a program.
local function compileRaw(source: string, filename: string?, options: Options?,
	session: Macros.Session?, exports: {[string]: Macro}?, recovery: Recover.Recovery?): (string, Node?)
	local path = filename or "<input>"
	-- With `recovery`: the unknown names that were reported, the macros that did not compile, and whether
	-- the macros of a module that did not are missing.
	local unknown: {[string]: boolean}, lost: {[string]: boolean} = {}, {}
	local lostModule = false
	-- The macro called at each position, and what was reported for it.
	local calls: {[string]: string}, callsReported: {[string]: boolean} = {}, {}
	local function reportIn(file: string, line: number, column: number, message: string, name: string?)
		local problems = (recovery :: Recover.Recovery).problems
		-- A second error at a position is most likely about the same mistake.
		for _, problem in problems do
			if problem.line == line and problem.column == column and problem.path == file then
				return
			end
		end
		if #problems < Recover.most then
			table.insert(problems, { path = file, line = line, column = column, message = message, name = name })
		end
		-- Not every error leaves the form that it is in, so the search ends here and not in `recovering`.
		if #problems >= Recover.most then
			error(Recover.reported, 0)
		end
	end
	local function report(at: Node, message: string, name: string?)
		-- A mistake in a macro shows at each of its calls.
		local call = calls[at.line .. ":" .. at.column]
		if call and callsReported[call .. " " .. message] then
			return
		elseif call then
			callsReported[call .. " " .. message] = true
		end
		reportIn(path, at.line, at.column, message, name)
	end
	local forms = Reader.read(source, path, if recovery then function(line, column, message)
		reportIn(path, line, column, message)
	end else nil)
	-- The REPL session is the entry's; a macro module that it imports has its own names.
	local entry = if session then nil else options and options.repl
	local state = session or (entry and entry.session) or Macros.newSession()
	if not session then
		-- A later entry reads a macro module again, so that it sees changes to the file.
		state.site, state.importing, state.modules = nil, { [path] = true }, {}
	end
	if entry then
		entry.session = state
	end
	local preview = entry ~= nil and entry.preview == true
	local repl = if preview then nil else entry
	local requires: {[string]: Required} = options and options.requires or {}
	local globals: {[string]: boolean} = table.clone(luauGlobals)
	for _, name in options and options.globals or {} do
		globals[name] = true
	end
	-- With the `check` option: what the scan of the module found; the locals, by target, whose
	-- type may leave out values they can hold; and those whose fields the code around compares.
	local check = options ~= nil and options.check == true and not session
	local scanned: Tags.Scan = { optional = {}, narrowed = {} }
	local doubted: {[string]: boolean}, compared: {[string]: boolean} = {}, {}
	local checks = 0
	-- A position in a report of the type functions in tags.luau, padded so that reports sort by it.
	local function reportPosition(at: Node): string
		return ("%6d:%6d"):format(at.line, at.column)
	end
	-- A statement that makes luau-analyze run the type function `name`.
	local function reportLine(name: string, arguments: {string}): string
		checks += 1
		return ("type __taro_check%d = %s<%s>"):format(checks, name, table.concat(arguments, ", "))
	end
	-- The names of `requires` that the module uses without binding them.
	local required: {[string]: boolean} = {}
	-- Macros visible in this file: defined here or imported.
	local macros: {[string]: Macro} = if not entry then {} elseif preview or recovery then table.clone(entry.macros) else entry.macros
	-- The file's top-level scope. Its `...` has a binding of its own, to tell it from the `...`
	-- of a function, and `arguments` is the first symbol that uses it.
	local moduleVarargs: Binding = { target = "...", mutable = false }
	local top: Env = { ["..."] = moduleVarargs }
	-- What the body of a type-fn sees: `types` and the type functions of the file.
	local typeFunctions: Env = { types = { target = "types", mutable = false, settled = "typed" } }
	local arguments: Node? = nil
	if entry then
		for name, binding in entry.bindings do
			top[name] = binding
		end
	end
	local emit: (Node, Env) -> string
	-- A call that operation is compiling as an operand. An operator takes one value from each
	-- operand, so the call needs no parentheses, and Luau refines through type(x) == "string"
	-- only when the call is bare.
	local bareCall: Node? = nil
	local statement: (Node, Env, Tail) -> string
	local comprehension: (Node, Env) -> (string, string)
	local symbol: (Node, Env) -> string
	-- Readable Luau names for names that are not Luau identifiers, such as make_xs for
	-- make-xs. Filled from the whole module before it compiles; see `readableNames`.
	local readable: {[string]: string} = {}

	-- With `recovery`: how many errors there were when the compiler came to a form.
	local started: {[Node]: number} = {}
	local function fail(node: Node, message: string): never
		if recovery then
			-- An error in the form that was found before this one may be the reason for it.
			if not Recover.damaged(node) and #recovery.problems <= (started[node] or math.huge) then
				report(node, message)
			end
			error(Recover.reported, 0)
		end
		error(("%s:%d:%d: %s"):format(path, node.line, node.column, message), 0)
	end

	-- An error that says nothing of the code around it, which is compiled with a name in this place.
	local function mistake(node: Node, message: string, name: string?): string
		if not recovery then
			return fail(node, message)
		elseif not node.hole then
			report(node, message, name)
		end
		return holeName
	end
	local function mistakenName(name: string, node: Node, env: Env, message: string): string
		if unknown[name] or env[anyKey] then
			return holeName
		end
		unknown[name] = true
		return mistake(node, message, name)
	end
	local function mistakeInType(node: Node, message: string)
		if not Recover.damaged(node) then
			report(node, message)
		end
	end

	-- A body that first runs the host's step, except in a macro or a type function.
	local function stepped(code: string, scope: Env): string
		local step = options and options.step
		return if step and not scope[macroKey] and scope.types ~= typeFunctions.types then step .. (if code == "" then "" else "\n" .. code) else code
	end

	-- `code` without the source position markers before it.
	local function unmarked(code: string): string
		while code:sub(1, 1) == "\1" do
			code = code:sub((code:find("\2", 1, true) :: number) + 1)
		end
		return code
	end

	-- The types of function literals' parameters that the call they are in decides.
	local parameterTypes: {[Node]: string} = {}

	local function mark(node: Node): string
		return "\1" .. node.line .. ":" .. node.column .. "\2"
	end

	-- A name as a Luau identifier that it cannot share with another name.
	local function encodedName(name: string): string
		if isIdentifier(name) and name:sub(1, 7) ~= "__taro_" and not generatedGlobals[name] then
			return name
		end
		return "__taro_" .. name:gsub(".", function(ch)
			return ("%02x"):format(string.byte(ch))
		end)
	end

	-- The local a name is bound to at the top of a module: one of `requires` in the header, or
	-- one from the session in a preview.
	local function moduleName(name: string): string
		return readable[name] or encodedName(name)
	end

	local function rename(node: Node, value: string): Node
		local copy = table.clone(node)
		copy.value = value
		return copy
	end

	-- Statements that must run before the statement being compiled: a statement form inside
	-- an expression is hoisted here, assigning its value to a temporary. nil where an
	-- expression may not run unconditionally before its statement, such as an `and` operand;
	-- there a statement form becomes an immediately called function instead.
	local hoist: {string}? = nil

	-- Run `f` with a fresh hoist buffer, returning the hoisted statements and f's result.
	local function capture(f: () -> string): ({string}, string)
		local saved = hoist
		local buffer: {string} = {}
		hoist = buffer
		local value = f()
		hoist = saved
		return buffer, value
	end

	-- Run `f` where nothing may be hoisted.
	local function unhoisted(f: () -> string): string
		local saved = hoist
		hoist = nil
		local value = f()
		hoist = saved
		return value
	end

	-- The names that `inferLiterals` has added to the function being compiled. Luau allows a
	-- function 200 locals, so past a limit the literals stay without types.
	local inferenceNames = 0

	-- Run `f`. With `recovery`, where it raises an error, report that, and give `otherwise()`.
	local nested = 0
	local function recovering<T>(f: () -> T, otherwise: () -> T): T
		-- Luau allows 200 calls of pcall inside each other.
		if not recovery or nested >= 100 then
			return f()
		end
		local savedHoist, savedBareCall, savedNames = hoist, bareCall, inferenceNames
		nested += 1
		local done, result: any = pcall(f)
		nested -= 1
		if done then
			return result
		end
		hoist, bareCall, inferenceNames = savedHoist, savedBareCall, savedNames
		if result ~= Recover.reported then
			-- The error of an assert-compile or of a type. Anything else is a fault in going on.
			local text = tostring(if type(result) == "table" then result.taro else result)
			local file, line, column, message = text:match("^([^\n]-):(%d+):(%d+): (.*)$")
			if file and line and column and message then
				reportIn(file, tonumber(line) :: number, tonumber(column) :: number, message)
			end
		end
		if #recovery.problems >= Recover.most then
			error(Recover.reported, 0)
		end
		return otherwise()
	end

	-- Run `f`, and keep only the first error in it.
	local function firstError<T>(f: () -> T): T
		local problems = (recovery :: Recover.Recovery).problems
		local before, known = #problems, table.clone(unknown)
		local value = f()
		for i = #problems, before + 2, -1 do
			problems[i] = nil
		end
		local first = problems[before + 1]
		unknown = known
		if first and first.name then
			unknown[first.name] = true
		end
		return value
	end

	-- Let `names` stand for anything. Calls of one that may be a macro's are not checked. With `unsure`,
	-- each may be one, and a name that is bound already stays as it is.
	local function assume(names: {[string]: boolean}, env: Env, unsure: boolean?)
		for name, macro in names do
			if env == top and (globals[name] or requires[name]) then
				-- Most likely not a name of the code's own, which only setting it would tell.
				unknown[name] = true
			elseif not unsure or not env[name] then
				env[name] = { target = if macro or unsure then lostName else holeName, mutable = true }
			end
		end
	end

	-- Whether a form calls an unknown name, which is then reported. The name may be a form of another
	-- language, such as (defn f [x] x), so what follows it says nothing.
	local function unknownCall(node: Node, env: Env): boolean
		local head = if node.kind == "list" then node.items[1] else nil
		local name = if head and head.kind == "symbol" and not isFormName(head.value) then head.value:match("^[^.:]+") else nil
		if not head or not name then
			return false
		elseif env[name] and env[name].target == lostName then
			return true
		elseif env[head.value] or env[name] or globals[name] or requires[name] then
			return false
		end
		symbol(if head.value:match("^[^:]+:[^:]+$") then rename(head, name) else head, env)
		return true
	end

	-- Whether a definition with an error does not say what name it is for, as where the name is missing.
	local function nameless(node: Node): boolean
		if not (isForm(node, "local") or isForm(node, "var")) then
			return false
		elseif #node.items < 3 then
			return true
		end
		local pattern = node.items[2]
		local first = if pattern.kind == "list" then pattern.items[1] else pattern
		return first == nil or first.kind == "string" or first.kind == "number"
			or (first.kind == "symbol" and (isFormName(first.value) or globals[first.value:match("^[^.:]*") :: string] == true))
	end

	-- Compile the statement `node` with `f`. With `recovery`, where it has an error, the names it would
	-- have bound stand for anything in the statements after it.
	local function recoverStatement(node: Node, env: Env, f: () -> ())
		if not recovery then
			f()
		elseif node.hole then
			assume(node.hole, env)
		elseif unknownCall(node, env) then
			assume(Recover.namesOf(node), env, true)
		else
			started[node] = #recovery.problems
			recovering(function(): any
				if not Recover.misshapen(node, isFormName) then
					f()
					return nil
				end
				firstError(function(): any
					f()
					return nil
				end)
				if #(recovery :: Recover.Recovery).problems > started[node] then
					assume(Recover.namesOf(node), env, true)
				end
				return nil
			end, function(): any
				assume(Recover.namesBound(node), env)
				if nameless(node) then
					env[anyKey] = inLoop
				end
				return nil
			end)
		end
	end

	-- The items of a body, with the forms of each (splice form ...) from items[start] on in its
	-- place.
	local function spliced(items: {Node}, start: number): {Node}
		local result: {Node}? = nil
		for i = start, #items do
			if isForm(items[i], "splice") then
				local target = result or table.move(items, 1, i - 1, 1, {})
				local inner = spliced(items[i].items, 2)
				table.move(inner, 2, #inner, #target + 1, target)
				result = target
			elseif result then
				table.insert(result, items[i])
			end
		end
		return result or items
	end

	local function misplacedSplice(node: Node): never
		return fail(node, "splice must be at the top level of a file or in a body, such as that of fn, let or do")
	end

	-- With the `check` option: whether a branch in tail position calls print, or another function of
	-- Luau that gives no value, whether one gives a value, and the last forms where the first is true
	-- and the second is not.
	local tailPrints, tailGives = false, false
	local printsLast: {[Node]: boolean} = {}
	-- A call of process.exit or error, which does not return.
	local function exits(node: Node, env: Env): boolean
		return isForm(node, "process.exit") and not env.process or isForm(node, "error") and not env.error
	end
	-- Whether every branch of a form ends in such a call.
	local function alwaysExits(node: Node, env: Env): boolean
		local items = node.items
		if isForm(node, "do") or isForm(node, "let") then
			return #items > 1 and alwaysExits(items[#items], env)
		elseif isForm(node, "if") then
			for i = 3, #items do
				if (i % 2 == 1 or i == #items) and not alwaysExits(items[i], env) then
					return false
				end
			end
			return #items >= 4 and #items % 2 == 0
		elseif isForm(node, "case") or isForm(node, "match") then
			for i = 4, #items, 2 do
				if not alwaysExits(items[i], env) then
					return false
				end
			end
			return #items >= 4 and token(items[#items - 1], "_")
		end
		return exits(node, env)
	end
	-- With the `check` option: whether the function being compiled has no declared result and only some
	-- of its branches exit. Luau compares `return process.exit(1)`, of type never, with the results of
	-- the others, so the call is a statement there (#278).
	local someExit = false
	local function noteTail(node: Node, env: Env)
		local op = if node.kind == "list" and node.items[1] and node.items[1].kind == "symbol" then node.items[1].value else ""
		if givesNothing[op] and isCall(node) and not env[op:match("^[^.]+") :: string] then
			tailPrints = true
		elseif op == "if" then
			for i = 3, #node.items do
				if i % 2 == 1 or i == #node.items then
					noteTail(node.items[i], env)
				end
			end
		elseif not (token(node, "nil") or givesNil[op] or exits(node, env)) then
			tailGives = true
		end
	end

	-- Compile items[start..] as a block. A tail block returns the value of its last form. With `open`,
	-- it is the body of a script, or of a function with no declared result, for the type checker. Where
	-- some branches of its last form give no value and the others nil, Luau rejects the returns, so such a
	-- form is a statement. Where one gives a value, the returns stay, for the type of the result.
	local function body(items: {Node}, start: number, env: Env, tail: Tail, open: boolean?): string
		items = spliced(items, start)
		local lines: {string} = {}
		local outer = someExit
		local function add(i: number)
			if open ~= nil and i == #items then
				someExit = open and not alwaysExits(items[i], env)
			end
			if i < #items and (isForm(items[i], "break") or isForm(items[i], "continue")) then
				fail(items[i + 1], "unreachable form after (" .. items[i].items[1].value .. ")")
			end
			local names = inferenceNames
			local function compiled(last: Tail): string
				return withPrelude(capture(function()
					return statement(items[i], env, last)
				end))
			end
			local code = ""
			if not open or i < #items or isCall(items[i]) then
				code = compiled(if i == #items then tail else false)
			else
				if not printsLast[items[i]] then
					tailPrints, tailGives = false, false
					code = compiled(tail)
					printsLast[items[i]] = tailPrints and not tailGives
				end
				if printsLast[items[i]] then
					-- Only now is it known, since a name such as print can be a local in the branch.
					inferenceNames = names
					code = compiled(false)
				end
			end
			if inferenceNames > names and (i < #items or tail == false) and isCall(items[i]) then
				-- The names end with the statement, so that they do not add up in a long body.
				code = block("do", code)
				inferenceNames = names
			end
			if code ~= "" then
				table.insert(lines, mark(items[i]) .. code)
			end
		end
		for i = start, #items do
			recoverStatement(items[i], env, function()
				add(i)
			end)
		end
		someExit = outer
		if #lines == 0 and tail == true then
			local added = env[addedKey]
			return if added then added.target else "return nil"
		end
		return table.concat(lines, "\n")
	end

	-- Compile the one form of an if branch or a case clause as a block.
	local function branchBody(node: Node, env: Env, tail: Tail): string
		if isForm(node, "splice") then
			misplacedSplice(node)
		end
		return body({ node }, 1, env, tail)
	end

	-- In a guard of a case, the paths that the names of its pattern stand for.
	local guardPaths = ""

	-- `target`, or in a guard another name where a path that the guard reads refers to `target`.
	local function outsidePaths(target: string): string
		while guardPaths ~= "" and refersTo(guardPaths, target) do
			target = "__taro_inner_" .. target
		end
		return target
	end

	local function bind(node: Node, env: Env, mutable: boolean): string
		local name = node.value
		if node.hash then
			-- $1 to $9 cannot be written as binding names, so they cannot collide with others.
			local target = outsidePaths("__taro_arg" .. name:sub(2))
			env[name] = { target = target, mutable = mutable }
			return target
		end
		if node.kind ~= "symbol" or literals[name] or not name:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
			fail(node, "expected a binding name")
		end
		if special[name] or infix[name] then
			mistake(node, "cannot bind reserved form " .. name)
		elseif macros[name] then
			mistake(node, "cannot bind " .. name .. "; it is a macro")
		elseif node.quoted and not node.gensym then
			mistake(node, "a macro template binds " .. name .. "; write " .. name
				.. "# for a fresh name, or (sym :" .. name .. ") to bind it on purpose")
		end
		-- Reserve this namespace for encoded identifiers and discarded values.
		local target = name
		if node.gensym then
			target = name -- gensym makes a unique identifier
		elseif repl and env == top then
			-- REPL fields persist between entries, which one module's scan cannot see.
			target = encodedName(name)
		else
			target = outsidePaths(readable[name] or encodedName(name))
		end
		if repl and env == top then
			target = "__taro_repl." .. target
		end
		env[name] = { target = target, mutable = mutable }
		if mutable and scanned.narrowed[name] then
			doubted[target] = true
		end
		return target
	end

	-- Add the locals whose fields `node` compares to `compared`, for the code in it.
	local function compare(node: Node)
		local found: {Node} = {}
		Tags.compared(node, found)
		compared = table.clone(compared)
		for _, item in found do
			local name = item.value:match("^[^.]+") or ""
			compared[if item.hash then "__taro_arg" .. name:sub(2) else moduleName(name)] = true
		end
	end

	-- Whether the type of a Luau expression may leave out values that it can have. Luau narrows
	-- a var to the type of the value last assigned, also at the start of a loop that assigns
	-- another later, and a field to the value it was compared with, also after a call.
	local function doubtful(code: string): boolean
		local root = ""
		for path in code:gsub("\1[^\2]*\2", ""):gsub("%b[]", ".k"):gmatch("%.?[%a_][%w_]*") do
			local inField = path:sub(1, 1) == "."
			if not inField then
				root = path
			end
			if (if inField then compared else doubted)[root] then
				return true
			end
		end
		return false
	end

	-- Whether `target` is a REPL field rather than a local name.
	local function isField(target: string): boolean
		return target:sub(1, 12) == "__taro_repl."
	end

	-- What to write for an unknown name that @taro/core has. The names come from the library's
	-- source, read once, where the host can read it. Macros and type functions cannot use the library.
	local coreNames: {[string]: any}? = nil
	local function coreHint(name: string, env: Env): string?
		local readModule = options and options.readModule
		if not readModule or env[macroKey] or env.types == typeFunctions.types then
			return nil
		end
		local names = coreNames
		if not names then
			local read, found = pcall(function()
				return Signatures.ofModule(Reader.read(readModule("@taro/core", path)))
			end)
			names = if read then found else {}
			coreNames = names
		end
		return if names and names[name]
			then ("it is in @taro/core: (local {: %s} (require :@taro/core))"):format(name)
			else nil
	end

	function symbol(node: Node, env: Env): string
		local name = node.value
		if name:sub(1, 1) == ":" and #name > 1 then
			return quote(name:sub(2))
		end
		if literals[name] then
			return if node.hole then holeName else name
		end
		if env[name] then
			env[name].used = true
			if env[name] == moduleVarargs then
				arguments = arguments or node
			end
			return env[name].target
		end
		if name == "..." then
			return mistake(node, "... is only available in a function that takes ...")
		end
		if name:match("^[^:]+:[^:]+$") then
			return mistake(node, "method reference " .. name .. " must be called")
		end
		local first, rest = name:match("^([^.]+)(.*)$")
		local free = first ~= nil and not env[first] and requires[first] ~= nil
		if not first or not rest or not (env[first] or free or globals[first]) then
			if first and first:match("^[A-Za-z_\128-\255][A-Za-z_0-9?!%-\128-\255]*$") then
				local hint = unknownHints[first] or coreHint(first, env)
				return mistakenName(first, node, env, "unknown name " .. first .. (if hint then "; " .. hint else ""))
			end
			return mistake(node, "invalid or unbound symbol " .. name)
		end
		if env[first] then
			env[first].used = true
		end
		if free then
			required[first] = true
		end
		local result = if env[first] then env[first].target elseif free then moduleName(first) else first
		while rest ~= "" do
			local field, tail = rest:match("^%.([A-Za-z_][A-Za-z_0-9%-?!]*)(.*)$")
			if not field or not tail then
				return mistake(node, "invalid field in " .. name)
			end
			result ..= if isIdentifier(field) then "." .. field else "[" .. quote(field) .. "]"
			rest = tail
		end
		return result
	end

	-- Emit the type at `index`. A type written as in Luau continues past that one form, as in
	-- `number | string` or `(number) -> string`; point at Taro's spelling for those.
	local function typed(items: {Node}, index: number, results: boolean?, pattern: boolean?): string
		local at = items[index]
		local op = items[index + 1]
		-- `& name` at the end of a pattern, or before &as, is a rest pattern, not an intersection.
		-- The name can have a type, as in `& name: [number]`, and be a pattern, as in `& [a]: [number]`.
		local tail = items[index + 2]
		local after = items[index + 3]
		if tail and tail.kind == "symbol" and tail.value:sub(-1) == ":" then
			after = items[index + 4]
		elseif tail and tail.kind ~= "symbol" and after and after.kind == "symbol" and after.value == ":" then
			after = items[index + 5]
		end
		local rest = pattern and op and op.kind == "symbol" and op.value == "&"
			and (after == nil or (after.kind == "symbol" and after.value == "&as"))
		if at.kind == "symbol" and at.value:find("<", 1, true) and not at.value:find(">", 1, true) then
			local pieces = { at.value }
			local found = false
			local nextIndex = index + 1
			while items[nextIndex] do
				local piece = items[nextIndex]
				table.insert(pieces, piece.value)
				if piece.kind == "symbol" and piece.value:find(">", 1, true) then
					found = true
					break
				end
				nextIndex += 1
			end
			local written = table.concat(pieces, " ")
			if found and written:sub(-1) ~= "?" then
				local generic = (written:gsub(",", " "):gsub(">", ""):gsub("<", " "):gsub("%s+", " "))
					:match("^%s*(.-)%s*$") :: string
				fail(at, "expected a Luau type name; a generic type is written (of " .. generic .. ")")
			end
			local name = at.value:match("^([^<]+)<") :: string
			fail(at, "expected a Luau type name; a generic type is written (of " .. name .. " arguments ...)")
		end
		if op and op.kind == "symbol" and op.value == "->"
			and items[index + 2] and items[index + 2].kind ~= "number" then
			local args: {Node} = if at.kind == "list" or at.kind == "vector" then at.items else {at}
			local parts: {string} = {}
			for _, arg in ipairs(args) do
				table.insert(parts, Types.spell(arg))
			end
			fail(op, "a function type is written (-> [" .. table.concat(parts, " ") .. "] "
				.. Types.spell(items[index + 2]) .. ")")
		end
		if recovery and (if at.kind == "list" then at.items[1] and special[at.items[1].value] and not typeForms[at.items[1].value]
			else at.kind == "symbol" and (at.value:match("^[%a_:]") == nil or at.value:sub(-1) == ":")) then
			-- The type is missing, and this is what comes after it.
			Types.emit(at, path, results)
		end
		local text = Types.emit(at, path, results, if recovery then mistakeInType else nil)
		if op and not rest and op.kind == "symbol" and (op.value == "|" or op.value == "&") and items[index + 2] then
			local form = if op.value == "|" then "a union" else "an intersection"
			fail(op, form .. " is written (" .. op.value .. " " .. Types.spell(at) .. " "
				.. Types.spell(items[index + 2]) .. ")")
		end
		return text
	end

	-- A trailing colon consumes the next form as a type, including compound types.
	local function typedBinding(items: {Node}, index: number, pattern: boolean?): (Node, string, number)
		local name = items[index]
		if name.kind ~= "symbol" or name.value:sub(-1) ~= ":" then
			return name, "", index + 1
		end
		if not items[index + 1] then
			fail(name, "expected a type after ':'")
		end
		if name.value == "...:" and Types.packName(items[index + 1]) then
			return rename(name, "..."), ": " .. items[index + 1].value, index + 2
		end
		return rename(name, name.value:sub(1, -2)), ": " .. typed(items, index + 1, nil, pattern), index + 2
	end

	-- Like typedBinding, but a vector or map pattern takes its type after a separate ':'.
	local function bindingEntry(items: {Node}, index: number, pattern: boolean?): (Node, string, number)
		local node = items[index]
		if node.kind ~= "vector" and node.kind ~= "map" then
			return typedBinding(items, index, pattern)
		end
		if not token(items[index + 1], ":") then
			return node, "", index + 1
		end
		if not items[index + 2] then
			fail(items[index + 1], "expected a type after ':'")
		end
		return node, ": " .. typed(items, index + 2, nil, pattern), index + 3
	end

	local temporaries = 0

	-- Number temporaries and fresh names after those a program writes itself, so that a local
	-- it names __taro_tmp1 or __taro_g1_x is never one of them.
	local function skipWritten(node: Node)
		if node.kind == "symbol" then
			local kind, digits = node.value:match("^__taro_([tmpg]+)(%d+)")
			local n = if digits and #digits < 16 then tonumber(digits) :: number else 0
			if kind == "tmp" then
				temporaries = math.max(temporaries, n)
			elseif kind == "g" then
				state.gensyms = math.max(state.gensyms, n)
			end
		end
		for _, item in node.items do
			skipWritten(item)
		end
	end

	local function temporary(): string
		temporaries += 1
		return "__taro_tmp" .. temporaries
	end

	-- Whether a tail assigns several temporaries, "a, b", as a collect body does.
	local function multiTail(tail: Tail): boolean
		return type(tail) == "string" and tail:find(",", 1, true) ~= nil
	end

	-- The assignment of one value to a tail, with nil for any further temporaries.
	local function assign(tail: string, value: string): string
		local _, extra = tail:gsub(",", "")
		return tail .. " = " .. value .. string.rep(", nil", extra)
	end

	-- Whether the last statement of `code` assigns the tail, so that no way through it, short of an
	-- error, leaves the tail as it was.
	local function assigns(code: string, tail: string): boolean
		local last = 0
		local plain = "\n" .. code:gsub("\1[^\2]*\2", "")
		for at in plain:gmatch("\n()[^%s})%]]") do
			last = at
		end
		return plain:sub(last, last + #tail + 2) == tail .. " = "
	end

	-- The statement that delivers `value` as a tail: a return, or an assignment to a temporary.
	local function deliver(tail: Tail, value: string): string
		return if tail == true then "return " .. value elseif type(tail) == "string" then assign(tail, value) else ""
	end

	-- Whether evaluating `node`, compiled to `code`, later than written gives the same value:
	-- literals, names other than vars, and temporaries. Taro code cannot assign a global.
	local function pure(node: Node, env: Env, code: string): boolean
		if code:match("^__taro_tmp%d+$") or node.kind == "number" or node.kind == "string" then
			return true
		elseif node.kind == "symbol" then
			local binding = env[node.value]
			if node.value:match("^:.") then
				return true
			end
			local owner, field = node.value:match("^([^.]+)%.([^.]+)$")
			local module = if owner and env[owner] and env[owner].library then env[owner].module else nil
			if module and field and module[field] then
				return true -- a function of one of Taro's own libraries
			end
			-- A field such as t.x can change.
			return not node.value:find(".", 1, true) and (binding == nil or not binding.mutable)
		end
		-- Creating an anonymous function has no effects to reorder.
		return isForm(node, "fn") and simple(node)
	end

	-- Compile operands in order. When one hoists statements, the operands before it that are
	-- not pure are saved to temporaries first, so they still evaluate in written order.
	local function sequence(nodes: {Node}, env: Env, compile: (Node, number) -> string): {string}
		local results: {string} = {}
		for i, node in nodes do
			local current = hoist
			local before = if current then #current else 0
			results[i] = compile(node, i)
			local buffer = hoist
			if buffer and #buffer > before then
				local at = before
				for j = 1, i - 1 do
					if not pure(nodes[j], env, results[j]) then
						local saved = temporary()
						at += 1
						table.insert(buffer, at, "local " .. saved .. " = " .. results[j])
						results[j] = saved
					end
				end
			end
		end
		-- A last node that gives no values, such as (values), leaves nothing to write. The one
		-- before it still gives one value, also where it is a call or "...".
		if results[#results] == "" then
			table.remove(results)
			local last = results[#results]
			if last and (last:sub(-1) == ")" or last:sub(-3) == "...") then
				results[#results] = "(" .. last .. ")"
			end
		end
		return results
	end

	local destructureFields: (Node, string, Env, boolean, {string}, {[string]: boolean}) -> ()

	-- Bind a name or pattern to the Luau expression `value`, appending declarations to `lines`.
	local function destructure(pattern: Node, value: string, annotation: string, env: Env, mutable: boolean,
		lines: {string}, seen: {[string]: boolean}, nested: boolean)
		if pattern.kind == "symbol" then
			if nested and pattern.value == "_" then
				return
			end
			local target = bind(pattern, env, mutable)
			if seen[target] then
				fail(pattern, "duplicate binding " .. pattern.value)
			end
			seen[target] = true
			if check and annotation == "" and doubtful(value) then
				doubted[target] = true
			end
			table.insert(lines, if isField(target) then target .. " = " .. value else "local " .. target .. annotation .. " = " .. value)
			return
		elseif pattern.kind ~= "vector" and pattern.kind ~= "map" then
			fail(pattern, "expected a binding name or a destructuring pattern")
		end
		local source = temporary()
		if check and annotation == "" and doubtful(value) then
			doubted[source] = true
		end
		table.insert(lines, "local " .. source .. annotation .. " = " .. value)
		destructureFields(pattern, source, env, mutable, lines, seen)
	end

	-- The name of a string or keyword key that is a Luau identifier, written as `t.name`.
	local function identifierKey(key: Node): string?
		local name = if key.kind == "string" then key.value
			elseif key.kind == "symbol" and key.value:match("^:.") then key.value:sub(2)
			else nil
		return if name and isIdentifier(name) then name else nil
	end

	local function field(source: string, name: string): string
		return source .. (if isIdentifier(name) then "." .. name else "[" .. quote(name) .. "]")
	end

	destructureFields = function(pattern: Node, source: string, env: Env, mutable: boolean,
		lines: {string}, seen: {[string]: boolean})
		local items = pattern.items
		local entries: {{pattern: Node, annotation: string, value: string}} = {}
		local i = 1
		if pattern.kind == "vector" then
			local position = 1
			while i <= #items do
				local item = items[i]
				if token(item, "&as") then
					local whole = items[i + 1]
					if not whole or whole.kind ~= "symbol" or items[i + 2] then
						fail(item, "&as expects one name at the end of a pattern")
					end
					table.insert(entries, { pattern = whole, annotation = "", value = source })
					i += 2
				elseif token(item, "&") then
					if not items[i + 1] then
						fail(item, "& expects a rest pattern")
					end
					local rest, annotation, nextIndex = bindingEntry(items, i + 1)
					if items[nextIndex] and not token(items[nextIndex], "&as") then
						fail(item, "& expects one rest pattern at the end")
					end
					local value = "{table.unpack(" .. source .. ", " .. position .. ")}"
					table.insert(entries, { pattern = rest, annotation = annotation, value = value })
					i = nextIndex
				else
					local child, annotation, nextIndex = bindingEntry(items, i, true)
					table.insert(entries, { pattern = child, annotation = annotation, value = source .. "[" .. position .. "]" })
					position += 1
					i = nextIndex
				end
			end
		else
			-- Keys are compiled before any name in this pattern is bound.
			while i <= #items do
				local key = items[i]
				if not items[i + 1] then
					fail(key, "map pattern expects key/pattern pairs")
				end
				local child, annotation, nextIndex = bindingEntry(items, i + 1)
				local value: string
				if token(key, "&as") then
					value = source
				elseif token(key, ":") then
					if child.kind ~= "symbol" then
						fail(key, "':' shorthand expects a name")
					end
					value = field(source, child.value)
				elseif key.kind == "symbol" and key.value:match("^:.") then
					value = field(source, key.value:sub(2))
				else
					value = source .. "[" .. emit(key, env) .. "]"
				end
				table.insert(entries, { pattern = child, annotation = annotation, value = value })
				i = nextIndex
			end
		end
		for _, entry in entries do
			destructure(entry.pattern, entry.value, entry.annotation, env, mutable, lines, seen, true)
		end
	end

	-- Run statements as an expression. Inside a vararg function the wrapper forwards `...`.
	local function immediate(inner: string, env: Env): string
		if env["..."] then
			return "(function(...)\n" .. indent(inner) .. "\nend)(...)"
		end
		return "(function()\n" .. indent(inner) .. "\nend)()"
	end


	local function declarationName(node: Node): (Node, string)
		local base, parameters = node.value:match("^([^<>]+)<([^<>]*)>$")
		if not base or not parameters then
			return node, ""
		end
		local names = parameters:split(",")
		local seen: {[string]: boolean} = {}
		local packs = false
		for _, name in names do
			local several = name:match("^(.+)%.%.%.$")
			if not Types.typeName(several or name) or seen[several or name] then
				fail(node, "invalid or duplicate generic parameter '" .. name .. "'")
			elseif packs and not several then
				fail(node, "generic parameter '" .. name .. "' goes before those with ...")
			end
			packs = several ~= nil
			seen[several or name] = true
		end
		return rename(node, base), "<" .. table.concat(names, ", ") .. ">"
	end

	local function fnName(node: Node): Node?
		local candidate = node.items[if token(node.items[2], "@native") then 3 else 2]
		return if candidate and candidate.kind == "symbol" then candidate else nil
	end

	-- Record that Luau knows the types of the names that `pattern` binds. `open` is set for a
	-- table literal bound without a type, whose fields later code may still add.
	local function settle(pattern: Node, env: Env, open: boolean?)
		if pattern.kind == "symbol" then
			local binding = env[pattern.value]
			if binding and not binding.mutable then
				binding.settled = if open then "open" else "typed"
			end
		end
		for _, item in pattern.items do
			settle(item, env)
		end
	end

	-- What a literal is: number, string or boolean, or a table with the shapes of its items.
	-- "?" for anything else.
	local function shape(node: Node): string
		if node.kind == "map" or node.kind == "vector" then
			local parts: {string} = {}
			for i = 1, #node.items, if node.kind == "map" then 2 else 1 do
				local item = node.items[i]
				table.insert(parts, if node.kind == "vector" then shape(item)
					elseif node.items[i + 1] then item.value .. " " .. shape(node.items[i + 1]) else "")
			end
			table.sort(parts)
			return node.kind .. "(" .. table.concat(parts, " ") .. ")"
		end
		return if node.kind == "string" or node.value:match("^:.") then "string"
			elseif node.kind == "number" then "number"
			elseif node.value == "true" or node.value == "false" then "boolean"
			else "?"
	end

	-- The signature of the function that `head` names: one of this file, or a function of a
	-- required module, as in c.map. Also what the names of the module's types start with.
	local function signatureOf(head: Node, env: Env): (Signatures.Signature?, string)
		if head.kind ~= "symbol" then
			return nil, ""
		end
		local binding = env[head.value]
		if binding then
			return binding.signature, binding.types or ""
		end
		local owner, field = head.value:match("^([^.:]+)%.([^.:]+)$")
		local holder = if owner then env[owner] else nil
		local module = if holder then holder.module else nil
		return if module and field then module[field] else nil, if holder then holder.types or "" else ""
	end

	local threaded: (Node) -> Node

	-- Whether Luau knows the type of `node`'s value where it is written. It does not know what
	-- a loop puts in a table, or what an unannotated parameter is, until the function ends, and
	-- a type written from such a value would be `unknown`.
	local function settled(node: Node, env: Env): boolean
		local items = node.items
		if node.kind == "symbol" then
			local name = node.value
			if literals[name] or name:match("^:.") then
				return name ~= "nil"
			end
			local owner = env[name:match("^[^.]+") or ""]
			return if env[name] then env[name].settled ~= nil else owner ~= nil and owner.settled == "typed"
		elseif node.kind == "vector" or node.kind == "map" then
			local step = if node.kind == "map" then 2 else 1
			for i = step, #items, step do
				if not isForm(items[i], "fn") and not settled(items[i], env) then
					return false
				elseif step == 1 and shape(items[i]) ~= shape(items[1]) then
					-- Luau gives the first of [{:a 1 :b 2} {:a 1}] a type of its own.
					return false
				end
			end
			return #items > 0
		elseif node.kind ~= "list" then
			return true
		end
		local head = items[1]
		local op = if head and head.kind == "symbol" then head.value else ""
		if op == "::" then
			return true
		elseif op == "->" or op == "->>" then
			return #items > 1 and settled(threaded(node), env)
		elseif op == "." then
			local first = items[2]
			local binding = if first and first.kind == "symbol" then env[first.value] else nil
			return first ~= nil and settled(first, env) and not (binding and binding.settled == "open")
		elseif op == "" or (special[op] and not infix[op] and op ~= "not" and op ~= "#") then
			return false
		end
		if not infix[op] and not special[op] then
			local signature = signatureOf(head, env)
			local owner = env[op:match("^[^.:]+") or ""]
			if signature then
				if not signature.result or not next(signature.generics) then
					return signature.result ~= nil
				end
			elseif op:find(":", 1, true) or (owner and not owner.external) then
				return false
			end
		end
		-- An operator, and a function of Luau's or of another module, gives a known type when
		-- its operands have one.
		for i = 2, #items do
			if not isForm(items[i], "fn") and not settled(items[i], env) then
				return false
			end
		end
		return true
	end

	-- Whether Luau has no type for `node` until the function ends: a table that starts empty or
	-- that a loop fills, an unannotated parameter, and what comes from them.
	local function loose(node: Node, env: Env): boolean
		if node.kind == "symbol" then
			local binding = env[node.value:match("^[^.]+") or ""]
			return binding ~= nil and binding.loose == true
		elseif node.kind ~= "list" then
			return #node.items == 0 and (node.kind == "vector" or node.kind == "map")
		end
		local op = if node.items[1] then node.items[1].value else ""
		return op == "icollect" or op == "fcollect" or op == "collect"
			or ((op == "." or op == "ipairs" or op == "pairs") and node.items[2] ~= nil and loose(node.items[2], env))
	end

	-- `header` is "function", "local function f" or "function t.f"; a method header binds self.
	local function fn(node: Node, env: Env, header: string, generics: string, named: boolean, method: boolean,
		explicitSelf: boolean?): string
		local items = node.items
		local native = token(items[2], "@native")
		local index = if native then 3 else 2
		if named then
			index += 1
		end
		local params = items[index]
		if not params or params.kind ~= "vector" then
			fail(node, "fn expects a parameter vector")
		end
		local scope = table.clone(env)
		-- Each function decides for itself whether `...` is in scope.
		scope["..."] = nil
		scope[loopKey] = nil
		scope[strictResultKey] = nil
		scope[resultKey] = inLoop
		scope[declaredKey] = nil
		local outerDoubted, outerCompared = doubted, compared
		if check then
			doubted = table.clone(doubted)
			compare(node)
		end
		local receiver = if method then outsidePaths("self") else nil
		if receiver then
			scope.self = { target = receiver, mutable = false }
		end
		local names: {string}, seen: {[string]: boolean}, prelude: {string} = {}, {}, {}
		if explicitSelf and receiver then
			table.insert(names, receiver)
		end
		local i = 1
		while i <= #params.items do
			local param, annotation, nextIndex = bindingEntry(params.items, i)
			if annotation == "" and parameterTypes[param] then
				annotation = ": " .. parameterTypes[param]
			end
			local target: string
			if token(param, "...") then
				if nextIndex <= #params.items then
					fail(param, "... must be the last parameter")
				end
				scope["..."] = varargs
				target = "..."
			elseif param.kind == "vector" or param.kind == "map" then
				target = temporary()
				destructureFields(param, target, scope, false, prelude, seen)
			else
				target = bind(param, scope, false)
				if (seen[target] and target ~= "_") or target == receiver then
					fail(param, "duplicate parameter " .. param.value)
				end
				seen[target] = true
				doubted[target] = nil
			end
			if annotation ~= "" then
				settle(param, scope)
			end
			local binding = if param.kind == "symbol" then scope[param.value] else nil
			if binding and not token(param, "...") then
				binding.declared = if annotation ~= "" then annotation:sub(3) else nil
				binding.loose = annotation == ""
			end
			table.insert(names, target .. annotation)
			i = nextIndex
		end
		local start = index + 1
		local resultType = ""
		if token(items[start], "->") then
			if not items[start + 1] then
				fail(items[start], "expected a return type after '->'")
			end
			local text = typed(items, start + 1, true)
			resultType = ": " .. text
			scope[declaredKey] = inLoop
			-- A case that matches nothing returns nil, unless the declared type rules nil out.
			if not allowsNil(items[start + 1], text, path) then
				scope[strictResultKey] = inLoop
			end
			if text == "nil" or text == "()" then
				scope[resultKey] = nil
			end
			start += 2
		end
		items = spliced(items, start)
		-- A string before other body forms is a docstring. A named function keeps it as a
		-- `---` comment, which Luau tooling shows as documentation; otherwise it is dropped.
		local doc = ""
		if items[start] and items[start].kind == "string" and start < #items then
			if named then
				for _, line in docLines(items[start].value) do
					doc ..= (if line == "" then "---" else "--- " .. line) .. "\n"
				end
				doc ..= mark(node)
			end
			start += 1
		end
		local prefix = if native then "@native " else ""
		local outerNames, outerPrints, outerGives = inferenceNames, tailPrints, tailGives
		inferenceNames = 0
		for _, misplaced in if check and not scope[macroKey] and scope.types ~= typeFunctions.types
			then Tags.misplacedTypes(params, table.move(items, start, #items, 1, {})) else {} do
			local name, parameter = misplaced.name, misplaced.parameter.value
			table.insert(prelude, reportLine(Tags.noteName, { quote(("%s %s is a parameter of its own here, not the type of %s; write %s: %s")
				:format(reportPosition(name), name.value, parameter, parameter, name.value)) }))
		end
		local declared = if token(items[index + 1], "->") then items[index + 2] else nil
		local added = addedReturn(declared)
		local empty = declared and added == "return" and #declared.items == 1
		scope[refusesNeverKey] = if refusesNever(declared) then inLoop else nil
		scope[addedKey] = if added then { target = added, mutable = false, declared = if empty then "()" else nil } else nil
		local inner = withPrelude(prelude, body(items, start, scope, true, check and resultType == ""))
		if added == "return" then
			-- The end of the function returns without it.
			inner = if inner == "return" then "" else (inner:gsub("\nreturn$", ""))
		end
		inferenceNames, tailPrints, tailGives = outerNames, outerPrints, outerGives
		doubted, compared = outerDoubted, outerCompared
		return doc .. block(prefix .. header .. generics .. "(" .. table.concat(names, ", ") .. ")" .. resultType, stepped(inner, scope))
	end

	local comparisons: {[string]: boolean} = { ["="] = true, ["~="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true }
	-- What (+), (*), (..), (and) and (or) give with no operands, as in Fennel.
	local identities: {[string]: string} = { ["+"] = "0", ["*"] = "1", [".."] = '""', ["and"] = "true", ["or"] = "false" }

	local function operation(node: Node, env: Env, op: string): string
		local items = node.items
		local n = #items - 1
		if n == 1 and (op == "-" or op == "not" or op == "#") then
			return "(" .. mark(node) .. op .. " " .. emit(items[2], env) .. ")"
		elseif n == 1 and op == "/" then
			return "(" .. mark(node) .. "1 / " .. emit(items[2], env) .. ")"
		elseif n == 1 and identities[op] then
			-- One operand is its own result, kept to one value.
			return "(" .. mark(node) .. emit(items[2], env) .. ")"
		elseif n == 0 and identities[op] then
			return mark(node) .. identities[op]
		elseif n > 2 and comparisons[op] then
			-- (< a b c) is (and (< a b) (< b c)). A middle operand that is not a name or a
			-- literal is bound once, with the operands before it, so each runs once, in order.
			local operands = table.move(items, 2, #items, 1, {})
			local last = 0
			for i = 2, n - 1 do
				if operands[i].kind ~= "symbol" and operands[i].kind ~= "number" and operands[i].kind ~= "string" then
					last = i
				end
			end
			local bindings: {Node} = {}
			for i = 1, last do
				local operand = operands[i]
				local binding = if operand.kind == "symbol" then env[operand.value] else nil
				if operand.kind ~= "number" and operand.kind ~= "string" and not (operand.kind == "symbol"
					and (operand.value:match("^:.") or literals[operand.value] or (binding and not binding.mutable))) then
					state.gensyms += 1
					local name = rename(items[1], "__taro_g" .. state.gensyms .. "_operand")
					name.gensym = true
					table.insert(bindings, name)
					table.insert(bindings, operand)
					operands[i] = name
				end
			end
			local tests: {Node} = { rename(items[1], "and") }
			for i = 1, n - 1 do
				local test = table.clone(node)
				test.items = { items[1], operands[i], operands[i + 1] }
				table.insert(tests, test)
			end
			local chain = table.clone(node)
			chain.items = tests
			if #bindings == 0 then
				return emit(chain, env)
			end
			local vector: Node = { kind = "vector", value = "", items = bindings, line = node.line, column = node.column }
			local letNode = table.clone(node)
			letNode.items = { rename(items[1], "let"), vector, chain }
			return emit(letNode, env)
		end
		if op == "not" or op == "#" or n < 2 or (binaryOnly[op] and n ~= 2) then
			fail(node, "wrong number of operands for " .. items[1].value)
		end
		local operands = table.move(items, 2, #items, 1, {})
		if op == "and" or op == "or" then
			local later = table.move(items, 3, #items, 1, {})
			local needsStatements = false
			for _, operand in later do
				needsStatements = needsStatements or not deepSimple(operand)
			end
			local buffer = hoist
			if needsStatements and buffer then
				-- Only the first operand always runs: test each operand, and run the next one's
				-- statements only when it allows. Each branch assigns the result from the tested
				-- local, so Luau's refinement of that local gives the result a precise type.
				local result = temporary()
				table.insert(buffer, "local " .. result)
				local function tested(operand: Node, code: string, lines: {string}): string
					if operand.kind == "symbol" and not operand.value:find(".", 1, true) and code:match("^[%a_][%w_]*$")
						and pure(operand, env, code) then
						return code
					end
					local temp = code:match("^\1[^\2]*\2(__taro_tmp%d+)$")
					if temp then
						return temp
					end
					local saved = temporary()
					table.insert(lines, "local " .. saved .. " = " .. code)
					return saved
				end
				local function chain(i: number, value: string): string
					local continue_, stop: string
					if i > #items then
						return result .. " = " .. value
					end
					local prelude, nextCode = capture(function()
						return emit(items[i], env)
					end)
					local nextValue = if i == #items then nextCode else tested(items[i], nextCode, prelude)
					continue_ = withPrelude(prelude, chain(i + 1, nextValue))
					stop = result .. " = " .. value
					if op == "and" then
						return "if " .. value .. " then\n" .. indent(continue_) .. "\nelse\n" .. indent(stop) .. "\nend"
					end
					return "if " .. value .. " then\n" .. indent(stop) .. "\nelse\n" .. indent(continue_) .. "\nend"
				end
				local first = tested(items[2], emit(items[2], env), buffer)
				table.insert(buffer, chain(3, first))
				return mark(node) .. result
			end
			local first = emit(items[2], env)
			local rest = unhoisted(function()
				local parts: {string} = {}
				for _, operand in later do
					table.insert(parts, emit(operand, env))
				end
				return table.concat(parts, " " .. infix[op] .. " ")
			end)
			return "(" .. mark(node) .. first .. " " .. infix[op] .. " " .. rest .. ")"
		end
		local parts = sequence(operands, env, function(operand)
			bareCall = operand
			local code = emit(operand, env)
			bareCall = nil
			return code
		end)
		return "(" .. mark(node) .. table.concat(parts, " " .. infix[op] .. " ") .. ")"
	end

	-- The call `step` with `value` inserted as its first argument, or its last when `last`.
	local function threadStep(step: Node, value: Node, last: boolean): Node
		local head = if step.kind == "list" then step.items[1] else step
		if not head then
			return fail(step, "empty threading step")
		end
		local call: {Node} = {head}
		if not last then
			table.insert(call, value)
		end
		if step.kind == "list" then
			for j = 2, #step.items do
				table.insert(call, step.items[j])
			end
		end
		if last then
			table.insert(call, value)
		end
		return { kind = "list", items = call, value = "", line = step.line, column = step.column }
	end

	-- Expand (-> x (f a) g) into (g (f x a)), and (->> x (f a) g) into (g (f a x)).
	threaded = function(node: Node): Node
		local items = node.items
		local op = items[1].value
		if #items < 2 then
			return fail(node, op .. " expects a starting value")
		end
		local value: Node = items[2]
		for i = 3, #items do
			value = threadStep(items[i], value, op == "->>" or op == "-?>>")
		end
		return value
	end

	local function methodName(node: Node?, at: Node): string
		local name = if node and node.kind == "string" then node.value
			elseif node and node.kind == "symbol" and node.value:sub(1, 1) == ":" then node.value:sub(2)
			else nil
		if not name or not isIdentifier(name) then
			return fail(node or at, "expected a method name such as :push")
		end
		return name
	end

	local multiValue: (Node, Env, (number | Node)?) -> string
	local noValues: (Node, Env) -> string?

	-- The last argument of a call and the last item of an array keep every value of a call, of
	-- (values ...) or of (pick-values n ...), as in Luau. Elsewhere, and for any other form, an
	-- operand is one value.
	local function spread(part: Node, last: boolean, env: Env): string?
		if last and (isCall(part) or isForm(part, "values") or isForm(part, "pick-values")
			or isForm(part, "->") or isForm(part, "->>")) then
			local values = noValues(part, env) or multiValue(part, env)
			return if values == "" then "" else mark(part) .. values
		end
		return nil
	end

	-- Whether a function literal's result, `node`, is of the kind that `initial` is, so that an
	-- accumulator keeps the type of its initial value. The names in `same` hold the accumulator.
	-- `kind` is a number, a string or a record literal, or "?" for a value of some other type.
	local function givesLike(node: Node, initial: Node, kind: string, same: {[string]: boolean}, env: Env): boolean
		if node.kind == "symbol" then
			local field = node.value:match("%.(.+)$")
			if same[node.value] then
				return true
			elseif field and same[node.value:match("^[^.]+") :: string] then
				-- A field of the accumulator, for the same field of the result.
				return initial.value == ":" .. field
			end
		end
		if node.kind == "map" then
			if initial.kind ~= "map" or #node.items ~= #initial.items then
				return false
			end
			for i = 1, #node.items - 1, 2 do
				local key, value = node.items[i], nil :: Node?
				for j = 1, #initial.items - 1, 2 do
					value = if initial.items[j].value == key.value then initial.items[j + 1] else value
				end
				-- A name for the field, so that $1.n counts as the type of :n.
				local item = node.items[i + 1]
				local own = item.kind == "symbol" and same[item.value:match("^([^.]+)%.") or ""]
					and item.value:match("%.(.+)$") == key.value:gsub("^:", "")
				if not value or not (own or givesLike(item, value, shape(value), {}, env)) then
					return false
				end
			end
			return #node.items > 0
		elseif node.kind ~= "list" then
			return kind ~= "?" and shape(node) == kind
		end
		local op = if node.items[1] then node.items[1].value else ""
		if op == "if" then
			for i = 3, #node.items, 2 do
				if not givesLike(node.items[i], initial, kind, same, env) then
					return false
				end
			end
			return #node.items % 2 == 0 and givesLike(node.items[#node.items], initial, kind, same, env)
		elseif op == "do" or op == "let" then
			local names = if op == "let" then node.items[2] else nil
			for _, item in if names then names.items else {} do
				if same[item.value] or same[(item.value:gsub(":$", ""))] then
					return false
				end
			end
			return #node.items > 1 and givesLike(node.items[#node.items], initial, kind, same, env)
		elseif op == ".." then
			return kind == "string"
		elseif op == "+" or op == "-" or op == "*" or op == "/" or op == "//" or op == "%" or op == "^" or op == "#" then
			return kind == "number"
		end
		-- A function that is declared to give the type that the initial value has.
		local signature = signatureOf(node.items[1], env)
		local binding = if initial.kind == "symbol" then env[initial.value] else nil
		if signature and signature.result and not next(signature.generics) and binding and binding.declared then
			local ok, text = pcall(Types.emit, signature.result, path, true, nil)
			return ok and text == binding.declared
		end
		return false
	end

	-- A type known without compiling the value: that of a Luau name or path, an array of
	-- `item`, or the type `text`.
	type Known = { path: string?, item: Known?, text: string? }

	local function typeText(known: Known): string
		return if known.path then "typeof(" .. known.path .. ")"
			elseif known.item then "{" .. typeText(known.item) .. "}"
			else known.text :: string
	end

	-- Record in `found` the type variables that a value of type `known` gives for the declared
	-- type `form`.
	local function learn(form: Node, known: Known, generics: {[string]: boolean}, found: {[string]: Known})
		if form.kind == "symbol" and generics[form.value] then
			found[form.value] = found[form.value] or known
		elseif form.kind == "vector" and #form.items == 1 then
			local item: Known? = if known.path then { path = known.path .. "[1]" } else known.item
			if item then
				learn(form.items[1], item, generics, found)
			end
		end
	end

	-- A declared type with its variables filled in, or nil when one is not known. `types_` is
	-- what the names of its module's types start with.
	local function filled(form: Node, generics: {[string]: boolean}, found: {[string]: Known}, types_: string): Known?
		if form.kind == "symbol" then
			if generics[form.value] then
				return found[form.value]
			end
			return if plainTypes[form.value:gsub("%?$", "")] then { text = form.value } else nil
		elseif form.kind == "vector" and #form.items == 1 then
			local item = filled(form.items[1], generics, found, types_)
			return if item then { item = item } else nil
		elseif isForm(form, "of") and #form.items > 2 then
			local texts: {string} = {}
			for i = 3, #form.items do
				local argument = filled(form.items[i], generics, found, types_)
				if not argument then
					return nil
				end
				table.insert(texts, typeText(argument))
			end
			return { text = types_ .. form.items[2].value .. "<" .. table.concat(texts, ", ") .. ">" }
		end
		return nil
	end

	local describe: (Node, Env) -> Known?

	-- The variables of a signature that the arguments `parts[2]` on give, without those that a
	-- function passed to it decides.
	local function solve(signature: Signatures.Signature, parts: {Node}, env: Env): {[string]: Known}
		local found: {[string]: Known}, decided: {[string]: boolean} = {}, {}
		local function mark_(form: Node)
			decided[form.value] = true
			for _, item in form.items do
				mark_(item)
			end
		end
		for _, parameter in signature.parameters do
			if parameter.type and isForm(parameter.type, "->") and parameter.type.items[3] then
				mark_(parameter.type.items[3])
			end
		end
		for i, parameter in signature.parameters do
			local part = parts[i + 1]
			if part and parameter.type and not parameter.rest and not isForm(parameter.type, "->") then
				local known = describe(part, env)
				if known then
					learn(parameter.type, known, signature.generics, found)
				end
			end
		end
		for name in decided do
			found[name] = nil
		end
		return found
	end

	-- The type of a value whose code has nothing to run, or that a declared type gives.
	describe = function(node: Node, env: Env): Known?
		local kind = shape(node)
		if kind == "number" or kind == "string" then
			return { text = kind }
		elseif node.kind == "symbol" then
			local binding = env[node.value] or env[node.value:match("^[^.]+") or ""]
			local code = if binding and settled(node, env) then unmarked(symbol(node, env)) else ""
			return if code:match("^[%a_][%w_.]*$") then { path = code } else nil
		elseif node.kind == "vector" and settled(node, env) then
			return if shape(node.items[1]) == "number" then { item = { text = "number" } } else nil
		elseif isForm(node, "->") or isForm(node, "->>") then
			return if #node.items > 1 then describe(threaded(node), env) else nil
		end
		if node.kind ~= "list" or not node.items[1] then
			return nil
		end
		local signature, types_ = signatureOf(node.items[1], env)
		return if signature and signature.result
			then filled(signature.result, signature.generics, solve(signature, node.items, env), types_) else nil
	end

	-- How to compile the arguments of a call whose function literals get their parameters'
	-- types from the other arguments. `later` holds the literals, `named` the arguments to save
	-- to a name for their type; `name` takes the code of one of those and returns what to pass,
	-- and `finish` compiles the literals.
	type Inference = {
		later: {[number]: boolean}, named: {[number]: boolean},
		name: (number, string) -> string, finish: ({string}) -> (),
	}
	-- Luau does not infer the parameters of a function literal passed to a generic function,
	-- such as #(+ $ 1) in (c.map #(+ $ 1) xs). The declared type of the function called says
	-- how they follow from the other arguments: with [f: (-> [T] U) xs: [T]], $ is an item of
	-- xs, typeof(xs[1]). A literal gets types for all its parameters or for none, since one
	-- with some is generic, which the function called may not take.
	local function inferLiterals(parts: {Node}, env: Env): Inference?
		local signature, types_ = signatureOf(parts[1], env)
		if not signature or not next(signature.generics) then
			return nil
		end
		local generics, declared = signature.generics, signature.parameters
		local function declaredAt(i: number): Node?
			local parameter = declared[i - 1]
			return if i > 1 and parameter and not parameter.rest then parameter.type else nil
		end

		local literalAt: {[number]: {vector: Node, wanted: {Node}, given: {Signatures.Parameter}}} = {}
		local found: {[string]: Known} = {}
		for i, part in parts do
			local form = declaredAt(i)
			local wanted = if form and isForm(form, "->") then form.items[2] else nil
			local given = if wanted and wanted.kind == "vector" and isForm(part, "fn") and not fnName(part)
				then Signatures.ofFn(part) else nil
			if not wanted or not given or isForm(part.items[#part.items], "values") then
				continue
			end
			for at, parameter in given.parameters do
				local item = wanted.items[at]
				if item and parameter.type and generics[item.value] and not found[item.value] then
					local ok, text = pcall(Types.emit, parameter.type, path, false, nil)
					found[item.value] = if ok then { text = text } else nil
				elseif item and not parameter.type and not parameter.rest then
					local vector = part.items[if token(part.items[2], "@native") then 3 else 2]
					literalAt[i] = { vector = vector, wanted = wanted.items, given = given.parameters }
				end
			end
		end
		-- An array literal for a parameter of type (path P) keeps the type of each item, as the
		-- type P with the fields "1", "2" and so on.
		local paths: {[number]: string} = {}
		for i, part in parts do
			local form = declaredAt(i)
			if form and isForm(form, "path") and form.items[2] and part.kind == "vector" then
				local fields: {string} = {}
				for at, item in part.items do
					local known: Known? = if shape(item) == "string" then { text = unmarked(emit(item, env)) } else describe(item, env)
					table.insert(fields, '["' .. at .. '"]: ' .. (if known then typeText(known) else "any"))
				end
				paths[i] = "{" .. table.concat(fields, ", ") .. "}"
				found[form.items[2].value] = { text = paths[i] }
			end
		end
		-- (| K "") keeps the type of a string literal: with (c.update order :id f), K is "id".
		for i, part in parts do
			local form = declaredAt(i)
			if form and isForm(form, "|") and generics[form.items[2].value] and form.items[3] and form.items[3].kind == "string"
				and shape(part) == "string" then
				found[form.items[2].value] = { text = unmarked(emit(part, env)) }
			end
		end
		-- Nothing says what an accumulator that starts as {} or [] will hold, so it is `any`.
		local empty: {[number]: boolean} = {}
		for i, part in parts do
			local form = declaredAt(i)
			if not form or not generics[form.value] or #part.items > 0 or (part.kind ~= "map" and part.kind ~= "vector") then
				continue
			end
			for _, parameter in declared do
				if parameter.type and isForm(parameter.type, "->") and token(parameter.type.items[3], form.value) then
					empty[i] = true
					found[form.value] = { text = "any" }
				end
			end
		end
		-- A function of this file says what a table literal beside it holds: with (fn label
		-- [s: State] ...), the array in (c.map label [:draft :placed]) is a {State}.
		local typed_: {[number]: string} = {}
		local fromFunctions: {[string]: Known} = {}
		for i, part in parts do
			local form = declaredAt(i)
			local given = if form and isForm(form, "->") and form.items[2].kind == "vector" and part.kind == "symbol"
				and env[part.value] and not env[part.value].types then env[part.value].signature else nil
			for at, item in if form and given and not next(given.generics) then form.items[2].items else {} do
				local parameter = (given :: Signatures.Signature).parameters[at]
				if parameter and parameter.type and generics[item.value] and not plainTypes[parameter.type.value] then
					local ok, text = pcall(Types.emit, parameter.type, path, false, nil)
					fromFunctions[item.value] = if ok then { text = text } else nil
				end
			end
		end
		for i, part in parts do
			local form = declaredAt(i)
			if form and (part.kind == "map" or part.kind == "vector") and #part.items > 0 and not paths[i] then
				local known = filled(form, generics, fromFunctions, types_)
				typed_[i] = if known then typeText(known) else nil
			end
		end
		-- A type function cannot tell anything of a type that Luau does not know yet.
		local vague: {[number]: boolean} = {}
		-- With `any`, a type function gives `any`, whatever the function beside it gives.
		-- Luau has no type for (or x 1) where x is `any`, and cannot pass it to a type function.
		local untyped = false
		if signature.result and isForm(signature.result, "of") then
			for i, part in parts do
				local form = declaredAt(i)
				vague[i] = if form and generics[form.value] and part.kind ~= "vector" and part.kind ~= "map"
					and loose(part, env) then true else nil
				local binding = if part.kind == "symbol" then env[part.value] else nil
				untyped = untyped or vague[i] == true or (binding ~= nil and binding.declared == "any")
					or (isForm(part, "::") and token(part.items[3], "any"))
			end
		end
		if not next(literalAt) and not next(paths) and not next(empty) and not next(typed_) and not next(vague)
			and not untyped then
			return nil
		end

		-- The kind of an accumulator's initial value.
		local function kindOf(part: Node): string
			local binding = if part.kind == "symbol" then env[part.value] else nil
			local text = if binding then binding.declared else nil
			return if text == "number" or text == "string" then text else shape(part)
		end
		-- Whether each literal whose result has the type `name` gives a value like `initial`, as
		-- #(+ $1 $2) does for the 0 of (c.reduce #(+ $1 $2) 0 xs). Where one does not, the
		-- variable's type is wider than the argument's.
		local function keeps(name: string, initial: Node): boolean
			if initial.kind == "symbol" and env[initial.value] and env[initial.value].declared == "any" then
				return true
			end
			for i, literal in literalAt do
				local form = declaredAt(i) :: Node
				if token(form.items[3], name) then
					local same: {[string]: boolean} = {}
					for at, item in literal.wanted do
						local param = literal.vector.items[at]
						if param and token(item, name) and #literal.vector.items == #literal.given then
							same[param.value] = true
						end
					end
					if not givesLike(parts[i].items[#parts[i].items], initial, kindOf(initial), same, env) then
						return false
					end
				end
			end
			return true
		end
		-- A call in last place passes every value it gives, so it can be saved to one name only
		-- if it gives one value, or the function called takes no more.
		local function single(i: number): boolean
			local called = if parts[i].kind == "list" then signatureOf(parts[i].items[1], env) else nil
			return i < #parts or i > #declared or not isCall(parts[i])
				or (called ~= nil and called.result ~= nil and not isForm(called.result, "values"))
		end
		local later: {[number]: boolean}, open: {number} = {}, {}
		-- A lone number or string says less than an array of its type, so it comes last.
		for _, scalars in { false, true } do
			for i, part in parts do
				local form = declaredAt(i)
				later[i] = if literalAt[i] then true else nil
				if form and not isForm(form, "->") and not isForm(form, "path") then
					local known = describe(part, env)
					local scalar = known ~= nil and known.text ~= nil and form.kind == "symbol"
					if vague[i] and generics[form.value] then
						found[form.value] = { text = "any" }
					elseif scalar == scalars and not (generics[form.value] and not keeps(form.value, part)) then
						if known then
							learn(form, known, generics, found)
						elseif settled(part, env) and single(i) then
							table.insert(open, i)
						end
					end
				end
			end
		end

		-- Save an argument to a name only for a variable that a literal needs and nothing else
		-- gives.
		local named: {[number]: boolean} = {}
		local needed: {[string]: boolean} = {}
		local function need(form: Node)
			needed[form.value] = if generics[form.value] and not found[form.value] then true else needed[form.value]
			for _, item in form.items do
				need(item)
			end
		end
		for _, literal in literalAt do
			for at, parameter in literal.given do
				if not parameter.type and literal.wanted[at] then
					need(literal.wanted[at])
				end
			end
		end
		for _, i in open do
			local gives: {[string]: Known} = {}
			learn(declaredAt(i) :: Node, { path = "" }, generics, gives)
			for variable in gives do
				if needed[variable] and hoist and inferenceNames < 60 then
					needed[variable] = nil
					named[i] = true
				end
			end
		end

		for i in typed_ do
			named[i] = hoist ~= nil and inferenceNames < 60
		end
		local function name(i: number, code: string): string
			local text = unmarked(code)
			local buffer = hoist
			if buffer and typed_[i] then
				local saved = temporary()
				inferenceNames += 1
				table.insert(buffer, "local " .. saved .. ": " .. typed_[i] .. " = " .. code)
				return saved
			end
			if buffer and not text:match("^__taro_tmp%d+$") then
				text = temporary()
				inferenceNames += 1
				table.insert(buffer, "local " .. text .. " = " .. code)
			end
			learn(declaredAt(i) :: Node, { path = text }, generics, found)
			return text
		end
		local function finish(codes: {string})
			for i in vague do
				codes[i] = "(" .. codes[i] .. " :: any)"
			end
			for i in empty do
				codes[i] = "(" .. codes[i] .. " :: any)"
			end
			for i, text in paths do
				codes[i] = "((" .. codes[i] .. " :: any) :: " .. text .. ")"
			end
			-- Luau gives a parameter without a type the type unknown, and rejects most of what the
			-- literal does with it. Where no argument says the type, it is `any`.
			local function open(form: Node)
				if generics[form.value] and not found[form.value] then
					found[form.value] = { text = "any" }
				end
				for _, item in form.items do
					open(item)
				end
			end
			for _, literal in literalAt do
				for position, parameter in literal.given do
					local form = literal.wanted[position]
					if form and not parameter.type and not parameter.rest then
						open(form)
					end
				end
			end
			for i, literal in literalAt do
				local texts: {[Node]: string} = {}
				local all, at = true, 1
				for position, parameter in literal.given do
					local param = literal.vector.items[at]
					if parameter.type then
						at += if param.kind == "symbol" then 2 else 3
					elseif not parameter.rest then
						local form = literal.wanted[position]
						local known = if form then filled(form, generics, found, types_) else nil
						if known then
							texts[param] = typeText(known)
						else
							all = false
						end
						at += 1
					end
				end
				for param, text in texts do
					parameterTypes[param] = if all then text else nil
				end
				codes[i] = emit(parts[i], env)
				for param in texts do
					parameterTypes[param] = nil
				end
			end
			for i in if untyped then parts else {} do
				local form = declaredAt(i)
				if form and isForm(form, "->") then
					codes[i] = "(" .. codes[i] .. " :: any)"
				end
			end
		end
		return { later = later, named = named, name = name, finish = finish }
	end

	-- Give the names that `pattern` binds to a module, or to its functions, their signatures.
	local function bindModule(pattern: Node, signatures: {[string]: Signatures.Signature}, library: boolean, env: Env,
		types_: string?)
		if pattern.kind == "symbol" then
			env[pattern.value].module, env[pattern.value].library = signatures, library
			env[pattern.value].types = env[pattern.value].target .. "."
		elseif pattern.kind == "map" then
			for i = 1, #pattern.items - 1, 2 do
				local key, child = pattern.items[i], pattern.items[i + 1]
				if child.kind == "symbol" and env[child.value] then
					local field = if token(key, ":") then child.value else key.value:gsub("^:", "")
					env[child.value].signature = signatures[field]
					env[child.value].types = types_
				end
			end
		end
	end

	-- The signatures of the functions that a required .taro module gives, or nil, and whether
	-- the module ships with Taro.
	local function moduleSignatures(value: Node, env: Env): ({[string]: Signatures.Signature}?, boolean)
		local readModule = options and options.readModule
		if not readModule or env.require or not isForm(value, "require") or #value.items ~= 2 then
			return nil, false
		end
		local target = value.items[2]
		local required = if target.kind == "string" then target.value else target.value:match("^:(.+)$")
		if not required then
			return nil, false
		end
		local found, source, file = pcall(readModule, required, path)
		if not found then
			return nil, false
		end
		local read, forms = pcall(Reader.read, source, file, nil)
		return if read then Signatures.ofModule(forms) else nil, required:sub(1, 6) == "@taro/"
	end

	-- Record what the value of a `local` or `let` says about the names it binds. `known` tells
	-- whether Luau knows the value's type. `line` is the first line of the code: a module
	-- that a pattern takes apart is saved to a local there, which its types are reached through.
	local function learnBinding(pattern: Node, annotation: string, value: Node, known: boolean, env: Env, line: string?)
		if known then
			settle(pattern, env, annotation == "" and value.kind == "map")
		end
		local signatures, library = moduleSignatures(value, env)
		if signatures then
			local name = line and line:match("^local ([%w_]+) = ")
			bindModule(pattern, signatures, library, env, if name then name .. "." else "")
		end
		if pattern.kind == "symbol" then
			local binding = env[pattern.value]
			local kind = shape(value)
			binding.declared = if annotation ~= "" then annotation:sub(3)
				elseif kind == "number" or kind == "string" then kind
				else nil
			binding.loose = annotation == "" and loose(value, env)
			binding.external = isForm(value, "require") and not env.require
		end
	end

	-- A call without the surrounding parentheses, so it can be a statement or keep every result.
	local callForm: (Node, Env) -> string
	local function call(node: Node, env: Env): string
		if recovery and unknownCall(node, env) then
			return holeName
		elseif recovery and Recover.misshapen(node, isFormName) then
			return firstError(function(): string
				return callForm(node, env)
			end)
		end
		return callForm(node, env)
	end

	function callForm(node: Node, env: Env): string
		local items = node.items
		local head = items[1]
		-- The callee, or the object of a method call, then the arguments, in evaluation order.
		local parts: {Node} = {}
		local method: string? = nil
		local first = 2
		if token(head, ":") then
			if not items[2] then
				fail(node, ": expects an object and a method name")
			end
			local name = items[3]
			local literal = if name and name.kind == "string" then name.value
				elseif name and name.kind == "symbol" and name.value:match("^:.") then name.value:sub(2)
				else nil
			if name and not (literal and isIdentifier(literal)) then
				-- A method name that is not a literal identifier is looked up: obj[name](obj, ...).
				table.move(items, 2, #items, 1, parts)
				local codes = sequence(parts, env, function(part, i)
					return spread(part, i > 2 and i == #parts, env) or emit(part, env)
				end)
				local object = codes[1]
				if not object:gsub("^\1[^\2]*\2", ""):match("^[%a_][%w_]*$") then
					local buffer = hoist
					if not buffer then
						return "(function(o, k, ...) return o[k](o, ...) end)(" .. table.concat(codes, ", ") .. ")"
					end
					local saved = temporary()
					table.insert(buffer, "local " .. saved .. " = " .. object)
					object = saved
				end
				codes[1] = object
				return prefixExpression(object) .. "[" .. codes[2] .. "](" .. object
					.. (if #codes > 2 then ", " .. table.concat(codes, ", ", 3) else "") .. ")"
			end
			parts[1], method, first = items[2], methodName(name, node), 4
		elseif head.kind == "symbol" and head.value:match("^[^:]+:[^:]+$") then
			local owner, name = head.value:match("^([^:]+):([^:]+)$")
			parts[1], method = rename(head, owner :: string), methodName(rename(head, ":" .. (name :: string)), head)
		else
			parts[1] = head
		end
		table.move(items, first, #items, 2, parts)
		local inference = if method then nil else inferLiterals(parts, env)
		local codes = sequence(parts, env, function(part, i)
			if inference and inference.later[i] then
				return "nil" -- replaced below, when the other arguments' types are known
			elseif inference and inference.named[i] then
				return inference.name(i, emit(part, env))
			end
			return if i == 1 and method and part.kind == "symbol" then symbol(part, env)
				else spread(part, i > 1 and i == #parts, env) or emit(part, env)
		end)
		if inference then
			inference.finish(codes)
		end
		local callee = prefixExpression(codes[1]) .. (if method then ":" .. method else "")
		return callee .. "(" .. table.concat(codes, ", ", 2) .. ")"
	end

	-- The n of (pick-values n expr), which must be a non-negative integer literal.
	local function pickCount(node: Node): number
		local items = node.items
		if #items ~= 3 or items[2].kind ~= "number" or not items[2].value:match("^%d+$") then
			fail(node, "pick-values expects a non-negative integer literal and an expression")
		elseif isForm(items[3], "splice") then
			misplacedSplice(items[3])
		end
		return tonumber(items[2].value) :: number
	end

	-- (pick-values n expr) as forms Taro already compiles: `single` where one value is
	-- wanted, otherwise where all n values are, in tail position or a multiple binding.
	local function pickForm(node: Node, single: boolean): Node
		local items = node.items
		local n, value = pickCount(node), items[3]
		local function form(head: string, ...: Node): Node
			local copy = table.clone(node)
			copy.items = { rename(items[1], head), ... }
			return copy
		end
		if n == 0 then
			-- Run it for its effects; no values, or nil where one is wanted.
			return form("do", value, if single then rename(items[1], "nil") else form("values"))
		elseif single and not isForm(value, "values") then
			-- A call in an expression already gives one value.
			return value
		end
		local names: {Node} = {}
		for i = 1, n do
			state.gensyms += 1
			local name = rename(items[1], "__taro_g" .. state.gensyms .. "_pick")
			name.gensym = true
			names[i] = name
		end
		local binding = table.clone(node)
		binding.items = names
		local vector = table.clone(node)
		vector.kind = "vector"
		vector.items = { binding, value }
		return form("let", vector, if single then names[1] else form("values", table.unpack(names)))
	end

	-- (pick-values n expr) as an expression that gives n values, for where no temporaries can
	-- go first.
	local function pickCall(node: Node, env: Env): string
		local scope = table.clone(env)
		scope[loopKey] = scope[loopKey] and inExpression
		return mark(node) .. immediate(withPrelude(capture(function()
			return statement(pickForm(node, false), scope, true)
		end)), env)
	end

	local function rawExpression(node: Node, env: Env): string
		if isForm(node, "->") or isForm(node, "->>") then
			return rawExpression(threaded(node), env)
		end
		-- (pick-values n expr) with n > 1 gives n values where several count.
		if isForm(node, "pick-values") and pickCount(node) > 1 then
			if not hoist then
				return pickCall(node, env)
			end
			local value = multiValue(node.items[3], env, pickCount(node))
			local names: {string} = {}
			for i = 1, pickCount(node) do
				names[i] = temporary()
			end
			local list = table.concat(names, ", ")
			table.insert(hoist, "local " .. list .. " = " .. value)
			return mark(node) .. list
		end
		-- An accumulate with several accumulators gives all of them where several values count.
		if hoist and (isForm(node, "accumulate") or isForm(node, "faccumulate"))
			and node.items[2] and node.items[2].kind == "vector" and node.items[2].items[1]
			and node.items[2].items[1].kind == "list" then
			local scope = table.clone(env)
			scope[loopKey] = scope[loopKey] and inExpression
			local code, value = comprehension(node, scope)
			table.insert(hoist, code)
			return mark(node) .. value
		end
		return if isCall(node) then call(node, env) else emit(node, env)
	end

	-- (pick-values 0 expr) last in a list of values: "" once expr has run, or nil for any
	-- other form.
	function noValues(node: Node, env: Env): string?
		if isForm(node, "values") and #node.items == 1 then
			return ""
		elseif isForm(node, "->") or isForm(node, "->>") then
			return noValues(threaded(node), env)
		elseif not isForm(node, "pick-values") or pickCount(node) > 0 then
			return nil
		end
		local buffer = hoist
		if not buffer then
			return pickCall(node, env)
		end
		local scope = table.clone(env)
		scope[loopKey] = scope[loopKey] and inExpression
		local run = table.clone(node)
		run.items = { rename(node.items[1], "do"), node.items[3] }
		table.insert(buffer, statement(run, scope, false))
		return ""
	end

	-- Every value of an expression: (values a b) gives "a, b", a call keeps all its results.
	-- `wanted` is the number of names or targets that take the values, or the (a b ...) that binds
	-- them. With it, an if or when with values in a branch runs as statements, which assign a
	-- temporary for each.
	function multiValue(node: Node, env: Env, wanted: (number | Node)?): string
		node = flattened(node, threaded)
		local inner = if wanted then throughTemporaries(node, threaded) else nil
		local buffer = hoist
		if wanted and buffer and inner then
			local count = 0
			if type(wanted) == "number" then
				count = wanted
			else
				local i = 1
				while i <= #wanted.items do
					local _, _, nextIndex = bindingEntry(wanted.items, i)
					count += 1
					i = nextIndex
				end
			end
			-- One name takes no temporary.
			if count > 1 then
				local names: {string} = {}
				for i = 1, count do
					names[i] = temporary()
				end
				local targets = table.concat(names, ", ")
				local scope = table.clone(env)
				scope[loopKey] = scope[loopKey] and inExpression -- as for any statement form in an expression
				local prelude, code = capture(function()
					return statement(inner, scope, targets)
				end)
				table.insert(buffer, "local " .. targets)
				table.insert(buffer, withPrelude(prelude, code))
				return mark(node) .. targets
			end
		end
		if not isForm(node, "values") then
			return rawExpression(node, env)
		end
		local last = #node.items - 1
		-- As in Luau, only the last expression contributes more than one value.
		local parts = sequence(table.move(node.items, 2, #node.items, 1, {}), env, function(item, i)
			return if i == last then noValues(item, env) or rawExpression(item, env) else emit(item, env)
		end)
		return table.concat(parts, ", ")
	end

	-- Bind (a b ...) to every value of `value`. Items may be names, `_` or patterns.
	local function multiBind(list: Node, value: string, env: Env, mutable: boolean, lines: {string})
		if #list.items == 0 or value == "" then
			fail(list, "expected names and a value to bind")
		end
		local names: {string}, prelude: {string}, seen: {[string]: boolean} = {}, {}, {}
		local fields: {string} = {}
		local doubt = check and doubtful(value)
		local i = 1
		while i <= #list.items do
			local entry, annotation, nextIndex = bindingEntry(list.items, i)
			local target: string
			if entry.kind == "vector" or entry.kind == "map" then
				target = temporary()
				doubted[target] = if doubt and annotation == "" then true else nil
				destructureFields(entry, target, env, mutable, prelude, seen)
			elseif token(entry, "_") then
				target = "_"
			else
				target = bind(entry, env, mutable)
				if seen[target] then
					fail(entry, "duplicate binding " .. entry.value)
				end
				seen[target] = true
				if doubt and annotation == "" then
					doubted[target] = true
				end
				if isField(target) then
					local local_ = temporary()
					table.insert(fields, target .. " = " .. local_)
					target = local_
				end
			end
			table.insert(names, target .. annotation)
			i = nextIndex
		end
		table.insert(lines, "local " .. table.concat(names, ", ") .. " = " .. value)
		table.move(fields, 1, #fields, #lines + 1, lines)
		table.move(prelude, 1, #prelude, #lines + 1, lines)
	end

	local function scopedBody(node: Node, env: Env, tail: Tail): string
		local scope = table.clone(env)
		if isForm(node, "do") then
			return body(node.items, 2, scope, tail)
		end

		local bindings = node.items[2]
		if not bindings or bindings.kind ~= "vector" then
			return fail(node, "let expects a vector of name/value pairs")
		end
		local lines: {string} = {}
		-- A binding's hoisted statements go just before it, after the bindings it can see.
		local saved = hoist
		hoist = lines
		local i = 1
		while i <= #bindings.items do
			local pattern, annotation, valueAt = bindingEntry(bindings.items, i)
			if not bindings.items[valueAt] then
				return fail(node, "let expects a value for each binding")
			end
			if pattern.kind == "list" then
				multiBind(pattern, multiValue(bindings.items[valueAt], scope, pattern), scope, false, lines)
			else
				local value = bindings.items[valueAt]
				local known = annotation ~= "" or settled(value, scope)
				local at = #lines + 1
				destructure(pattern, emit(value, scope), annotation, scope, false, lines, {}, false)
				learnBinding(pattern, annotation, value, known, scope, lines[at])
			end
			i = valueAt + 1
		end
		hoist = saved
		local rest = body(node.items, 3, scope, tail)
		if rest ~= "" then
			table.insert(lines, rest)
		end
		return table.concat(lines, "\n")
	end

	local function ifExpression(node: Node, env: Env): string
		local items = node.items
		if #items < 3 then
			fail(node, "if expects a condition and a value")
		end
		-- Only the first condition always runs, so only it may hoist statements.
		local condition = emit(items[2], env)
		return "(if " .. condition .. unhoisted(function()
			local code = " then " .. emit(items[3], env)
			local i = 4
			while items[i + 1] do
				code ..= " elseif " .. emit(items[i], env) .. " then " .. emit(items[i + 1], env)
				i += 2
			end
			return code .. " else " .. (if items[i] then emit(items[i], env) else "nil") .. ")"
		end)
	end

	local function ifStatement(node: Node, env: Env, tail: Tail): string
		local items = node.items
		if #items < 3 then
			fail(node, "if expects a condition and a value")
		end
		node = judged(node, threaded, true)
		items = node.items
		-- One return keeps Luau's inferred result type a union such as number?.
		if tail ~= false and not multiTail(tail) and simple(node) and not (tail == true and (spreads(node, threaded)
			or env[refusesNeverKey] and alwaysExits(judged(node, threaded), env))) then
			if tail == true then
				noteTail(node, env)
			end
			return deliver(tail, ifExpression(node, env))
		end
		local function branch(opening: string, at: Node): string
			local inner = branchBody(at, table.clone(env), tail)
			return opening .. (if inner ~= "" then "\n" .. indent(inner) else "")
		end
		-- The clauses from items[i], whose condition compiled to `condition`. A later condition
		-- that hoists statements starts a nested if in the else branch, so its statements run
		-- only when the conditions before it fail.
		local function chain(i: number, condition: string): string
			local code = branch("if " .. condition .. " then", items[i + 1])
			local j = i + 2
			while items[j + 1] do
				local prelude, nextCondition = capture(function()
					return emit(items[j], env)
				end)
				if #prelude > 0 then
					return code .. "\nelse\n" .. indent(withPrelude(prelude, chain(j, nextCondition))) .. "\nend"
				end
				code ..= "\n" .. branch("elseif " .. nextCondition .. " then", items[j + 1])
				j += 2
			end
			if items[j] then
				code ..= "\n" .. branch("else", items[j])
			end
			return code .. "\nend"
		end
		local code = chain(2, emit(items[2], env))
		local hasElse = #items % 2 == 0
		local added = env[addedKey]
		return if tail == true and not hasElse then code .. "\n" .. (if added then added.target else "return nil") else code
	end

	type CaseBinding = { name: Node, path: string }
	-- A test of a case clause. Pure tests have no effects, so clauses can share them.
	-- `tag` marks a test of a field against a literal, such as e.kind == "num", and `presence`
	-- one that a field bound to a name is not nil. `path` is what either tests. With the `check`
	-- option, `either` is set for an `or` that compares a field of the table `owner` with several
	-- literals. `setup` is a statement to run between the tests before and after it, not a test.
	type Test = {
		code: string, pure: boolean, tag: boolean?, presence: boolean?, path: string?, setup: string?,
		either: { owner: string, codes: {string} }?,
	}
	-- The table that the path of a field is in, for the paths in patterns.
	local owners: {[string]: string} = {}
	-- The paths in patterns that build the rest of an array, which is never nil.
	local rests: {[string]: boolean} = {}
	-- Whether the tests being compiled become one expression, which has no place for a setup.
	local inOneTest = false

	local function joinTests(tests: {Test}): string
		local codes: {string} = {}
		for _, test in tests do
			table.insert(codes, test.code)
		end
		return table.concat(codes, " and ")
	end

	-- Several alternatives as one test that passes when any of them does.
	local function anyTest(alternatives: {{Test}}, path: string): Test
		local parts: {string} = {}
		local pure = true
		local codes: {string} = {}
		for _, tests in alternatives do
			if #tests == 1 and tests[1].tag then
				table.insert(codes, tests[1].code)
			end
			table.insert(parts, if #tests == 0 then "true" elseif #tests == 1 then tests[1].code else "(" .. joinTests(tests) .. ")")
			for _, test in tests do
				pure = pure and test.pure
			end
		end
		local owner = owners[path]
		return {
			code = "(" .. table.concat(parts, " or ") .. ")", pure = pure,
			either = if check and owner and #codes == #alternatives then { owner = owner, codes = codes } else nil,
		}
	end

	-- The names a case pattern binds. In match, a name bound outside the pattern is a pin.
	local function patternNames(pattern: Node, env: Env, pin: boolean, names: {[string]: boolean})
		if pattern.kind == "symbol" then
			local name = pattern.value
			if name == "_" or name == "&" or name == "&as" or (name:sub(1, 1) == ":" and #name > 1) or literals[name] then
				return
			end
			local nilable = name:sub(1, 1) == "?" and #name > 1
			local real = if nilable then name:sub(2) else name
			if not (pin and env[real] and not nilable) then
				names[real] = true
			end
		elseif pattern.kind == "vector" or (pattern.kind == "list" and not isForm(pattern, "=") and not isForm(pattern, "or")) then
			for _, item in pattern.items do
				patternNames(item, env, pin, names)
			end
		elseif pattern.kind == "map" then
			for i = 2, #pattern.items, 2 do
				patternNames(pattern.items[i], env, pin, names)
			end
		elseif isForm(pattern, "or") and pattern.items[2] then
			patternNames(pattern.items[2], env, pin, names)
		end
	end

	-- Checks that every alternative of `(or ...)` binds the same names; true when they bind any.
	local function orBinds(pattern: Node, env: Env, pin: boolean): boolean
		if not pattern.items[2] then
			fail(pattern, "or expects at least one pattern")
		end
		local first: {[string]: boolean} = {}
		patternNames(pattern.items[2], env, pin, first)
		for i = 3, #pattern.items do
			local names: {[string]: boolean} = {}
			patternNames(pattern.items[i], env, pin, names)
			for name in names do
				if not first[name] then
					fail(pattern.items[i], "every or alternative must bind the same names; " .. name .. " is not bound by the first")
				end
			end
			for name in first do
				if not names[name] then
					fail(pattern.items[i], "every or alternative must bind the same names; this one does not bind " .. name)
				end
			end
		end
		return next(first) ~= nil
	end

	-- The patterns a clause tries in order: each or whose alternatives bind names becomes one
	-- pattern per alternative, since the names come from different places in each.
	local function expandPattern(pattern: Node, env: Env, pin: boolean): {Node}
		if isForm(pattern, "or") then
			for i = 2, #pattern.items do
				expandPattern(pattern.items[i], env, pin) -- checks nested alternatives
			end
			if not orBinds(pattern, env, pin) then
				return { pattern }
			end
			local expanded: {Node} = {}
			for i = 2, #pattern.items do
				for _, alternative in expandPattern(pattern.items[i], env, pin) do
					table.insert(expanded, alternative)
				end
			end
			return expanded
		elseif pattern.kind == "vector" or pattern.kind == "map"
			or (pattern.kind == "list" and not isForm(pattern, "=") and not isForm(pattern, "where")) then
			local combinations: {{Node}} = { {} }
			for _, item in pattern.items do
				local next: {{Node}} = {}
				for _, prefix in combinations do
					for _, alternative in expandPattern(item, env, pin) do
						local combination = table.clone(prefix)
						table.insert(combination, alternative)
						table.insert(next, combination)
					end
				end
				combinations = next
			end
			if #combinations == 1 then
				return { pattern }
			end
			local expanded: {Node} = {}
			for _, items in combinations do
				local copy = table.clone(pattern)
				copy.items = items
				table.insert(expanded, copy)
			end
			return expanded
		end
		return { pattern }
	end

	-- Compile one case pattern against the Luau expression `path`. Tests are joined with `and`;
	-- each test may index `path` because earlier tests have checked that it is a table.
	local function casePattern(pattern: Node, path: string, env: Env, pin: boolean,
		tests: {Test}, binds: {CaseBinding}, bound: {[string]: string})
		local function test(code: string)
			table.insert(tests, { code = code, pure = true })
		end
		local function requireTable()
			if not rests[path] then
				test("type(" .. path .. ") == \"table\"")
			end
		end
		-- Whether `path` is a field or an item of the matched value, not the value itself.
		local inside = path:find("[.%[]") ~= nil
		if pattern.kind == "number" or pattern.kind == "string" then
			table.insert(tests, { code = path .. " == " .. emit(pattern, env), pure = true, tag = inside, path = path })
		elseif pattern.kind == "symbol" then
			local name = pattern.value
			if (name:sub(1, 1) == ":" and #name > 1) or literals[name] then
				table.insert(tests, { code = path .. " == " .. emit(pattern, env), pure = true, tag = inside, path = path })
			elseif name ~= "_" then
				local nilable = name:sub(1, 1) == "?" and #name > 1
				local real = if nilable then name:sub(2) else name
				local id = rename(pattern, real)
				if bound[real] then
					-- A repeated name must match the same value each time.
					test(path .. " == " .. bound[real])
				elseif pin and env[real] and not nilable then
					env[real].used = true
					test(path .. " == " .. env[real].target)
				else
					bind(id, {}, false) -- validates the name
					if not nilable and not rests[path] then
						table.insert(tests, { code = path .. " ~= nil", pure = true, presence = inside, path = path })
					end
					bound[real] = path
					table.insert(binds, { name = id, path = path })
				end
			end
		elseif pattern.kind == "vector" then
			requireTable()
			local items = pattern.items
			local position, i = 1, 1
			while i <= #items do
				local item = items[i]
				if token(item, "&as") or token(item, "&") then
					local target = items[i + 1]
					if token(item, "&as") and (not target or items[i + 2]) then
						fail(item, "&as expects one name at the end of a pattern")
					elseif not target or (items[i + 2] and not token(items[i + 2], "&as")) then
						fail(item, "& expects one rest pattern at the end")
					end
					local value = path
					if token(item, "&") then
						-- Parenthesized, because a nested pattern indexes the rest table.
						value = "({table.unpack(" .. path .. ", " .. position .. ")})"
						if (target.kind == "vector" or target.kind == "map" or target.kind == "list") and not inOneTest then
							-- A nested pattern reads the rest several times, so it is built once.
							local saved = temporary()
							table.insert(tests, { code = "", pure = false, setup = "local " .. saved .. " = " .. value })
							value = saved
						end
						rests[value] = true
					end
					casePattern(target, value, env, pin, tests, binds, bound)
					i += 2
				else
					casePattern(item, path .. "[" .. position .. "]", env, pin, tests, binds, bound)
					position += 1
					i += 1
				end
			end
		elseif pattern.kind == "map" then
			requireTable()
			local items = pattern.items
			if #items % 2 ~= 0 then
				fail(pattern, "map pattern expects key/pattern pairs")
			end
			for i = 1, #items, 2 do
				local key, child = items[i], items[i + 1]
				local value: string
				if token(key, "&as") then
					value = path
				elseif token(key, ":") then
					if child.kind ~= "symbol" then
						fail(key, "':' shorthand expects a name")
					end
					value = field(path, if child.value:sub(1, 1) == "?" then child.value:sub(2) else child.value)
				elseif key.kind == "symbol" and key.value:match("^:.") then
					value = field(path, key.value:sub(2))
				else
					value = path .. "[" .. emit(key, env) .. "]"
				end
				owners[value] = path
				casePattern(child, value, env, pin, tests, binds, bound)
			end
		elseif isForm(pattern, "=") then
			if #pattern.items ~= 2 then
				fail(pattern, "(= value) expects one value")
			end
			local value = emit(pattern.items[2], env)
			table.insert(tests, { code = path .. " == " .. value, pure = pure(pattern.items[2], env, value) })
		elseif isForm(pattern, "where") then
			fail(pattern, "where must wrap a whole case clause pattern")
		elseif isForm(pattern, "or") then
			-- Alternatives that bind no names: one test that any of them passes.
			local alternatives: {{Test}} = {}
			local outer = inOneTest
			inOneTest = true
			for i = 2, #pattern.items do
				local alternative: {Test}, names: {CaseBinding} = {}, {}
				casePattern(pattern.items[i], path, env, pin, alternative, names, table.clone(bound))
				if #names > 0 then
					fail(pattern.items[i], "internal error: or alternative binds names")
				end
				table.insert(alternatives, alternative)
			end
			inOneTest = outer
			table.insert(tests, anyTest(alternatives, path))
		else
			fail(pattern, "expected a case pattern")
		end
	end

	-- A list pattern such as (true value) matches several values, unless it is a pin or a guard.
	local function multiPattern(pattern: Node): boolean
		return pattern.kind == "list" and not isForm(pattern, "=") and not isForm(pattern, "where") and not isForm(pattern, "or")
	end

	-- Luau narrows a union by one literal, but not by an `or` of them, as in
	-- (e.op == "add" or e.op == "mul") and e.args ~= nil. With the `check` option, the fields
	-- that such a clause binds are read into locals first, for one literal at a time. Adds the
	-- locals to `lines`; `saved` has their names by value, so that clauses share them.
	local function saveFields(tests: {Test}, binds: {CaseBinding}, saved: {[string]: string}, lines: {string})
		for i, either in tests do
			local alternatives = either.either
			if not alternatives then
				continue
			end
			local before = ""
			for j = 1, i - 1 do
				if tests[j].pure and not tests[j].presence then
					before ..= tests[j].code .. " and "
				end
			end
			for _, test in tests do
				local path = test.path
				if not (test.presence and path and owners[path] == alternatives.owner) then
					continue
				end
				local value = ""
				for _, code in alternatives.codes do
					value ..= "if " .. before .. code .. " then " .. path .. " else"
				end
				if not saved[value] then
					saved[value] = temporary()
					table.insert(lines, "local " .. saved[value] .. " = " .. value .. " nil")
					doubted[saved[value]] = if doubtful(path) then true else nil
				end
				test.code, test.path = saved[value] .. " ~= nil", nil
				for _, entry in binds do
					if entry.path == path then
						entry.path = saved[value]
					end
				end
			end
		end
	end

	-- With the `check` option: types that luau-analyze reports when a tag in a pattern is no
	-- value of the type, or when a case whose value is used has no clause for a tag. Also the type
	-- of what such a case gives where no clause matches: never when the clauses handle every tag.
	local function caseChecks(node: Node, env: Env, tail: Tail, pin: boolean, values: {string}, binding: Binding?): (string?, string?)
		local items = node.items
		local fromMacro = items[1].quoted == true
		local mutable = binding ~= nil and binding.target == values[1] and binding.mutable
		local function unsure(value: string): boolean
			return compared[value] or (doubted[value] and not mutable)
		end
		local uses: {{string}}, clauses: {Tags.Clause} = {}, {}
		local seen: {[string]: boolean} = {}
		local effects = true
		for i = 3, #items, 2 do
			local pattern, guarded = items[i], false
			if isForm(pattern, "where") then
				pattern, guarded = pattern.items[2], #pattern.items > 2
			end
			table.insert(clauses, { pattern = pattern, guarded = guarded })
			effects = effects and Tags.effect(items[i + 1])
			for j, part in if multiPattern(pattern) then pattern.items else { pattern } do
				-- The catch clauses of case-try are for the values of every step.
				local skipped = (node.attempt and i > 3) or (not mutable and unsure(values[j]))
				for _, tag in if skipped then {} else Tags.tagsIn(part) do
					local at = reportPosition(tag.node)
					if not (tag.node.quoted or seen[at] or (fromMacro and tag.node.kind == "string")) then
						seen[at] = true
						uses[j] = uses[j] or {}
						table.insert(uses[j], '["' .. at .. '"]: ' .. tag.type)
					end
				end
			end
		end
		local typed = tail ~= false and #values == 1 and not (node.attempt or fromMacro or effects or unsure(values[1]))
		-- Where the value may be nil on purpose, a tag that is left out is no mistake.
		local used = typed and (tail ~= true or env[resultKey] ~= nil) and not scanned.optional[node]
		local clausesType = if typed then Tags.clausesType(clauses, function(name)
			return pin and env[name] ~= nil
		end) else nil
		local lines: {string} = {}
		local function add(value: string, tags: {string}, clausesText: string)
			table.insert(lines, reportLine(Tags.functionName,
				{ "typeof(" .. value .. ")", "{" .. table.concat(tags, ", ") .. "}", clausesText, quote(reportPosition(node)) }))
		end
		for j, value in values do
			local tags = uses[j]
			if tags and mutable then
				-- In a function, a var has the types of all its values.
				add(value, tags, "{}")
				lines = { block("local function __taro_check" .. checks .. "()", lines[1]) }
				tags = nil
			end
			local reported = if j == 1 and used then clausesType else nil
			if tags or reported then
				add(value, tags or {}, reported or "{}")
			end
		end
		return if #lines > 0 then table.concat(lines, "\n") else nil,
			if clausesType and not mutable then Tags.functionName .. "<typeof(" .. values[1] .. "), {}, " .. clausesType .. ", nil>" else nil
	end

	local function caseStatement(node: Node, env: Env, tail: Tail, pin: boolean): string
		local items = node.items
		local name = items[1].value
		if not items[2] then
			fail(node, name .. " expects a value and pattern/body pairs")
		end
		if (#items - 2) % 2 ~= 0 then
			fail(items[#items], name .. " expects a body after each pattern")
		end
		-- Each clause becomes one or more alternatives sharing its guards and body.
		type Clause = { pattern: Node, guards: {Node}, body: Node }
		local clauses: {Clause} = {}
		for i = 3, #items, 2 do
			local pattern, guards = items[i], {} :: {Node}
			if isForm(pattern, "where") then
				if not pattern.items[2] then
					fail(pattern, "where expects a pattern and guards")
				end
				guards = table.move(pattern.items, 3, #pattern.items, 1, {})
				pattern = pattern.items[2]
			end
			for _, alternative in expandPattern(pattern, env, pin) do
				table.insert(clauses, { pattern = alternative, guards = guards, body = items[i + 1] })
			end
		end

		-- Several values are kept when a clause matches a list pattern such as (ok value).
		local count = 1
		local function measure(pattern: Node)
			if isForm(pattern, "or") then
				for i = 2, #pattern.items do
					measure(pattern.items[i])
				end
			elseif multiPattern(pattern) then
				if #pattern.items == 0 then
					fail(pattern, "expected a case pattern")
				end
				count = math.max(count, #pattern.items)
			end
		end
		for _, clause in clauses do
			measure(clause.pattern)
		end
		local setup: {string} = {}
		local values: {string} = {}
		local subjectCode = ""
		local subject = items[2]
		local binding = if subject.kind == "symbol" then env[subject.value] else nil
		if count == 1 and binding and binding.target ~= "..." then
			binding.used = true
			values[1] = binding.target
		else
			for i = 1, count do
				values[i] = temporary()
			end
			local value = if count > 1 then multiValue(subject, env, count) else emit(subject, env)
			table.insert(setup, "local " .. table.concat(values, ", ") .. " = " .. (if value == "" then "nil" else value))
			if check and doubtful(value) then
				for _, target in values do
					doubted[target] = true
				end
			end
			subjectCode = value
		end
		local typeChecks: string?, unmatched: string? = nil, nil
		if check then
			typeChecks, unmatched = caseChecks(node, env, tail, pin, values, binding)
		end

		-- A top-level pattern may match several values, or be an or of such patterns.
		local function clauseTests(pattern: Node, tests: {Test}, binds: {CaseBinding}, bound: {[string]: string})
			if isForm(pattern, "or") then
				local alternatives: {{Test}} = {}
				local outer = inOneTest
				inOneTest = true
				for i = 2, #pattern.items do
					local alternative: {Test} = {}
					clauseTests(pattern.items[i], alternative, {}, table.clone(bound))
					table.insert(alternatives, alternative)
				end
				inOneTest = outer
				table.insert(tests, anyTest(alternatives, values[1]))
			elseif multiPattern(pattern) then
				for j, item in pattern.items do
					casePattern(item, values[j], env, pin, tests, binds, bound)
				end
			else
				casePattern(pattern, values[1], env, pin, tests, binds, bound)
			end
		end

		-- Each clause becomes an arm: its tests, then its body. An arm with no tests always
		-- matches, so the clauses after it never run. A group holds arms that share tests.
		-- `setup` is a statement to run before the arms of a group.
		type Arm = { tests: {Test}, code: string?, arms: {Arm}?, setup: string? }
		local saved: {[string]: string}, fields: {string} = {}, {}
		local arms: {Arm} = {}
		local exhaustive = false
		for _, clause in clauses do
			local tests: {Test}, binds: {CaseBinding}, bound: {[string]: string} = {}, {}, {}
			-- Tests run only when the clauses before fail, so they cannot hoist statements.
			unhoisted(function()
				clauseTests(clause.pattern, tests, binds, bound)
				saveFields(tests, binds, saved, fields)
				-- Guards see pattern names as the paths they were matched at.
				local guardEnv = table.clone(env)
				local outerPaths = guardPaths
				for _, entry in binds do
					guardEnv[entry.name.value] = { target = entry.path, mutable = false }
					guardPaths ..= " " .. entry.path
				end
				for _, guard in clause.guards do
					table.insert(tests, { code = emit(guard, guardEnv), pure = false })
				end
				guardPaths = outerPaths
				return ""
			end)
			local outerCompared = compared
			if check then
				-- In the clause, the value and a name for all of it have been compared.
				compared = table.clone(compared)
				for word in (values[1] .. " " .. subjectCode):gsub("\1[^\2]*\2", ""):gmatch("[%a_][%w_]*") do
					compared[word] = true
				end
			end
			-- Only the names that the body uses become locals, so strict Luau sees none unused.
			local branchEnv = table.clone(env)
			local locals: {{ target: string, binding: Binding, path: string }} = {}
			for _, entry in binds do
				local target = bind(entry.name, branchEnv, false)
				if check and doubtful(entry.path) then
					doubted[target] = true
				end
				if check and entry.path == values[1] then
					compared[target] = true
				end
				table.insert(locals, { target = target, binding = branchEnv[entry.name.value], path = entry.path })
			end
			local inner = branchBody(clause.body, branchEnv, tail)
			local prelude: {string} = {}
			local targets: {string}, paths: {string} = {}, {}
			local captured = false
			for _, entry in locals do
				if entry.binding.used then
					for _, target in targets do
						captured = captured or refersTo(entry.path, target)
					end
					table.insert(targets, entry.target)
					table.insert(paths, entry.path)
					table.insert(prelude, "local " .. entry.target .. " = " .. entry.path)
				end
			end
			if captured then
				-- A name of the pattern is also the name of what a later path reads, such as the
				-- matched value. One statement reads every path before it binds a name.
				prelude = { "local " .. table.concat(targets, ", ") .. " = " .. table.concat(paths, ", ") }
			end
			compared = outerCompared
			table.insert(arms, { tests = tests, code = withPrelude(prelude, inner) })
			if #tests == 0 then
				exhaustive = true
				break
			end
		end

		-- Consecutive arms that start with the same pure tests share them in a group, so each
		-- test runs once and strict Luau refines the value once for all of the group's arms.
		local function sameTest(a: Test?, b: Test?): boolean
			return a ~= nil and b ~= nil and a.pure and b.pure and a.code == b.code
		end
		local function group(list: {Arm}): {Arm}
			local result: {Arm} = {}
			local i = 1
			while i <= #list do
				local first = list[i].tests[1]
				local j = i
				while j < #list and sameTest(first, list[j + 1].tests[1]) do
					j += 1
				end
				if j == i then
					table.insert(result, list[i])
				else
					local shared = 1
					while true do
						local candidate = list[i].tests[shared + 1]
						local all = candidate ~= nil
						for k = i + 1, j do
							all = all and sameTest(candidate, list[k].tests[shared + 1])
						end
						if not all then
							break
						end
						shared += 1
					end
					local members: {Arm} = {}
					for k = i, j do
						local tests = list[k].tests
						local rest = table.move(tests, shared + 1, #tests, 1, {})
						if rest[1] and rest[1].setup then
							-- A setup runs inside the test before it, so this arm repeats that test.
							table.insert(rest, 1, { code = tests[shared].code, pure = false })
						end
						table.insert(members, { tests = rest, code = list[k].code })
					end
					table.insert(result, { tests = table.move(list[i].tests, 1, shared, 1, {}), arms = group(members) })
				end
				i = j + 1
			end
			return result
		end

		-- An arm that tests a tag and then that fields are present, such as e.kind == "num" and
		-- e.value ~= nil, becomes a group of the tests before the first presence test, holding
		-- an arm with the rest. One condition with both makes Luau carry the negation of the
		-- whole conjunction into the arms after it, where a union of several tagged tables no
		-- longer has its fields (#120). Nested, each test refines on its own. A setup splits the
		-- tests of an arm in the same way, since it runs after the ones before it.
		local function nest(list: {Arm}): {Arm}
			local result: {Arm} = {}
			for _, arm in list do
				local armArms = arm.arms
				local at: number? = nil
				local tagged, setups = false, false
				for _, test in arm.tests do
					setups = setups or test.setup ~= nil
				end
				if not armArms then
					for i, test in arm.tests do
						if test.setup or (test.presence and tagged) then
							at = i
							break
						end
						tagged = tagged or test.tag == true
					end
				end
				if armArms then
					table.insert(result, { tests = arm.tests, arms = nest(armArms) })
				elseif at then
					local tests = arm.tests
					local setup, from = tests[at].setup, at
					while setup and tests[from + 1] and tests[from + 1].setup do
						from += 1
						setup ..= "\n" .. tests[from].setup :: string
					end
					local inner: {Arm} = { { tests = table.move(tests, if setup then from + 1 else at, #tests, 1, {}), code = arm.code } }
					table.insert(result, {
						tests = table.move(tests, 1, at - 1, 1, {}),
						arms = if setups then nest(inner) else inner,
						setup = setup,
					})
				else
					table.insert(result, arm)
				end
			end
			return result
		end

		local lines: {string} = table.clone(setup)
		if typeChecks then
			table.insert(lines, typeChecks)
		end
		table.move(fields, 1, #fields, #lines + 1, lines)
		local scoped = #setup > 0
		-- Emit arms as an if chain; `miss` is a statement to run when none matches. A group
		-- whose arms all fail falls through to the arms after it. In a tail case every arm
		-- returns, so the chain can end there and continue in a new if; elsewhere a flag
		-- records the miss.
		local function chain(list: {Arm}, miss: string?, nested: boolean): string
			local out: {string} = {}
			local current: string = ""
			local function close(otherwise: string?)
				if otherwise and #current > 0 then
					current ..= "\nelse\n" .. indent(otherwise)
				end
				if #current > 0 then
					table.insert(out, current .. "\nend")
				elseif otherwise then
					table.insert(out, otherwise)
				end
				current = ""
			end
			local function branch(condition: string, code: string)
				current ..= (if current == "" then "if " else "\nelseif ") .. condition .. " then"
					.. (if code ~= "" then "\n" .. indent(code) else "")
			end
			for index, arm in list do
				local armArms = arm.arms
				if #arm.tests == 0 then
					local code = arm.code or ""
					if #current > 0 then
						current ..= "\nelse" .. (if code ~= "" then "\n" .. indent(code) else "")
						close()
					elseif tail == true or nested or scoped then
						table.insert(out, code)
					elseif code ~= "" then
						table.insert(out, block("do", code))
					end
					return table.concat(out, "\n")
				elseif not armArms then
					branch(joinTests(arm.tests), arm.code or "")
				else
					local last = index == #list
					local covered = false
					for _, member in armArms do
						covered = covered or #member.tests == 0
					end
					local setup = if arm.setup then arm.setup .. "\n" else ""
					if last or covered then
						branch(joinTests(arm.tests), setup .. chain(armArms, if last then miss else nil, true))
					elseif tail == true then
						branch(joinTests(arm.tests), setup .. chain(armArms, nil, true))
						close()
					else
						fail(node, "internal error: a case group that falls through outside tail position")
					end
				end
			end
			close(miss)
			return table.concat(out, "\n")
		end

		-- Whether a group that is not the last of its list can fail as a whole, so that the
		-- arms after it must be tried.
		local function fallsThrough(list: {Arm}): boolean
			for index, arm in list do
				local armArms = arm.arms
				if armArms then
					local covered = false
					for _, member in armArms do
						covered = covered or #member.tests == 0
					end
					if (index < #list and not covered) or fallsThrough(armArms) then
						return true
					end
				end
			end
			return false
		end

		-- Whether nothing is tried after an arm: it has no test, and neither has one of its arms.
		local function always(arm: Arm): boolean
			local covered = arm.arms == nil
			for _, member in arm.arms or {} do
				covered = covered or always(member)
			end
			return covered and #arm.tests == 0
		end

		-- Outside tail position an arm cannot return, so when a group may fall through, each
		-- arm becomes its own if, and a flag records that one matched. `final` is true when
		-- nothing is tried after the list.
		local assigned: string? = if exhaustive and type(tail) == "string" then tail else nil
		local function flat(list: {Arm}, matched: string, final: boolean): string
			local out: {string} = {}
			for index, arm in list do
				local last = final and index == #list
				local conditions: {string} = {}
				if index > 1 then
					table.insert(conditions, "not " .. matched)
				end
				if #arm.tests > 0 then
					table.insert(conditions, joinTests(arm.tests))
				end
				local armArms = arm.arms
				local code: string
				if armArms then
					code = (if arm.setup then arm.setup .. "\n" else "") .. flat(armArms, matched, last)
				else
					code = arm.code or ""
					local result = assigned
					if result and not assigns(code, result) then
						code = assign(result, "nil") .. (if code ~= "" then "\n" .. code else "")
					end
					if not last then
						code = matched .. " = true" .. (if code ~= "" then "\n" .. code else "")
					end
				end
				if #conditions == 0 then
					table.insert(out, code)
				else
					table.insert(out, block("if " .. table.concat(conditions, " and ") .. " then", code))
				end
				if always(arm) then
					-- The arms after this one never run, and would read the matched value in the
					-- scope of this one's names.
					break
				end
			end
			return table.concat(out, "\n")
		end

		-- A name as the last clause matches every value but nil, so where no clause matches, the
		-- matched value is nil. The result then has the type that the matched value has with every
		-- type but nil taken out, which is never when its type rules out nil. Luau works that out
		-- only before the tests narrow the value.
		local last = clauses[#clauses]
		local named = last ~= nil and not exhaustive and count == 1 and #last.guards == 0 and last.pattern.kind == "symbol"
			and arms[#arms].tests[1].code == values[1] .. " ~= nil"
		if named then
			unmatched = "(typeof(" .. values[1] .. ") & nil)"
		end
		-- The tests narrow the value, so a type taken from it is named before them.
		local rest: string? = nil
		local added = env[addedKey]
		if unmatched and not named and tail == true and not exhaustive and not env[strictResultKey] and not added then
			checks += 1
			rest = "__taro_rest" .. checks
			table.insert(lines, "type " .. rest .. " = " .. unmatched)
		end
		if unmatched and type(tail) == "string" and not tail:find(",", 1, true) then
			table.insert(lines, assign(tail, "(nil :: any) :: " .. unmatched))
			for _, arm in arms do
				local code = arm.code or ""
				if not assigns(code, tail) then
					arm.code = assign(tail, "nil") .. (if code ~= "" then "\n" .. code else "")
				end
			end
		end

		local grouped = nest(group(arms))
		local code: string
		if tail ~= true and fallsThrough(grouped) then
			local matched = temporary()
			table.insert(lines, "local " .. matched .. " = false")
			if assigned then
				-- One clause always runs, which Luau does not see. As never, the value that the
				-- result has before them adds nothing to its type (#202).
				table.insert(lines, assigned .. " = " .. assigned:gsub("[^, ]+", "(nil :: any) :: never"))
			end
			scoped = true
			code = flat(grouped, matched, true)
		else
			code = chain(grouped, nil, false)
		end
		if code ~= "" then
			table.insert(lines, code)
		end
		if tail == true and not exhaustive then
			-- Luau does not check that clauses cover a union, so where the declared result type
			-- rules out nil, a value that no clause matches is an error instead (#44).
			table.insert(lines, if env[strictResultKey] then 'error("no case matched")'
				elseif added then added.target
				elseif named then "return " .. values[1]
				elseif rest then "return (nil :: any) :: " .. rest
				else "return nil")
		end
		local result = table.concat(lines, "\n")
		-- Keep the temporaries scoped to the case when it is not the last statement.
		return if tail == true or not scoped then result else block("do", result)
	end

	local function setTarget(target: Node, env: Env): string
		if target.kind == "symbol" and (target.value:sub(1, 1) == ":" or literals[target.value] or target.value == "...") then
			return fail(target, "set expects a var, a field or a (. table key) target")
		elseif target.kind == "symbol" and not target.value:find(".", 1, true) then
			local binding = env[target.value]
			if not binding then
				return mistakenName(target.value, target, env, "cannot set unbound name " .. target.value)
			elseif not binding.mutable then
				return mistake(target, "cannot set " .. target.value .. "; declare it with var")
			end
			return binding.target
		elseif target.kind == "symbol" then
			return symbol(target, env)
		elseif isForm(target, ".") then
			return emit(target, env)
		end
		return fail(target, "set expects a var, a field or a (. table key) target")
	end

	local function setStatement(node: Node, env: Env): string
		local items = node.items
		if #items ~= 3 then
			fail(node, "set expects a target and a value")
		end
		-- (set (a b) (f)) assigns every result; (set (. t k) v) is a single indexed target.
		local multiple = items[2].kind == "list" and not isForm(items[2], ".")
		if multiple and #items[2].items == 0 then
			fail(items[2], "set expects targets in (a b ...)")
		end
		local targetNodes = if multiple then items[2].items else { items[2] }
		-- Targets are compiled first, so they evaluate before the value. An indexed target is
		-- kept as a table and a key, so that both can be saved if the value hoists statements.
		local targets: {{code: string, base: Node?, baseCode: string?, key: Node?, keyCode: string?, dotted: string?}} = {}
		for _, item in targetNodes do
			local owner: string?, field_: string? = nil, nil
			if item.kind == "symbol" then
				owner, field_ = item.value:match("^(.+)%.([^.]+)$")
			end
			if isForm(item, ".") and #item.items >= 3 then
				local base = if #item.items == 3 then item.items[2] else (function(): Node
					local copy = table.clone(item)
					copy.items = table.move(item.items, 1, #item.items - 1, 1, {})
					return copy
				end)()
				local parts = sequence({ base, item.items[#item.items] }, env, function(part)
					return emit(part, env)
				end)
				table.insert(targets, { code = "", base = base, baseCode = parts[1], key = item.items[#item.items], keyCode = parts[2] })
			elseif owner and field_ and item.value:sub(1, 1) ~= ":" then
				symbol(item, env) -- validates the name
				local base = rename(item, owner)
				table.insert(targets, { code = "", base = base, baseCode = symbol(base, env), dotted = field_ })
			else
				table.insert(targets, { code = setTarget(item, env) })
			end
		end
		local prelude, value = capture(function()
			return if multiple then multiValue(items[3], env, #targetNodes) else emit(items[3], env)
		end)
		if multiple and value == "" then
			fail(items[3], "set expects at least one value")
		end
		local codes: {string}, saves: {string} = {}, {}
		for _, target in targets do
			local base, baseCode = target.base, target.baseCode
			if base and baseCode then
				-- Statements the value hoists run after the target's table and key are read.
				if #prelude > 0 and not pure(base, env, baseCode) then
					local saved = temporary()
					table.insert(saves, "local " .. saved .. " = " .. baseCode)
					baseCode = saved
				end
				local key, keyCode = target.key, target.keyCode
				if key and keyCode and #prelude > 0 and not pure(key, env, keyCode) then
					local saved = temporary()
					table.insert(saves, "local " .. saved .. " = " .. keyCode)
					keyCode = saved
				end
				local name = if key then identifierKey(key) else nil
				target.code = if target.dotted then field(baseCode, target.dotted)
					elseif name then prefixExpression(baseCode) .. "." .. name
					else prefixExpression(baseCode) .. "[" .. (keyCode :: string) .. "]"
			end
			table.insert(codes, target.code)
		end
		table.move(prelude, 1, #prelude, #saves + 1, saves)
		local code = withPrelude(saves, statementText(table.concat(codes, ", ") .. " = " .. value))
		-- A set binds no name, so the temporaries for several targets can end with it (#306).
		return if #targetNodes > 1 and takesTemporaries(items[3], threaded) then block("do", code) else code
	end

	-- The binding vector without a trailing `&until condition`, and that condition.
	local function loopSpec(node: Node, name: string): (Node, Node?)
		local spec = node.items[2]
		if not spec or spec.kind ~= "vector" then
			fail(node, name .. " expects a binding vector")
		end
		assert(spec)
		for i, item in spec.items do
			if token(item, "&until") then
				if i ~= #spec.items - 1 then
					fail(item, "&until expects one condition at the end of the binding vector")
				end
				local copy = table.clone(spec)
				copy.items = table.move(spec.items, 1, i - 1, 1, {})
				return copy, spec.items[i + 1]
			end
		end
		return spec, nil
	end

	-- A loop body: `prelude` binds destructured names, then `until` can stop the loop.
	-- `inner`, when given, compiles the body in place of the node's body forms.
	local function loopBody(node: Node, scope: Env, prelude: {string}, condition: Node?, inner: ((Env) -> string)?): string
		scope[loopKey] = inLoop
		local lines = table.clone(prelude)
		if condition then
			local saved = hoist
			hoist = lines
			local test = emit(condition, scope)
			hoist = saved
			table.insert(lines, "if " .. test .. " then\n\tbreak\nend")
		end
		return stepped(withPrelude(lines, if inner then inner(scope) else body(node.items, 3, scope, false)), scope)
	end

	local function forStatement(node: Node, env: Env, inner: ((Env) -> string)?): string
		local name = node.items[1].value
		local spec, condition = loopSpec(node, name)
		if not spec.items[1] then
			fail(spec, name .. " expects [name start stop step?]")
		end
		local id, annotation, at = typedBinding(spec.items, 1)
		local count = #spec.items - at + 1
		if count ~= 2 and count ~= 3 then
			fail(spec, name .. " expects [name start stop step?]")
		end
		local bounds = sequence(table.move(spec.items, at, #spec.items, 1, {}), env, function(item)
			return emit(item, env)
		end)
		local scope = table.clone(env)
		local target = bind(id, scope, false)
		settle(id, scope)
		return block("for " .. target .. annotation .. " = " .. table.concat(bounds, ", ") .. " do",
			loopBody(node, scope, {}, condition, inner))
	end

	local function eachStatement(node: Node, env: Env, inner: ((Env) -> string)?): string
		local name = node.items[1].value
		local spec, condition = loopSpec(node, name)
		local first = spec.items[1]
		if #spec.items == 2 and first.kind == "list" then
			-- Fennel's `[(k v) iterator]` is `[k v iterator]`.
			if #first.items == 0 then
				fail(first, name .. " expects names in its binding list")
			end
			local iterator = spec.items[2]
			spec = table.clone(spec)
			spec.items = table.move(first.items, 1, #first.items, 1, {})
			table.insert(spec.items, iterator)
		end
		local count = #spec.items
		local entries: {{name: Node, annotation: string}} = {}
		local i = 1
		while i < count do
			local id, annotation, nextIndex = bindingEntry(spec.items, i)
			if nextIndex > count then
				fail(spec, name .. " expects an iterator after its bindings")
			end
			table.insert(entries, { name = id, annotation = annotation })
			i = nextIndex
		end
		if #entries == 0 or i ~= count then
			fail(spec, name .. " expects [name ... iterator]")
		end
		-- An unparenthesized call keeps every result, such as the three that pairs returns.
		local known, unsure = settled(spec.items[count], env), loose(spec.items[count], env)
		local iterator = rawExpression(spec.items[count], env)
		local scope = table.clone(env)
		local names: {string}, seen: {[string]: boolean}, prelude: {string} = {}, {}, {}
		local doubt = check and doubtful(iterator)
		for _, entry in entries do
			local target: string
			if entry.name.kind == "vector" or entry.name.kind == "map" then
				target = temporary()
				doubted[target] = if doubt and entry.annotation == "" then true else nil
				destructureFields(entry.name, target, scope, false, prelude, seen)
			else
				target = bind(entry.name, scope, false)
				if seen[target] and target ~= "_" then
					fail(entry.name, "duplicate binding " .. entry.name.value)
				end
				seen[target] = true
				if doubt and entry.annotation == "" then
					doubted[target] = true
				end
			end
			if known or entry.annotation ~= "" then
				settle(entry.name, scope)
			elseif entry.name.kind == "symbol" and scope[entry.name.value] then
				scope[entry.name.value].loose = unsure
			end
			table.insert(names, target .. entry.annotation)
		end
		-- With one binding, a loop over an array gives the indexes, where the items are most likely meant.
		-- A name that starts with "_" is not used, and an iterator is no array.
		local report = ""
		local value, single = spec.items[count], entries[1].name
		local called = (isForm(value, "ipairs") and not env.ipairs) or (isForm(value, "pairs") and not env.pairs)
		if check and #entries == 1 and not (doubt or called or env[macroKey] or single.quoted or single.value:sub(1, 1) == "_")
			and not iterator:find("function(", 1, true) then
			local over = if value.kind == "symbol" then "(ipairs " .. value.value .. ")" else "(ipairs xs)"
			local bound = if single.kind == "symbol" then single.value else nil
			local message = if bound
				then ("%s is each index of the array, not each item; bind _ %s %s for the items, or %s _ %s for the indexes")
					:format(bound, bound, over, bound, over)
				else ("the pattern gets each index of the array, not each item; bind _ before it, over %s"):format(over)
			report = reportLine(Tags.loopName, { "typeof(" .. unmarked(iterator) .. ")",
				quote(reportPosition(single) .. " " .. message) }) .. "\n"
		end
		return report .. block("for " .. table.concat(names, ", ") .. " in " .. iterator .. " do",
			loopBody(node, scope, prelude, condition, inner))
	end

	-- A local or global name, which can be read twice instead of saved in a temporary.
	local function plainName(text: string): boolean
		return text:match("^[%a_][%w_]*$") ~= nil and not literals[text]
	end

	-- icollect, collect, fcollect, accumulate and faccumulate: a loop that builds a value in
	-- temporaries. Returns the statements and the expression for the result.
	comprehension = function(node: Node, env: Env): (string, string)
		local op = node.items[1].value
		local numeric = op == "fcollect" or op == "faccumulate"
		local spec = node.items[2]
		if not spec or spec.kind ~= "vector" then
			fail(node, op .. " expects a binding vector")
		end
		assert(spec)
		local forms = #node.items - 2
		if op == "collect" then
			if forms ~= 1 and forms ~= 2 then
				fail(node, "collect expects one body form giving a key and a value, or two forms; wrap several in do")
			end
		elseif forms ~= 1 then
			fail(node, op .. " expects one body form; wrap several in do")
		end
		local lines: {string} = {}
		local loopItems = table.clone(spec.items)
		local scope = env
		local result: string
		local inner: (Env) -> string

		-- Compile the body forms in `bodyEnv` to `count` values, returning the statements that
		-- compute them and the values.
		local function values(bodyEnv: Env, count: number): ({string}, string)
			if count == 1 then
				return capture(function()
					return emit(node.items[3], bodyEnv)
				end)
			elseif forms == 2 then
				-- collect's key and value forms.
				return capture(function()
					local parts = sequence({ node.items[3], node.items[4] }, bodyEnv, function(item)
						return emit(item, bodyEnv)
					end)
					return table.concat(parts, ", ")
				end)
			end
			local form = flattened(node.items[3], threaded)
			while isForm(form, "values") and #form.items == 2 and spreads(form.items[2], threaded) do
				form = flattened(form.items[2], threaded)
			end
			if not lastNilSafe(form, threaded) and (isForm(form, "values") or isForm(form, "pick-values")
				or isCall(form) or (deepSimple(form) and not spreads(form, threaded))) then
				return capture(function()
					local code = multiValue(form, bodyEnv)
					return if code == "" then "nil" else code
				end)
			end
			-- A statement form, such as (when ok (values k v)), assigns every temporary.
			local names: {string} = {}
			for i = 1, count do
				names[i] = temporary()
			end
			local targets = table.concat(names, ", ")
			local formEnv = table.clone(bodyEnv)
			formEnv[loopKey] = formEnv[loopKey] and inExpression -- as for any statement form in an expression
			local prelude, code = capture(function()
				return statement(form, formEnv, targets)
			end)
			table.insert(prelude, 1, "local " .. targets)
			if code ~= "" then
				table.insert(prelude, code)
			end
			return prelude, targets
		end

		if op == "accumulate" or op == "faccumulate" then
			if #loopItems < 4 then
				fail(spec, op .. " expects [accumulator initial-value ...] before the loop bindings")
			end
			-- One accumulator, or several as a list: (accumulate [(a b) (values 0 1) ...] ...).
			local several = loopItems[1].kind == "list"
			local ids: {Node}, annotations: {string} = {}, {}
			local initAt = 2
			if several then
				local names = loopItems[1].items
				if #names == 0 then
					fail(loopItems[1], op .. " expects accumulator names")
				end
				local i = 1
				while i <= #names do
					local id, annotation, nextIndex = typedBinding(names, i)
					table.insert(ids, id)
					table.insert(annotations, annotation)
					i = nextIndex
				end
			else
				local id, annotation, nextIndex = typedBinding(loopItems, 1)
				ids[1], annotations[1], initAt = id, annotation, nextIndex
			end
			local init = loopItems[initAt]
			if not init then
				fail(spec, op .. " expects an initial value")
			end
			local initCode = if several then multiValue(init, env, #ids) else emit(init, env)
			if initCode == "" then -- (values)
				fail(init, op .. " expects an initial value")
			end
			-- The accumulators live in temporaries, so their names cannot shadow outer locals in Luau.
			scope = table.clone(env)
			local targets: {string}, declared: {string}, seen: {[string]: boolean} = {}, {}, {}
			for i, id in ids do
				if seen[id.value] then
					fail(id, "duplicate accumulator " .. id.value)
				end
				seen[id.value] = true
				bind(id, scope, true) -- validates the name
				targets[i] = temporary()
				declared[i] = targets[i] .. annotations[i]
				scope[id.value] = { target = targets[i], mutable = true }
			end
			table.insert(lines, "local " .. table.concat(declared, ", ") .. " = " .. initCode)
			loopItems = table.move(loopItems, initAt + 1, #loopItems, 1, {})
			result = table.concat(targets, ", ")
			inner = function(bodyEnv)
				local prelude, value = values(bodyEnv, #targets)
				table.insert(prelude, result .. " = " .. value)
				return table.concat(prelude, "\n")
			end
		else
			-- &into puts the results in an existing table.
			local into: Node? = nil
			for i = #loopItems - 1, 1, -1 do
				if token(loopItems[i], "&into") then
					if into then
						fail(loopItems[i], "expected only one &into")
					end
					into = loopItems[i + 1]
					table.remove(loopItems, i)
					table.remove(loopItems, i)
				end
			end
			if token(loopItems[#loopItems], "&into") then
				fail(loopItems[#loopItems], "&into expects a table")
			end
			local target = temporary()
			result = target
			table.insert(lines, "local " .. target .. " = " .. (if into then emit(into, env) else "{}"))
			if op == "collect" then
				inner = function(bodyEnv)
					local prelude, value = values(bodyEnv, 2)
					local names = unmarked(value):split(", ")
					for i, name in names do
						names[i] = unmarked(name)
					end
					local key, item = names[1], names[2]
					if #names ~= 2 or not plainName(key) or not plainName(item) then
						key = temporary()
						item = temporary()
						table.insert(prelude, "local " .. key .. ", " .. item .. " = " .. value)
					end
					table.insert(prelude, block("if " .. key .. " ~= nil and " .. item .. " ~= nil then",
						target .. "[" .. key .. "] = " .. item))
					return table.concat(prelude, "\n")
				end
			else
				-- A counter is faster than table.insert; with &into the table may already hold items.
				local counter = if into then nil else temporary()
				if counter then
					table.insert(lines, "local " .. counter .. " = 0")
				end
				inner = function(bodyEnv)
					local prelude, value = values(bodyEnv, 1)
					-- A name is read again directly; anything else is computed once into a local.
					local item = unmarked(value)
					if not plainName(item) then
						item = temporary()
						table.insert(prelude, "local " .. item .. " = " .. value)
					end
					local store = if counter then counter .. " += 1\n" .. target .. "[" .. counter .. "] = " .. item
						else "table.insert(" .. target .. ", " .. item .. ")"
					table.insert(prelude, block("if " .. item .. " ~= nil then", store))
					return table.concat(prelude, "\n")
				end
			end
		end

		-- The loop's own hoisted statements, from its iterator or bounds, run after the setup.
		local loopSpecNode = table.clone(spec)
		loopSpecNode.items = loopItems
		local loopNode = table.clone(node)
		loopNode.items = { node.items[1], loopSpecNode }
		local prelude, loop = capture(function()
			return if numeric then forStatement(loopNode, scope, inner) else eachStatement(loopNode, scope, inner)
		end)
		table.move(prelude, 1, #prelude, #lines + 1, lines)
		table.insert(lines, loop)
		return table.concat(lines, "\n"), result
	end

	-- A temporary that Taro code in `scope` can refer to, as a symbol node.
	local function temporarySymbol(scope: Env, at: Node): Node
		local name = temporary()
		scope[name] = { target = name, mutable = false }
		return { kind = "symbol", value = name, items = {}, line = at.line, column = at.column }
	end

	-- (-?> x (f a) g) and (-?>> ...): each result is saved and tested, so a nil result stops
	-- the chain with nil, and luau-analyze narrows each step to a non-nil value.
	local function maybeThread(node: Node, env: Env, tail: Tail, outer: Node?): string
		local items = node.items
		local op = items[1].value
		if #items < 2 then
			fail(node, op .. " expects a starting value")
		elseif #items == 2 and not outer then
			return statement(items[2], env, tail)
		end
		local scope = table.clone(env)
		local lines: {string} = {}
		local function compiled(at: Node): string
			local prelude, code = capture(function()
				return emit(at, env)
			end)
			table.move(prelude, 1, #prelude, #lines + 1, lines)
			return code
		end
		-- The operands of values before the thread are evaluated first, each once.
		local earlier: {Node} = {}
		if outer then
			for i = 1, #outer.items - 1 do
				local operand = outer.items[i]
				if i > 1 and operand.kind ~= "number" and operand.kind ~= "string" then
					local code = compiled(operand)
					if operand.kind ~= "symbol" or not pure(operand, env, unmarked(code)) then
						operand = temporarySymbol(scope, operand)
						table.insert(lines, "local " .. operand.value .. " = " .. code)
					end
				end
				earlier[i] = operand
			end
		end
		-- (values earlier... last), or `last` itself without earlier operands.
		local function after(last: Node): Node
			if not outer then
				return last
			end
			local whole = table.clone(outer)
			whole.items = table.clone(earlier)
			if isForm(last, "values") then
				table.move(last.items, 2, #last.items, #whole.items + 1, whole.items)
			else
				table.insert(whole.items, last)
			end
			return whole
		end
		local function run(value: Node): string
			local prelude, code = capture(function()
				return statement(after(value), scope, tail)
			end)
			return withPrelude(prelude, code)
		end
		if #items == 2 then
			table.insert(lines, run(items[2]))
			return table.concat(lines, "\n")
		end
		-- What the earlier operands give where a step stops the chain. Without a declared result, a
		-- return says (nil :: any), since Luau rejects one with nil where another has the results of
		-- the last step. With one, a plain nil lets Luau report a type that rules nil out.
		local stopped: string? = nil
		if outer then
			local function made(kind: "list" | "symbol", value: string, parts: {Node}): Node
				return { kind = kind, value = value, items = parts, line = node.line, column = node.column }
			end
			local none = made("symbol", "nil", {})
			if tail == true and not env[declaredKey] then
				none = made("list", "", { made("symbol", "::", {}), none, made("symbol", "any", {}) })
			end
			stopped = run(none)
		end
		-- A return ends each way that runs every step, and an assignment takes a branch for a stop.
		local function tested(name: string, inner: string): string
			local opening = "if " .. name .. " ~= nil then"
			if stopped and tail ~= true then
				return opening .. "\n" .. indent(inner) .. "\nelse\n" .. indent(stopped) .. "\nend"
			end
			return block(opening, inner)
		end
		-- A local that cannot change is tested directly; anything else is saved first.
		local start = compiled(items[2])
		local first, subject = items[2], unmarked(start)
		if items[2].kind ~= "symbol" or not plainName(subject) or not pure(items[2], env, start) then
			first = temporarySymbol(scope, node)
			subject = first.value
			table.insert(lines, "local " .. first.value .. " = " .. start)
		end
		local function step(i: number, value: Node): string
			local call = threadStep(items[i], value, op == "-?>>")
			if i == #items then
				return run(call)
			end
			local result = temporarySymbol(scope, items[i])
			local prelude, code = capture(function()
				return emit(call, scope)
			end)
			table.insert(prelude, "local " .. result.value .. " = " .. code)
			table.insert(prelude, tested(result.value, step(i + 1, result)))
			return table.concat(prelude, "\n")
		end
		table.insert(lines, tested(subject, step(3, first)))
		if tail == true then
			local added = env[addedKey]
			table.insert(lines, stopped or (if added then added.target else "return nil"))
		end
		return table.concat(lines, "\n")
	end

	-- (doto x (f a) (: :m)) calls each form with x, evaluated once, as its first argument and
	-- yields x. Returns the statements and the temporary holding x.
	local function doto(node: Node, env: Env): (string, string)
		local items = node.items
		if #items < 2 then
			fail(node, "doto expects a value")
		end
		local scope = table.clone(env)
		local value = temporarySymbol(scope, node)
		local lines = { "local " .. value.value .. " = " .. emit(items[2], env) }
		for i = 3, #items do
			local prelude, code = capture(function()
				return statement(threadStep(items[i], value, false), scope, false)
			end)
			table.move(prelude, 1, #prelude, #lines + 1, lines)
			if code ~= "" then
				table.insert(lines, code)
			end
		end
		return table.concat(lines, "\n"), value.value
	end

	-- Declare (fn name ...), (fn t.name ...) or (fn t:name ...) in the current block.
	local function fnStatement(node: Node, declared: Node, env: Env): (string, string)
		local id, generics = declarationName(declared)
		local owner, separator, key = id.value:match("^(.+)([.:])([^.:]+)$")
		if not owner or not separator or not key then
			local name = bind(id, env, false)
			env[id.value].signature = (Signatures.ofFn(node))
			settle(id, env)
			local header = if isField(name) then "function " .. name else "local function " .. name
			return fn(node, env, header, generics, true, false), name
		end
		if not key:match("^[A-Za-z_][A-Za-z_0-9%-?!]*$") then
			fail(declared, "invalid field in " .. id.value)
		end
		-- These compile to values rather than names, so they have no field to define.
		if owner:sub(1, 1) == ":" or literals[owner] or owner == "..." then
			fail(declared, "expected a binding name")
		end
		local base = symbol(rename(id, owner), env)
		local method = separator == ":"
		local holder, signature = env[owner], (Signatures.ofFn(node))
		if holder and signature and not method and not holder.library then
			local functions = holder.module or {}
			functions[key] = signature
			holder.module = functions
		end
		local valid = isIdentifier(key)
		for _, segment in base:split(".") do
			valid = valid and isIdentifier(segment)
		end
		if valid then
			-- A method that cannot name its receiver self, in the guard of a case, writes it out too.
			local explicit = method and outsidePaths("self") ~= "self"
			return fn(node, env, "function " .. base .. (if explicit then "." else separator) .. key, generics, true, method, explicit),
				base .. "." .. key
		end
		-- Luau's function statement takes only identifiers, so `t["my-name"] = function` keeps the
		-- name as written, as (set t.my-name (fn ...)) does. A method gets `self` written out.
		local target = field(base, key)
		return fn(node, env, target .. " = function", generics, true, method, method), target
	end

	-- Compile one form in a block. In tail position the code returns the form's value.
	-- (type-fn Name [param ...] body ...): a Luau type function. Luau runs it apart from the
	-- program, so its body sees no name of the file but the other type functions.
	local function typeFunction(node: Node, env: Env): string
		local op, name, params = node.items[1].value, node.items[2], node.items[3]
		if env ~= top then
			fail(node, op .. " must be at the top level of a file")
		elseif not name or name.kind ~= "symbol" or not params or params.kind ~= "vector" or not node.items[4] then
			fail(node, op .. " expects a name, a parameter vector and a body")
		elseif not Types.typeName(name.value) then
			fail(name, "invalid type function name; it is a Luau name such as Assoc, without type parameters")
		end
		for i = 1, #params.items do
			local param = params.items[i]
			if param.kind == "symbol" and param.value:sub(-1) ~= ":" and not token(params.items[i - 1], ":")
				and (i == 1 or params.items[i - 1].value:sub(-1) ~= ":") then
				parameterTypes[param] = "type"
			end
		end
		local keyword = if op == "export-type-fn" then "export type function " else "type function "
		return fn(node, table.clone(typeFunctions), keyword .. name.value, "", true, false)
	end

	statement = function(node: Node, env: Env, tail: Tail): string
		local function finish(code: string, value: string): string
			if tail == true then
				local added = env[addedKey]
				return code .. "\n" .. (if value == "nil" and added then added.target else "return " .. value)
			elseif type(tail) == "string" and value ~= "nil" then
				return code .. "\n" .. assign(tail, value)
			end
			return code
		end
		node = flattened(node, threaded)
		local op = if node.kind == "list" and node.items[1] and node.items[1].kind == "symbol" then node.items[1].value else ""
		local declared = if op == "fn" then fnName(node) else nil
		if tail == true and not givesBranch[op] then
			noteTail(node, env)
		end

		-- Where a function declares no results or several, a tail when or if that can lack a value
		-- runs as statements, so that the compiler writes the result that it adds (#294, #299). With
		-- (values), every tail if does, since a Luau if expression has a value.
		local added = if tail == true then env[addedKey] else nil
		if added and (op == "if" or op == "when") then
			-- A branch that is a threading form counts as what it expands to.
			node = judged(node, threaded)
		end
		if added and (op == "when" and #node.items == 3 or op == "if" and #node.items >= 3)
			and (added.declared == "()" or lacksValue(node)) then
			local copy = table.clone(node)
			copy.items = table.clone(node.items)
			-- A variadic pack takes every value of a call, so where the form would be a Luau
			-- expression, with one value from each branch, each branch still gives one.
			if added.target == "return" and added.declared ~= "()"
				and (if op == "when" then deepSimple(node.items[3]) else simple(node)) and not spreads(node, threaded) then
				for i = 3, #node.items do
					if (i % 2 == 1 or i == #node.items)
						and not (env[refusesNeverKey] and alwaysExits(node.items[i], env)) then
						copy.items[i] = oneValue(node.items[i])
					end
				end
			end
			-- A do in the first branch keeps the form from being an expression.
			local branch = table.clone(node)
			branch.items = { rename(node.items[1], "do"), copy.items[3] }
			copy.items[3] = branch
			node = copy
		end

		-- A function that declares no results gives none where a step of case-try without catch
		-- fails to match.
		if added and added.declared == "()" and passesThrough(node) then
			return "return"
		end

		local nilSafe = if tail == true or multiTail(tail) then lastNilSafe(node, threaded) else nil
		if nilSafe then
			return maybeThread(nilSafe, env, tail, node)
		end

		if typeFunctionForms[op] then
			return finish(typeFunction(node, env), "nil")
		elseif op == "type-alias" or op == "export-type" then
			if #node.items < 3 or node.items[2].kind ~= "symbol" then
				fail(node, op .. " expects a name and a type")
			end
			local name, generics = declarationName(node.items[2])
			if not Types.typeName(name.value) then
				fail(name, "invalid type alias name")
			end
			local text = typed(node.items, 3)
			if #node.items ~= 3 then
				fail(node, op .. " expects a name and a type")
			end
			local keyword = if op == "export-type" then "export type " else "type "
			return finish(keyword .. name.value .. generics .. " = " .. text, "nil")
		elseif op == "local" or op == "var" then
			if #node.items < 3 then
				fail(node, op .. " expects a name and a value")
			end
			local pattern, annotation, valueAt = bindingEntry(node.items, 2)
			if op == "var" and valueAt == #node.items + 1 and annotation ~= "" and pattern.kind == "symbol" then
				-- (var f: T) declares f with no value, for a function defined after the code that
				-- calls it (#123). Luau takes the declared type, as for `local f: T`.
				local target = bind(pattern, env, true)
				return finish(if isField(target) then target .. " = nil" else "local " .. target .. annotation, "nil")
			end
			if valueAt ~= #node.items then
				fail(node, op .. " expects exactly one value")
			end
			local lines: {string} = {}
			if pattern.kind == "list" then
				multiBind(pattern, multiValue(node.items[valueAt], env, pattern), env, op == "var", lines)
			else
				local value = node.items[valueAt]
				local known = annotation ~= "" or settled(value, env)
				destructure(pattern, emit(value, env), annotation, env, op == "var", lines, {}, false)
				if op == "local" then
					learnBinding(pattern, annotation, value, known, env, lines[1])
				end
			end
			return finish(table.concat(lines, "\n"), "nil")
		elseif declared then
			local code, value = fnStatement(node, declared, env)
			return finish(code, value)
		elseif op == "if" then
			return ifStatement(node, env, tail)
		elseif op == "when" then
			if #node.items < 2 then
				fail(node, "when expects a condition")
			end
			node = judged(node, threaded, true)
			if tail ~= false and not multiTail(tail) and #node.items == 3 and deepSimple(node.items[3])
				and not (tail == true and spreads(node.items[3], threaded)) then
				if tail == true then
					noteTail(node.items[3], env)
				end
				local condition = emit(node.items[2], env)
				return deliver(tail, "(if " .. condition .. unhoisted(function()
					return " then " .. emit(node.items[3], env) .. " else nil)"
				end))
			end
			local code = block("if " .. emit(node.items[2], env) .. " then", body(node.items, 3, table.clone(env), tail))
			return finish(code, "nil")
		elseif op == "do" or op == "let" then
			-- Tail bindings stay in the enclosing function for type refinements and native codegen.
			if tail == true then
				return scopedBody(node, env, true)
			end
			return block("do", scopedBody(node, env, tail))
		elseif op == "while" then
			if #node.items < 2 then
				fail(node, "while expects a condition")
			end
			local prelude, condition = capture(function()
				return emit(node.items[2], env)
			end)
			if #prelude > 0 then
				-- The condition's statements run before each test.
				table.insert(prelude, "if not " .. prefixExpression(condition) .. " then\n\tbreak\nend")
				return finish(block("while true do", loopBody(node, table.clone(env), prelude, nil)), "nil")
			end
			return finish(block("while " .. condition .. " do", loopBody(node, table.clone(env), {}, nil)), "nil")
		elseif op == "break" or op == "continue" then
			if #node.items ~= 1 then
				fail(node, "(" .. op .. ") takes no arguments")
			elseif not env[loopKey] then
				fail(node, "(" .. op .. ") must be inside a while, for or each body in the same function")
			elseif env[loopKey] == inExpression then
				fail(node, "(" .. op .. ") must be a statement, not part of an expression")
			end
			return op
		elseif op == "for" then
			return finish(forStatement(node, env), "nil")
		elseif op == "each" then
			return finish(eachStatement(node, env), "nil")
		elseif op == "icollect" or op == "collect" or op == "fcollect" or op == "accumulate" or op == "faccumulate" then
			local code, value = comprehension(node, env)
			-- Several accumulators give every value in tail position, and as many as are assigned.
			if type(tail) == "string" then
				local wanted = #tail:split(", ")
				local values = value:split(", ")
				value = table.concat(values, ", ", 1, math.min(wanted, #values))
			end
			return finish(code, value)
		elseif op == "case" or op == "match" then
			return caseStatement(node, env, tail, op == "match")
		elseif op == "tset" then
			-- Fennel's (tset t k ... v) is (set (. t k ...) v).
			local items = node.items
			if #items < 4 then
				fail(node, "tset expects a table, at least one key and a value")
			end
			local target: Node = { kind = "list", value = "", line = node.line, column = node.column,
				items = table.move(items, 2, #items - 1, 2, { rename(items[1], ".") }) }
			local form: Node = { kind = "list", value = "", line = node.line, column = node.column,
				items = { rename(items[1], "set"), target, items[#items] } }
			return statement(form, env, tail)
		elseif op == "comment" then
			-- No code; the value is nil.
			local written = env[addedKey]
			return if tail ~= true then "" elseif written then written.target else "return nil"
		elseif op == "set" then
			return finish(setStatement(node, env), "nil")
		elseif op == "->" or op == "->>" then
			return statement(threaded(node), env, tail)
		elseif op == "-?>" or op == "-?>>" then
			return maybeThread(node, env, tail)
		elseif op == "?." then
			-- (?. t a b) is (-?> t (. a) (. b)).
			if #node.items < 3 then
				fail(node, "?. expects a table and at least one key")
			end
			local function form(items: {Node}): Node
				return { kind = "list", value = "", items = items, line = node.line, column = node.column }
			end
			local head = rename(node.items[1], "-?>")
			local chain: {Node} = { head, node.items[2] }
			for i = 3, #node.items do
				table.insert(chain, form({ rename(node.items[1], "."), node.items[i] }))
			end
			return maybeThread(form(chain), env, tail)
		elseif op == "doto" then
			local code, value = doto(node, env)
			return finish(code, value)
		elseif op == "pick-values" and not node.asOperand then
			if not tail then
				return statement(pickForm(node, true), env, false)
			elseif tail == true or multiTail(tail) then
				if pickCount(node) == 1 and not isForm(node.items[3], "values") then
					-- One value needs no temporaries: return (f()).
					local code = emit(node.items[3], env)
					return if tail == true then "return " .. code else assign(tail :: string, code)
				end
				return statement(pickForm(node, false), env, tail)
			end
			return statement(pickForm(node, true), env, tail)
		elseif (tail == true or multiTail(tail)) and isForm(node, "values") and #node.items == 2
			and (spreads(node.items[2], threaded)
				or isThreading(node.items[2]) and givesSeveral(node.items[2], threaded)) then
			-- Only as a statement does -?> keep the results of its last step.
			return statement(node.items[2], env, tail)
		elseif tail == true and isForm(node, "values") then
			local values = multiValue(node, env)
			return if values == "" then "return" else "return " .. values
		elseif tail == true and (someExit or env[refusesNeverKey]) and exits(node, env) then
			-- Luau knows that a block that ends in a call of error does not return, but not one of
			-- process.exit.
			return statementText(call(node, env)) .. (if op == "error" then "" else '\nerror("process.exit returned")')
		elseif tail == true then
			-- A call in tail position returns all of its results.
			return "return " .. (if isCall(node) then call(node, env) else emit(node, env))
		elseif multiTail(tail) and (isForm(node, "values") or isCall(node)) then
			local values = multiValue(node, env)
			if values == "" then
				return assign(tail :: string, "nil")
			end
			-- nil for each target that a shorter (values ...) gives no value to.
			local padding = ""
			if isForm(node, "values") and not givesSeveral(node.items[#node.items], threaded) then
				local _, extra = (tail :: string):gsub(",", "")
				padding = string.rep(", nil", extra + 2 - #node.items)
			end
			return (tail :: string) .. " = " .. values .. padding
		elseif tail then
			return deliver(tail, emit(node, env))
		elseif isCall(node) then
			return statementText(call(node, env))
		end
		return "do local __taro_discard = " .. emit(node, env) .. " end"
	end

	-- Luau code that builds the form `node` in a macro body. In a quasiquote, ,x inserts the
	-- value of x, ,@xs inserts each item of the array xs, and name# is a fresh name, which
	-- name#: gives a type.
	local function template(node: Node, env: Env, quasi: boolean): string
		local function build(at: Node): string
			if quasi and isForm(at, "unquote") then
				if #at.items ~= 2 then
					fail(at, "unquote expects one form")
				end
				return "__taro_m_value(" .. emit(at.items[2], env) .. ")"
			elseif quasi and isForm(at, "unquote-splicing") then
				return fail(at, "unquote-splicing must be inside a list, vector or table")
			elseif quasi and isForm(at, "quasiquote") then
				return fail(at, "nested quasiquote is not supported")
			elseif at.kind == "symbol" then
				local base, colon = at.value:match("^(.+)#(:?)$")
				if quasi and base and colon then
					return "__taro_m_auto(" .. quote(base) .. ", " .. quote(colon) .. ")"
				end
				return "__taro_m_sym(" .. quote(at.value) .. (if at.touches then ", true, true)" else ", true)")
			elseif at.kind == "number" or at.kind == "string" then
				return "__taro_m_node(" .. quote(at.kind) .. ", " .. quote(at.value) .. ")"
			end
			local parts: {string} = {}
			for _, item in at.items do
				if quasi and isForm(item, "unquote-splicing") then
					if #item.items ~= 2 then
						fail(item, "unquote-splicing expects one form")
					end
					local spliced = item.items[2]
					table.insert(parts, if token(spliced, "...") then "{" .. emit(spliced, env) .. "}" else emit(spliced, env))
				else
					table.insert(parts, "{" .. build(item) .. "}")
				end
			end
			return "__taro_m_seq(" .. quote(at.kind) .. (if #parts > 0 then ", " .. table.concat(parts, ", ") else "") .. ")"
		end
		local tree = build(node)
		return if quasi then "__taro_m_qq(" .. tree .. ")" else tree
	end

	local emitForm: (Node, Env) -> string
	emit = function(node: Node, env: Env): string
		if not recovery or #node.items == 0 then
			return emitForm(node, env)
		elseif unknownCall(node, env) then
			return holeName
		end
		started[node] = #recovery.problems
		return recovering(function(): string
			return if Recover.misshapen(node, isFormName) then firstError(function(): string
				return emitForm(node, env)
			end) else emitForm(node, env)
		end, function(): string
			return holeName
		end)
	end

	function emitForm(node: Node, env: Env): string
		local items = node.items
		local bare = bareCall == node
		bareCall = nil
		-- Literals carry markers so a type error in an argument points at the argument.
		if node.kind == "number" then
			local value = specialNumbers[node.value] or node.value
			return mark(node) .. (if value:sub(1, 1) == "-" then "(" .. value .. ")" else value)
		elseif node.kind == "string" then
			return mark(node) .. quote(node.value)
		elseif node.kind == "symbol" then
			return symbol(node, env)
		elseif node.kind == "vector" or node.kind == "map" then
			local fields: {string} = {}
			if node.kind == "map" and #items % 2 ~= 0 then
				fail(node, "map expects key/value pairs")
			end
			-- `{: x}` is `{:x x}`: a lone `:` key takes the name of the local after it.
			if node.kind == "map" then
				local expanded: {Node}? = nil
				for i = 1, #items, 2 do
					if token(items[i], ":") then
						local value = items[i + 1]
						if value.kind ~= "symbol" or not value.value:match("^[^:.]+$") or literals[value.value]
							or value.value == "..." then
							fail(items[i], "':' shorthand expects a name")
						end
						expanded = expanded or table.clone(items)
						assert(expanded)[i] = {
							kind = "string", items = items[i].items, value = value.value,
							line = items[i].line, column = items[i].column,
						}
					end
				end
				items = expanded or items
			end
			local parts = sequence(items, env, function(item, i)
				return spread(item, node.kind == "vector" and i == #items, env) or emit(item, env)
			end)
			if node.kind == "map" then
				for i = 1, #parts, 2 do
					-- A string key that is an identifier is written `name = v`, which Luau builds
					-- from a table template; other keys are written `[k] = v`.
					local name = identifierKey(items[i])
					if name then
						table.insert(fields, (parts[i]:match("^[\1][^\2]*\2") or "") .. name .. " = " .. parts[i + 1])
					else
						table.insert(fields, "[" .. parts[i] .. "] = " .. parts[i + 1])
					end
				end
			else
				fields = parts
			end
			return mark(node) .. "{" .. table.concat(fields, ", ") .. "}"
		end

		local head = items[1]
		if not head then
			fail(node, "empty call")
		end
		local op = if head.kind == "symbol" then head.value else ""
		if op == "quasiquote" or op == "quote" then
			if #items ~= 2 then
				fail(node, op .. " expects one form")
			elseif not env[macroKey] then
				fail(node, op .. " is only available in a macro body")
			end
			return mark(node) .. template(items[2], env, op == "quasiquote")
		elseif op == "unquote" or op == "unquote-splicing" then
			fail(node, op .. " must be inside a quasiquote")
		elseif op == "macro" or op == "macros" or op == "import-macros" then
			fail(node, op .. " must be at the top level of a file")
		elseif op == "splice" then
			misplacedSplice(node)
		end
		-- A statement form in an expression runs as statements before the expression, leaving
		-- its value in a temporary. Where statements cannot go first, it becomes a wrapper.
		local function hoisted(): string
			-- break and continue still cannot reach an outer loop from an expression.
			local scope = table.clone(env)
			scope[loopKey] = scope[loopKey] and inExpression
			local buffer = hoist
			local target = temporary()
			local prelude, code = capture(function()
				return statement(node, scope, target)
			end)
			code = withPrelude(prelude, code)
			if op == "fn" then
				code = block("do", code)
			end
			if not buffer then
				-- The wrapper returns the temporary, so it yields one value, as elsewhere.
				local inner = "local " .. target .. (if code ~= "" then "\n" .. code else "") .. "\nreturn " .. target
				return mark(node) .. "(" .. immediate(inner, env) .. ")"
			end
			table.insert(buffer, "local " .. target)
			if code ~= "" then
				table.insert(buffer, code)
			end
			return mark(node) .. target
		end
		if op == "if" then
			node = judged(node, threaded, true)
			items = node.items
			if hoist and not simple(node) then
				return hoisted()
			end
			return ifExpression(node, env)
		elseif op == "fn" then
			if fnName(node) then
				return hoisted()
			end
			return "(" .. mark(node) .. fn(node, env, "function", "", false, false) .. ")"
		elseif op == "::" then
			if #items ~= 3 then
				if #items > 3 then
					typed(items, 3)
				end
				fail(node, ":: expects a value and a type")
			end
			return "(" .. emit(items[2], env) .. " :: " .. typed(items, 3) .. ")"
		elseif blockForms[op] then
			return hoisted()
		elseif op == "." then
			if #items < 3 then
				fail(node, ". expects a table and at least one key")
			end
			local parts = sequence(table.move(items, 2, #items, 1, {}), env, function(item)
				return emit(item, env)
			end)
			local result = prefixExpression(parts[1])
			for i = 2, #parts do
				-- A string key that is an identifier is written as a field, t.name.
				local name = identifierKey(items[i + 1])
				result ..= if name then "." .. name else "[" .. parts[i] .. "]"
			end
			return result
		elseif op == "pick-values" then
			if node.asOperand then
				-- Compiled as an operand before the last one is, and kept to one value.
				local code = emit(items[3], env)
				-- A call is already in parentheses, except a bare require; "..." is not.
				local open = code:sub(1, 1) ~= "(" and (code:sub(-1) == ")" or code:sub(-3) == "...")
				return if open then "(" .. code .. ")" else code
			end
			return emit(pickForm(node, true), env)
		elseif op == "values" then
			if #items ~= 2 then
				fail(node, "values with other than one value must be in tail position or bound with (local (a b) ...)")
			end
			return emit(items[2], env)
		elseif op == "local" or op == "var" or op == "type-alias" or op == "export-type" or typeFunctionForms[op] then
			fail(node, op .. " requires a body position")
		elseif op == "native" then
			fail(node, "(native) must be the first form in the file")
		elseif op == "break" or op == "continue" then
			fail(node, "(" .. op .. ") must be a statement, not part of an expression")
		elseif op == "->" or op == "->>" then
			return emit(threaded(node), env)
		elseif op == "length" or op == "not=" then
			-- Fennel's names for # and ~=.
			return operation(node, env, if op == "length" then "#" else "~=")
		elseif op == "comment" then
			return "nil"
		elseif infix[op] or op == "not" or op == "#" then
			return operation(node, env, op)
		end
		-- require returns one value, and luau-analyze only sees a module's exported types
		-- through a bare require("path") call.
		if op == "require" and not env.require then
			return mark(node) .. call(node, env)
		end
		if bare then
			return mark(node) .. call(node, env)
		end
		-- Parenthesize calls so a final argument or table element stays single-valued.
		return "(" .. mark(node) .. call(node, env) .. ")"
	end

	-- Macros: compiled with this compiler and run at compile time with `loadstring`.

	-- Compile a macro body, `(fn [params] body...)`, to a function with the helpers in scope.
	local function loadMacro(node: Node, fnNode: Node, name: string): Macro
		local env: Env = { [macroKey] = inLoop }
		for user, target in Macros.userNames do
			env[user] = { target = target, mutable = false }
		end
		local before = if recovery then #recovery.problems else 0
		local body = emit(fnNode, env)
		if recovery and (#recovery.problems > before or Recover.damaged(fnNode)) then
			error(Recover.reported, 0)
		end
		-- What macros print was printed by the compile that found the first error.
		local code = strip("local " .. table.concat(Macros.order, ", ") .. " = ...\n"
			.. (if recovery then "local print = function(...) end\n" else "") .. "return " .. body)
		local load = (loadstring :: any) :: ((string, string) -> (((...any) -> ...any)?, string?))?
		if not load then
			fail(node, "macros need loadstring, which this Luau host does not provide")
		end
		assert(load)
		local chunk, err = load(code, "=taro-macro")
		if not chunk then
			fail(node, "internal error compiling macro " .. name .. ": " .. tostring(err))
		end
		assert(chunk)
		local previous = state.site
		state.site = node
		local f = chunk(table.unpack(Macros.helpers(state, macros)))
		state.site = previous
		return f
	end

	-- Check that `name`, written at `at`, can name a new macro.
	local function checkMacroName(name: string, at: Node)
		if literals[name] or not name:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
			fail(at, "expected a macro name")
		elseif special[name] or infix[name] then
			fail(at, "cannot define a macro named " .. name .. "; it is a reserved form")
		elseif macros[name] and not entry then
			-- A REPL entry can define a macro again, as it can a function.
			fail(at, "macro " .. name .. " is already defined")
		end
	end

	local function addMacro(name: string, macro: Macro)
		macros[name] = macro
		if exports then
			exports[name] = macro
		end
	end

	local function defineMacro(node: Node)
		local items = node.items
		local name, params = items[2], items[3]
		if not name or name.kind ~= "symbol" or not params or params.kind ~= "vector" then
			fail(node, "macro expects a name, a parameter vector and a body")
		end
		checkMacroName(name.value, name)
		local fnNode = table.clone(node)
		fnNode.items = table.move(items, 3, #items, 2, { rename(items[1], "fn") })
		local macro = loadMacro(node, fnNode, name.value)
		macroOrigins[macro] = { path = path, source = source, form = node }
		addMacro(name.value, macro)
	end

	-- The function written as the value of :name in a table in `node`, such as the one that
	-- (macros {:name (fn [x] ...)}) defines a macro with.
	local function keyedFunction(node: Node, name: string): Node?
		for i, item in node.items do
			local value = node.items[i + 1]
			if node.kind == "map" and i % 2 == 1 and value and isForm(value, "fn")
				and (token(item, ":" .. name) or item.kind == "string" and item.value == name) then
				return value
			end
			local found = keyedFunction(item, name)
			if found then
				return found
			end
		end
		return nil
	end

	-- (macros table) defines a macro for each function in the table, which is evaluated at
	-- compile time like a macro body. Functions defined around the table can be shared.
	local function defineMacros(node: Node)
		if #node.items ~= 2 then
			fail(node, "macros expects a table of macro functions, such as (macros {:name (fn [x] ...)})")
		end
		local vector: Node = { kind = "vector", value = "", items = {}, line = node.line, column = node.column }
		local fnNode = table.clone(node)
		fnNode.items = { rename(node.items[1], "fn"), vector, node.items[2] }
		local make = loadMacro(node, fnNode, "macros")
		local previous = state.site
		state.site = node
		local ok, result = pcall(make)
		state.site = previous
		if not ok then
			local err: any = result
			if type(err) == "table" and type(err.taro) == "string" then
				error(err.taro, 0)
			elseif err == Recover.reported then
				error(err, 0)
			end
			fail(node, "macros failed: " .. (tostring(err):gsub("^taro%-macro:%d+: ", "")))
		end
		local value: any = result
		if type(value) ~= "table" or type(value.kind) == "string" then
			fail(node.items[2], "macros expects a table of macro functions, got " .. typeof(value))
		end
		local names: {string} = {}
		for key, macro in value do
			if type(key) ~= "string" then
				fail(node.items[2], "macros expects string keys, got " .. typeof(key))
			elseif type(macro) ~= "function" then
				fail(node.items[2], "macro " .. key .. " is " .. typeof(macro) .. ", not a function")
			end
			table.insert(names, key)
		end
		table.sort(names)
		for _, name in names do
			checkMacroName(name, node.items[2])
			macroOrigins[value[name]] = { path = path, source = source, form = keyedFunction(node.items[2], name) or node }
			addMacro(name, value[name])
		end
	end

	-- Files of macro modules with errors, which were reported.
	local brokenModules: {[string]: boolean} = {}

	-- The macros a module path names, compiling the module once per compile.
	local function macroModule(target: Node): {[string]: Macro}
		if target.kind ~= "string" and not (target.kind == "symbol" and target.value:match("^:.")) then
			fail(target, "import-macros expects a module path, such as (import-macros :./macros)")
		end
		local required = if target.kind == "string" then target.value else target.value:sub(2)
		local readModule = options and options.readModule
		if not readModule then
			fail(target, "import-macros needs a module reader; compile with the CLI or pass options.readModule")
		end
		assert(readModule)
		local ok, source, file = pcall(readModule, required, path)
		if not ok then
			fail(target, tostring(source))
		end
		if state.importing[file] then
			fail(target, "import-macros cycle through " .. file)
		end
		local imported = state.modules[file]
		if not imported then
			imported = {}
			state.importing[file] = true
			local before = if recovery then #recovery.problems else 0
			compileRaw(source, file, options, state, imported, recovery)
			state.importing[file] = nil
			state.modules[file] = imported
			if recovery and #recovery.problems > before then
				brokenModules[file] = true
			end
		end
		assert(imported)
		if brokenModules[file] then
			error(Recover.reported, 0)
		end
		return imported
	end

	-- Importing a module again, directly or through another module, adds the same macros.
	local function importMacro(name: string, macro: Macro, at: Node)
		if macros[name] and macros[name] ~= macro and not entry then
			fail(at, "macro " .. name .. " is already defined")
		end
		macros[name] = macro
	end

	-- (import-macros :./m) imports every macro of a module. Fennel's binding/module pairs
	-- choose: {: a :b c} imports a, and b as c; a name m binds the module, so (m.a ...) works.
	local function importMacros(node: Node)
		local items = node.items
		if #items == 2 then
			for name, macro in macroModule(items[2]) do
				importMacro(name, macro, node)
			end
			return
		end
		if #items < 3 or #items % 2 ~= 1 then
			fail(node, "import-macros expects a module path, or binding and module path pairs, such as (import-macros {: unless} :./macros)")
		end
		for i = 2, #items, 2 do
			local binding, target = items[i], items[i + 1]
			if binding.kind == "map" then
				local imported = macroModule(target)
				local pairs = binding.items
				if #pairs == 0 or #pairs % 2 ~= 0 then
					fail(binding, "import-macros expects {: name} or {:name local-name} pairs")
				end
				for j = 1, #pairs, 2 do
					local key, value = pairs[j], pairs[j + 1]
					local name: string
					if token(key, ":") then
						name = value.value
					elseif key.kind == "string" then
						name = key.value
					elseif key.kind == "symbol" and key.value:match("^:.") then
						name = key.value:sub(2)
					else
						fail(key, "expected a macro name, such as :unless")
					end
					if value.kind ~= "symbol" then
						fail(value, "expected a name to bind the macro to")
					end
					local macro = imported[name]
					if not macro then
						fail(if token(key, ":") then value else key, "module " .. (if target.kind == "string" then target.value else target.value:sub(2)) .. " does not define macro " .. name)
					end
					assert(macro)
					if macros[value.value] ~= macro then
						checkMacroName(value.value, value)
					end
					importMacro(value.value, macro, value)
				end
			elseif binding.kind == "symbol" then
				if literals[binding.value] or not binding.value:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
					fail(binding, "expected a name to bind the macro module to")
				end
				for name, macro in macroModule(target) do
					importMacro(binding.value .. "." .. name, macro, binding)
				end
			else
				fail(binding, "import-macros expects a {: name} table or a name before each module path")
			end
		end
	end

	local expandForm: (Node, number) -> Node

	-- Check and complete `value`, a form from the macro call `node`. `subject` starts an error,
	-- such as "macro m returned". A macro may put strings, numbers and booleans into a form's
	-- items, as unquote does; anything else that is not a form is an error at the call. A form
	-- built by hand as a table may leave out `items` and `value`, and takes the call's position,
	-- as forms from the helpers do. Such a form is copied, not changed, so a macro that returns
	-- the same table again gets the position of each call.
	local function completed(value: any, node: Node, subject: string): any
		local previousSite = state.site
		local toNode = Macros.helpers(state)[3]
		local settled: {[any]: any} = {}
		local function settle(form: any): any
			if settled[form] then
				return settled[form]
			end
			local kind = form.kind
			if not formKinds[kind] then
				fail(node, subject .. " a form of kind " .. kind
					.. "; expected list, vector, map, symbol, string or number")
			end
			local text = form.value
			if kind == "number" then
				-- The text of a number as the reader writes it, so math.huge is .inf.
				if type(text) == "number" then
					state.site = node
					text = toNode(text).value
					state.site = previousSite
				end
				local ok, parsed = pcall(Reader.read, if type(text) == "string" then text else "", path, nil)
				if not ok or #parsed ~= 1 or parsed[1].kind ~= "number" or parsed[1].value ~= text then
					fail(node, subject .. " a number form whose value is "
						.. (if type(text) == "string" then quote(text) else typeof(text)) .. "; expected a number")
				end
			elseif text == nil then
				text = ""
			elseif type(text) == "number" then
				text = tostring(text)
			elseif type(text) ~= "string" then
				fail(node, subject .. " a form whose value is " .. typeof(text) .. "; expected a string")
			end
			if form.items ~= nil and type(form.items) ~= "table" then
				fail(node, subject .. " a form whose items are " .. typeof(form.items) .. "; expected a table")
			end
			local result = form
			if type(form.line) ~= "number" or type(form.column) ~= "number" or text ~= form.value or form.items == nil then
				result = table.clone(form)
				if type(form.line) ~= "number" or type(form.column) ~= "number" then
					result.line, result.column = node.line, node.column
				end
				result.value, result.items = text, form.items or {}
			end
			settled[form] = result
			local items: {any} = result.items
			local count, last = 0, 0
			for key in items :: {[any]: any} do
				if type(key) ~= "number" or key < 1 or key % 1 ~= 0 then
					fail(node, subject .. " a form whose items have the key " .. Macros.view(key) .. "; expected an array")
				end
				count += 1
				last = math.max(last, key)
			end
			if last > count then
				local gap = 1
				while items[gap] ~= nil do
					gap += 1
				end
				fail(node, subject .. " a form whose item " .. gap .. " is nil; write (sym :nil) for a nil in the form")
			end
			local copy: {any}? = nil
			for i, item in items do
				local settledItem: any
				if type(item) == "boolean" or type(item) == "number" or type(item) == "string" then
					state.site = node
					settledItem = toNode(item)
					state.site = previousSite
				elseif type(item) ~= "table" or type(item.kind) ~= "string" then
					fail(node, subject .. " a form containing " .. typeof(item) .. "; expected forms")
				else
					settledItem = settle(item)
				end
				if settledItem ~= item then
					local target = copy or table.clone(items)
					target[i] = settledItem
					copy = target
				end
			end
			if copy then
				if result == form then
					result = table.clone(form)
					settled[form] = result
				end
				result.items = copy
			end
			return result
		end
		return settle(value)
	end

	local function invoke(node: Node, macro: Macro, depth: number): Node
		local name = node.items[1].value
		local previousSite, previousFile, previousExpand = state.site, state.file, state.expand
		state.site, state.file = node, path
		state.expand = function(form: any): Node
			local ok, result = pcall(completed, form, node, "macro " .. name .. " gave macroexpand")
			if result == Recover.reported then
				error(result, 0)
			elseif not ok then
				-- The macro runs in a pcall that would add its own position to a plain message.
				local raised: Macros.CompileError = { taro = tostring(result) }
				error(raised, 0)
			end
			return expandForm(result, depth + 1)
		end
		local before = if recovery then #recovery.problems else 0
		if recovery then
			calls[node.line .. ":" .. node.column] = calls[node.line .. ":" .. node.column] or name
		end
		local result = table.pack(pcall(macro, table.unpack(node.items, 2)))
		state.site, state.file, state.expand = previousSite, previousFile, previousExpand
		if not result[1] then
			local err: any = result[2]
			if recovery and (err == Recover.reported or #recovery.problems > before or Recover.damaged(node)) then
				error(Recover.reported, 0)
			end
			if type(err) == "table" and type(err.taro) == "string" then
				error(err.taro, 0)
			end
			fail(node, "macro " .. name .. " failed: " .. (tostring(err):gsub("^taro%-macro:%d+: ", "")))
		end
		local value: any = result[2]
		if value == nil or type(value) == "boolean" or type(value) == "number" or type(value) == "string" then
			state.site = node
			value = Macros.helpers(state)[3](value)
			state.site = previousSite
		elseif type(value) ~= "table" or type(value.kind) ~= "string" then
			fail(node, "macro " .. name .. " returned " .. typeof(value) .. "; expected a form")
		end
		return completed(value, node, "macro " .. name .. " returned")
	end

	-- The macro a list calls, if any. A symbol from a macro template names a macro of the
	-- file that defines that macro first, then one where the macro is called.
	local function macroFor(node: Node): Macro?
		local head = node.items[1]
		if node.kind ~= "list" or not head or head.kind ~= "symbol" then
			return nil
		end
		local scope = head.scope
		return scope and scope[head.value] or macros[head.value]
	end

	-- What is left of a form that has an error: a name for its value, and the names it may define.
	local function hole(node: Node): Node
		return { kind = "symbol", value = "nil", items = {}, line = node.line, column = node.column, hole = Recover.namesOf(node) }
	end

	-- Names that the file has in another place than the head of a form. With an unknown macro module,
	-- a head that is not one of them may be a macro's.
	local mentioned: {[string]: boolean} = {}
	local function mention(node: Node)
		for i, item in node.items do
			if i > 1 or node.kind ~= "list" or item.kind ~= "symbol" then
				Recover.namesOf(item, mentioned)
			end
		end
	end

	-- Whether a form may be a call of a macro that did not compile.
	local function lostCall(node: Node): boolean
		local head = if node.kind == "list" then node.items[1] else nil
		if not head or head.kind ~= "symbol" then
			return false
		end
		local name = head.value
		local owner = name:match("^([^.]+)%.")
		return lost[name] or (owner ~= nil and lost[owner])
			or (lostModule and not (special[name] or infix[name] or mentioned[name:match("^[^.:]+") or name] or mentioned[name]
				or globals[owner or name] or requires[owner or name] ~= nil))
	end

	-- Expand macro calls at the head of `node` until it is not one.
	local function expandHead(node: Node, depth: number): Node
		local steps = 0
		local macro = macroFor(node)
		while macro do
			if lost[node.items[1].value] then
				return hole(node)
			end
			steps += 1
			if steps > 1000 or depth > 200 then
				lost[node.items[1].value] = true
				fail(node, "macro expansion of " .. node.items[1].value .. " does not terminate")
			end
			node = invoke(node, macro, depth)
			macro = macroFor(node)
		end
		return node
	end

	-- Inside a quasiquote only the unquoted forms are code.
	local function expandTemplate(node: Node, depth: number): Node
		if isForm(node, "unquote") or isForm(node, "unquote-splicing") then
			local copy = table.clone(node)
			copy.items = table.clone(node.items)
			if copy.items[2] then
				copy.items[2] = expandForm(copy.items[2], depth + 1)
			end
			return copy
		elseif #node.items > 0 then
			local copy = table.clone(node)
			copy.items = {}
			for i, item in node.items do
				copy.items[i] = expandTemplate(item, depth + 1)
			end
			return copy
		end
		return node
	end

	-- (hashfn form), written #form, is (fn [$1 ... $n] form) for the highest $n in form, or
	-- (fn [...] form) when form uses $.... `$` means $1, and `$1.x` and `$1:m` index it.
	-- The body is expanded first, so a nested #(...) is already a fn whose arguments are
	-- marked as its own.
	local function hashFunction(node: Node, body: Node): Node
		local used, varargs = 0, false
		local function argument(at: Node, index: number, rest: string): Node
			local copy = rename(at, "$" .. index .. rest)
			copy.hash = true
			return copy
		end
		local function walk(at: Node): Node
			if at.kind == "symbol" then
				if at.hash then
					return at
				elseif at.value == "$..." then
					varargs = true
					return rename(at, "...")
				end
				local digit, rest = at.value:match("^%$([1-9]?)(.*)$")
				if digit and rest and (rest == "" or rest:match("^[.:][^.:]")) then
					local index = tonumber(digit) or 1
					used = math.max(used, index)
					return argument(at, index, rest)
				end
				return at
			elseif #at.items == 0 or isForm(at, "quote") or isForm(at, "quasiquote") then
				return at
			end
			local copy = table.clone(at)
			copy.items = {}
			for i, item in at.items do
				copy.items[i] = walk(item)
			end
			return copy
		end
		body = walk(body)
		if varargs and used > 0 then
			fail(node, "#(...) cannot use both $... and numbered arguments")
		end
		local params: {Node} = {}
		for index = 1, used do
			table.insert(params, argument(node.items[1], index, ""))
		end
		if varargs then
			table.insert(params, rename(node.items[1], "..."))
		end
		local vector: Node = { kind = "vector", value = "", items = params, line = node.line, column = node.column }
		local fnNode = table.clone(node)
		fnNode.items = { rename(node.items[1], "fn"), vector, body }
		return fnNode
	end

	-- (case-try value pattern1 body1 pattern2 body2 ... (catch pattern body ...)) is nested
	-- cases: value is matched against pattern1, then body1 against pattern2, and so on, and
	-- the last body is the result. Each case also tries the catch clauses, so they see the
	-- first value that fails to match. Without catch clauses, that value is the result.
	local function tryForm(node: Node): Node
		local how = node.items[1]
		local op = how.value
		local steps = table.move(node.items, 2, #node.items, 1, {})
		local catches: {Node}? = nil
		local last = steps[#steps]
		if last and isForm(last, "catch") then
			table.remove(steps)
			catches = table.move(last.items, 2, #last.items, 1, {})
			if #(catches :: {Node}) == 0 or #(catches :: {Node}) % 2 ~= 0 then
				fail(last, "catch expects a pattern and a body for each clause")
			end
		end
		if #steps < 3 or #steps % 2 ~= 1 then
			fail(node, op .. " expects a value, then a pattern and a body for each step")
		end
		-- How many values a pattern looks at: a list at the top matches several.
		local function arity(pattern: Node): number
			if pattern.kind ~= "list" or #pattern.items == 0 then
				return 1
			elseif isForm(pattern, "where") and pattern.items[2] then
				return arity(pattern.items[2])
			elseif isForm(pattern, "or") then
				local most = 1
				for i = 2, #pattern.items do
					most = math.max(most, arity(pattern.items[i]))
				end
				return most
			elseif isForm(pattern, "=") then
				return 1
			end
			return #pattern.items
		end
		local function fresh(): Node
			state.gensyms += 1
			local name = rename(how, "__taro_g" .. state.gensyms .. "_unmatched")
			name.gensym = true
			return name
		end
		local function build(index: number, subject: Node): Node
			local pattern = steps[index]
			local result = if index + 1 == #steps then steps[index + 1] else build(index + 2, steps[index + 1])
			local items = { rename(how, if op == "match-try" then "match" else "case"), subject, pattern, result }
			if catches then
				table.move(catches, 1, #catches, #items + 1, items)
			else
				-- Give back the values that failed to match, as many as the pattern looks at.
				local names: {Node} = {}
				local patterns: {Node} = {}
				for _ = 1, arity(pattern) do
					local name = fresh()
					table.insert(names, name)
					table.insert(patterns, rename(name, "?" .. name.value))
				end
				local fallback = table.clone(how)
				fallback.kind = "list"
				fallback.value = ""
				if #patterns == 1 then
					table.insert(items, patterns[1])
					table.insert(items, names[1])
				else
					fallback.items = patterns
					table.insert(items, fallback)
					local values = table.clone(fallback)
					values.items = { rename(how, "values"), table.unpack(names) }
					table.insert(items, values)
				end
			end
			local case = table.clone(node)
			case.items = items
			case.attempt = true
			return case
		end
		return build(2, steps[1])
	end

	local expandItems: (Node, number) -> Node
	function expandForm(node: Node, depth: number): Node
		if not recovery then
			return expandItems(node, depth)
		end
		return recovering(function(): Node
			return expandItems(node, depth)
		end, function(): Node
			return hole(node)
		end)
	end

	function expandItems(node: Node, depth: number): Node
		node = expandHead(node, depth)
		if node.hole or lostCall(node) then
			return hole(node)
		elseif isForm(node, "case-try") or isForm(node, "match-try") then
			return expandForm(tryForm(node), depth + 1)
		elseif isForm(node, "macrodebug") then
			-- The expansion as source text, for printing or for the REPL to show.
			-- A second argument picks Fennel's behavior: true gives the string,
			-- false or nil prints it.
			if #node.items ~= 2 and #node.items ~= 3 then
				fail(node, "macrodebug expects a form and an optional true or false")
			end
			local flag = node.items[3]
			if flag and not (flag.kind == "symbol" and (flag.value == "true" or flag.value == "false" or flag.value == "nil")) then
				fail(flag, "macrodebug expects true, false or nil after the form")
			end
			local text = table.clone(node)
			text.kind = "string"
			text.value = Macros.view(expandForm(node.items[2], depth + 1))
			text.items = {}
			if flag and flag.value ~= "true" then
				local print = table.clone(node)
				print.kind = "symbol"
				print.value = "print"
				print.items = {}
				local call = table.clone(node)
				call.items = {print, text}
				return call
			end
			return text
		elseif isForm(node, "hashfn") then
			if #node.items ~= 2 then
				fail(node, "hashfn expects one form")
			end
			return hashFunction(node, expandForm(node.items[2], depth + 1))
		elseif isForm(node, "quote") then
			return node
		elseif isForm(node, "quasiquote") then
			return expandTemplate(node, depth)
		elseif #node.items > 0 then
			local copy = table.clone(node)
			copy.items = {}
			for i, item in node.items do
				copy.items[i] = expandForm(item, depth + 1)
			end
			return copy
		end
		return node
	end

	local native = options and options.native
	-- Define and import macros in order, expanding each other top-level form with the macros
	-- defined before it. A file that ends with a definition returns nil.
	local expanded: {Node} = {}
	if not session then
		for _, module in options and options.macros or {} do
			local target: Node = { kind = "string", value = module, items = {}, line = 1, column = 1 }
			for name, macro in macroModule(target) do
				importMacro(name, macro, target)
			end
		end
	end
	-- Whether no form comes before the next one, which may then be (native).
	local first = true
	-- The last form, when it is a definition.
	local definition: Node? = nil
	local function expandTop(form: Node, depth: number)
		local node = expandHead(form, depth)
		if node.hole or lostCall(node) then
			table.insert(expanded, hole(node))
			definition, first = nil, false
			return
		elseif isForm(node, "splice") then
			-- One at a time, so that a macro defined in a splice expands in the forms after it.
			for i = 2, #node.items do
				expandTop(node.items[i], depth + 1)
			end
			return
		end
		definition = node
		if first and isForm(node, "native") then
			if #node.items ~= 1 then
				fail(node, "(native) takes no arguments")
			end
			native = true
			definition = nil
		elseif isForm(node, "macro") then
			defineMacro(node)
		elseif isForm(node, "macros") then
			defineMacros(node)
		elseif isForm(node, "import-macros") then
			importMacros(node)
		else
			table.insert(expanded, expandForm(node, depth))
			definition = nil
		end
		first = false
	end
	for _, form in forms do
		skipWritten(form)
	end
	-- Note the macros that a top-level form with an error would have defined.
	local function lose(form: Node)
		if isForm(form, "macro") and form.items[2] then
			lost[form.items[2].value] = true
		end
		for name, macro in Recover.namesOf(form) do
			lost[name] = lost[name] or ((macro or isForm(form, "macros")) and not isFormName(name))
		end
		lostModule = lostModule or isForm(form, "import-macros") or (form.hole ~= nil and form.hole["import-macros"] ~= nil)
	end
	for _, form in if recovery then forms else {} do
		if form.hole then
			lose(form)
		elseif not isForm(form, "import-macros") and not isForm(form, "macros") then
			mention(form)
		end
	end
	for _, form in forms do
		recovering(function(): any
			expandTop(form, 0)
			return nil
		end, function(): any
			definition, first = nil, false
			if isForm(form, "macro") or isForm(form, "macros") or isForm(form, "import-macros") then
				lose(form)
			else
				table.insert(expanded, hole(form))
			end
			return nil
		end)
	end
	if definition and #expanded > 0 then
		table.insert(expanded, rename(definition.items[1], "nil"))
	end
	-- Give each name with `-`, `?` or `!` a readable Luau name: `-` becomes `_`, `?` becomes
	-- `_p` and `!` becomes `_bang`. A name keeps the encoded form when its readable name
	-- appears anywhere in the module as a symbol, such as my_value beside my-value, or
	-- when another name has the same readable name, such as a-p beside a?. So a readable
	-- name can never refer to, or shadow, a name the module writes.
	do
		local written: {[string]: boolean} = {}
		local function scan(node: Node)
			if node.kind == "symbol" and node.value:sub(1, 1) ~= ":" then
				local first = node.value:match("^[^.:]+")
				if first then
					written[first] = true
				end
			end
			for _, item in node.items do
				scan(item)
			end
		end
		for _, node in expanded do
			scan(node)
		end
		local claims: {[string]: {string}} = {}
		for name in written do
			if not isIdentifier(name) and name:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
				local candidate = name:gsub("%-", "_"):gsub("%?", "_p"):gsub("!", "_bang")
				if isIdentifier(candidate) and candidate:sub(1, 6) ~= "__taro" and not written[candidate] then
					claims[candidate] = claims[candidate] or {}
					table.insert(claims[candidate], name)
				end
			end
		end
		for candidate, names in claims do
			if #names == 1 then
				readable[names[1]] = candidate
			end
		end
	end
	if preview and entry then
		-- Show the session's names as the module that defined them would write them.
		for name, binding in entry.bindings do
			top[name] = { target = moduleName(name), mutable = binding.mutable }
		end
	end
	for _, node in expanded do
		if node.hole then
			assume(node.hole, typeFunctions)
		end
		if (isForm(node, "type-fn") or isForm(node, "export-type-fn")) and node.items[2] then
			typeFunctions[node.items[2].value] = {
				target = node.items[2].value, mutable = false, signature = (Signatures.ofFn(node)),
			}
		end
	end
	local header = if native then "--!strict\n--!native\n" else "--!strict\n"
	if check then
		scanned = Tags.scan(expanded)
		for _, node in expanded do
			if not isForm(node, "fn") and not isForm(node, "type-fn") and not isForm(node, "export-type-fn") then
				compare(node)
			end
		end
	end
	local code = body(expanded, 1, top, true, check)
	if repl and not recovery then
		for name, binding in top do
			if isField(binding.target) then
				repl.bindings[name] = binding
			end
		end
	end
	local names: {string} = {}
	for name in required do
		table.insert(names, name)
	end
	table.sort(names)
	for _, name in names do
		local origin = requires[name]
		local expression = if type(origin) == "string"
			then "require(" .. quote(origin) .. ")"
			else "require(" .. quote(origin.module) .. ")[" .. quote(origin.field) .. "]"
		header ..= "local " .. moduleName(name) .. " = " .. expression .. "\n"
	end
	if check then
		header ..= Tags.declarations(code)
	end
	-- After a require line, a statement that starts with ( keeps its ; so that it is not read as a call.
	return header .. (if #names > 0 then code else opening(code)) .. "\n", arguments
end

-- Every error of a source whose compile raised `first`.
local function everyError(first: string, source: string, filename: string?, options: Options?): string
	local recovery: Recover.Recovery = { problems = {} }
	-- Going on after an error can fail in turn, and then the errors up to there are what there is.
	pcall(function()
		compileRaw(source, filename, options, nil, nil, recovery)
	end)
	return Recover.text(recovery, first) or first
end

-- Compile Taro source to a Luau module and a map from generated positions to source positions.
-- Raises every error, each from "file:line:column: " on, separated by line breaks.
local function compileWithMap(source: string, filename: string?, options: Options?): (string, SourceMap)
	local repl = options and options.repl
	local macros = if repl and not repl.preview then table.clone(repl.macros) else nil
	local arguments: Node? = nil
	local compiled, result: any = pcall(function(): string
		local code
		code, arguments = compileRaw(source, filename, options)
		return code
	end)
	if compiled then
		return strip(result, if macros then nil else arguments)
	end
	if repl and macros then
		-- An entry that fails to compile leaves the session's macros as they were.
		table.clear(repl.macros)
		for name, macro in macros do
			repl.macros[name] = macro
		end
	end
	error(if type(result) == "string" then everyError(result, source, filename, options) else result, 0)
end

local function compile(source: string, filename: string?, options: Options?): string
	return (compileWithMap(source, filename, options))
end

-- The source positions of a generated line, in order, or of the closest mapped line before it.
local function positions(map: SourceMap, line: number): {{line: number, column: number}}
	for at = math.min(line, #map.lines), 1, -1 do
		if #map.lines[at] > 0 then
			local found: {{line: number, column: number}} = {}
			for _, mark in map.lines[at] do
				table.insert(found, { line = mark.line, column = mark.sourceColumn })
			end
			return found
		end
	end
	return {}
end

-- Where the function of a macro, as in a REPL session's `macros`, was defined.
local function macroOrigin(macro: Macro): MacroOrigin?
	return macroOrigins[macro]
end

-- The names of the forms and operators that have compiler meaning.
local function formNames(): {string}
	local names: {string} = {}
	for _, set in { special, infix } :: {{[string]: any}} do
		for name in set do
			table.insert(names, name)
		end
	end
	table.sort(names)
	return names
end

-- The globals that a module can use without a binding or an option.
local function globalNames(): {string}
	local names: {string} = {}
	for name in luauGlobals do
		table.insert(names, name)
	end
	table.sort(names)
	return names
end

return {
	compile = compile, compileWithMap = compileWithMap, locate = locate, positions = positions,
	macroOrigin = macroOrigin, formNames = formNames, globalNames = globalNames, docLines = docLines,
}
