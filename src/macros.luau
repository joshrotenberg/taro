--!strict
-- Compile-time support for macros: the forms macro code builds and the helpers it calls.
local Reader = require("./reader")
type Node = Reader.Node

-- State shared by one compile and the macro modules it imports.
export type Session = {
	gensyms: number,
	-- The macro call being expanded, whose position new forms take, and its file.
	site: Node?,
	file: string,
	importing: {[string]: boolean},
}

-- Raised by assert-compile; the compiler reports `message` as written.
export type CompileError = { taro: string }

local function newSession(): Session
	return { gensyms = 0, site = nil, file = "<input>", importing = {} }
end

-- Names available in macro bodies, and the Luau locals that hold their helpers.
local userNames: {[string]: string} = {
	["sym"] = "__taro_m_sym",
	["gensym"] = "__taro_m_gensym",
	["list"] = "__taro_m_list",
	["sym?"] = "__taro_m_is_sym",
	["list?"] = "__taro_m_is_list",
	["vector?"] = "__taro_m_is_vector",
	["map?"] = "__taro_m_is_map",
	["assert-compile"] = "__taro_m_assert",
}

-- Helper locals in the order macro chunks receive them through `...`.
local order = {
	"__taro_m_node", "__taro_m_seq", "__taro_m_value", "__taro_m_qq", "__taro_m_auto",
	"__taro_m_sym", "__taro_m_gensym", "__taro_m_list", "__taro_m_is_sym", "__taro_m_is_list",
	"__taro_m_is_vector", "__taro_m_is_map", "__taro_m_assert",
}

local function helpers(session: Session): {any}
	local function at(kind: string, value: string, items: {Node}?): any
		local site = session.site
		return {
			kind = kind, value = value, items = items or {},
			line = if site then site.line else 0, column = if site then site.column else 0,
		}
	end

	local function isNode(value: any): boolean
		return type(value) == "table" and type(value.kind) == "string" and type(value.items) == "table"
	end

	-- A form from a value a macro produced.
	local function value(v: any): Node
		if isNode(v) then
			return v
		elseif type(v) == "number" then
			if v ~= v or v == math.huge or v == -math.huge then
				error("cannot turn " .. tostring(v) .. " into a number literal", 0)
			end
			return at("number", tostring(v))
		elseif type(v) == "string" then
			return at("string", v)
		elseif type(v) == "boolean" or v == nil then
			return at("symbol", tostring(v))
		end
		return error("expected a form, number, string, boolean or nil, got " .. typeof(v), 0)
	end

	local function sym(name: any, quoted: boolean?): Node
		if type(name) ~= "string" or name == "" then
			error("sym expects a name", 0)
		end
		local node = at("symbol", name)
		if quoted then
			node.quoted = true
		end
		return node
	end

	local function gensym(base: any): Node
		session.gensyms += 1
		local suffix = if type(base) == "string" then string.gsub(base :: string, "[^%w_]", "_") else ""
		local node = at("symbol", "__taro_g" .. session.gensyms .. (if suffix ~= "" then "_" .. suffix else ""))
		node.gensym = true
		return node
	end

	-- A list, vector or table from arrays of items: `,@xs` contributes xs and `x` contributes {x}.
	local function seq(kind: string, ...: any): Node
		local items: {Node} = {}
		for i = 1, select("#", ...) do
			local part = select(i, ...)
			if type(part) ~= "table" or isNode(part) then
				error("unquote-splicing expects an array of forms, got " .. (if isNode(part) then "a form" else typeof(part)), 0)
			end
			for _, item in part do
				table.insert(items, value(item))
			end
		end
		return at(kind, "", items)
	end

	local function list(...: any): Node
		local items: {Node} = {}
		for i = 1, select("#", ...) do
			table.insert(items, value((select(i, ...))))
		end
		return at("list", "", items)
	end

	-- `x#` in a template: one fresh name per evaluation of the template, resolved by `qq`.
	local function auto(base: string): any
		local node = at("symbol", base)
		node.auto = true
		return node
	end

	local function qq(tree: any): Node
		local names: {[string]: string} = {}
		local function walk(node: any)
			if node.auto then
				names[node.value] = names[node.value] or gensym(node.value).value
				node.value = names[node.value]
				node.gensym = true
				node.auto = nil
			end
			for _, child in node.items do
				walk(child)
			end
		end
		walk(tree)
		return tree
	end

	local function kindTest(kind: string): (any) -> boolean
		return function(x: any): boolean
			return isNode(x) and x.kind == kind
		end
	end

	local function assertCompile(condition: any, message: any, form: any): any
		if not condition then
			local where: any = if isNode(form) then form else session.site
			local text = tostring(message or "assertion failed")
			if where then
				text = ("%s:%d:%d: %s"):format(session.file, where.line, where.column, text)
			end
			local raised: CompileError = { taro = text }
			error(raised, 0)
		end
		return condition
	end

	local byName: {[string]: any} = {
		__taro_m_node = at, __taro_m_seq = seq, __taro_m_value = value, __taro_m_qq = qq, __taro_m_auto = auto,
		__taro_m_sym = sym, __taro_m_gensym = gensym, __taro_m_list = list,
		__taro_m_is_sym = kindTest("symbol"), __taro_m_is_list = kindTest("list"),
		__taro_m_is_vector = kindTest("vector"), __taro_m_is_map = kindTest("map"),
		__taro_m_assert = assertCompile,
	}
	local values: {any} = {}
	for i, name in order do
		values[i] = byName[name]
	end
	return values
end

return {
	newSession = newSession,
	helpers = helpers,
	userNames = userNames,
	order = order,
}
