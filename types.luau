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

local function emit(node: Node, path: string): string
	local function fail(at: Node, message: string): never
		error(("%s:%d:%d: %s"):format(path, at.line, at.column, message), 0)
	end

	local function visit(at: Node): string
		local items = at.items
		if at.kind == "symbol" then
			local name = at.value
			local optional = name:sub(-1) == "?"
			if optional then
				name = name:sub(1, -2)
			end
			if not typeName(name) and name ~= "nil" and name ~= "true" and name ~= "false" then
				return fail(at, "expected a Luau type name")
			end
			return name .. (if optional then "?" else "")
		elseif at.kind == "vector" then
			if #items ~= 1 then
				return fail(at, "array type expects one element type")
			end
			return "{" .. visit(items[1]) .. "}"
		elseif at.kind == "map" then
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
		if at.kind ~= "list" or not head or head.kind ~= "symbol" then
			return fail(at, "expected a type")
		end
		local parts: {string} = {}
		if head.value == "->" then
			if #items ~= 3 or items[2].kind ~= "vector" then
				return fail(at, "function type expects (-> [arguments] result)")
			end
			for _, arg in items[2].items do
				table.insert(parts, visit(arg))
			end
			return "((" .. table.concat(parts, ", ") .. ") -> " .. visit(items[3]) .. ")"
		elseif head.value == "|" or head.value == "&" then
			if #items < 3 then
				return fail(at, "expected two or more member types")
			end
			for i = 2, #items do
				table.insert(parts, visit(items[i]))
			end
			return "(" .. table.concat(parts, " " .. head.value .. " ") .. ")"
		elseif head.value == "of" and #items >= 3 and items[2].kind == "symbol" and typeName(items[2].value) then
			for i = 3, #items do
				table.insert(parts, visit(items[i]))
			end
			return items[2].value .. "<" .. table.concat(parts, ", ") .. ">"
		end
		return fail(at, "invalid type form " .. head.value)
	end

	return visit(node)
end

return { emit = emit, identifier = identifier, typeName = typeName }
