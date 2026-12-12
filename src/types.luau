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
				return fail(at, "expected a Luau type name")
			end
			return name .. (if optional then "?" else "")
		elseif at.kind == "vector" then
			if #items ~= 1 then
				return fail(at, "array type expects one element type")
			end
			return "{" .. visit(items[1]) .. "}"
		elseif at.kind == "map" then
			for _, item in items do
				if item.kind == "symbol" and item.value == "?" then
					return fail(item, "? must follow a type name directly, as in string?; write an optional array, record or type form as (| T nil)")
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
				table.insert(parts, visit(items[i]))
			end
			return items[2].value .. "<" .. table.concat(parts, ", ") .. ">"
		elseif head.value == "values" then
			return fail(at, "a type pack (values ...) is only allowed as a result type")
		end
		return fail(at, "invalid type form " .. head.value)
	end

	return if results then result(node) else visit(node)
end

return { emit = emit, identifier = identifier, typeName = typeName }
