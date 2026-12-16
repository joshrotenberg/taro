local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local stdio = require("@lune/stdio")
local taro = require("./src/taro")
local Format = require("./src/format")

-- The release workflow checks that a v* tag matches this.
local version = "0.1.0" -- x-release-please-version

local usage = [[
Usage:
  taro                                          Start an interactive session
  taro [--native] <file.taro> [args...]         Compile and run a file in Lune
  taro [--native] -                             Compile and run standard input
  taro -e <code> [args...]                      Compile and run code in Lune, printing its values;
                                                with - as the code, read it from standard input
  taro -i -o -e <code>, taro -i -o <file.taro>  Before -e or a file: -i binds `lines` to the lines of
                                                standard input, and -o prints each value, or each
                                                item of an array result, on its own line
  taro -c [--native] <file.taro> [-o <out.luau>]
                                                Compile a file to stdout, or to <out.luau>
  taro run [--native] <file.taro> [args...]     Compile and run a file, as taro <file.taro> does
  taro repl [--native]                          Start an interactive session
  taro build [--native] <src> -o <out>          Compile a file, or every .taro file under a directory
  taro build --standalone <file.taro> -o <out>  Build an executable that runs the file, with the
                                                modules it requires and the Taro runtime inside
  taro check [--native] <paths...>              Type-check files and the .taro files under directories
                                                with luau-analyze, reporting .taro positions
  taro fmt [--check] <paths...>                 Format files in place, or list files that need it
  taro fmt -                                    Format standard input to standard output
  taro test [--native] [--match <text>] [paths...]
                                                Run the tests in *_test.taro files under paths
  taro tasks                                    List the tasks of tasks.taro, found in the current
                                                directory or a parent
  taro task [--native] [--quiet] <name> [args...]
                                                Run a task after its dependencies, each once,
                                                naming each task and sh! command on stderr
  taro --version                                Print the version

A command name wins over a file of the same name: `taro ./test` runs a file named test.
From a checkout, `lune run cli.luau` takes the same arguments.
]]

-- Lune's libraries, usable in every module without a require: the compiler adds
-- `local fs = require("@lune/fs")` to a module that uses fs without binding it.
local luneLibraries: {[string]: string} = {}
for _, name in { "fs", "process", "net", "serde", "stdio", "regex", "datetime" } do
	luneLibraries[name] = "@lune/" .. name
end
-- A file named tasks.taro also has the task macro, and these names, without an import.
local taskRequires: {[string]: taro.Required} = table.clone(luneLibraries) :: any
for _, name in { "sh", "sh!", "parse-args" } do
	taskRequires[name] = { module = "@taro/script", field = name }
end
taskRequires["task-root"] = { module = "@taro/task", field = "task-root" }

-- The taro binary built from runner/ has this module; Lune alone does not. The cast keeps the
-- require from being resolved where there is no such module.
local hasHost, host = pcall(require :: any, "@native/host")
-- Loads a program's code with its globals. The runner's loader keeps calls of builtins fast
-- and compiles to native code where the code asks for it; Lune's does neither for a chunk
-- that has its own globals.
local function loadCode(code: string, name: string, environment: {[string]: any}): (...any) -> ...any
	if hasHost then
		return host.load(code, { debugName = name, environment = environment })
	end
	return luau.load(code, { debugName = name, environment = environment })
end

local function exitWith(message: string, code: number): never
	stdio.ewrite(message .. "\n")
	return process.exit(code)
end

-- Arguments
local args = table.clone(process.args)
-- Without a command, a file runs, -c compiles it, -e runs code, and no file starts the REPL.
local command = "default"
local commands = { build = true, check = true, run = true, repl = true, fmt = true, test = true, task = true, tasks = true }
if commands[args[1]] then
	command = table.remove(args, 1) :: string
end
local native = false
local checkOnly = false
local standalone = false
local output: string? = nil
local given: string? = nil
-- Arguments after the file of `run` go to the program.
local programArgs: {string} = {}
local testPaths: {string} = {}
-- The files and directories that fmt and check take.
local paths: {string} = {}
local testMatch: string? = nil
-- taro task --quiet: no task: and $ lines on standard error.
local quiet = false
-- -i gives the program the lines of standard input as `lines`; -o prints its result line by line.
local readLines = false
local writeLines = false
local i = 1
while i <= #args do
	local arg = args[i]
	if (command == "run" or command == "default" or command == "task") and given then
		programArgs = table.move(args, i, #args, 1, {})
		break
	elseif arg == "--help" or arg == "-h" then
		stdio.write(usage)
		process.exit(0)
	elseif arg == "--version" then
		stdio.write("taro " .. version .. "\n")
		process.exit(0)
	elseif arg == "--native" and command ~= "fmt" then
		native = true
	elseif arg == "--standalone" and command == "build" then
		standalone = true
	elseif arg == "--quiet" and command == "task" and not quiet then
		quiet = true
	elseif arg == "--check" and command == "fmt" then
		checkOnly = true
	elseif arg == "-" and (command == "fmt" or command == "default") and not given then
		given = arg
	elseif (arg == "-c" or arg == "--compile") and command == "default" and not given then
		command = "print"
	elseif arg == "-e" and command == "default" and not given and args[i + 1] then
		-- Arguments after the code go to the program.
		command = "eval"
		given = args[i + 1]
		programArgs = table.move(args, i + 2, #args, 1, {})
		break
	elseif arg == "-i" and command == "default" and not given and not readLines then
		readLines = true
	elseif arg == "-o" and command == "default" and not given and not writeLines then
		writeLines = true
	elseif arg == "--match" and command == "test" and args[i + 1] and not testMatch then
		testMatch = args[i + 1]
		i += 1
	elseif command == "test" and arg:sub(1, 1) ~= "-" then
		table.insert(testPaths, arg)
	elseif (command == "fmt" or command == "check") and arg:sub(1, 1) ~= "-" and given ~= "-" then
		table.insert(paths, arg)
		given = given or arg
	elseif arg == "-o" and (command == "build" or command == "print") and args[i + 1] and not output then
		output = args[i + 1]
		i += 1
	elseif arg:sub(1, 1) == "-" or given or command == "repl" or command == "tasks" then
		exitWith(usage, 2)
	else
		given = arg
	end
	i += 1
end
if command == "default" then
	command = if given == "-" then "stdin" elseif given then "run" else "repl"
end
-- -i and -o go with a program that runs: -e code, a file, or for -o standard input as code.
if (readLines and ((command ~= "eval" and command ~= "run") or given == "-"))
	or (writeLines and command ~= "eval" and command ~= "run" and command ~= "stdin") then
	exitWith(usage, 2)
end
if (command ~= "repl" and command ~= "test" and command ~= "tasks" and not given) or (command == "build" and not output) then
	exitWith(usage, 2)
end
-- The names that -i gives the program, which it uses without binding them.
local inputNames: {string}? = if readLines then { "lines" } else nil

-- Resolves "." and ".." segments, keeping leading ".." of a relative path.
local function normalize(path: string): string
	local absolute = path:sub(1, 1) == "/"
	local parts: {string} = {}
	for _, part in path:split("/") do
		if part == ".." and #parts > 0 and parts[#parts] ~= ".." then
			table.remove(parts)
		elseif part == ".." and not absolute then
			table.insert(parts, part)
		elseif part ~= "." and part ~= "" and part ~= ".." then
			table.insert(parts, part)
		end
	end
	local joined = table.concat(parts, "/")
	return if absolute then "/" .. joined else (if joined == "" then "." else joined)
end

-- Paths use forward slashes, without "." segments or a trailing slash.
local function trim(path: string): string
	return normalize((path:gsub("\\", "/")))
end

local function join(directory: string, name: string): string
	return if directory == "" or directory == "." then name else directory .. "/" .. name
end

local function parent(path: string): string
	return path:match("^(.*)/[^/]*$") or "."
end

local function luauName(path: string): string
	return (path:gsub("%.taro$", ".luau"))
end

-- Files under root, relative to it, in sorted order. Skips hidden entries and the
-- directory `skip`.
local function walk(root: string, skip: string?): {string}
	local found: {string} = {}
	local function visit(relative: string)
		local names = fs.readDir(if relative == "" then root else join(root, relative))
		table.sort(names)
		for _, name in names do
			local path = join(relative, name)
			local full = join(root, path)
			if name:sub(1, 1) == "." or full == skip then
				continue
			elseif fs.isDir(full) then
				visit(path)
			else
				table.insert(found, path)
			end
		end
	end
	visit("")
	return found
end

-- The files that fmt and check work on: each file named, and the .taro files under each
-- directory named, in order, each once.
local function taroFiles(roots: {string}): {string}
	local files: {string} = {}
	local seen: {[string]: boolean} = {}
	local function add(path: string)
		path = normalize(path)
		if not seen[path] then
			seen[path] = true
			table.insert(files, path)
		end
	end
	for _, root in roots do
		root = trim(root)
		if fs.isDir(root) then
			for _, relative in walk(root) do
				if relative:match("%.taro$") then
					add(join(root, relative))
				end
			end
		elseif fs.isFile(root) then
			add(root)
		else
			exitWith(root .. ": no such file or directory", 1)
		end
	end
	return files
end

-- Libraries that ship with Taro, required as `@taro/<name>`: from a checkout, lib/<name>.taro
-- beside this file; in the executable, the sources scripts/bundle.luau embeds here.
local bundledLibraries: {[string]: string}? = nil -- filled in by scripts/bundle.luau
local libraryDirectory = join(parent(trim(debug.info(1, "s"))), "lib")

local function isLibrary(path: string): boolean
	return path:match("^@taro/[%w_%-]+$") ~= nil
end

-- The source of a library, by its `@taro/<name>` path, or nil if there is no such library.
local function library(path: string): string?
	local name = path:sub(7)
	if bundledLibraries then
		return bundledLibraries[name]
	end
	local file = join(libraryDirectory, name .. ".taro")
	return if fs.isFile(file) then fs.readFile(file) else nil
end

-- Whether a module path holds Taro source: a .taro file or a library.
local function isTaro(path: string): boolean
	return path:match("%.taro$") ~= nil or isLibrary(path)
end

-- The module file a relative require names, as Luau resolves it, or nil. In an init
-- module, "./" names siblings of its directory and "@self/" names its own directory.
local function resolve(from: string, required: string): string?
	local directory = parent(from)
	local init = from:match("[^/]+$"):match("^init%.") ~= nil
	if required:sub(1, 6) == "@self/" then
		if not init then
			return nil
		end
		required = "./" .. required:sub(7)
	elseif init then
		directory = parent(directory)
	end
	local base = normalize(join(directory, required))
	for _, suffix in { ".taro", ".luau", ".lua", "/init.taro", "/init.luau", "/init.lua" } do
		if fs.isFile(base .. suffix) then
			return base .. suffix
		end
	end
	return nil
end

-- The source and path of the .taro file an import-macros path names, relative to `from`.
local function readModule(required: string, from: string): (string, string)
	if isLibrary(required) then
		local source = library(required)
		if not source then
			error("cannot find library " .. required, 0)
		end
		return source :: string, required
	end
	if not required:match("^%.%.?/") then
		error("import-macros expects a relative path such as ./macros or a library such as @taro/test, got " .. required, 0)
	end
	local base = normalize(join(parent(from), required))
	for _, candidate in { base .. ".taro", base .. "/init.taro" } do
		if fs.isFile(candidate) then
			return fs.readFile(candidate), candidate
		end
	end
	return error("cannot find " .. base .. ".taro", 0)
end

-- Raises "path:line:column: message" on a read or compile error.
local function compile(path: string): (string, any)
	local readable, source = pcall(function(): string
		if isLibrary(path) then
			return library(path) or error("no such library", 0)
		end
		return fs.readFile(path)
	end)
	if not readable then
		error(path .. ": " .. tostring(source):split("\n")[1], 0)
	end
	local tasks = path:match("[^/]+$") == "tasks.taro"
	return taro.compileWithMap(source, path, {
		native = native,
		readModule = readModule,
		requires = if tasks then taskRequires else luneLibraries,
		macros = if tasks then { "@taro/task" } else nil,
		globals = inputNames,
	})
end

local function attempt<T...>(f: () -> T..., cleanup: (() -> ())?): T...
	local result = table.pack(pcall(f))
	if not result[1] then
		if cleanup then
			cleanup()
		end
		exitWith(tostring(result[2]), 1)
	end
	return table.unpack(result, 2, result.n)
end

-- Rewrites `[string "path"]:line:` in a runtime error to the .taro position of that line.
local function locateError(message: string, maps: {[string]: any}): string
	return (message:gsub('%[string "(.-)"%]:(%d+):', function(name: string, row: string)
		local map = maps[name]
		local line, column
		if map then
			line, column = taro.locate(map, tonumber(row) :: number, 1)
		end
		if line then
			return ("%s:%d:%d:"):format(name, line, column :: number)
		end
		return name .. ":" .. row .. ":"
	end))
end

-- A `require` for code loaded from `from`. Relative requires load .taro modules, compiled
-- on first use, and .luau modules; `@taro/` requires load libraries; other paths, such as
-- @lune/fs, use Lune's require.
local loaded: {[string]: any} = {}
local loading: {[string]: boolean} = {}
local maps: {[string]: any} = {}
local loadFile: (string, boolean?) -> (...any) -> ...any

local function requireFrom(from: string): (string) -> any
	return function(required: string): any
		local path: string?
		if isLibrary(required) then
			path = if library(required) then required else nil
		elseif required:match("^%.%.?/") or required:match("^@self/") then
			path = resolve(from, required)
		else
			return require(required)
		end
		if not path then
			error(("%s: cannot find module %s"):format(from, required), 2)
		end
		assert(path)
		if loaded[path] == nil then
			if loading[path] then
				error(("%s: require cycle through %s"):format(from, path), 2)
			end
			loading[path] = true
			local result = loadFile(path)()
			loading[path] = nil
			loaded[path] = if result == nil then true else result
		end
		return loaded[path]
	end
end
-- The pcall and xpcall that loaded code sees: a string error they catch names the .taro line,
-- as an uncaught error does, in place of the line of the generated Luau.
local function located(message: any): any
	return if type(message) == "string" then locateError(message, maps) else message
end
local function locatingPcall(f: (...any) -> ...any, ...: any): ...any
	local results = table.pack(pcall(f, ...))
	if not results[1] then
		results[2] = located(results[2])
	end
	return table.unpack(results, 1, results.n)
end
local function locatingXpcall(f: (...any) -> ...any, handler: (any) -> ...any, ...: any): ...any
	return xpcall(f, function(message: any): ...any
		return handler(located(message))
	end, ...)
end
-- The globals of loaded code, starting from `environment`.
local function runtimeGlobals(environment: {[string]: any}, from: string): {[string]: any}
	environment.require = requireFrom(from)
	environment.pcall = locatingPcall
	environment.xpcall = locatingXpcall
	return environment
end

-- The globals that -i gives the program: `lines`, the lines of standard input.
local function inputGlobals(): {[string]: any}
	local lines: {string} = {}
	if readLines then
		for line in (stdio.readToEnd() .. "\n"):gmatch("(.-)\r?\n") do
			table.insert(lines, line)
		end
		if lines[#lines] == "" then
			table.remove(lines)
		end
	end
	return if readLines then { lines = lines } else {}
end

-- `script` marks the file named on the command line, which is Taro unless it ends in .luau or
-- .lua, so a script run through a #! line needs no extension.
loadFile = function(path: string, script: boolean?): (...any) -> ...any
	local code: string
	if isTaro(path) or (script and not path:match("%.luau?$")) then
		local map
		code, map = compile(path)
		maps[path] = map
	else
		code = fs.readFile(path)
	end
	local environment = runtimeGlobals(if script then inputGlobals() else {}, path)
	return loadCode(code, path, environment)
end

-- Values from `first` on, as the REPL shows them: strings quoted, separated by tabs.
local function shownValues(values: {n: number, [number]: any}, first: number): string
	local shown: {string} = {}
	for at = first, values.n do
		local value = values[at]
		table.insert(shown, if type(value) == "string" then ("%q"):format(value) else stdio.format(value))
	end
	return table.concat(shown, "\t")
end

-- For -o: each value a program gives, from the second of `results`, on its own line, and
-- each item of an array on its own line. Strings print without quotes; nil prints nothing.
local function printLines(results: {n: number, [number]: any})
	for at = 2, results.n do
		local value = results[at]
		if type(value) == "table" then
			for _, item in ipairs(value) do
				stdio.write(tostring(item) .. "\n")
			end
		elseif value ~= nil then
			stdio.write(tostring(value) .. "\n")
		end
	end
end

-- Whether a compile error only says that the input stopped early.
local function incomplete(message: string): boolean
	return message:find(": unclosed ", 1, true) ~= nil or message:find(": unterminated string", 1, true) ~= nil
		or message:find(": expected a form after ", 1, true) ~= nil
end

if command == "repl" then
	local state: taro.Repl = { bindings = {}, macros = {} }
	local environment = { __taro_repl = {}, require = requireFrom("repl") }
	stdio.write("Taro " .. version .. " (Ctrl-D to exit)\n")
	local buffer = ""
	-- With a person at a terminal, the runner's line editor reads the lines.
	local editing = hasHost and host.terminal()
	while true do
		local prompt = if buffer == "" then "taro> " else "  ... "
		local line: string
		if editing then
			local text, stop = host.readline(prompt)
			if stop == "interrupt" then
				-- Ctrl-C drops what was typed so far.
				buffer = ""
				continue
			elseif not text then
				break
			end
			line = text .. "\n"
		else
			stdio.write(prompt)
			-- readLine keeps the newline, so it returns "" only at the end of input.
			line = stdio.readLine()
			if line == "" then
				stdio.write("\n")
				break
			end
		end
		buffer ..= line
		if not buffer:find("%S") then
			buffer = ""
			continue
		end
		local compiled, code, map = pcall(taro.compileWithMap, buffer, "repl",
			{ native = native, readModule = readModule, repl = state, requires = luneLibraries })
		if not compiled and incomplete(tostring(code)) then
			continue
		end
		buffer = ""
		if not compiled then
			stdio.ewrite(tostring(code) .. "\n")
			continue
		end
		local results = table.pack(pcall(function()
			return loadCode(code, "repl", environment)()
		end))
		if not results[1] then
			stdio.ewrite(locateError(tostring(results[2]), { repl = map }) .. "\n")
		elseif results.n > 1 then
			stdio.write(shownValues(results, 2) .. "\n")
		end
	end
	process.exit(0)
end

if command == "fmt" then
	if given == "-" then
		local source = stdio.readToEnd()
		stdio.write(attempt(function()
			return Format.format(source, "stdin")
		end))
		process.exit(0)
	end
	-- Format everything before writing, so an unreadable file leaves every file as it was.
	local changed: {{path: string, code: string}} = {}
	attempt(function()
		for _, path in taroFiles(paths) do
			local source = fs.readFile(path)
			local code = Format.format(source, path)
			if code ~= source then
				table.insert(changed, { path = path, code = code })
			end
		end
	end)
	for _, file in changed do
		if checkOnly then
			stdio.write(file.path .. "\n")
		else
			fs.writeFile(file.path, file.code)
		end
	end
	process.exit(if checkOnly and #changed > 0 then 1 else 0)
end

-- Before any path is read: the code can hold characters that are invalid in a Windows path.
-- -e code and standard input are modules named -e and stdin, so errors read "-e:1:5:" and
-- requires resolve from the current directory. -e prints the values the code gives.
if command == "eval" or command == "stdin" then
	local name = if command == "eval" then "-e" else "stdin"
	local source = if command == "stdin" or given == "-" then stdio.readToEnd() else given :: string
	local code, map = attempt(function()
		return taro.compileWithMap(source, name, {
			native = native,
			readModule = readModule,
			requires = luneLibraries,
			globals = inputNames,
		})
	end)
	maps[name] = map
	local chunk = loadCode(code, name, runtimeGlobals(inputGlobals(), name))
	local results = table.pack(pcall(chunk, table.unpack(programArgs)))
	if not results[1] then
		exitWith(locateError(tostring(results[2]), maps), 1)
	elseif writeLines then
		printLines(results)
	elseif command == "eval" and (results.n > 2 or (results.n == 2 and results[2] ~= nil)) then
		stdio.write(shownValues(results, 2) .. "\n")
	end
	process.exit(0)
end

if command == "test" then
	local files: {string} = {}
	for _, path in (if #testPaths > 0 then testPaths else { "." }) do
		path = trim(path)
		if fs.isDir(path) then
			for _, relative in walk(path) do
				if relative:match("[_%-]test%.taro$") then
					table.insert(files, join(path, relative))
				end
			end
		elseif fs.isFile(path) then
			table.insert(files, path)
		else
			exitWith(path .. ": no such file or directory", 1)
		end
	end
	if #files == 0 then
		exitWith("no test files: their names end in _test.taro or -test.taro", 1)
	end

	-- Loading a file registers its tests with @taro/test; then they run in order.
	local library = requireFrom("test")("@taro/test")
	local tests: {{name: string, test: () -> ()}} = library.tests
	local ran, failed, broken = 0, 0, 0
	for _, file in files do
		local first = #tests + 1
		local loaded, problem = pcall(function()
			loadFile(file)()
		end)
		if not loaded then
			broken += 1
			stdio.write(("ERROR %s\n  %s\n"):format(file, locateError(tostring(problem), maps)))
			continue
		end
		for at = first, #tests do
			local entry = tests[at]
			if testMatch and not entry.name:find(testMatch, 1, true) then
				continue
			end
			ran += 1
			local ok, err = pcall(entry.test)
			if not ok then
				failed += 1
				stdio.write(("FAIL %s\n  %s\n"):format(entry.name, locateError(tostring(err), maps)))
			end
		end
	end
	local summary = ("%d test%s, %d passed, %d failed"):format(ran, if ran == 1 then "" else "s", ran - failed, failed)
	if broken > 0 then
		summary ..= (", %d file%s did not load"):format(broken, if broken == 1 then "" else "s")
	end
	stdio.write(summary .. "\n")
	process.exit(if failed > 0 or broken > 0 or ran == 0 then 1 else 0)
end

if command == "task" or command == "tasks" then
	-- tasks.taro in the working directory or the closest parent that has one, named relative
	-- to the working directory, and the absolute directory that holds it.
	local directory = trim(process.cwd)
	local file = "tasks.taro"
	while not fs.isFile(file) do
		local up = parent(directory)
		if up == "" then
			up = "/"
		end
		if up == directory or up == "." then
			exitWith("no tasks.taro in this directory or its parents", 1)
		end
		directory = up
		file = "../" .. file
	end
	local library = requireFrom("tasks")("@taro/task")
	library["set-root"](directory)
	local chunk = attempt(function()
		return loadFile(file)
	end)
	local loaded, problem = pcall(chunk)
	if not loaded then
		exitWith(locateError(tostring(problem), maps), 1)
	end
	if command == "tasks" then
		local width = 0
		for _, entry in library.tasks do
			width = math.max(width, #entry.name)
		end
		for _, entry in library.tasks do
			local line = if entry.doc == "" then entry.name else entry.name .. string.rep(" ", width - #entry.name + 2) .. entry.doc
			stdio.write(line .. "\n")
		end
		process.exit(0)
	end
	local planned, order = pcall(library.plan, given)
	if not planned then
		exitWith(locateError(tostring(order), maps), 1)
	end
	requireFrom("tasks")("@taro/script")["set-echo"](not quiet)
	-- Each task is named on standard error before it runs, and in its error if it fails.
	for index, entry in order do
		if not quiet then
			stdio.ewrite("task: " .. entry.name .. "\n")
		end
		local ran, failure
		if index == #order then
			ran, failure = pcall(entry.run, table.unpack(programArgs))
		else
			ran, failure = pcall(entry.run)
		end
		if not ran then
			exitWith(("task %s: %s"):format(entry.name, locateError(tostring(failure), maps)), 1)
		end
	end
	process.exit(0)
end

local input = trim(given :: string)
local isDirectory = fs.isDir(input)

if command == "print" then
	local code = attempt(function()
		return (compile(input))
	end)
	if output then
		attempt(function()
			fs.writeDir(parent(trim(output)))
			fs.writeFile(trim(output), code)
		end)
	else
		stdio.write(code)
	end
	process.exit(0)
end

if command == "run" then
	local chunk = attempt(function()
		return loadFile(input, true)
	end)
	local results = table.pack(pcall(chunk, table.unpack(programArgs)))
	if not results[1] then
		exitWith(locateError(tostring(results[2]), maps), 1)
	elseif writeLines then
		printLines(results)
	end
	process.exit(0)
end


-- build --standalone: one executable holding the program, every module it reaches through a
-- require of a literal path, and the runtime. It needs the `taro` binary built from runner/,
-- which copies itself and appends the program's bytecode.
if command == "build" and standalone then
	local out = trim(output :: string)
	if not hasHost or isDirectory then
		exitWith(if isDirectory then "build --standalone expects a file, not a directory"
			else "build --standalone needs the taro binary built from runner/", 2)
	end
	local count = attempt(function(): number
		-- Each module becomes a function in the bundle, and a require of it a call that runs
		-- the function once. Other requires, such as @lune/fs, are left to the runtime.
		local parts: {string} = {
			"local __modules: {[string]: (...any) -> any} = {}",
			"local __loaded: {[string]: {value: any}} = {}",
			"local function __require(name: string): any",
			"\tif not __loaded[name] then",
			"\t\t__loaded[name] = { value = __modules[name]() }",
			"\tend",
			"\treturn __loaded[name].value",
			"end",
		}
		local seen: {[string]: boolean} = {}
		local modules = 0
		local function visit(path: string): string
			local code = if isTaro(path) then (compile(path)) else fs.readFile(path)
			local found: {[string]: string} = {}
			for required in code:gmatch('require%("([^"]*)"%)') do
				local target = if required:match("^%.%.?/") or required:match("^@self/")
					then resolve(path, required)
					elseif isLibrary(required) and library(required) then required
					else nil
				if target then
					found[required] = target
					if not seen[target] then
						seen[target] = true
						local body = visit(target)
						table.insert(parts, ("__modules[%q] = function(...: any): any\n%s\nend"):format(target, body))
					end
				end
			end
			modules += 1
			return (code:gsub('require%("([^"]*)"%)', function(required: string): string?
				return if found[required] then ("__require(%q)"):format(found[required]) else nil
			end))
		end
		table.insert(parts, visit(input))
		local bytecode = luau.compile(table.concat(parts, "\n"), { optimizationLevel = 1, debugLevel = 1 })
		fs.writeDir(parent(out))
		host.standalone(out, bytecode)
		return modules
	end)
	stdio.ewrite(("built %s from %d module%s\n"):format(out, count, if count == 1 then "" else "s"))
	process.exit(0)
end

if command == "build" then
	local out = trim(output :: string)
	local built = attempt(function()
		if not isDirectory then
			local code = compile(input)
			local required = code:match('require%("(@taro/[^"]*)"%)')
			if required then
				error(("%s: requires %s; build its directory to include the library"):format(input, required), 0)
			end
			fs.writeDir(parent(out))
			fs.writeFile(out, code)
			return 1
		end
		-- Compile everything before writing, so a compile error leaves no partial build.
		-- Luau files are copied, so that the output tree runs on its own.
		local files: {{target: string, code: string}} = {}
		local origins: {[string]: string} = {}
		local count = 0
		local function add(source: string, target: string, code: string)
			if origins[target] then
				error(("%s: %s would also be written by %s"):format(source, target, origins[target]), 0)
			end
			origins[target] = source
			table.insert(files, { target = target, code = code })
		end
		for _, relative in walk(input, out) do
			local source = join(input, relative)
			if relative:match("%.taro$") then
				add(source, join(out, luauName(relative)), (compile(source)))
				count += 1
			elseif relative:match("%.luau?$") then
				add(source, join(out, relative), fs.readFile(source))
			end
		end
		-- Libraries the output requires go in out/.taro, reached through an alias in out/.luaurc.
		local libraries: {[string]: boolean} = {}
		local at = 1
		while at <= #files do
			for required in files[at].code:gmatch('require%("(@taro/[^"]*)"%)') do
				if not libraries[required] and isLibrary(required) and library(required) then
					libraries[required] = true
					add(required, join(out, ".taro/" .. required:sub(7) .. ".luau"), (compile(required)))
				end
			end
			at += 1
		end
		if next(libraries) then
			add("@taro", join(out, ".luaurc"), '{"aliases": {"taro": "./.taro"}}\n')
		end
		for _, file in files do
			fs.writeDir(parent(file.target))
			fs.writeFile(file.target, file.code)
		end
		return count
	end)
	stdio.ewrite(("compiled %d .taro file%s to %s\n"):format(built, if built == 1 then "" else "s", out))
	process.exit(0)
end

-- check: compile the checked files and every module they reach through relative requires
-- into a hidden mirror, so that requires between .taro modules resolve, and analyze them in
-- one luau-analyze run. The mirror sits in the closest directory holding all of them, so
-- .luaurc files there and above still apply.


local seeds = taroFiles(paths)
if #seeds == 0 then
	exitWith(table.concat(paths, " ") .. ": no .taro files to check", 1)
end

-- Compile each seed and follow relative requires from the generated and copied code.
local modules: {{path: string, code: string, map: any}} = {}
local seen: {[string]: boolean} = {}
attempt(function()
	local queue = table.clone(seeds)
	while #queue > 0 do
		local path = table.remove(queue, 1) :: string
		if seen[path] then
			continue
		end
		seen[path] = true
		local code, map
		if isTaro(path) then
			code, map = compile(path)
		else
			code = fs.readFile(path)
		end
		table.insert(modules, { path = path, code = code, map = map })
		for required in code:gmatch('require%("([^"]*)"%)') do
			local found = if required:match("^%.%.?/") or required:match("^@self/")
				then resolve(path, required)
				elseif isLibrary(required) and library(required) then required
				else nil
			if found then
				table.insert(queue, found)
			end
		end
	end
end)

-- The deepest directory holding every module and the checked directory, found from
-- absolute paths so that relative paths climbing above the working directory work.
local function absolute(path: string): string
	local rooted = path:sub(1, 1) == "/" or path:match("^%a:/") ~= nil -- a Windows drive, as in C:/
	return if rooted then normalize(path) else normalize(join(trim(process.cwd), path))
end
local common: {string}? = nil
local function include(directory: string)
	local parts = absolute(directory):split("/")
	if not common then
		common = parts
		return
	end
	local length = 0
	while length < #common and length < #parts and common[length + 1] == parts[length + 1] do
		length += 1
	end
	common = table.move(common, 1, length, 1, {})
end
for _, module in modules do
	if not isLibrary(module.path) then
		include(parent(module.path))
	end
end
for _, path in paths do
	if fs.isDir(path) then
		include(trim(path))
	end
end
local root = table.concat(common :: {string}, "/")
if root == "" then
	root = "/"
end
local mirror = join(root, ".taro-check")
local function cleanup()
	if fs.isDir(mirror) then
		fs.removeDir(mirror)
	end
end
cleanup()

local sources: {[string]: {path: string, map: any}} = {}
local targets: {string} = {}
local checked: {[string]: boolean} = {}
for _, seed in seeds do
	checked[seed] = true
end
attempt(function()
	for _, module in modules do
		-- Targets are relative to the mirror, where luau-analyze runs: on Windows it cannot
		-- resolve requires from a module given by an absolute path.
		local target = if isLibrary(module.path)
			then ".taro/" .. module.path:sub(7) .. ".luau"
			else luauName(absolute(module.path):sub(if root == "/" then 2 else #root + 2))
		fs.writeDir(parent(join(mirror, target)))
		fs.writeFile(join(mirror, target), module.code)
		sources[target] = { path = module.path, map = module.map }
		if checked[module.path] then
			table.insert(targets, target)
		end
	end
end, cleanup)

-- Aliases in the mirror, relative to it, since luau-analyze on Windows does not resolve absolute
-- ones: `@taro/` requires resolve to the compiled libraries in .taro-check/.taro, and `@lune/`
-- requires to a copy of the type definitions `lune setup` writes for the running Lune version.
local aliases: {string} = {}
local usesLune = false
for _, module in modules do
	usesLune = usesLune or module.code:find('require%("@lune/') ~= nil
	if isLibrary(module.path) and #aliases == 0 then
		table.insert(aliases, `"taro": "./.taro"`)
	end
end
attempt(function()
	if usesLune then
		-- `lune setup` writes to the user's profile directory on Windows.
		local home = trim((if process.os == "windows" then process.env.USERPROFILE else process.env.HOME) or "")
		local version = _VERSION:match("^Lune (%d+%.%d+%.%d+)") or "?"
		local types = home .. "/.lune/.typedefs/" .. version
		if not fs.isDir(types) then
			local ok, setup = pcall(process.exec, "lune", { "setup" }, { cwd = mirror })
			if not ok or not setup.ok or not fs.isDir(types) then
				error(`cannot find Lune {version} type definitions in {types}: run \`lune setup\` with Lune {version}`, 0)
			end
		end
		fs.writeDir(join(mirror, ".lune"))
		for _, name in fs.readDir(types) do
			fs.writeFile(join(mirror, ".lune/" .. name), fs.readFile(join(types, name)))
		end
		table.insert(aliases, `"lune": "./.lune"`)
	end
	if #aliases > 0 then
		fs.writeFile(join(mirror, ".luaurc"), `\{"aliases": \{{table.concat(aliases, ", ")}}}\n`)
	end
end, cleanup)

local analyzerArgs = { "--formatter=gnu" }
for _, target in targets do
	table.insert(analyzerArgs, target)
end
local analyzed = process.exec("luau-analyze", analyzerArgs, { cwd = mirror })
cleanup()

-- luau-analyze --formatter=gnu prints "file:line.column-line.column: Kind: message", and a
-- long message continues on the lines after it. It names a target as it was given, and a
-- module that a target requires by its absolute path in the mirror. When the two are both
-- analyzed, a diagnostic comes once for each, so each is reported once.
local report = analyzed.stdout .. analyzed.stderr
local blocks: {{string}} = {}
for _, line in report:split("\n") do
	line = line:gsub("\r$", "")
	local file, row, column, message = line:match("^(.-):(%d+)%.(%d+)%-%d+%.%d+: (.*)$")
	if file then
		local name = file:gsub("\\", "/"):gsub("^%./", "")
		local _, last = name:find(".*/%.taro%-check/")
		local source = sources[if last then name:sub(last + 1) else name]
		if source and not source.map then
			line = ("%s:%s:%s: %s"):format(source.path, row, column, message)
		elseif source then
			local sourceLine, sourceColumn = taro.locate(source.map, tonumber(row) :: number, tonumber(column) :: number)
			if sourceLine then
				line = ("%s:%d:%d: %s"):format(source.path, sourceLine, sourceColumn, message)
			else
				line = ("%s: %s"):format(source.path, message)
			end
		end
		table.insert(blocks, { line })
	elseif line ~= "" then
		if #blocks == 0 then
			table.insert(blocks, {})
		end
		table.insert(blocks[#blocks], line)
	end
end
local reported: {[string]: boolean} = {}
for _, block in blocks do
	local text = table.concat(block, "\n")
	if not reported[text] then
		reported[text] = true
		stdio.ewrite(text .. "\n")
	end
end
process.exit(analyzed.code)
