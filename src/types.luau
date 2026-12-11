--!strict
local Reader = require("./reader")
type Node = Reader.Node

local reserved: {[string]: boolean} = {}
for word in ("and break do else elseif end false for function if in local nil not or repeat return then true until while"):gmatch("%S+") do
	reserved[word] = true
end

local function identifier(name: string): boolean
	return name:match("^[A-Za-z_][A-Za-z_0-9]*$") ~= nil and not reserved[name]
end

local function typeName(name: string): boolean
	return identifier(name) and name ~= "typeof"
end

-- A type name, or one exported from a required module: geo.Point.
local function typeReference(name: string): boolean
	local module, member = name:match("^([^.]+)%.([^.]+)$")
	if module and member then
		return identifier(module) and typeName(member)
	end
	return typeName(name)
end

-- A type form as Taro writes it, for messages that point at Taro's spelling of a form
-- written as in Luau. Those spellings are translated: one type in braces is an array, a
-- `:` after an indexer or a field name is dropped, and infix `|` and `->` are prefix forms.
local spell: (Node) -> string

-- One item of a record in `spell`, with a Luau field separator folded into the field name.
local function recordPart(item: Node): string
	if item.kind == "list" and item.items[1] and item.items[1].kind == "symbol"
		and item.items[1].value == "unquote" and item.items[2] then
		return recordPart(item.items[2])
	elseif item.kind == "symbol" then
		local name, rest = item.value:match("^:?([A-Za-z_][A-Za-z_0-9%-]*):(.*)$")
		if name and rest ~= nil then
			return if rest == "" then ":" .. name else ":" .. name .. " " .. rest
		end
	end
	return spell(item)
end

spell = function(at: Node): string
	if at.kind == "string" then
		return ("%q"):format(at.value)
	elseif at.kind == "symbol" or at.kind == "number" then
		return at.value
	end
	local items = at.items
	local parts: {string} = {}
	if at.kind == "vector" then
		for _, item in ipairs(items) do
			table.insert(parts, spell(item))
		end
		return "[" .. table.concat(parts, " ") .. "]"
	elseif at.kind == "map" then
		if #items == 1 then
			return "[" .. spell(items[1]) .. "]"
		end
		for _, item in ipairs(items) do
			if item.kind == "symbol" and item.value == ":" then
				continue
			end
			table.insert(parts, recordPart(item))
		end
		return "{" .. table.concat(parts, " ") .. "}"
	end
	local head = items[1]
	if not head then
		return "()"
	elseif head.kind == "symbol" and head.value == "unquote" and items[2] then
		return spell(items[2])
	elseif #items == 3 and items[2].kind == "symbol" and items[2].value == "->" then
		local args: {Node} = if head.kind == "list" or head.kind == "vector" then head.items else {head}
		for _, arg in ipairs(args) do
			table.insert(parts, spell(arg))
		end
		return "(-> [" .. table.concat(parts, " ") .. "] " .. spell(items[3]) .. ")"
	elseif head.kind == "symbol" and items[2] and items[2].kind == "symbol"
		and (items[2].value == "|" or items[2].value == "&") then
		table.insert(parts, spell(head))
		for i = 3, #items do
			if not (items[i].kind == "symbol" and (items[i].value == "|" or items[i].value == "&")) then
				table.insert(parts, spell(items[i]))
			end
		end
		return "(" .. items[2].value .. " " .. table.concat(parts, " ") .. ")"
	elseif head.kind == "symbol" and head.value == "->" and #items == 3
		and (items[2].kind == "vector" or items[2].kind == "list") then
		for _, arg in ipairs(items[2].items) do
			table.insert(parts, spell(arg))
		end
		return "(-> [" .. table.concat(parts, " ") .. "] " .. spell(items[3]) .. ")"
	elseif #items == 1 then
		return spell(head)
	end
	for _, item in ipairs(items) do
		table.insert(parts, spell(item))
	end
	return "(" .. table.concat(parts, " ") .. ")"
end

-- `results` allows a type pack such as (values number string), as in a return type.
local function emit(node: Node, path: string, results: boolean?): string
	local function fail(at: Node, message: string): never
		error(("%s:%d:%d: %s"):format(path, at.line, at.column, message), 0)
	end

	local visit: (Node) -> string

	-- A list of types in which the last may be variadic, written ...T.
	local function pack(items: {Node}, first: number): string
		local parts: {string} = {}
		for i = first, #items do
			local item = items[i]
			if item.kind == "symbol" and item.value:sub(1, 3) == "..." then
				if i ~= #items then
					return fail(item, "only the last type can be variadic")
				end
				local rest = table.clone(item)
				rest.value = item.value:sub(4)
				table.insert(parts, "..." .. visit(rest))
			elseif item.kind == "symbol" and (item.value == "|" or item.value == "&") then
				local form = if item.value == "|" then "a union" else "an intersection"
				local left = if items[i - 1] then spell(items[i - 1]) else "left"
				local right = if items[i + 1] then spell(items[i + 1]) else "right"
				return fail(item, "expected a Luau type name; " .. form
					.. " is written (" .. item.value .. " " .. left .. " " .. right .. ")")
			else
				table.insert(parts, visit(item))
			end
		end
		return table.concat(parts, ", ")
	end

	local function result(at: Node): string
		if at.kind == "list" and at.items[1] and at.items[1].kind == "symbol" and at.items[1].value == "values" then
			return "(" .. pack(at.items, 2) .. ")"
		end
		return visit(at)
	end

	visit = function(at: Node): string
		local items = at.items
		-- A string or keyword is a singleton type, as in {:kind "circle"}.
		if at.kind == "string" then
			return ("%q"):format(at.value)
		elseif at.kind == "symbol" and at.value:match("^:.") then
			return ("%q"):format(at.value:sub(2))
		elseif at.kind == "symbol" then
			local name = at.value
			local optional = name:sub(-1) == "?"
			if optional then
				name = name:sub(1, -2)
			end
			if not typeReference(name) and name ~= "nil" and name ~= "true" and name ~= "false" then
				if name == "|" or name == "&" then
					local form = if name == "|" then "a union" else "an intersection"
					return fail(at, "expected a Luau type name; " .. form
						.. " is written (" .. name .. " left right)")
				elseif name == "->" then
					return fail(at, "expected a Luau type name; a function type is written (-> [arguments] result)")
				elseif name:find("<", 1, true) then
					local generic = (name:gsub(",", " "):gsub(">", ""):gsub("<", " ")):match("^%s*(.-)%s*$") :: string
					return fail(at, "expected a Luau type name; a generic type is written (of " .. generic .. ")")
				end
				return fail(at, "expected a Luau type name")
			end
			return name .. (if optional then "?" else "")
		elseif at.kind == "vector" then
			if #items ~= 1 then
				for i = 2, #items do
					local item = items[i]
					if item.kind == "symbol" and (item.value == "|" or item.value == "&") and items[i + 1] then
						local form = if item.value == "|" then "a union" else "an intersection"
						return fail(at, "array type expects one element type; " .. form
							.. " is written (" .. item.value .. " " .. spell(items[1]) .. " " .. spell(items[i + 1]) .. ")")
					end
				end
				return fail(at, "array type expects one element type")
			end
			return "{" .. visit(items[1]) .. "}"
		elseif at.kind == "map" then
			-- One type in braces is Luau's array spelling, as in {number}; in Taro it is [number].
			if #items == 1 and not (items[1].kind == "symbol" and items[1].value == ":") then
				local only = items[1]
				if only.kind == "symbol" then
					local field, fieldType = only.value:match("^:?([A-Za-z_][A-Za-z_0-9%-]*):(.+)$")
					if field and fieldType then
						return fail(at, "record type expects field/type pairs; a field is written :"
							.. field .. " " .. fieldType)
					end
				end
				return fail(at, "record type expects field/type pairs; an array of "
					.. spell(only) .. " is [" .. spell(only) .. "]")
			end
			-- A standalone `:` is Luau's separator after an indexer or a field name.
			for i, item in ipairs(items) do
				if item.kind == "symbol" and item.value == ":" then
					if i == 2 and items[1].kind == "vector" and items[3] then
						return fail(at, "record type expects field/type pairs; an indexer is written {"
							.. spell(items[1]) .. " " .. spell(items[3]) .. "}")
					end
					return fail(item, "record type expects field/type pairs; a field is written :name type,"
						.. " with no colon after the name")
				end
			end
			if #items % 2 ~= 0 then
				return fail(at, "record type expects field/type pairs")
			end
			local fields: {string}, seen: {[string]: boolean} = {}, {}
			local indexed = false
			for i = 1, #items, 2 do
				local key = items[i]
				-- A one-element vector key declares the indexer, as in {[string] number}.
				if key.kind == "vector" then
					if #key.items ~= 1 or indexed then
						return fail(key, "record type allows one indexer such as [string]")
					end
					indexed = true
					table.insert(fields, "[" .. visit(key.items[1]) .. "]: " .. visit(items[i + 1]))
					continue
				end
				local name = key.value:match("^:([A-Za-z_][A-Za-z_0-9%-]*)$")
				if key.kind ~= "symbol" or not name then
					if key.kind == "symbol" and (key.value == "|" or key.value == "&") and items[i - 1] and items[i + 1] then
						local form = if key.value == "|" then "a union" else "an intersection"
						return fail(key, "expected a record field such as :name; " .. form
							.. " is written (" .. key.value .. " " .. spell(items[i - 1]) .. " " .. spell(items[i + 1]) .. ")")
					elseif key.kind == "symbol" then
						local field = key.value:match("^:?([A-Za-z_][A-Za-z_0-9%-]*):$")
						local tight, tightType = key.value:match("^:?([A-Za-z_][A-Za-z_0-9%-]*):(.+)$")
						if field then
							return fail(key, "expected a record field such as :name; a field is written :"
								.. field .. " " .. spell(items[i + 1]))
						elseif tight and tightType then
							return fail(key, "expected a record field such as :name; a field is written :"
								.. tight .. " " .. tightType)
						end
					end
					return fail(key, "expected a record field such as :name")
				end
				if seen[name] then
					return fail(key, "duplicate record field " .. name)
				end
				seen[name] = true
				local field = if identifier(name) then name else '["' .. name .. '"]'
				table.insert(fields, field .. ": " .. visit(items[i + 1]))
			end
			return "{" .. table.concat(fields, ", ") .. "}"
		end

		local head = items[1]
		-- ((number) -> string) is Luau's function type: the arguments are a list, not a vector.
		if at.kind == "list" and #items == 3 and items[2].kind == "symbol" and items[2].value == "->" then
			local args: {Node} = if head.kind == "list" or head.kind == "vector" then head.items else {head}
			local argParts: {string} = {}
			for _, arg in ipairs(args) do
				table.insert(argParts, spell(arg))
			end
			return fail(at, "expected a type; a function type is written (-> ["
				.. table.concat(argParts, " ") .. "] " .. spell(items[3]) .. ")")
		end
		if at.kind ~= "list" or not head or head.kind ~= "symbol" then
			return fail(at, "expected a type")
		end
		local parts: {string} = {}
		if head.value == "->" then
			if #items ~= 3 or items[2].kind ~= "vector" then
				if #items == 3 and items[2].kind == "list" then
					local argParts: {string} = {}
					for _, arg in ipairs(items[2].items) do
						table.insert(argParts, spell(arg))
					end
					return fail(at, "function type expects (-> [arguments] result); a function type is written (-> ["
						.. table.concat(argParts, " ") .. "] " .. spell(items[3]) .. ")")
				end
				return fail(at, "function type expects (-> [arguments] result)")
			end
			return "((" .. pack(items[2].items, 1) .. ") -> " .. result(items[3]) .. ")"
		elseif head.value == "|" or head.value == "&" then
			if #items < 3 then
				return fail(at, "expected two or more member types")
			end
			for i = 2, #items do
				table.insert(parts, visit(items[i]))
			end
			return "(" .. table.concat(parts, " " .. head.value .. " ") .. ")"
		elseif head.value == "of" and #items >= 3 and items[2].kind == "symbol" and typeReference(items[2].value) then
			for i = 3, #items do
				local item = items[i]
				if item.kind == "symbol" and (item.value == "|" or item.value == "&") then
					local form = if item.value == "|" then "a union" else "an intersection"
					local right = if items[i + 1] then spell(items[i + 1]) else "right"
					return fail(item, "expected a Luau type name; " .. form
						.. " is written (" .. item.value .. " " .. spell(items[i - 1]) .. " " .. right .. ")")
				end
				table.insert(parts, visit(item))
			end
			return items[2].value .. "<" .. table.concat(parts, ", ") .. ">"
		elseif head.value == "values" then
			return fail(at, "a type pack (values ...) is only allowed as a result type")
		end
		-- (number | string) is Luau's union: the operator goes first in Taro.
		if #items >= 3 and items[2].kind == "symbol" and (items[2].value == "|" or items[2].value == "&") then
			local form = if items[2].value == "|" then "a union" else "an intersection"
			local members: {string} = {spell(head)}
			for i = 3, #items do
				if not (items[i].kind == "symbol" and (items[i].value == "|" or items[i].value == "&")) then
					table.insert(members, spell(items[i]))
				end
			end
			return fail(at, "invalid type form " .. head.value .. "; " .. form
				.. " is written (" .. items[2].value .. " " .. table.concat(members, " ") .. ")")
		end
		if #items == 1 and head.value ~= "of" and (typeReference(head.value) or head.value == "nil"
			or head.value == "true" or head.value == "false") then
			return fail(at, "invalid type form " .. head.value .. "; write " .. head.value
				.. " without parentheses, or (-> [" .. head.value .. "] result) for a function type")
		end
		return fail(at, "invalid type form " .. head.value)
	end

	return if results then result(node) else visit(node)
end

return { emit = emit, identifier = identifier, typeName = typeName, spell = spell }
