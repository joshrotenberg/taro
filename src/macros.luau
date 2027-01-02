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
	-- The macros of each module already imported, by file, so importing it again adds the
	-- same macros.
	modules: {[string]: {[string]: any}},
	-- Expands the macros in a form, while a macro call is being expanded.
	expand: ((any) -> Node)?,
}

-- Raised by assert-compile; the compiler reports `message` as written.
export type CompileError = { taro: string }

local function newSession(): Session
	return { gensyms = 0, site = nil, file = "<input>", importing = {}, modules = {} }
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
	["table?"] = "__taro_m_is_table",
	["sequence?"] = "__taro_m_is_sequence",
	["varg?"] = "__taro_m_is_varg",
	["multi-sym?"] = "__taro_m_multi_sym",
	["macroexpand"] = "__taro_m_expand",
	["view"] = "__taro_m_view",
}

-- Helper locals in the order macro chunks receive them through `...`.
local order = {
	"__taro_m_node", "__taro_m_seq", "__taro_m_value", "__taro_m_qq", "__taro_m_auto",
	"__taro_m_sym", "__taro_m_gensym", "__taro_m_list", "__taro_m_is_sym", "__taro_m_is_list",
	"__taro_m_is_vector", "__taro_m_is_map", "__taro_m_assert", "__taro_m_is_table",
	"__taro_m_is_sequence", "__taro_m_is_varg", "__taro_m_multi_sym", "__taro_m_expand", "__taro_m_view",
}

local function isNode(value: any): boolean
	return type(value) == "table" and type(value.kind) == "string" and type(value.items) == "table"
end

-- A form, or a table a macro built as one, which may leave out `items` and hold plain values.
-- The compiler checks and completes such a table when the macro returns it or passes it to
-- macroexpand.
local function isForm(value: any): boolean
	return type(value) == "table" and type(value.kind) == "string"
end

local function viewString(text: string): string
	return '"' .. text:gsub('[%c"\\]', function(ch: string): string
		if ch == "\n" then
			return "\\n"
		elseif ch == "\t" then
			return "\\t"
		elseif ch == '"' or ch == "\\" then
			return "\\" .. ch
		end
		return ("\\%03d"):format(string.byte(ch))
	end) .. '"'
end

-- Source text for a form, or for a value a macro works with: strings are quoted, a table
-- that is not a form is written as a vector when it is a non-empty array and as a table
-- literal otherwise, with keys sorted.
local function view(x: any, seen: {[any]: boolean}?): string
	local visiting: {[any]: boolean} = seen or {}
	if isNode(x) then
		if x.kind == "string" then
			return viewString(x.value)
		elseif x.kind ~= "list" and x.kind ~= "vector" and x.kind ~= "map" then
			return x.value
		end
		local open, close = "(", ")"
		if x.kind == "vector" then
			open, close = "[", "]"
		elseif x.kind == "map" then
			open, close = "{", "}"
		end
		local parts: {string} = {}
		for _, item in x.items do
			table.insert(parts, view(item, visiting))
		end
		return open .. table.concat(parts, " ") .. close
	elseif type(x) == "string" then
		return viewString(x)
	elseif type(x) == "number" then
		-- Infinity and NaN in the spelling the reader accepts.
		return if x ~= x then ".nan" elseif x == math.huge then ".inf" elseif x == -math.huge then "-.inf" else tostring(x)
	elseif type(x) == "boolean" or x == nil then
		return tostring(x)
	elseif type(x) ~= "table" then
		return "#<" .. typeof(x) .. ">"
	elseif visiting[x] then
		return "#<cycle>"
	end
	visiting[x] = true
	local parts: {string} = {}
	local count = 0
	for _ in x do
		count += 1
	end
	if count > 0 and count == #x then
		for _, item in ipairs(x) do
			table.insert(parts, view(item, visiting))
		end
		visiting[x] = nil
		return "[" .. table.concat(parts, " ") .. "]"
	end
	local keys: {any} = {}
	for key in x do
		table.insert(keys, key)
	end
	table.sort(keys, function(a: any, b: any): boolean
		return tostring(a) < tostring(b)
	end)
	for _, key in keys do
		local name = if type(key) == "string" and (key :: string):match("^[%w_?!%-]+$") then ":" .. key else view(key, visiting)
		table.insert(parts, name .. " " .. view(x[key], visiting))
	end
	visiting[x] = nil
	return "{" .. table.concat(parts, " ") .. "}"
end

-- The helpers macro code calls. Symbols a template writes remember `scope`, the macros of
-- the file that defines the macro, so a template can name a macro its file imports.
local function helpers(session: Session, scope: {[string]: any}?): {any}
	local function at(kind: string, value: string, items: {Node}?): any
		local site = session.site
		return {
			kind = kind, value = value, items = items or {},
			line = if site then site.line else 0, column = if site then site.column else 0,
		}
	end

	-- A form from a value a macro produced.
	local function value(v: any): Node
		if isForm(v) then
			return v
		elseif type(v) == "number" then
			if v ~= v then
				return at("number", ".nan")
			elseif v == math.huge or v == -math.huge then
				return at("number", if v > 0 then ".inf" else "-.inf")
			end
			return at("number", tostring(v))
		elseif type(v) == "string" then
			return at("string", v)
		elseif type(v) == "boolean" or v == nil then
			return at("symbol", tostring(v))
		end
		local hint = if type(v) == "table" and (#v > 0 or next(v) == nil) then "; insert the items of an array with ,@, as in [,@xs]" else ""
		return error("expected a form, number, string, boolean or nil, got " .. typeof(v) .. hint, 0)
	end

	local function sym(name: any, quoted: boolean?, touches: boolean?): Node
		if type(name) ~= "string" or name == "" then
			error("sym expects a name", 0)
		end
		local node = at("symbol", name)
		if quoted then
			node.quoted = true
			node.scope = scope
			node.touches = touches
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
			if type(part) ~= "table" or isForm(part) then
				error("unquote-splicing expects an array of forms, got " .. (if isForm(part) then "a form" else typeof(part)), 0)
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
	-- `colon` is ":" for `x#:`, the same name before its type.
	local function auto(base: string, colon: string): any
		local node = at("symbol", base)
		node.auto = colon
		return node
	end

	local function qq(tree: any): Node
		local names: {[string]: string} = {}
		local function walk(node: any)
			if node.auto then
				names[node.value] = names[node.value] or gensym(node.value).value
				node.value = names[node.value] .. node.auto
				node.gensym = true
				node.auto = nil
			end
			-- A form built by hand may have no items, or plain values among them.
			if type(node.items) == "table" then
				for _, child in node.items do
					if type(child) == "table" then
						walk(child)
					end
				end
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

	local function isTable(x: any): boolean
		if isNode(x) then
			return x.kind == "vector" or x.kind == "map"
		end
		return type(x) == "table"
	end

	-- The parts of a symbol such as a.b.c or obj:method, or false.
	local function multiSym(x: any): any
		if not isNode(x) or x.kind ~= "symbol" or x.value:sub(1, 1) == ":" then
			return false
		end
		local text: string = x.value
		if not text:match("^[^.:]+[.:]") or text:match("[.:]$") or text:match("[.:][.:]") then
			return false
		end
		local parts: {string} = {}
		for part in text:gmatch("[^.:]+") do
			table.insert(parts, part)
		end
		return parts
	end

	local function expand(form: any): any
		local expander = session.expand
		if not expander then
			error("macroexpand is only available while a macro call is expanded", 0)
		end
		return if isForm(form) then expander(form) else form
	end

	local byName: {[string]: any} = {
		__taro_m_node = at, __taro_m_seq = seq, __taro_m_value = value, __taro_m_qq = qq, __taro_m_auto = auto,
		__taro_m_sym = sym, __taro_m_gensym = gensym, __taro_m_list = list,
		__taro_m_is_sym = kindTest("symbol"), __taro_m_is_list = kindTest("list"),
		__taro_m_is_vector = kindTest("vector"), __taro_m_is_map = kindTest("map"),
		__taro_m_assert = assertCompile, __taro_m_is_table = isTable,
		__taro_m_is_sequence = kindTest("vector"),
		__taro_m_is_varg = function(x: any): boolean
			return isNode(x) and x.kind == "symbol" and x.value == "..."
		end,
		__taro_m_multi_sym = multiSym, __taro_m_expand = expand,
		__taro_m_view = function(x: any): string
			return view(x)
		end,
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
	view = view,
	userNames = userNames,
	order = order,
}
