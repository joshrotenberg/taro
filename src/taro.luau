--!strict
local Reader = require("./reader")
local Types = require("./types")
local Macros = require("./macros")
type Node = Reader.Node
-- `used` is set when code refers to the name, so case can skip binding unused pattern names.
type Binding = { target: string, mutable: boolean, used: boolean? }
type Env = {[string]: Binding}
-- `readModule` finds the file an `(import-macros :path)` names, relative to the importing file,
-- and returns its source and filename.
type Macro = (...any) -> ...any
-- State carried between REPL entries. Top-level names compile to fields of `__taro_repl`, a
-- table the host provides, so later entries and earlier functions share them.
export type Repl = { bindings: {[string]: Binding}, macros: {[string]: Macro} }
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
}
for _, name in { "lshift", "rshift", "band", "bor", "bxor", "bnot" } do
	unknownHints[name] = "use bit32." .. name
end
-- Where a statement's value goes: false discards it, true returns it, and a string names the
-- local to assign it to, for a statement form hoisted out of an expression.
type Tail = boolean | string
-- Source positions for one generated line, ordered by generated column.
type Mark = { column: number, line: number, sourceColumn: number }
export type SourceMap = { lines: {{Mark}} }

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
for name in ("if when fn do let local var set while for each icollect collect fcollect accumulate faccumulate break continue case match values pick-values native type-alias export-type macro macros macrodebug import-macros quote quasiquote unquote unquote-splicing hashfn case-try match-try not # . ?. :: -> ->> -?> -?>> doto tset length not= comment :"):gmatch("%S+") do
	special[name] = true
end
-- Statement forms that need a function body when they appear inside an expression.
local blockForms: {[string]: boolean} = {}
for name in ("do let when while for each icollect collect fcollect accumulate faccumulate set tset case match ?. -?> -?>> doto"):gmatch("%S+") do
	blockForms[name] = true
end
local isIdentifier = Types.identifier
-- The binding for `...` in a vararg function or at the top of a module.
local varargs: Binding = { target = "...", mutable = false }
-- An Env entry that no symbol can name, present while compiling a loop body in the same function.
local loopKey = "(loop)"
local inLoop: Binding = { target = "", mutable = false }
-- Present while compiling a macro body, where quasiquote is available.
local macroKey = "(macro)"
-- Present while compiling the body of a function whose declared result type does not allow nil.
local strictResultKey = "(strict result)"

local escapes: {[string]: string} = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

-- The kinds of form the reader makes, which a macro may also build by hand.
local formKinds: {[string]: boolean} = {
	list = true, vector = true, map = true, symbol = true, string = true, number = true,
}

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

local deepSimple: (Node) -> boolean

-- True when a form compiles to a Luau expression without hoisting statements, apart from
-- statements its first operand may hoist.
local function simple(node: Node): boolean
	local head = if node.kind == "list" then node.items[1] else nil
	if not head or head.kind ~= "symbol" then
		return true
	end
	local op = head.value
	if blockForms[op] or op == "local" or op == "var" or op == "type-alias" or op == "export-type" then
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
			if blockForms[op] or op == "local" or op == "var" or op == "type-alias" or op == "export-type" then
				return false
			elseif op == "fn" then
				return simple(node)
			elseif op == "values" and #node.items ~= 2 then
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

local function withPrelude(prelude: {string}, code: string): string
	if #prelude == 0 then
		return code
	end
	return table.concat(prelude, "\n") .. (if code ~= "" then "\n" .. code else "")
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
local function strip(raw: string): (string, SourceMap)
	local out: {string} = {}
	local map: SourceMap = { lines = {} }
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

local function compileRaw(source: string, filename: string?, options: Options?,
	session: Macros.Session?, exports: {[string]: Macro}?): string
	local path = filename or "<input>"
	local forms = Reader.read(source, path)
	local state = session or Macros.newSession()
	if not session then
		state.importing[path] = true
	end
	local repl = options and options.repl
	local requires: {[string]: Required} = options and options.requires or {}
	local globals: {[string]: boolean} = table.clone(luauGlobals)
	for _, name in options and options.globals or {} do
		globals[name] = true
	end
	-- The names of `requires` that the module uses without binding them.
	local required: {[string]: boolean} = {}
	-- Macros visible in this file: defined here or imported.
	local macros: {[string]: Macro} = if repl then repl.macros else {}
	-- The file's top-level scope.
	local top: Env = { ["..."] = varargs }
	if repl then
		for name, binding in repl.bindings do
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
	-- Readable Luau names for names that are not Luau identifiers, such as make_xs for
	-- make-xs. Filled from the whole module before it compiles; see `readableNames`.
	local readable: {[string]: string} = {}

	local function fail(node: Node, message: string): never
		error(("%s:%d:%d: %s"):format(path, node.line, node.column, message), 0)
	end

	local function mark(node: Node): string
		return "\1" .. node.line .. ":" .. node.column .. "\2"
	end

	-- The local a free name of `requires` is bound to in the module's header.
	local function requiredName(name: string): string
		if readable[name] then
			return readable[name]
		elseif isIdentifier(name) and name:sub(1, 7) ~= "__taro_" then
			return name
		end
		return "__taro_" .. name:gsub(".", function(ch)
			return ("%02x"):format(string.byte(ch))
		end)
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

	-- Compile items[start..] as a block. A tail block returns the value of its last form.
	local function body(items: {Node}, start: number, env: Env, tail: Tail): string
		local lines: {string} = {}
		for i = start, #items do
			if i < #items and (isForm(items[i], "break") or isForm(items[i], "continue")) then
				fail(items[i + 1], "unreachable form after (" .. items[i].items[1].value .. ")")
			end
			local prelude, code = capture(function()
				return statement(items[i], env, if i == #items then tail else false)
			end)
			code = withPrelude(prelude, code)
			if code ~= "" then
				table.insert(lines, mark(items[i]) .. code)
			end
		end
		if #lines == 0 and tail == true then
			return "return nil"
		end
		return table.concat(lines, "\n")
	end

	local function bind(node: Node, env: Env, mutable: boolean): string
		local name = node.value
		if node.hash then
			-- $1 to $9 cannot be written as binding names, so they cannot collide with others.
			local target = "__taro_arg" .. name:sub(2)
			env[name] = { target = target, mutable = mutable }
			return target
		end
		if node.kind ~= "symbol" or literals[name] or not name:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
			fail(node, "expected a binding name")
		end
		if special[name] or infix[name] then
			fail(node, "cannot bind reserved form " .. name)
		elseif macros[name] then
			fail(node, "cannot bind " .. name .. "; it is a macro")
		elseif node.quoted and not node.gensym then
			fail(node, "a macro template binds " .. name .. "; write " .. name
				.. "# for a fresh name, or (sym :" .. name .. ") to bind it on purpose")
		end
		-- Reserve this namespace for encoded identifiers and discarded values. Names of globals
		-- that generated code calls are encoded too, so a local cannot capture them.
		local target = name
		if node.gensym then
			target = name -- gensym makes a unique identifier
		elseif readable[name] and not (repl and env == top) then
			-- REPL fields persist between entries, which one module's scan cannot see.
			target = readable[name]
		elseif not isIdentifier(name) or name:sub(1, 7) == "__taro_" or name == "type" or name == "table" then
			target = "__taro_" .. name:gsub(".", function(ch)
				return ("%02x"):format(string.byte(ch))
			end)
		end
		if repl and env == top then
			target = "__taro_repl." .. target
		end
		env[name] = { target = target, mutable = mutable }
		return target
	end

	-- Whether `target` is a REPL field rather than a local name.
	local function isField(target: string): boolean
		return target:sub(1, 12) == "__taro_repl."
	end

	local function symbol(node: Node, env: Env): string
		local name = node.value
		if name:sub(1, 1) == ":" and #name > 1 then
			return quote(name:sub(2))
		end
		if literals[name] then
			return name
		end
		if env[name] then
			env[name].used = true
			return env[name].target
		end
		if name == "..." then
			return fail(node, "... is only available in a function that takes ...")
		end
		if name:match("^[^:]+:[^:]+$") then
			return fail(node, "method reference " .. name .. " must be called")
		end
		local first, rest = name:match("^([^.]+)(.*)$")
		local free = first ~= nil and not env[first] and requires[first] ~= nil
		if not first or not rest or not (env[first] or free or globals[first]) then
			if first and first:match("^[A-Za-z_\128-\255][A-Za-z_0-9?!%-\128-\255]*$") then
				local hint = unknownHints[first]
				return fail(node, "unknown name " .. first .. (if hint then "; " .. hint else ""))
			end
			return fail(node, "invalid or unbound symbol " .. name)
		end
		if env[first] then
			env[first].used = true
		end
		if free then
			required[first] = true
		end
		local result = if env[first] then env[first].target elseif free then requiredName(first) else first
		while rest ~= "" do
			local field, tail = rest:match("^%.([A-Za-z_][A-Za-z_0-9%-?!]*)(.*)$")
			if not field or not tail then
				return fail(node, "invalid field in " .. name)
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
		local after = items[index + 3]
		-- `& name` at the end of a pattern, or before &as, is a rest pattern, not an intersection.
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
		local text = Types.emit(at, path, results)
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
			table.insert(lines, if isField(target) then target .. " = " .. value else "local " .. target .. annotation .. " = " .. value)
			return
		elseif pattern.kind ~= "vector" and pattern.kind ~= "map" then
			fail(pattern, "expected a binding name or a destructuring pattern")
		end
		local source = temporary()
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
		for _, name in names do
			if not Types.typeName(name) or seen[name] then
				fail(node, "invalid or duplicate generic parameter '" .. name .. "'")
			end
			seen[name] = true
		end
		return rename(node, base), "<" .. table.concat(names, ", ") .. ">"
	end

	local function fnName(node: Node): Node?
		local candidate = node.items[if token(node.items[2], "@native") then 3 else 2]
		return if candidate and candidate.kind == "symbol" then candidate else nil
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
		if method then
			scope.self = { target = "self", mutable = false }
		end
		local names: {string}, seen: {[string]: boolean}, prelude: {string} = {}, {}, {}
		if explicitSelf then
			table.insert(names, "self")
		end
		local i = 1
		while i <= #params.items do
			local param, annotation, nextIndex = bindingEntry(params.items, i)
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
				if (seen[target] and target ~= "_") or (method and target == "self") then
					fail(param, "duplicate parameter " .. param.value)
				end
				seen[target] = true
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
			-- A case that matches nothing returns nil, unless the declared type rules nil out.
			local nilable = text:match("%?$") or text == "any" or text == "unknown" or text == "nil"
				or text:match("|%s*nil%)?$") or text:match("^%(?nil%s*|")
			if not nilable then
				scope[strictResultKey] = inLoop
			end
			start += 2
		end
		-- A string before other body forms is a docstring. A named function keeps it as a
		-- `---` comment, which Luau tooling shows as documentation; otherwise it is dropped.
		local doc = ""
		if items[start] and items[start].kind == "string" and start < #items then
			if named then
				local text = items[start].value:gsub("[\0-\9\11-\31\127]", " ")
				local lines = text:split("\n")
				-- Lines after the first lose the indentation they share, as in Python's cleandoc.
				local shared: number? = nil
				for n = 2, #lines do
					local leading = #(lines[n]:match("^ *") :: string)
					if leading < #lines[n] then
						shared = math.min(shared or leading, leading)
					end
				end
				for n, line in lines do
					line = (if n > 1 and shared then line:sub(shared + 1) else line):gsub("%s+$", "")
					doc ..= (if line == "" then "---" else "--- " .. line) .. "\n"
				end
				doc ..= mark(node)
			end
			start += 1
		end
		local prefix = if native then "@native " else ""
		return doc .. block(prefix .. header .. generics .. "(" .. table.concat(names, ", ") .. ")" .. resultType,
			withPrelude(prelude, body(items, start, scope, true)))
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
	local function threaded(node: Node): Node
		local items = node.items
		local op = items[1].value
		if #items < 2 then
			return fail(node, op .. " expects a starting value")
		end
		local value: Node = items[2]
		for i = 3, #items do
			value = threadStep(items[i], value, op == "->>")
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

	local multiValue: (Node, Env) -> string

	-- The last argument of a call and the last item of an array keep every value of a call or
	-- of (values ...), as in Luau. Elsewhere, and for any other form, an operand is one value.
	local function spread(part: Node, last: boolean, env: Env): string?
		if last and (isCall(part) or isForm(part, "values") or isForm(part, "->") or isForm(part, "->>")) then
			return mark(part) .. multiValue(part, env)
		end
		return nil
	end

	-- A call without the surrounding parentheses, so it can be a statement or keep every result.
	local function call(node: Node, env: Env): string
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
		local codes = sequence(parts, env, function(part, i)
			return if i == 1 and method and part.kind == "symbol" then symbol(part, env)
				else spread(part, i > 1 and i == #parts, env) or emit(part, env)
		end)
		local callee = prefixExpression(codes[1]) .. (if method then ":" .. method else "")
		return callee .. "(" .. table.concat(codes, ", ", 2) .. ")"
	end

	-- The n of (pick-values n expr), which must be a non-negative integer literal.
	local function pickCount(node: Node): number
		local items = node.items
		if #items ~= 3 or items[2].kind ~= "number" or not items[2].value:match("^%d+$") then
			fail(node, "pick-values expects a non-negative integer literal and an expression")
		end
		return tonumber(items[2].value) :: number
	end

	local function rawExpression(node: Node, env: Env): string
		if isForm(node, "->") or isForm(node, "->>") then
			return rawExpression(threaded(node), env)
		end
		-- (pick-values n expr) with n > 1 gives n values where several count.
		if hoist and isForm(node, "pick-values") and pickCount(node) > 1 then
			local value = multiValue(node.items[3], env)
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
			scope[loopKey] = nil
			local code, value = comprehension(node, scope)
			table.insert(hoist, code)
			return mark(node) .. value
		end
		return if isCall(node) then call(node, env) else emit(node, env)
	end

	-- Every value of an expression: (values a b) gives "a, b", a call keeps all its results.
	function multiValue(node: Node, env: Env): string
		if not isForm(node, "values") then
			return rawExpression(node, env)
		end
		local last = #node.items - 1
		-- As in Luau, only the last expression contributes more than one value.
		local parts = sequence(table.move(node.items, 2, #node.items, 1, {}), env, function(item, i)
			return if i == last then rawExpression(item, env) else emit(item, env)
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
		local i = 1
		while i <= #list.items do
			local entry, annotation, nextIndex = bindingEntry(list.items, i)
			local target: string
			if entry.kind == "vector" or entry.kind == "map" then
				target = temporary()
				destructureFields(entry, target, env, mutable, prelude, seen)
			elseif token(entry, "_") then
				target = "_"
			else
				target = bind(entry, env, mutable)
				if seen[target] then
					fail(entry, "duplicate binding " .. entry.value)
				end
				seen[target] = true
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
				multiBind(pattern, multiValue(bindings.items[valueAt], scope), scope, false, lines)
			else
				destructure(pattern, emit(bindings.items[valueAt], scope), annotation, scope, false, lines, {}, false)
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
		-- One return keeps Luau's inferred result type a union such as number?.
		if tail ~= false and not multiTail(tail) and simple(node) then
			return deliver(tail, ifExpression(node, env))
		end
		local function branch(opening: string, at: Node): string
			local inner = body({at}, 1, table.clone(env), tail)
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
		return if tail == true and not hasElse then code .. "\nreturn nil" else code
	end

	type CaseBinding = { name: Node, path: string }
	-- A test of a case clause. Pure tests have no effects, so clauses can share them.
	-- `tag` marks a test of a field against a literal, such as e.kind == "num", and `presence`
	-- one that a field bound to a name is not nil.
	type Test = { code: string, pure: boolean, tag: boolean?, presence: boolean? }

	local function joinTests(tests: {Test}): string
		local codes: {string} = {}
		for _, test in tests do
			table.insert(codes, test.code)
		end
		return table.concat(codes, " and ")
	end

	-- Several alternatives as one test that passes when any of them does.
	local function anyTest(alternatives: {{Test}}): Test
		local parts: {string} = {}
		local pure = true
		for _, tests in alternatives do
			table.insert(parts, if #tests == 0 then "true" elseif #tests == 1 then tests[1].code else "(" .. joinTests(tests) .. ")")
			for _, test in tests do
				pure = pure and test.pure
			end
		end
		return { code = "(" .. table.concat(parts, " or ") .. ")", pure = pure }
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
			test("type(" .. path .. ") == \"table\"")
		end
		-- Whether `path` is a field or an item of the matched value, not the value itself.
		local inside = path:find("[.%[]") ~= nil
		if pattern.kind == "number" or pattern.kind == "string" then
			table.insert(tests, { code = path .. " == " .. emit(pattern, env), pure = true, tag = inside })
		elseif pattern.kind == "symbol" then
			local name = pattern.value
			if (name:sub(1, 1) == ":" and #name > 1) or literals[name] then
				table.insert(tests, { code = path .. " == " .. emit(pattern, env), pure = true, tag = inside })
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
					if not nilable then
						table.insert(tests, { code = path .. " ~= nil", pure = true, presence = inside })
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
					-- Parenthesized, because a nested pattern indexes the rest table.
					local value = if token(item, "&as") then path else "({table.unpack(" .. path .. ", " .. position .. ")})"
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
			for i = 2, #pattern.items do
				local alternative: {Test}, names: {CaseBinding} = {}, {}
				casePattern(pattern.items[i], path, env, pin, alternative, names, table.clone(bound))
				if #names > 0 then
					fail(pattern.items[i], "internal error: or alternative binds names")
				end
				table.insert(alternatives, alternative)
			end
			table.insert(tests, anyTest(alternatives))
		else
			fail(pattern, "expected a case pattern")
		end
	end

	-- A list pattern such as (true value) matches several values, unless it is a pin or a guard.
	local function multiPattern(pattern: Node): boolean
		return pattern.kind == "list" and not isForm(pattern, "=") and not isForm(pattern, "where") and not isForm(pattern, "or")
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
		local subject = items[2]
		local binding = if subject.kind == "symbol" then env[subject.value] else nil
		if count == 1 and binding and binding.target ~= "..." then
			binding.used = true
			values[1] = binding.target
		else
			for i = 1, count do
				values[i] = temporary()
			end
			local value = if count > 1 then multiValue(subject, env) else emit(subject, env)
			table.insert(setup, "local " .. table.concat(values, ", ") .. " = " .. (if value == "" then "nil" else value))
		end

		-- A top-level pattern may match several values, or be an or of such patterns.
		local function clauseTests(pattern: Node, tests: {Test}, binds: {CaseBinding}, bound: {[string]: string})
			if isForm(pattern, "or") then
				local alternatives: {{Test}} = {}
				for i = 2, #pattern.items do
					local alternative: {Test} = {}
					clauseTests(pattern.items[i], alternative, {}, table.clone(bound))
					table.insert(alternatives, alternative)
				end
				table.insert(tests, anyTest(alternatives))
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
		type Arm = { tests: {Test}, code: string?, arms: {Arm}? }
		local arms: {Arm} = {}
		local exhaustive = false
		for _, clause in clauses do
			local tests: {Test}, binds: {CaseBinding}, bound: {[string]: string} = {}, {}, {}
			-- Tests run only when the clauses before fail, so they cannot hoist statements.
			unhoisted(function()
				clauseTests(clause.pattern, tests, binds, bound)
				-- Guards see pattern names as the paths they were matched at.
				local guardEnv = table.clone(env)
				for _, entry in binds do
					guardEnv[entry.name.value] = { target = entry.path, mutable = false }
				end
				for _, guard in clause.guards do
					table.insert(tests, { code = emit(guard, guardEnv), pure = false })
				end
				return ""
			end)
			-- Only the names that the body uses become locals, so strict Luau sees none unused.
			local branchEnv = table.clone(env)
			local locals: {{ target: string, binding: Binding, path: string }} = {}
			for _, entry in binds do
				local target = bind(entry.name, branchEnv, false)
				table.insert(locals, { target = target, binding = branchEnv[entry.name.value], path = entry.path })
			end
			local inner = body({clause.body}, 1, branchEnv, tail)
			local prelude: {string} = {}
			for _, entry in locals do
				if entry.binding.used then
					table.insert(prelude, "local " .. entry.target .. " = " .. entry.path)
				end
			end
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
						table.insert(members, { tests = table.move(tests, shared + 1, #tests, 1, {}), code = list[k].code })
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
		-- longer has its fields (#120). Nested, each test refines on its own.
		local function nest(list: {Arm}): {Arm}
			local result: {Arm} = {}
			for _, arm in list do
				local armArms = arm.arms
				local at: number? = nil
				local tagged = false
				if not armArms then
					for i, test in arm.tests do
						if test.presence and tagged then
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
					table.insert(result, {
						tests = table.move(tests, 1, at - 1, 1, {}),
						arms = { { tests = table.move(tests, at, #tests, 1, {}), code = arm.code } },
					})
				else
					table.insert(result, arm)
				end
			end
			return result
		end

		local lines: {string} = table.clone(setup)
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
					if last or covered then
						branch(joinTests(arm.tests), chain(armArms, if last then miss else nil, true))
					elseif tail == true then
						branch(joinTests(arm.tests), chain(armArms, nil, true))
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

		-- Outside tail position an arm cannot return, so when a group may fall through, each
		-- arm becomes its own if, and a flag records that one matched. `final` is true when
		-- nothing is tried after the list.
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
					code = flat(armArms, matched, last)
				else
					code = arm.code or ""
					if not last then
						code = matched .. " = true" .. (if code ~= "" then "\n" .. code else "")
					end
				end
				if #conditions == 0 then
					table.insert(out, code)
				else
					table.insert(out, block("if " .. table.concat(conditions, " and ") .. " then", code))
				end
			end
			return table.concat(out, "\n")
		end

		local grouped = nest(group(arms))
		local code: string
		if tail ~= true and fallsThrough(grouped) then
			local matched = temporary()
			table.insert(lines, "local " .. matched .. " = false")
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
			table.insert(lines, if env[strictResultKey] then 'error("no case matched")' else "return nil")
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
				return fail(target, "cannot set unbound name " .. target.value)
			elseif not binding.mutable then
				return fail(target, "cannot set " .. target.value .. "; declare it with var")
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
			local owner, field_ = if item.kind == "symbol" then item.value:match("^(.+)%.([^.]+)$") else nil, nil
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
			return if multiple then multiValue(items[3], env) else emit(items[3], env)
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
		return withPrelude(saves, statementText(table.concat(codes, ", ") .. " = " .. value))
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
		return withPrelude(lines, if inner then inner(scope) else body(node.items, 3, scope, false))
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
		local iterator = rawExpression(spec.items[count], env)
		local scope = table.clone(env)
		local names: {string}, seen: {[string]: boolean}, prelude: {string} = {}, {}, {}
		for _, entry in entries do
			local target: string
			if entry.name.kind == "vector" or entry.name.kind == "map" then
				target = temporary()
				destructureFields(entry.name, target, scope, false, prelude, seen)
			else
				target = bind(entry.name, scope, false)
				if seen[target] and target ~= "_" then
					fail(entry.name, "duplicate binding " .. entry.name.value)
				end
				seen[target] = true
			end
			table.insert(names, target .. entry.annotation)
		end
		return block("for " .. table.concat(names, ", ") .. " in " .. iterator .. " do",
			loopBody(node, scope, prelude, condition, inner))
	end

	-- A local or global name, which can be read twice instead of saved in a temporary.
	local function plainName(text: string): boolean
		return text:match("^[%a_][%w_]*$") ~= nil and not literals[text]
	end

	-- `code` without the source position markers before it.
	local function unmarked(code: string): string
		while code:sub(1, 1) == "\1" do
			code = code:sub((code:find("\2", 1, true) :: number) + 1)
		end
		return code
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
			local form = node.items[3]
			if isForm(form, "values") or isCall(form) or deepSimple(form) then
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
			formEnv[loopKey] = nil -- as for any statement form in an expression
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
			local initCode = if several then multiValue(init, env) else emit(init, env)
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
	local function maybeThread(node: Node, env: Env, tail: Tail): string
		local items = node.items
		local op = items[1].value
		if #items < 2 then
			fail(node, op .. " expects a starting value")
		elseif #items == 2 then
			return statement(items[2], env, tail)
		end
		local scope = table.clone(env)
		-- A local that cannot change is tested directly; anything else is saved first.
		local start = emit(items[2], env)
		local first, tested = items[2], unmarked(start)
		local lines: {string} = {}
		if items[2].kind ~= "symbol" or not plainName(tested) or not pure(items[2], env, start) then
			first = temporarySymbol(scope, node)
			tested = first.value
			table.insert(lines, "local " .. first.value .. " = " .. start)
		end
		local function step(i: number, value: Node): string
			local call = threadStep(items[i], value, op == "-?>>")
			if i == #items then
				local prelude, code = capture(function()
					return statement(call, scope, tail)
				end)
				return withPrelude(prelude, code)
			end
			local result = temporarySymbol(scope, items[i])
			local prelude, code = capture(function()
				return emit(call, scope)
			end)
			table.insert(prelude, "local " .. result.value .. " = " .. code)
			table.insert(prelude, block("if " .. result.value .. " ~= nil then", step(i + 1, result)))
			return table.concat(prelude, "\n")
		end
		table.insert(lines, block("if " .. tested .. " ~= nil then", step(3, first)))
		if tail == true then
			table.insert(lines, "return nil")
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
			local header = if isField(name) then "function " .. name else "local function " .. name
			return fn(node, env, header, generics, true, false), name
		end
		if not key:match("^[A-Za-z_][A-Za-z_0-9%-?!]*$") then
			fail(declared, "invalid field in " .. id.value)
		end
		local base = symbol(rename(id, owner), env)
		local method = separator == ":"
		local valid = isIdentifier(key)
		for _, segment in base:split(".") do
			valid = valid and isIdentifier(segment)
		end
		if valid then
			return fn(node, env, "function " .. base .. separator .. key, generics, true, method), base .. "." .. key
		end
		-- Luau's function statement takes only identifiers, so `t["my-name"] = function` keeps the
		-- name as written, as (set t.my-name (fn ...)) does. A method gets `self` written out.
		local target = field(base, key)
		return fn(node, env, target .. " = function", generics, true, method, method), target
	end

	-- Compile one form in a block. In tail position the code returns the form's value.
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

	statement = function(node: Node, env: Env, tail: Tail): string
		local function finish(code: string, value: string): string
			if tail == true then
				return code .. "\nreturn " .. value
			elseif type(tail) == "string" and value ~= "nil" then
				return code .. "\n" .. assign(tail, value)
			end
			return code
		end
		local op = if node.kind == "list" and node.items[1] and node.items[1].kind == "symbol" then node.items[1].value else ""
		local declared = if op == "fn" then fnName(node) else nil

		if op == "type-alias" or op == "export-type" then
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
				multiBind(pattern, multiValue(node.items[valueAt], env), env, op == "var", lines)
			else
				destructure(pattern, emit(node.items[valueAt], env), annotation, env, op == "var", lines, {}, false)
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
			if tail ~= false and not multiTail(tail) and #node.items == 3 and deepSimple(node.items[3]) then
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
			return if tail == true then "return nil" else ""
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
		elseif op == "pick-values" then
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
		elseif tail == true and isForm(node, "values") then
			local values = multiValue(node, env)
			return if values == "" then "return" else "return " .. values
		elseif tail == true then
			-- A call in tail position returns all of its results.
			return "return " .. (if isCall(node) then call(node, env) else emit(node, env))
		elseif multiTail(tail) and (isForm(node, "values") or isCall(node)) then
			local values = multiValue(node, env)
			return if values == "" then assign(tail :: string, "nil") else (tail :: string) .. " = " .. values
		elseif tail then
			return deliver(tail, emit(node, env))
		elseif isCall(node) then
			return statementText(call(node, env))
		end
		return "do local __taro_discard = " .. emit(node, env) .. " end"
	end

	-- Luau code that builds the form `node` in a macro body. In a quasiquote, ,x inserts the
	-- value of x, ,@xs inserts each item of the array xs, and name# is a fresh name.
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
				if quasi and #at.value > 1 and at.value:sub(-1) == "#" then
					return "__taro_m_auto(" .. quote(at.value:sub(1, -2)) .. ")"
				end
				return "__taro_m_sym(" .. quote(at.value) .. ", true)"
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

	emit = function(node: Node, env: Env): string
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
		end
		-- A statement form in an expression runs as statements before the expression, leaving
		-- its value in a temporary. Where statements cannot go first, it becomes a wrapper.
		local function hoisted(): string
			-- break and continue still cannot reach an outer loop from an expression.
			local scope = table.clone(env)
			scope[loopKey] = nil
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
			if hoist and not simple(node) then
				return hoisted()
			end
			return ifExpression(node, env)
		elseif op == "fn" then
			if fnName(node) then
				return hoisted()
			end
			return "(" .. fn(node, env, "function", "", false, false) .. ")"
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
			return emit(pickForm(node, true), env)
		elseif op == "values" then
			if #items ~= 2 then
				fail(node, "values with other than one value must be in tail position or bound with (local (a b) ...)")
			end
			return emit(items[2], env)
		elseif op == "local" or op == "var" or op == "type-alias" or op == "export-type" then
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
		local code = strip("local " .. table.concat(Macros.order, ", ") .. " = ...\nreturn " .. emit(fnNode, env))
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
		elseif macros[name] then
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
		addMacro(name.value, loadMacro(node, fnNode, name.value))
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
			addMacro(name, value[name])
		end
	end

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
			compileRaw(source, file, options, state, imported)
			state.importing[file] = nil
			state.modules[file] = imported
		end
		assert(imported)
		return imported
	end

	-- Importing a module again, directly or through another module, adds the same macros.
	local function importMacro(name: string, macro: Macro, at: Node)
		if macros[name] and macros[name] ~= macro then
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

	local function invoke(node: Node, macro: Macro, depth: number): Node
		local name = node.items[1].value
		local previousSite, previousFile, previousExpand = state.site, state.file, state.expand
		state.site, state.file = node, path
		state.expand = function(form: Node): Node
			return expandForm(form, depth + 1)
		end
		local result = table.pack(pcall(macro, table.unpack(node.items, 2)))
		state.site, state.file, state.expand = previousSite, previousFile, previousExpand
		if not result[1] then
			local err: any = result[2]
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
		-- A macro may put strings, numbers and booleans into a form's items, as unquote does;
		-- anything else that is not a form is an error at the call. A form built by hand as a
		-- table may leave out `items` and `value`, and takes the call's position, as forms from
		-- the helpers do. Such a form is copied, not changed, so a macro that returns the same
		-- table again gets the position of each call.
		local toNode = Macros.helpers(state)[3]
		local settled: {[any]: any} = {}
		local function settle(form: any): any
			if settled[form] then
				return settled[form]
			end
			local kind = form.kind
			if not formKinds[kind] then
				fail(node, "macro " .. name .. " returned a form of kind " .. kind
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
				local ok, parsed = pcall(Reader.read, if type(text) == "string" then text else "", path)
				if not ok or #parsed ~= 1 or parsed[1].kind ~= "number" or parsed[1].value ~= text then
					fail(node, "macro " .. name .. " returned a number form whose value is "
						.. (if type(text) == "string" then quote(text) else typeof(text)) .. "; expected a number")
				end
			elseif text == nil then
				text = ""
			elseif type(text) == "number" then
				text = tostring(text)
			elseif type(text) ~= "string" then
				fail(node, "macro " .. name .. " returned a form whose value is " .. typeof(text) .. "; expected a string")
			end
			if form.items ~= nil and type(form.items) ~= "table" then
				fail(node, "macro " .. name .. " returned a form whose items are " .. typeof(form.items) .. "; expected a table")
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
			local copy: {any}? = nil
			for i, item in items do
				local settledItem: any
				if type(item) == "boolean" or type(item) == "number" or type(item) == "string" then
					state.site = node
					settledItem = toNode(item)
					state.site = previousSite
				elseif type(item) ~= "table" or type(item.kind) ~= "string" then
					fail(node, "macro " .. name .. " returned a form containing " .. typeof(item) .. "; expected forms")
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

	-- Expand macro calls at the head of `node` until it is not one.
	local function expandHead(node: Node, depth: number): Node
		local steps = 0
		local macro = macroFor(node)
		while macro do
			steps += 1
			if steps > 1000 or depth > 200 then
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
			return case
		end
		return build(2, steps[1])
	end

	function expandForm(node: Node, depth: number): Node
		node = expandHead(node, depth)
		if isForm(node, "case-try") or isForm(node, "match-try") then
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

	local start = 1
	local native = options and options.native
	if forms[1] and isForm(forms[1], "native") then
		if #forms[1].items ~= 1 then
			fail(forms[1], "(native) takes no arguments")
		end
		native = true
		start = 2
	end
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
	for i = start, #forms do
		local node = expandHead(forms[i], 0)
		if isForm(node, "macro") then
			defineMacro(node)
		elseif isForm(node, "macros") then
			defineMacros(node)
		elseif isForm(node, "import-macros") then
			importMacros(node)
		else
			table.insert(expanded, expandForm(node, 0))
			continue
		end
		if i == #forms and #expanded > 0 then
			table.insert(expanded, rename(node.items[1], "nil"))
		end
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
	local header = if native then "--!strict\n--!native\n" else "--!strict\n"
	local code = body(expanded, 1, top, true)
	if repl then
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
		header ..= "local " .. requiredName(name) .. " = " .. expression .. "\n"
	end
	-- After a require line, a statement that starts with ( keeps its ; so that it is not read as a call.
	return header .. (if #names > 0 then code else opening(code)) .. "\n"
end

-- Compile Taro source to a Luau module and a map from generated positions to source positions.
local function compileWithMap(source: string, filename: string?, options: Options?): (string, SourceMap)
	return strip(compileRaw(source, filename, options))
end

local function compile(source: string, filename: string?, options: Options?): string
	return (strip(compileRaw(source, filename, options)))
end

return { compile = compile, compileWithMap = compileWithMap, locate = locate }
