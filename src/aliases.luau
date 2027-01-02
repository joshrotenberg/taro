--!strict
-- Libraries that a project names with an alias in .luaurc, such as
-- {"aliases": {"radice": "./vendor/radice/src"}}: finding the alias, as Luau does, and laying out
-- copies of the library's modules so that they still find each other in the output of build and
-- in the files that check analyzes.
local Paths = require("./paths")
local Reader = require("./reader")

export type Host = {
	-- The directory that relative paths start from, itself from the root.
	directory: string,
	isFile: (path: string) -> boolean,
	readFile: (path: string) -> string,
	decodeJson: (text: string) -> any,
}
export type Alias = {
	name: string,
	-- The path that the require names, without an extension if it is a file, relative to the
	-- same place as the path of the module that requires it.
	path: string,
	-- The path the alias stands for, from the root.
	base: string,
	-- What follows the alias in the require, or "".
	rest: string,
}
-- A require between two modules, by the paths they were found at.
export type Edge = { from: string, required: string, to: string, alias: Alias? }

-- The aliases of the .luaurc in each directory of an output, by the directory's path there.
export type Configs = {[string]: {[string]: string}}

-- Names that Taro, Lune or Luau give a meaning.
local reserved: {[string]: boolean} = { taro = true, lune = true, self = true }

-- JSON without what .luaurc allows beyond it: // comments and commas before a closing bracket.
local function plainJson(text: string): string
	local parts: {string} = {}
	local at = 1
	while at <= #text do
		local ch = text:sub(at, at)
		if ch == '"' then
			local stop = at + 1
			while stop <= #text and text:sub(stop, stop) ~= '"' do
				stop += if text:sub(stop, stop) == "\\" then 2 else 1
			end
			table.insert(parts, text:sub(at, stop))
			at = stop + 1
		elseif text:sub(at, at + 1) == "//" then
			at = text:find("\n", at, true) or #text + 1
		elseif (ch == "}" or ch == "]") and #parts > 0 then
			-- Drop a comma that only whitespace and comments separate from the bracket.
			local last = #parts
			while last > 1 and not parts[last]:find("%S") do
				last -= 1
			end
			if parts[last] == "," then
				parts[last] = ""
			end
			table.insert(parts, ch)
			at += 1
		else
			table.insert(parts, ch)
			at += 1
		end
	end
	return table.concat(parts)
end

-- Whether a module is a directory's init module. Its relative requires, and its search for a
-- .luaurc, start from the directory that holds that one.
local function isInit(path: string): boolean
	return path:match("^init%.[^/]*$") ~= nil or path:match("/init%.[^/]*$") ~= nil
end

-- A finder of aliases, which reads each .luaurc once.
local function finder(host: Host): (from: string, required: string) -> Alias?
	-- The aliases of the .luaurc in each directory, by name in lower case: Luau ignores case.
	local configs: {[string]: {[string]: string}} = {}
	local function config(directory: string): {[string]: string}
		if configs[directory] then
			return configs[directory]
		end
		local aliases: {[string]: string} = {}
		local file = directory .. "/.luaurc"
		if host.isFile(file) then
			local read, content = pcall(function(): any
				return host.decodeJson(plainJson(Reader.unmarked(host.readFile(file))))
			end)
			if not read then
				error(file .. ": " .. tostring(content):split("\n")[1], 0)
			end
			if type(content) == "table" and type(content.aliases) == "table" then
				for name, path in content.aliases do
					if type(name) == "string" and type(path) == "string" then
						aliases[name:lower()] = path
					end
				end
			end
		end
		configs[directory] = aliases
		return aliases
	end

	return function(from: string, required: string): Alias?
		local name, rest = required:match("^@([^/]+)/?(.*)$")
		if not name or not rest or reserved[name:lower()] then
			return nil
		end
		name = name:lower()
		-- "" is the root, so that a directory and "/" and a name make a path.
		local here = Paths.parent(from)
		local directory = Paths.absolute(here, host.directory):gsub("^/$", "")
		if isInit(from) then
			directory = directory:match("^(.*)/[^/]*$") or directory
		end
		while true do
			local path = config(directory)[name]
			if path then
				local base = Paths.absolute((path:gsub("\\", "/")), directory .. "/")
				-- From the module that requires it, as a relative require gives it, so that a module
				-- has one path however it is required.
				local named = if rest == "" then base else Paths.absolute(rest, base)
				local steps = Paths.relative(named, Paths.absolute(here, host.directory))
				return {
					name = name,
					path = if Paths.isAbsolute(steps) then steps else Paths.normalize(Paths.join(here, steps)),
					base = base,
					rest = if rest == "" then "" else Paths.normalize(rest),
				}
			end
			local above = directory:match("^(.*)/[^/]*$")
			if not above then
				return nil
			end
			directory = above
		end
	end
end

-- The path of a module as a require names it: without its extension, or "/init" and it.
local function stem(path: string): string
	local name = path:gsub("%.%w+$", "")
	return if name == "init" then "." else (name:gsub("/init$", ""))
end

-- The stem that a relative require names, from the module at `from`.
local function relativeStem(from: string, required: string): string
	local directory = Paths.parent(from)
	required = required:gsub("\\", "/")
	if required:sub(1, 6) == "@self/" then
		required = "./" .. required:sub(7)
	elseif isInit(from) then
		directory = Paths.join(directory, "..")
	end
	return Paths.normalize(Paths.join(directory, required))
end

-- Where to copy the modules that aliases reach, given where the program's own modules go
-- (`placed`, from path to path in the output). Adds the copies to `placed`, under
-- .taro/aliases, and gives the aliases that a .luaurc in each directory of the output needs, by
-- directory: "." for most, and others where a name has another meaning there. Raises an error
-- where a copy could not find a module that the original does.
--
-- A library is copied with the directory that holds it, so that init modules, whose relative
-- requires start from there, keep working.
local function place(directory: string, edges: {Edge}, placed: {[string]: string}): Configs
	local function absolute(path: string): string
		return Paths.absolute(path, directory)
	end
	local copied: {[string]: boolean} = {}
	local roots: {string} = {}
	for _, edge in edges do
		if edge.alias and not placed[edge.to] then
			local root = Paths.parent(absolute(edge.alias.base))
			table.insert(roots, if root == "" then "/" else root)
		end
	end
	-- A directory inside another is copied as part of it.
	table.sort(roots)
	local groups: {{root: string, name: string}} = {}
	local names: {[string]: boolean} = {}
	for _, root in roots do
		local inside = false
		for _, group in groups do
			inside = inside or Paths.below(root, group.root) ~= nil
		end
		if not inside then
			local wanted: string = root:match("([^/:]+)$") or "root"
			local name, copy = wanted, 1
			while names[name] do
				copy += 1
				name = wanted .. "-" .. copy
			end
			names[name] = true
			table.insert(groups, { root = root, name = name })
		end
	end
	for _, edge in edges do
		if not placed[edge.to] then
			for _, group in groups do
				local path = Paths.below(absolute(edge.to), group.root)
				if path then
					copied[edge.to] = true
					placed[edge.to] = ".taro/aliases/" .. group.name .. "/" .. path:gsub("%.taro$", ".luau")
				end
			end
			if not placed[edge.to] then
				error(("%s: requires %s, which is outside the library's directory; point the alias at a directory that holds both")
					:format(edge.from, edge.required), 0)
			end
		end
	end

	-- What each alias stands for in each directory with a module that uses it. Modules of one
	-- directory see the same .luaurc files, in the output as in the original.
	local needs: {[string]: {[string]: string}} = {}
	for _, edge in edges do
		local target = stem(placed[edge.to])
		local alias = edge.alias
		if alias then
			local suffix = if alias.rest == "" then "" else "/" .. alias.rest
			-- An alias for the whole output stands for ".".
			local whole = if target == "." then "." else "./" .. target
			local base = whole:sub(1, #whole - #suffix)
			local here = Paths.parent(placed[edge.from])
			if isInit(placed[edge.from]) then
				if here == "." then
					continue -- No .luaurc of the output reaches it; see selfName.
				end
				here = Paths.parent(here)
			end
			needs[here] = needs[here] or {}
			if whole:sub(#whole - #suffix + 1) ~= suffix or (needs[here][alias.name] and needs[here][alias.name] ~= base) then
				error(("%s: requires %s, but the output has no one directory that @%s can stand for")
					:format(edge.from, edge.required, alias.name), 0)
			end
			needs[here][alias.name] = base
		elseif copied[edge.from] and relativeStem(placed[edge.from], edge.required) ~= target then
			error(("%s: requires %s, which the output cannot keep in the same place relative to it")
				:format(edge.from, edge.required), 0)
		end
	end
	local directories: {string} = {}
	for name in needs do
		table.insert(directories, name)
	end
	table.sort(directories)
	-- A name means the same everywhere unless a directory needs another meaning, which then holds
	-- for the directories in it too, until one of them needs another.
	local bases: {[string]: {[string]: string}} = { ["."] = {} }
	for _, here in directories do
		for name, base in needs[here] do
			bases["."][name] = bases["."][name] or base
		end
	end
	for _, here in directories do
		for name, base in needs[here] do
			local at = here
			while not (bases[at] and bases[at][name]) do
				at = Paths.parent(at)
			end
			if bases[at][name] ~= base then
				bases[here] = bases[here] or {}
				bases[here][name] = base
			end
		end
	end
	local configs: Configs = {}
	for here, aliases in bases do
		for name, base in aliases do
			local path = Paths.relative(Paths.absolute(base, "/"), Paths.absolute(here, "/"))
			configs[here] = configs[here] or {}
			-- luau-analyze takes "./" for the directory itself, and not ".".
			configs[here][name] = if path == "." then "./" elseif path:sub(1, 3) == "../" or path == ".." then path else "./" .. path
		end
	end
	return configs
end

-- What the init module at the top of the output writes for a module there: its own search for
-- modules and .luaurc files starts outside the output.
local function selfName(target: string): string
	return "@self/" .. stem(target)
end

-- What a quoted literal of Luau holds, without its quotes.
local function unquoted(text: string): string
	local escapes: {[string]: string} = { a = "\a", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", v = "\v" }
	local parts: {string} = {}
	local at = 1
	while at <= #text do
		local ch = text:sub(at, at)
		if ch ~= "\\" then
			table.insert(parts, ch)
			at += 1
			continue
		end
		local digits = text:match("^%d%d?%d?", at + 1)
		local hex = text:match("^x(%x%x)", at + 1)
		local code = text:match("^u{(%x+)}", at + 1)
		local space = text:match("^z%s*", at + 1)
		if digits then
			table.insert(parts, string.char(math.min(tonumber(digits) :: number, 255)))
			at += 1 + #digits
		elseif hex then
			table.insert(parts, string.char(tonumber(hex, 16) :: number))
			at += 4
		elseif code then
			table.insert(parts, utf8.char(tonumber(code, 16) :: number))
			at += 4 + #code
		elseif space then
			at += 1 + #space
		else
			local after = text:sub(at + 1, at + 1)
			table.insert(parts, escapes[after] or after)
			at += 2
		end
	end
	return table.concat(parts)
end

-- The forms in whose clauses a list such as (require e) can be a pattern that binds both names.
local patternForms: {[string]: boolean} = {
	case = true, match = true, ["case-try"] = true, ["match-try"] = true, catch = true, where = true, ["or"] = true,
}

-- Whether Taro source uses the name require for more than calls: as a local, a parameter, a loop
-- variable or a pattern, after which a call of it may be no require. Read from the source, not the
-- Luau: a binding writes the name somewhere other than at the head of a call. Any other use of the
-- name counts too, so that a module is reported on only where every require is a call.
local function bindsRequire(source: string, filename: string): boolean
	local function used(node: any, pattern: boolean): boolean
		if node.kind == "symbol" then
			-- A parameter with a type is read with its colon.
			return node.value == "require" or node.value == "require:"
		end
		local items = node.items
		local first = 1
		local head: string? = if node.kind == "list" and items[1] and items[1].kind == "symbol" then items[1].value else nil
		if head == "require" then
			local argument = items[2]
			if #items ~= 2 or (pattern and argument.kind == "symbol" and argument.value:sub(1, 1) ~= ":") then
				return true
			end
			first = 2
		elseif (head == "pcall" or head == "xpcall") and items[2] and items[2].kind == "symbol"
			and items[2].value == "require" then
			first = 3
		end
		for at = first, #items do
			local binds = node.kind ~= "list" or patternForms[head or ""] == true
				or ((head == "local" or head == "var") and at == 2)
			if used(items[at], binds) then
				return true
			end
		end
		return false
	end
	for _, form in Reader.read(source, filename) do
		if used(form, false) then
			return true
		end
	end
	return false
end

export type Require = { name: string, first: number, last: number }

-- The module names that Luau code requires, as literals: require("x"), with either quote,
-- spaces, or no parentheses, but not in comments and strings. `first` and `last` are the
-- positions of the literal, quotes included.
local function requires(code: string): {Require}
	local found: {Require} = {}
	-- The end of the long string or comment that opens at `at`, or nil if none does.
	local function longEnd(at: number): number?
		local level = code:match("^%[(=*)%[", at)
		if not level then
			return nil
		end
		local _, stop = code:find("]" .. level .. "]", at, true)
		return stop or #code
	end
	local function quotedEnd(at: number): number
		local quote = code:sub(at, at)
		local stop = at + 1
		while stop <= #code and code:sub(stop, stop) ~= quote do
			stop += if code:sub(stop, stop) == "\\" then 2 else 1
		end
		return stop
	end
	local at = 1
	-- The first character of the last token before `at`, outside comments, with .. as a space.
	local before = ""
	while at <= #code do
		local start = code:find("%S", at)
		if not start then
			break
		end
		at = start
		local ch = code:sub(at, at)
		if code:sub(at, at + 1) == "--" then
			at = (longEnd(at + 2) or code:find("\n", at, true) or #code) + 1
			continue
		elseif ch == '"' or ch == "'" or ch == "`" then
			at = quotedEnd(at) + 1
		elseif ch == "[" then
			at = (longEnd(at) or at) + 1
		elseif ch:match("[%w_]") then
			local word = code:match("^[%w_]+", at) :: string
			at += #word
			if word == "require" and before ~= "." and before ~= ":" then
				-- The whole argument, as opposed to ("a" .. b).
				local opening = code:match("^%s*%(%s*", at)
				local first = at + #(opening or code:match("^%s*", at) :: string)
				local quote = code:sub(first, first)
				if quote == '"' or quote == "'" then
					local last = quotedEnd(first)
					if last <= #code and (not opening or code:match("^%s*%)", last + 1)) then
						table.insert(found, { name = unquoted(code:sub(first + 1, last - 1)), first = first, last = last })
					end
				end
			end
		elseif ch == "." then
			local dots = code:match("^%.+", at) :: string
			at += #dots
			ch = if #dots == 1 then "." else " "
		else
			at += 1
		end
		before = ch
	end
	return found
end

return { finder = finder, place = place, requires = requires, bindsRequire = bindsRequire, selfName = selfName, isInit = isInit, relativeStem = relativeStem }
