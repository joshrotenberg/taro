--!strict

type Kind = "list" | "vector" | "map" | "string" | "symbol" | "number"
-- `quoted` marks a symbol written in a macro template; `gensym` marks a unique name from gensym;
-- `hash` marks an argument of a hash function, $1 to $9.
export type Node = {
	kind: Kind, value: string, items: {Node}, line: number, column: number,
	quoted: boolean?, gensym: boolean?, hash: boolean?,
	-- The macros visible where a macro template wrote this symbol.
	scope: {[string]: any}?,
}

local openKind: {[string]: Kind} = { ["("] = "list", ["["] = "vector", ["{"] = "map" }
local closer: {[string]: string} = { list = ")", vector = "]", map = "}" }
local escapes: {[string]: string} = {
	['"'] = '"', ["'"] = "'", ["\\"] = "\\", ["\n"] = "\n",
	a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v",
}
-- Characters that wrap the next form: 'x is (quote x), `x is (quasiquote x), and so on.
-- `#` wraps a form as (hashfn form) only when one follows it; alone it is the length operator.
local prefixes: {[string]: string} = {
	["'"] = "quote", ["`"] = "quasiquote", [","] = "unquote", ["#"] = "hashfn",
}
local empty: {Node} = {}
table.freeze(empty)

local function read(source: string, filename: string): {Node}
	source = source:gsub("\r\n", "\n"):gsub("\r", "\n")
	local root: Node = { kind = "list", items = {}, value = "", line = 1, column = 1 }
	local stack: {Node} = { root }
	-- Lists opened by a prefix character, closed after their one form.
	local wrappers: {[Node]: string} = {}
	local offset, line, column = 1, 1, 1

	local function fail(atLine: number, atColumn: number, message: string): never
		error(("%s:%d:%d: %s"):format(filename, atLine, atColumn, message), 0)
	end

	local function take()
		local ch = source:sub(offset, offset)
		offset += 1
		if ch == "\n" then
			line, column = line + 1, 1
		else
			column += 1
		end
		return ch
	end

	local function peek(): string
		return source:sub(offset, offset)
	end

	-- A `#!` first line lets a script run directly, as with `#!/usr/bin/env -S taro run`.
	if source:sub(1, 2) == "#!" then
		while offset <= #source and peek() ~= "\n" do
			take()
		end
	end

	-- Decode the escape after a backslash, as Luau does, but reject unknown escapes.
	local function escape(atLine: number, atColumn: number): string
		local function invalid(): never
			return fail(atLine, atColumn, "invalid string escape")
		end
		local ch = take()
		if escapes[ch] then
			return escapes[ch]
		elseif ch == "x" then
			local digits = source:sub(offset, offset + 1)
			if not digits:match("^%x%x$") then
				invalid()
			end
			take()
			take()
			return string.char(tonumber(digits, 16) :: number)
		elseif ch:match("^%d$") then
			local digits: string = ch
			while #digits < 3 and peek():match("^%d$") do
				digits ..= take()
			end
			local code = tonumber(digits) :: number
			if code > 255 then
				invalid()
			end
			return string.char(code)
		elseif ch == "u" then
			if take() ~= "{" then
				invalid()
			end
			local digits = ""
			while peek():match("^%x$") do
				digits ..= take()
			end
			if digits == "" or take() ~= "}" then
				invalid()
			end
			local code = tonumber(digits, 16) :: number
			if code > 0x10FFFF then
				invalid()
			end
			return utf8.char(code)
		elseif ch == "z" then
			while peek():match("^%s$") do
				take()
			end
			return ""
		end
		return invalid()
	end

	-- After a complete form, close the prefix wrappers waiting for it.
	local function settle()
		local top = stack[#stack]
		while wrappers[top] and #top.items == 2 do
			table.remove(stack)
			top = stack[#stack]
		end
	end

	while offset <= #source do
		local start, startLine, startColumn = offset, line, column
		local ch = take()
		local parent = stack[#stack]
		if ch:match("%s") then
			continue
		elseif ch == ";" then
			while offset <= #source and source:sub(offset, offset) ~= "\n" do
				take()
			end
		elseif prefixes[ch] and not (ch == "#" and peek():match("^[%s%)%]};]?$")) then
			local name = prefixes[ch]
			if ch == "," and peek() == "@" then
				take()
				name = "unquote-splicing"
			end
			local head: Node = { kind = "symbol", items = empty, value = name, line = startLine, column = startColumn }
			local node: Node = { kind = "list", items = { head }, value = "", line = startLine, column = startColumn }
			table.insert(parent.items, node)
			table.insert(stack, node)
			wrappers[node] = source:sub(start, offset - 1)
		elseif openKind[ch] then
			local node: Node = { kind = openKind[ch], items = {}, value = "", line = startLine, column = startColumn }
			table.insert(parent.items, node)
			table.insert(stack, node)
		elseif ch == ")" or ch == "]" or ch == "}" then
			if wrappers[parent] then
				fail(startLine, startColumn, "expected a form after " .. wrappers[parent])
			elseif parent == root then
				fail(startLine, startColumn, "unexpected " .. ch)
			elseif closer[parent.kind] ~= ch then
				fail(startLine, startColumn, "unexpected " .. ch
					.. (if closer[parent.kind] then ", expected " .. closer[parent.kind] else ""))
			end
			table.remove(stack)
			settle()
		elseif ch == '"' then
			local chars: {string} = {}
			while offset <= #source and source:sub(offset, offset) ~= '"' do
				ch = take()
				if ch == "\\" then
					ch = escape(line, column - 1)
				end
				table.insert(chars, ch)
			end
			if offset > #source then
				fail(startLine, startColumn, "unterminated string")
			end
			take()
			-- "a"b is most likely a typo, so a name, number or string cannot follow directly.
			if offset <= #source and not peek():match("^[%s%(%)%[%]{};'`,]") then
				fail(line, column, "expected whitespace or a closing bracket after a string")
			end
			local node: Node = {
				kind = "string", items = empty, value = table.concat(chars), line = startLine, column = startColumn,
			}
			table.insert(parent.items, node)
			settle()
		else
			-- Inside the angle brackets of a generic name, such as map<T,U>, a comma separates
			-- the parameters instead of starting an unquote.
			local angles = 0
			while offset <= #source do
				local char = peek()
				if char:match("[%s%(%)%[%]{};\"'`]") or (char == "," and angles == 0) then
					break
				elseif char == "<" then
					angles += 1
				elseif char == ">" and angles > 0 then
					angles -= 1
				end
				take()
			end
			local value = source:sub(start, offset - 1)
			-- [string]? reads as a vector and a separate ?, so it is not an optional type.
			local before = if start > 1 then source:sub(start - 1, start - 1) else ""
			if value == "?" and (before == "]" or before == "}" or before == ")") then
				fail(startLine, startColumn, "unexpected ? after " .. before
					.. "; write an optional array, record or type form as (| T nil)")
			end
			local kind: Kind = "symbol"
			if value == ".inf" or value == "-.inf" or value == ".nan" or value == "-.nan" then
				-- Fennel's names for infinity and NaN.
				kind = "number"
			elseif value:match("^[+-]?%.?%d") then
				-- Luau allows `_` between digits; check the digits without it and keep the text.
				local digits = value:gsub("^[+-]", ""):gsub("_", "")
				local mantissa = digits:gsub("[eE][+-]?%d+$", "")
				local valid = digits:match("^0[xX]%x+$") or digits:match("^0[bB][01]+$")
					or (not digits:match("^0[xXbB]") and (mantissa:match("^%d+%.?%d*$") or mantissa:match("^%.%d+$")))
				if not valid then
					fail(startLine, startColumn, "invalid number " .. value)
				end
				value = value:gsub("^%+", "")
				kind = "number"
			end
			table.insert(parent.items, { kind = kind, items = empty, value = value, line = startLine, column = startColumn })
			settle()
		end
	end
	local top = stack[#stack]
	if wrappers[top] then
		fail(top.line, top.column, "expected a form after " .. wrappers[top])
	elseif top ~= root then
		fail(top.line, top.column, "unclosed " .. top.kind .. ", expected " .. closer[top.kind])
	end
	return root.items
end

return { read = read }
