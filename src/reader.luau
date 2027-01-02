--!strict

type Kind = "list" | "vector" | "map" | "string" | "symbol" | "number"
-- `quoted` marks a symbol written in a macro template; `gensym` marks a unique name from gensym;
-- `hash` marks an argument of a hash function, $1 to $9; `attempt` marks a case made by case-try.
-- `touches` marks a keyword right after a `]`, as in {[string]:number}, where a type is meant.
export type Node = {
	kind: Kind, value: string, items: {Node}, line: number, column: number,
	quoted: boolean?, gensym: boolean?, hash: boolean?, attempt: boolean?, touches: boolean?,
	-- The macros visible where a macro template wrote this symbol.
	scope: {[string]: any}?,
	-- Set on the (pick-values 1 x) that the compiler writes for (values x (values)).
	asOperand: boolean?,
	-- Set where an error was reported and nothing can be compiled: the names that the code in its
	-- place has, any of which it may define, and whether each may be a macro's.
	hole: {[string]: boolean}?,
}
-- Takes each error, for a caller that wants all of them.
export type Report = (line: number, column: number, message: string) -> ()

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
-- Symbols that stand for a value.
local literals: {[string]: boolean} = { ["nil"] = true, ["true"] = true, ["false"] = true }
local empty: {Node} = {}
table.freeze(empty)

-- The forms that define a name. At the start of a line, one of these is at the top level.
local definitions: {[string]: boolean} = {}
for name in ("fn local var macro macros import-macros type-alias export-type type-fn export-type-fn deftest defschema"):gmatch("%S+") do
	definitions[name] = true
end

-- Add to `names` what the symbol `text` may define: x for x:, f for f<T>, t for t.name.
local function define(text: string, names: {[string]: boolean}, macro: boolean?)
	text = text:gsub("^[:?]", ""):gsub(":$", "")
	for _, name in { text, text:match("^[^.:<]+") or text } do
		names[name] = names[name] or macro == true
	end
end

-- Without the byte order mark that some editors write at the start of a file. Only one, and only
-- there: anywhere else its bytes are part of the source.
local function unmarked(source: string): string
	return if source:sub(1, 3) == "\239\187\191" then source:sub(4) else source
end

-- With `report`, goes on after an error: a form whose brackets do not match becomes a hole, and the
-- next form that starts in column 1 is read as usual.
local function read(source: string, filename: string, report: Report?): {Node}
	source = unmarked(source):gsub("\r\n", "\n"):gsub("\r", "\n")
	local root: Node = { kind = "list", items = {}, value = "", line = 1, column = 1 }
	local stack: {Node} = { root }
	-- Lists opened by a prefix character, closed after their one form.
	local wrappers: {[Node]: string} = {}
	local offset, line, column = 1, 1, 1

	local function fail(atLine: number, atColumn: number, message: string)
		if report then
			report(atLine, atColumn, message)
		else
			error(("%s:%d:%d: %s"):format(filename, atLine, atColumn, message), 0)
		end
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
		local function invalid(): string
			fail(atLine, atColumn, "invalid string escape")
			return ""
		end
		local ch = take()
		if escapes[ch] then
			return escapes[ch]
		elseif ch == "x" then
			local digits = source:sub(offset, offset + 1)
			if not digits:match("^%x%x$") then
				return invalid()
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
				return invalid()
			end
			return string.char(code)
		elseif ch == "u" then
			if peek() ~= "{" then
				return invalid()
			end
			take()
			local digits = ""
			while peek():match("^%x$") do
				digits ..= take()
			end
			if digits == "" or peek() ~= "}" then
				return invalid()
			end
			take()
			local code = tonumber(digits, 16) :: number
			if code > 0x10FFFF then
				return invalid()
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

	-- Every symbol so far, and where: what the code in a hole may define.
	local symbols: {{ name: string, offset: number }} = {}
	local function namesIn(from: number, to: number): {[string]: boolean}
		local names: {[string]: boolean} = {}
		-- (macro name ...) defines one macro, and (macros {:name ...}) one for each key.
		local before, keyed = "", false
		for _, symbol in symbols do
			if symbol.offset >= from and symbol.offset < to then
				define(symbol.name, names, before == "macro" or (keyed and symbol.name:sub(1, 1) == ":"))
				before = symbol.name
				keyed = keyed or before == "macros"
			end
		end
		return names
	end
	-- Where each top-level form starts and ends.
	type Extent = { offset: number, startsLine: boolean, line: number, column: number }
	local extents: {Extent} = {}
	-- Whether a token before the current one is on its line.
	local lineOfLast = 0
	-- Whether the top-level form being read has a line that is indented.
	local indented = false
	-- The first place in the form being read where a top-level form seems to start: the form is
	-- then most likely not closed before it.
	type Checkpoint = { offset: number, line: number, column: number, stack: {Node} }
	local checkpoint: Checkpoint? = nil
	-- The hole that takes the text up to the next form in column 1, after an error in brackets.
	local skipping: number? = nil
	-- Brackets to leave out, as the [1] of xs[1].
	local discarded: {[Node]: boolean} = {}
	local discard = false
	-- Whether a string with a missing quote was reported.
	local misquoted = false

	local function unclosed(at: Node)
		if wrappers[at] then
			fail(at.line, at.column, "expected a form after " .. wrappers[at])
		else
			fail(at.line, at.column, "unclosed " .. at.kind .. ", expected " .. closer[at.kind])
		end
	end

	-- Replace the top-level forms from `index` on by a hole that also takes the text that follows.
	local function damage(index: number)
		local first = root.items[index]
		for i = #root.items, index, -1 do
			root.items[i] = nil
		end
		skipping = if first then extents[index].offset else offset
		root.items[index] = {
			kind = "symbol", value = "nil", items = empty, hole = {},
			line = if first then first.line else line, column = if first then first.column else column,
		}
		stack, checkpoint, discard = { root }, nil, false
	end
	local function endSkipping()
		local from = skipping
		if from then
			root.items[#root.items].hole = namesIn(from, offset)
			skipping = nil
		end
	end

	-- The index of the top-level form being read, or of the next one.
	local function current(): number
		return if #stack > 1 then #root.items else #root.items + 1
	end

	-- After an error in brackets or in the quotes of a string, where the form being read is not
	-- closed before a form that starts in column 1: report that, and go on from there.
	local function reopen(): boolean
		local at = checkpoint
		if not at then
			return false
		end
		unclosed(at.stack[#at.stack])
		damage(current())
		offset, line, column = at.offset, at.line, at.column
		endSkipping()
		return true
	end

	-- The form that a closing bracket too many is for: the index of the last one that starts in
	-- column 1, where a form after it starts an indented line or it is a lone name, whose opening bracket
	-- is missing, and otherwise of the last one.
	local function strayFrom(): number
		for i = #root.items, 1, -1 do
			if extents[i].startsLine and root.items[i].column == 1 then
				for j = i + 1, #root.items do
					if extents[j].startsLine or root.items[i].kind == "symbol" then
						return i
					end
				end
				break
			end
		end
		return #root.items
	end

	local function stray(ch: string, atLine: number, atColumn: number)
		local index = strayFrom()
		local form, extent = root.items[index], extents[index]
		local message = "unexpected " .. ch
		if form and not form.hole and form.kind == "symbol" then
			if definitions[form.value] then
				message ..= ("; %s at %d:%d has no ( before it"):format(form.value, form.line, form.column)
			end
		elseif form and not form.hole then
			local head, name = form.items[1], form.items[2]
			local shown = if form.kind ~= "list" or not head or head.kind ~= "symbol" then "the form"
				elseif name and name.kind == "symbol" then ("(%s %s ...)"):format(head.value, name.value)
				else ("(%s%s)"):format(head.value, if name then " ..." else "")
			message ..= ("; %s at %d:%d already ended at %d:%d"):format(shown, form.line, form.column, extent.line, extent.column)
		end
		fail(atLine, atColumn, message)
		-- The form most likely has the mistake: it ended too early, or an opening bracket is missing. That
		-- can also be in a form before it on the line.
		while index > 1 and not extents[index].startsLine do
			index -= 1
		end
		damage(math.max(index, 1))
	end

	while offset <= #source or (#stack > 1 and reopen()) do
		local start, startLine, startColumn = offset, line, column
		local ch = take()
		if ch:match("%s") then
			continue
		elseif ch == ";" then
			while offset <= #source and source:sub(offset, offset) ~= "\n" do
				take()
			end
			continue
		end
		local startsLine = lineOfLast ~= startLine
		lineOfLast = startLine
		if startColumn == 1 and startsLine and (openKind[ch] or prefixes[ch]) then
			if skipping then
				offset, line, column = start, startLine, startColumn
				endSkipping()
				take()
			elseif #stack > 1 and not checkpoint
				and (indented or definitions[source:match("^%(([%a%-]+)", start) or ""]) then
				checkpoint = { offset = start, line = startLine, column = startColumn, stack = table.clone(stack) }
			end
		end
		if #stack == 1 then
			if not skipping and ch ~= ")" and ch ~= "]" and ch ~= "}" then
				extents[#root.items + 1] = { offset = start, startsLine = startsLine, line = startLine, column = startColumn }
			end
			checkpoint, indented = nil, false
		elseif startsLine and startColumn > 1 then
			indented = true
		end
		local parent = stack[#stack]
		if skipping and (openKind[ch] or ch == ")" or ch == "]" or ch == "}" or prefixes[ch]) then
			continue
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
			if discard then
				discarded[node] = true
			else
				table.insert(parent.items, node)
			end
			discard = false
			table.insert(stack, node)
		elseif ch == ")" or ch == "]" or ch == "}" then
			if wrappers[parent] then
				fail(startLine, startColumn, "expected a form after " .. wrappers[parent])
				while wrappers[stack[#stack]] do
					stack[#stack].hole = {}
					table.remove(stack)
				end
				parent = stack[#stack]
			end
			if parent == root then
				stray(ch, startLine, startColumn)
				continue
			elseif closer[parent.kind] ~= ch then
				if not reopen() then
					fail(startLine, startColumn, "unexpected " .. ch .. ", expected " .. closer[parent.kind])
					damage(current())
				end
				continue
			end
			table.remove(stack)
			if discarded[parent] then
				-- xs[i][j] and string[]? have more to leave out.
				discard = peek() == "["
				if peek() == "?" then
					take()
				end
			else
				settle()
			end
			if #stack == 1 then
				local extent = extents[#root.items]
				extent.line, extent.column = startLine, startColumn
			end
		elseif ch == '"' then
			local chars: {string} = {}
			while offset <= #source and source:sub(offset, offset) ~= '"' do
				ch = take()
				if ch == "\\" then
					ch = escape(line, column - 1)
				end
				table.insert(chars, ch)
			end
			local ended = offset <= #source
			if ended then
				take()
			end
			lineOfLast = line
			-- "a"b is most likely a typo, so a name, number or string cannot follow directly.
			if not ended or (offset <= #source and not peek():match("^[%s%(%)%[%]{};'`,]")) then
				-- A quote is missing, so what is in quotes and what is not is unclear from here on. Where
				-- the string holds the start of a form, go on from that.
				local inside = source:find("\n[%(%[{]", start)
				if inside and inside >= offset then
					inside = source:find("\n[%(%[{]", offset)
				end
				if misquoted or skipping then
					if not skipping then
						damage(current())
					end
				elseif reopen() then
					misquoted = true
					continue
				else
					if not ended or (inside and inside < offset) then
						fail(startLine, startColumn, "unterminated string")
					else
						fail(line, column, "expected whitespace or a closing bracket after a string")
					end
					damage(current())
				end
				misquoted = true
				local to = (inside or #source) + 1
				local from = if #stack > 1 then extents[#root.items].offset else start
				for word in source:sub(from, to - 1):gmatch("[^%s%(%)%[%]{};\"'`,]+") do
					table.insert(symbols, { name = word, offset = start })
				end
				local _, lines = source:sub(1, to - 1):gsub("\n", "")
				offset, line, column, lineOfLast = to, lines + 1, 1, lines
				continue
			elseif skipping then
				continue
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
			if report then
				table.insert(symbols, { name = value, offset = start })
			end
			if skipping then
				continue
			end
			-- [string]? reads as a vector and a separate ?, so it is not an optional type.
			local before = if start > 1 then source:sub(start - 1, start - 1) else ""
			if value == "?" and (before == "]" or before == "}" or before == ")") then
				fail(startLine, startColumn, "unexpected ? after " .. before
					.. "; write an optional array, record or type form as (| T nil)")
				continue
			end
			local hole: {[string]: boolean}? = nil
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
					hole = {}
				end
				value = value:gsub("^%+", "")
				kind = "number"
			end
			if kind == "symbol" then
				-- Luau's xs[1], number[] and #xs would read as other forms. A name that ends in ":"
				-- is one of the forms in xs:[number].
				if peek() == "[" and value:match("^%??[%a_$\128-\255]") and value:sub(-1) ~= ":" then
					local inner = source:match("^%[%s*([^%s%(%)%[%]{};\"'`,]*)%s*%]", offset)
					fail(startLine, startColumn, "unexpected [ after " .. value .. "; write "
						.. (if inner == "" then "[" .. value .. "] for the type of an array"
							else "(. " .. value .. " " .. (inner or "key") .. ") for an item")
						.. ", or put a space before [")
					hole, discard = {}, true
				elseif wrappers[parent] == "#" and value:match("^[%a_\128-\255]") and not literals[value] then
					fail(parent.line, parent.column, "#" .. value .. " is a function that gives " .. value
						.. "; write (# " .. value .. ") for the length, or (fn [] " .. value .. ") for the function")
					hole = {}
				end
			end
			table.insert(parent.items, {
				kind = kind, items = empty, value = value, line = startLine, column = startColumn, hole = hole,
				touches = if before == "]" and value:match("^:.") then true else nil,
			})
			settle()
		end
	end
	endSkipping()
	if #stack > 1 then
		unclosed(stack[#stack])
		damage(current())
		endSkipping()
	end
	return root.items
end

return { read = read, define = define, unmarked = unmarked }
