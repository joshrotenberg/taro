--!strict
local Reader = require("./reader")
local Types = require("./types")
type Node = Reader.Node
type Env = {[string]: string}
export type Options = { native: boolean? }

local infix: {[string]: string} = {
	["+"] = "+", ["-"] = "-", ["*"] = "*", ["/"] = "/", ["//"] = "//",
	["%"] = "%", ["^"] = "^", [".."] = "..", ["="] = "==", ["~="] = "~=",
	["<"] = "<", ["<="] = "<=", [">"] = ">", [">="] = ">=",
	["and"] = "and", ["or"] = "or",
}
local binaryOnly: {[string]: boolean} = { ["="] = true, ["~="] = true, ["<"] = true, ["<="] = true, [">"] = true, [">="] = true, ["^"] = true }
local literals: {[string]: boolean} = { ["nil"] = true, ["true"] = true, ["false"] = true }
local special: {[string]: boolean} = {
	["if"] = true, fn = true, ["do"] = true, let = true, ["local"] = true,
	["not"] = true, ["type-alias"] = true, native = true,
}
local isIdentifier = Types.identifier

local escapes: {[string]: string} = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }

local function quote(value: string): string
	local escaped = value:gsub('[%c"\\]', function(ch)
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

local function indent(text: string): string
	return "\t" .. text:gsub("\n", "\n\t")
end

-- Luau allows a name or a parenthesized expression before a call or an index.
local function prefixExpression(text: string): string
	if text:match("^[A-Za-z_(]") and not literals[text] then
		return text
	end
	return "(" .. text .. ")"
end

local function compile(source: string, filename: string?, options: Options?): string
	local path = filename or "<input>"
	local forms = Reader.read(source, path)
	local emit: (Node, Env) -> string
	local body: ({Node}, number, Env) -> string

	local function fail(node: Node, message: string): never
		error(("%s:%d:%d: %s"):format(path, node.line, node.column, message), 0)
	end

	local function bind(node: Node, env: Env): string
		local name = node.value
		if node.kind ~= "symbol" or literals[name] or not name:match("^[A-Za-z_][A-Za-z_0-9?!%-]*$") then
			fail(node, "expected a binding name")
		end
		if special[name] or infix[name] then
			fail(node, "cannot bind reserved form " .. name)
		end
		-- Reserve this namespace for encoded identifiers and discarded values.
		local target = name
		if not isIdentifier(name) or name:sub(1, 7) == "__taro_" then
			target = "__taro_" .. name:gsub(".", function(ch)
				return ("%02x"):format(string.byte(ch))
			end)
		end
		env[name] = target
		return target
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
			return env[name]
		end
		local first, rest = name:match("^([^.]+)(.*)$")
		if not first or not rest or not (env[first] or (isIdentifier(first) and first:sub(1, 7) ~= "__taro_")) then
			return fail(node, "invalid or unbound symbol " .. name)
		end
		local result = env[first] or first
		while rest ~= "" do
			local field, tail = rest:match("^%.([A-Za-z_][A-Za-z_0-9%-]*)(.*)$")
			if not field or not tail then
				return fail(node, "invalid field in " .. name)
			end
			result ..= if isIdentifier(field) then "." .. field else "[" .. quote(field) .. "]"
			rest = tail
		end
		return result
	end

	-- A trailing colon consumes the next form as a type, including compound types.
	local function typedBinding(items: {Node}, index: number): (Node, string, number)
		local name = items[index]
		if name.kind ~= "symbol" or name.value:sub(-1) ~= ":" then
			return name, "", index + 1
		end
		if not items[index + 1] then
			fail(name, "expected a type after ':'")
		end
		name = table.clone(name)
		name.value = name.value:sub(1, -2)
		return name, ": " .. Types.emit(items[index + 1], path), index + 2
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
		local stripped = table.clone(node)
		stripped.value = base
		return stripped, "<" .. table.concat(names, ", ") .. ">"
	end

	local function fnName(node: Node): Node?
		local candidate = node.items[if token(node.items[2], "@native") then 3 else 2]
		return if candidate and candidate.kind == "symbol" then candidate else nil
	end

	local function fn(node: Node, env: Env, name: string?, generics: string): string
		local items = node.items
		local native = token(items[2], "@native")
		local index = if native then 3 else 2
		if name then
			index += 1
		end
		local params = items[index]
		if not params or params.kind ~= "vector" then
			fail(node, "fn expects a parameter vector")
		end
		local scope = table.clone(env)
		local names: {string}, seen: {[string]: boolean} = {}, {}
		local i = 1
		while i <= #params.items do
			local param, annotation, nextIndex = typedBinding(params.items, i)
			local target = bind(param, scope)
			if seen[target] then
				fail(param, "duplicate parameter " .. param.value)
			end
			seen[target] = true
			table.insert(names, target .. annotation)
			i = nextIndex
		end
		local start = index + 1
		local resultType = ""
		if token(items[start], "->") then
			if not items[start + 1] then
				fail(items[start], "expected a return type after '->'")
			end
			resultType = ": " .. Types.emit(items[start + 1], path)
			start += 2
		end
		local prefix = if native then "@native " else ""
		return prefix .. (if name then "local function " .. name else "function") .. generics
			.. "(" .. table.concat(names, ", ") .. ")" .. resultType .. "\n" .. indent(body(items, start, scope)) .. "\nend"
	end

	local function operation(node: Node, env: Env, op: string): string
		local items = node.items
		local n = #items - 1
		if n == 1 and (op == "-" or op == "not" or op == "#") then
			return "(" .. op .. " " .. emit(items[2], env) .. ")"
		end
		if op == "not" or op == "#" or n < 2 or (binaryOnly[op] and n ~= 2) then
			fail(node, "wrong number of operands for " .. op)
		end
		local parts: {string} = {}
		for i = 2, #items do
			table.insert(parts, emit(items[i], env))
		end
		return "(" .. table.concat(parts, " " .. infix[op] .. " ") .. ")"
	end

	local function threadStep(step: Node, input: Node): Node
		local head = if step.kind == "list" then step.items[1] else step
		if not head then
			return fail(step, "empty threading step")
		end
		local call: {Node} = {head, input}
		if step.kind == "list" then
			for i = 2, #step.items do
				table.insert(call, step.items[i])
			end
		end
		return { kind = "list", items = call, value = "", line = step.line, column = step.column }
	end

	local function scopedBody(node: Node, env: Env): string
		local scope = table.clone(env)
		if isForm(node, "do") then
			return body(node.items, 2, scope)
		end

		local bindings = node.items[2]
		if not bindings or bindings.kind ~= "vector" then
			return fail(node, "let expects a vector of name/value pairs")
		end
		local lines: {string} = {}
		local i = 1
		while i <= #bindings.items do
			local id, annotation, valueAt = typedBinding(bindings.items, i)
			if not bindings.items[valueAt] then
				return fail(node, "let expects a value for each binding")
			end
			local value = emit(bindings.items[valueAt], scope)
			local name = bind(id, scope)
			table.insert(lines, "local " .. name .. annotation .. " = " .. value)
			i = valueAt + 1
		end
		table.insert(lines, body(node.items, 3, scope))
		return table.concat(lines, "\n")
	end

	emit = function(node: Node, env: Env): string
		local items = node.items
		if node.kind == "number" then
			return if node.value:sub(1, 1) == "-" then "(" .. node.value .. ")" else node.value
		elseif node.kind == "string" then
			return quote(node.value)
		elseif node.kind == "symbol" then
			return symbol(node, env)
		elseif node.kind == "vector" or node.kind == "map" then
			local fields: {string} = {}
			if node.kind == "map" then
				if #items % 2 ~= 0 then
					fail(node, "map expects key/value pairs")
				end
				for i = 1, #items, 2 do
					table.insert(fields, "[" .. emit(items[i], env) .. "] = " .. emit(items[i + 1], env))
				end
			else
				for _, item in items do
					table.insert(fields, emit(item, env))
				end
			end
			return "{" .. table.concat(fields, ", ") .. "}"
		end

		local head = items[1]
		if not head then
			fail(node, "empty call")
		end
		local op = if head.kind == "symbol" then head.value else ""
		if op == "if" then
			if #items ~= 3 and #items ~= 4 then
				fail(node, "if expects a condition, a then value and an optional else value")
			end
			return "(if " .. emit(items[2], env) .. " then " .. emit(items[3], env)
				.. " else " .. (if items[4] then emit(items[4], env) else "nil") .. ")"
		elseif op == "fn" then
			if fnName(node) then
				local definitions: {Node} = {node}
				local declaration = body(definitions, 1, table.clone(env))
				return "(function()\n" .. indent(declaration) .. "\nend)()"
			end
			return "(" .. fn(node, env, nil, "") .. ")"
		elseif op == "::" then
			if #items ~= 3 then
				fail(node, ":: expects a value and a type")
			end
			return "(" .. emit(items[2], env) .. " :: " .. Types.emit(items[3], path) .. ")"
		elseif op == "do" or op == "let" then
			return "(function()\n" .. indent(scopedBody(node, env)) .. "\nend)()"
		elseif op == "." then
			if #items < 3 then
				fail(node, ". expects a table and at least one key")
			end
			local result = prefixExpression(emit(items[2], env))
			for i = 3, #items do
				result ..= "[" .. emit(items[i], env) .. "]"
			end
			return result
		elseif op == "local" or op == "type-alias" then
			fail(node, op .. " requires a body position")
		elseif op == "native" then
			fail(node, "(native) must be the first form in the file")
		elseif op == "->" then
			if #items < 2 then
				fail(node, "-> expects a starting value")
			end
			local value: Node = items[2]
			for i = 3, #items do
				value = threadStep(items[i], value)
			end
			return emit(value, env)
		elseif infix[op] or op == "not" or op == "#" then
			return operation(node, env, op)
		end
		local args: {string} = {}
		for i = 2, #items do
			table.insert(args, emit(items[i], env))
		end
		local callee = prefixExpression(emit(head, env))
		-- Parenthesize calls so a final argument or table element stays single-valued.
		return "(" .. callee .. "(" .. table.concat(args, ", ") .. "))"
	end

	body = function(items: {Node}, start: number, env: Env): string
		local lines: {string} = {}
		for i = start, #items do
			local node = items[i]
			local declared = if isForm(node, "fn") then fnName(node) else nil
			if isForm(node, "type-alias") then
				if #node.items ~= 3 or node.items[2].kind ~= "symbol" then
					fail(node, "type-alias expects a name and a type")
				end
				local name, generics = declarationName(node.items[2])
				if not Types.typeName(name.value) then
					fail(name, "invalid type alias name")
				end
				table.insert(lines, "type " .. name.value .. generics .. " = " .. Types.emit(node.items[3], path))
				if i == #items then
					table.insert(lines, "return nil")
				end
			elseif isForm(node, "local") then
				if #node.items < 3 then
					fail(node, "local expects a name and a value")
				end
				local id, annotation, valueAt = typedBinding(node.items, 2)
				if valueAt ~= #node.items then
					fail(node, "local expects exactly one value")
				end
				local value = emit(node.items[valueAt], env)
				local name = bind(id, env)
				table.insert(lines, "local " .. name .. annotation .. " = " .. value)
				if i == #items then
					table.insert(lines, "return nil")
				end
			elseif declared then
				local id, generics = declarationName(declared)
				local name = bind(id, env)
				table.insert(lines, fn(node, env, name, generics))
				if i == #items then
					table.insert(lines, "return " .. name)
				end
			elseif i == #items and (isForm(node, "let") or isForm(node, "do")) then
				-- Keep tail bindings in the same function for type refinements and native codegen.
				table.insert(lines, scopedBody(node, env))
			elseif i == #items then
				table.insert(lines, "return " .. emit(node, env))
			else
				table.insert(lines, "do local __taro_discard = " .. emit(node, env) .. " end")
			end
		end
		return if #lines > 0 then table.concat(lines, "\n") else "return nil"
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
	local header = if native then "--!strict\n--!native\n" else "--!strict\n"
	return header .. body(forms, start, {}) .. "\n"
end

return { compile = compile }
