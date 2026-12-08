--!strict

type Kind = "list" | "vector" | "map" | "string" | "symbol" | "number"
export type Node = { kind: Kind, value: string, items: {Node}, line: number, column: number }

local openKind: {[string]: Kind} = { ["("] = "list", ["["] = "vector", ["{"] = "map" }
local closer: {[string]: string} = { list = ")", vector = "]", map = "}" }
local escapes: {[string]: string} = { ['"'] = '"', ["\\"] = "\\", n = "\n", r = "\r", t = "\t" }
local empty: {Node} = {}
table.freeze(empty)

local function read(source: string, filename: string): {Node}
	source = source:gsub("\r\n", "\n"):gsub("\r", "\n")
	local root: Node = { kind = "list", items = {}, value = "", line = 1, column = 1 }
	local stack: {Node} = { root }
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
		elseif openKind[ch] then
			local node: Node = { kind = openKind[ch], items = {}, value = "", line = startLine, column = startColumn }
			table.insert(parent.items, node)
			table.insert(stack, node)
		elseif ch == ")" or ch == "]" or ch == "}" then
			if parent == root then
				fail(startLine, startColumn, "unexpected " .. ch)
			elseif closer[parent.kind] ~= ch then
				fail(startLine, startColumn, "unexpected " .. ch
					.. (if closer[parent.kind] then ", expected " .. closer[parent.kind] else ""))
			end
			table.remove(stack)
		elseif ch == '"' then
			local chars: {string} = {}
			while offset <= #source and source:sub(offset, offset) ~= '"' do
				ch = take()
				if ch == "\\" then
					local slashLine, slashColumn = line, column - 1
					ch = escapes[take()]
					if not ch then
						fail(slashLine, slashColumn, "invalid string escape")
					end
				end
				table.insert(chars, ch)
			end
			if offset > #source then
				fail(startLine, startColumn, "unterminated string")
			end
			take()
			local node: Node = {
				kind = "string", items = empty, value = table.concat(chars), line = startLine, column = startColumn,
			}
			table.insert(parent.items, node)
		else
			while offset <= #source and not source:sub(offset, offset):match('[%s%(%)%[%]{};"]') do
				take()
			end
			local value = source:sub(start, offset - 1)
			local kind: Kind = "symbol"
			if value:match("^[+-]?%.?%d") then
				local mantissa = value:gsub("[eE][+-]?%d+$", "")
				if not (mantissa:match("^[+-]?%d+%.?%d*$") or mantissa:match("^[+-]?%.%d+$")) then
					fail(startLine, startColumn, "invalid number " .. value)
				end
				value = value:gsub("^%+", "")
				kind = "number"
			end
			table.insert(parent.items, { kind = kind, items = empty, value = value, line = startLine, column = startColumn })
		end
	end
	local top = stack[#stack]
	if top ~= root then
		fail(top.line, top.column, "unclosed " .. top.kind .. ", expected " .. closer[top.kind])
	end
	return root.items
end

return { read = read }
