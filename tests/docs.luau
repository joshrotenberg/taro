-- Checks the examples in the documentation against the compiler:
--   * every ```taro or ```clojure block compiles, one that starts `; tasks.taro` with the
--     names that a tasks.taro file has;
--   * a ```luau block that follows one, with only prose between, appears in its output;
--   * in a table whose header reads "Taro ... | ... Luau", each row's Taro compiles, as a
--     program or as a type, and its output contains the row's Luau. In expected Luau,
--     " ... " stands for any text. One Taro example can list several Luau examples.
-- A line `<!-- doctest: forms -->` before a table puts `forms` before each of its rows, and
-- before a ```taro or ```clojure block puts them before the block, for the names it uses.
local fs = require("@lune/fs")
local process = require("@lune/process")
local taro = require("../src/taro")

local files = { "docs/reference.md", "docs/fennel.md", "README.md", "AGENTS.md" }
local failures: {string} = {}
local checked = 0

-- Examples can import macros from the libraries in lib/, as `@taro/<name>`.
local function readModule(required: string): (string, string)
	local name = required:match("^@taro/(.+)$")
	if not name then
		error("examples can only import macros from @taro/ libraries, got " .. required, 0)
	end
	return fs.readFile("lib/" .. name .. ".taro"), required
end

-- Examples run under Lune, as cli.luau runs them, so Lune's libraries need no require.
local luneLibraries: {[string]: taro.Required} = {}
for _, name in { "fs", "process", "net", "serde", "stdio", "regex", "datetime" } do
	luneLibraries[name] = "@lune/" .. name
end
-- A block whose first line is `; tasks.taro` compiles as cli.luau compiles a tasks.taro file.
local taskRequires: {[string]: taro.Required} = table.clone(luneLibraries)
taskRequires["task-root"] = { module = "@taro/task", field = "task-root" }
for _, name in { "sh", "sh!", "parse-args" } do
	taskRequires[name] = { module = "@taro/script", field = name }
end

-- `context` comes from a `<!-- doctest: forms -->` line and goes before the source.
local function compile(source: string, context: string?): (boolean, string)
	local tasks = source:match("^; tasks%.taro\n") ~= nil
	local ok, result = pcall(taro.compile, (context or "") .. source, "doc.taro", {
		readModule = readModule,
		requires = if tasks then taskRequires else luneLibraries,
		macros = if tasks then { "@taro/task" } else nil,
	})
	return ok, tostring(result)
end

-- Lines without surrounding whitespace, so indentation does not matter.
local function normalize(code: string): string
	local lines: {string} = {}
	for _, line in code:split("\n") do
		local trimmed = line:match("^%s*(.-)%s*$") :: string
		if trimmed ~= "" then
			table.insert(lines, trimmed)
		end
	end
	return table.concat(lines, "\n")
end

-- Whether `output` contains `expected`, where " ... " in `expected` stands for any text.
local function contains(output: string, expected: string): boolean
	local text = normalize(output)
	local position = 1
	for _, piece in normalize(expected):split(" ... ") do
		local first, last = text:find(piece, position, true)
		if not first or not last then
			return false
		end
		position = last + 1
	end
	return true
end

local function fail(where: string, message: string)
	table.insert(failures, where .. ": " .. message)
end

-- Table cells, split on | outside of `\|` escapes.
local function cells(line: string): {string}
	local parts: {string} = {}
	local current = ""
	local i = 1
	while i <= #line do
		local ch = line:sub(i, i)
		if ch == "\\" and line:sub(i + 1, i + 1) == "|" then
			current ..= "\\|"
			i += 2
			continue
		elseif ch == "|" then
			table.insert(parts, current)
			current = ""
		else
			current ..= ch
		end
		i += 1
	end
	table.insert(parts, current)
	-- Drop the empty cells outside the leading and trailing pipes.
	table.remove(parts, 1)
	table.remove(parts)
	return parts
end

-- The code spans in a cell, with `\|` unescaped. A span opened by n backticks closes at n.
local function spans(cell: string): {string}
	local found: {string} = {}
	local i = 1
	while i <= #cell do
		local ticks = cell:match("^`+", i)
		if ticks then
			local close = cell:find(ticks, i + #ticks, true)
			if not close then
				break
			end
			local code = cell:sub(i + #ticks, close - 1):gsub("\\|", "|")
			table.insert(found, (code:match("^ ?(.-) ?$") :: string))
			i = close + #ticks
		else
			i += 1
		end
	end
	return found
end

-- Whether `taro` compiles, as a program or as a type, to output containing `expected`.
local function checkRow(where: string, context: string, source: string, expected: string?)
	checked += 1
	local attempts = { context .. source, context .. "(local doc: " .. source .. " nil)" }
	local errors: {string} = {}
	for _, attempt in attempts do
		local ok, output = compile(attempt)
		if ok and (not expected or contains(output, expected)) then
			return
		end
		table.insert(errors, if ok then "output:\n" .. output else output)
	end
	local wanted = if expected then " to contain `" .. expected .. "`" else " to compile"
	fail(where, "expected `" .. source .. "`" .. wanted .. "\n  " .. table.concat(errors, "\n  "):gsub("\n", "\n  "))
end

local function checkTable(file: string, startLine: number, rows: {{string}}, context: string)
	for index, row in rows do
		local where = ("%s:%d"):format(file, startLine + index + 1)
		local taroSpans = spans(row[1] or "")
		local luauSpans = spans(row[2] or "")
		if #taroSpans == 0 then
			continue
		elseif #luauSpans == 0 then
			for _, source in taroSpans do
				checkRow(where, context, source, nil)
			end
		elseif #luauSpans == #taroSpans then
			for i, source in taroSpans do
				checkRow(where, context, source, luauSpans[i])
			end
		elseif #luauSpans == 1 then
			for _, source in taroSpans do
				checkRow(where, context, source, luauSpans[1])
			end
		elseif #taroSpans == 1 then
			for _, expected in luauSpans do
				checkRow(where, context, taroSpans[1], expected)
			end
		else
			fail(where, ("cannot pair %d Taro examples with %d Luau examples"):format(#taroSpans, #luauSpans))
		end
	end
end

for _, file in files do
	local lines = fs.readFile(file):split("\n")
	local context = ""
	-- The last Taro block, and whether anything but prose has come since.
	local lastTaro: {line: number, output: string?}? = nil
	local i = 1
	while i <= #lines do
		local line = lines[i]
		local fence = line:match("^```(%w*)%s*$")
		if fence then
			local start = i
			local body: {string} = {}
			i += 1
			while i <= #lines and not lines[i]:match("^```%s*$") do
				table.insert(body, lines[i])
				i += 1
			end
			local code = table.concat(body, "\n")
			local where = ("%s:%d"):format(file, start)
			if fence == "taro" or fence == "clojure" then
				checked += 1
				local ok, output = compile(code, context)
				context = ""
				if not ok then
					fail(where, "example does not compile: " .. output)
				end
				lastTaro = { line = start, output = if ok then output else nil }
			elseif fence == "luau" and lastTaro then
				checked += 1
				if lastTaro.output and not contains(lastTaro.output, code) then
					fail(where, ("output of the example at line %d does not contain this block; it is:\n%s")
						:format(lastTaro.line, lastTaro.output))
				end
				lastTaro = nil
			else
				lastTaro = nil
			end
		elseif line:match("^<!%-%- doctest: .* %-%->$") then
			context = (line:match("^<!%-%- doctest: (.*) %-%->$") :: string) .. "\n"
		elseif line:match("^|") and lines[i + 1] and lines[i + 1]:match("^|[%s%-:|]+$") then
			lastTaro = nil
			local header = cells(line)
			local start = i
			local rows: {{string}} = {}
			i += 2
			while i <= #lines and lines[i]:match("^|") do
				table.insert(rows, cells(lines[i]))
				i += 1
			end
			i -= 1
			if (header[1] or ""):match("^%s*Taro") and (header[2] or ""):match("Luau") then
				checkTable(file, start, rows, context)
			end
			context = ""
		elseif line:match("^#") then
			lastTaro = nil
			context = ""
		end
		i += 1
	end
end

if #failures > 0 then
	for _, failure in failures do
		print(failure)
	end
	print(("%d of %d documentation examples failed"):format(#failures, checked))
	process.exit(1)
end
print(("Documentation examples passed (%d checked)"):format(checked))
