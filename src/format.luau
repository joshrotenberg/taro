--!strict
-- Formats Taro source. Line breaks are kept as written, except before a closing bracket;
-- otherwise the formatter only changes whitespace within and at the start of lines:
--   * each line is indented by the forms open at its start;
--   * tokens on a line are separated by one space, with none just inside brackets or
--     after a quote prefix or `#`;
--   * closing brackets at the start of a line move to the end of the line before;
--   * runs of blank lines become one, and the file ends with one newline.
-- Strings and comments are kept verbatim, apart from trailing whitespace after a comment.
local Reader = require("./reader")

type TokenKind = "open" | "close" | "prefix" | "string" | "comment" | "atom"
type Token = { kind: TokenKind, text: string, newlines: number }

-- Forms whose body is indented two spaces from the opening bracket, whatever follows
-- the head on its line. Other lists, including `if` and `do`, align their items with the
-- first argument when it is on the head's line. `deftest` and `testing` are the macros of
-- the @taro/test library, and `task` the macro of @taro/task.
local bodyForms: {[string]: boolean} = {}
for name in ([[fn macro local var set tset let when while for each icollect collect fcollect
	accumulate faccumulate case match case-try match-try catch doto comment type-alias export-type
	deftest testing task]]):gmatch("%S+") do
	bodyForms[name] = true
end

local delimiter = "[%s%(%)%[%]{};\"'`,]"

-- Splits source into tokens. Each token records how many newlines precede it.
local function tokenize(source: string): {Token}
	local tokens: {Token} = {}
	local offset = 1
	local newlines = 0
	local function add(kind: TokenKind, text: string)
		table.insert(tokens, { kind = kind, text = text, newlines = newlines })
		newlines = 0
	end
	while offset <= #source do
		local ch = source:sub(offset, offset)
		if ch == "\n" then
			newlines += 1
			offset += 1
		elseif ch:match("%s") then
			offset += 1
		elseif ch == ";" then
			local stop = source:find("\n", offset, true) or #source + 1
			add("comment", (source:sub(offset, stop - 1):gsub("%s+$", "")))
			offset = stop
		elseif ch == "(" or ch == "[" or ch == "{" then
			add("open", ch)
			offset += 1
		elseif ch == ")" or ch == "]" or ch == "}" then
			add("close", ch)
			offset += 1
		elseif ch == "," and source:sub(offset + 1, offset + 1) == "@" then
			add("prefix", ",@")
			offset += 2
		elseif ch == "'" or ch == "`" or ch == ","
			or ch == "#" and not source:sub(offset + 1, offset + 1):match("^[%s%)%]};]?$") then
			add("prefix", ch)
			offset += 1
		elseif ch == '"' then
			local stop = offset + 1
			while stop <= #source and source:sub(stop, stop) ~= '"' do
				stop += if source:sub(stop, stop) == "\\" then 2 else 1
			end
			add("string", source:sub(offset, stop))
			offset = stop + 1
		else
			local stop = offset
			-- As in the reader, a comma inside the angle brackets of map<T,U> is part of the name.
			local angles = 0
			while stop <= #source do
				local char = source:sub(stop, stop)
				if char:match(delimiter) and not (char == "," and angles > 0) then
					break
				elseif char == "<" then
					angles += 1
				elseif char == ">" and angles > 0 then
					angles -= 1
				end
				stop += 1
			end
			add("atom", source:sub(offset, stop - 1))
			offset = stop
		end
	end
	return tokens
end

-- An open bracket: its output column, the line it is on, and what follows it there.
type Frame = {
	bracket: string, column: number, line: number, items: number,
	head: string?, argument: number?,
}

local function format(source: string, filename: string): string
	source = source:gsub("\r\n", "\n"):gsub("\r", "\n")
	-- Reject what the compiler cannot read, so formatting never changes its meaning.
	Reader.read(source, filename)
	-- A `#!` first line stays as written, above the formatted forms.
	local shebang = source:match("^#![^\n]*")
	if shebang then
		local rest = source:sub(#shebang + 2)
		return shebang .. "\n" .. (if rest:match("^%s*$") then "" else format(rest, filename))
	end

	local lines: {string} = {}
	local current: {string} = {}
	local column = 0
	local stack: {Frame} = {}
	local previous: Token? = nil

	local function indent(): number
		local frame = stack[#stack]
		if not frame then
			return 0
		elseif frame.bracket ~= "(" or frame.items == 0 then
			return frame.column + 1
		elseif frame.head and bodyForms[frame.head] then
			return frame.column + 2
		elseif frame.argument then
			return frame.argument
		elseif frame.head then
			return frame.column + 2
		end
		return frame.column + 1
	end

	local function newline(blank: boolean)
		table.insert(lines, table.concat(current))
		if blank then
			table.insert(lines, "")
		end
		current = {}
		local width = indent()
		if width > 0 then
			table.insert(current, string.rep(" ", width))
		end
		column = width
	end

	-- Count a token toward the innermost open bracket.
	local function item(token: Token, at: number)
		local frame = stack[#stack]
		if not frame then
			return
		end
		frame.items += 1
		if frame.items == 1 and #lines + 1 == frame.line and token.kind == "atom" then
			frame.head = token.text
		elseif frame.items == 2 and #lines + 1 == frame.line then
			frame.argument = at
		end
	end

	for _, token in tokenize(source) do
		local prior = previous
		if prior == nil then
			-- The first token starts the first line.
		elseif token.newlines > 0 and not (token.kind == "close" and prior.kind ~= "comment") then
			newline(token.newlines > 1)
		elseif not (prior.kind == "open" or prior.kind == "prefix" or token.kind == "close") then
			table.insert(current, " ")
			column += 1
		end

		local at = column
		if token.kind == "close" then
			table.remove(stack)
		elseif token.kind ~= "comment" and (prior == nil or prior.kind ~= "prefix") then
			-- A prefixed form counts once, at its prefix.
			item(token, at)
		end
		table.insert(current, token.text)
		local last = token.text:match("\n([^\n]*)$")
		column = if last then #last else column + #token.text
		if token.kind == "open" then
			table.insert(stack, { bracket = token.text, column = at, line = #lines + 1, items = 0 })
		end
		previous = token
	end
	if previous then
		table.insert(lines, table.concat(current))
	end
	while lines[#lines] == "" do
		table.remove(lines)
	end
	return if #lines == 0 then "" else table.concat(lines, "\n") .. "\n"
end

return { format = format }
