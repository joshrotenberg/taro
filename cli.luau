local fs = require("@lune/fs")
local luau = require("@lune/luau")
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local task = require("@lune/task")
local taro = require("./src/taro")
local Format = require("./src/format")
local Repl = require("./src/repl")
local Protocol = require("./src/protocol")
local Diagnostics = require("./src/diagnostics")
local Recover = require("./src/recover")
local Paths = require("./src/paths")
local Auto = require("./src/auto")
local Aliases = require("./src/aliases")
local Scaffold = require("./src/scaffold")
local Reader = require("./src/reader")
local Mcp = require("./src/mcp")
local OpenApi = require("./src/openapi")
local Tags = require("./src/tags")

-- The release workflow checks that a v* tag matches this.
local version = "0.3.0" -- x-release-please-version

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
  taro repl [--native] [--json]                 Start an interactive session; --json is for editors,
                                                with a JSON request and reply on each line
  taro build [--native] <src> -o <out>          Compile a file, or every .taro file under a directory
  taro check [--native] <paths...>              Type-check files and the .taro files under directories
                                                with luau-analyze, reporting .taro positions
  taro check --json [--unsaved] <paths...>      Print the result as JSON; --unsaved reads a JSON object
                                                of paths and texts to check in place of the files
  taro check --schema                           Print the JSON Schema of that result
  taro fmt [--check] <paths...>                 Format files in place, or list files that need it
  taro fmt -                                    Format standard input to standard output
  taro test [--native] [--match <text>] [paths...]
                                                Run the tests in *_test.taro files under paths
  taro test --auto [--seed <n>] [--match <text>] [paths...]
                                                Call the functions of modules under paths with random
                                                arguments of their types, and report what breaks
  taro tasks                                    List the tasks of tasks.taro, found in the current
                                                directory or a parent
  taro task [--native] [--quiet] <name> [args...]
                                                Run a task after its dependencies, each once,
                                                naming each task and sh! command on stderr
  taro new [--lib] <directory>                  Create a project, an application or with --lib a
                                                library, named after the directory
  taro add mcp <file.taro> [<command> ... | <url>] [--header "name: value"]
                                                Write a module with a typed function for each tool of
                                                the MCP server that the command starts or that is at
                                                the address; without one, update the file and show
                                                what changed
  taro add api <directory> [<file or url>]      Write modules with a typed function for each endpoint of
                                                an OpenAPI description; without one, read the same
                                                description again and show what changed
  taro guide                                    Print Taro on one page, for coding agents and people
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

local function exitWith(message: string, code: number): never
	stdio.ewrite(Diagnostics.briefText(message) .. "\n")
	return process.exit(code)
end

-- Arguments
local args = table.clone(process.args)
-- Without a command, a file runs, -c compiles it, -e runs code, and no file starts the REPL.
local command = "default"
local commands = { new = true, build = true, check = true, run = true, repl = true, fmt = true, test = true, task = true, tasks = true, add = true, guide = true }
if commands[args[1]] then
	command = table.remove(args, 1) :: string
end
local native = false
local checkOnly = false
local output: string? = nil
local given: string? = nil
-- Arguments after the file of `run` go to the program.
local programArgs: {string} = {}
-- Whether `add` writes the modules of an OpenAPI description.
local addsApi = false
local testPaths: {string} = {}
-- The files and directories that fmt and check take.
local paths: {string} = {}
local testMatch: string? = nil
-- taro test --auto: tests made from the types of functions, and the seed of their arguments.
local auto = false
local firstSeed = 1
-- taro new --lib: a library in place of an application.
local newLibrary = false
-- taro task --quiet: no task: and $ lines on standard error.
local quiet = false
-- taro repl --json: requests and replies for editors, in place of a prompt. taro check --json: the
-- result as one JSON object.
local json = false
-- taro check --unsaved: standard input holds the texts of files, in place of what is on disk.
local readsUnsaved = false
-- -i gives the program the lines of standard input as `lines`; -o prints its result line by line.
local readLines = false
local writeLines = false
local i = 1
while i <= #args do
	local arg = args[i]
	if (command == "run" or command == "default" or command == "task") and given then
		programArgs = table.move(args, i, #args, 1, {})
		break
	elseif command == "add" and arg == "api" and args[i + 1] and args[i + 1]:sub(1, 1) ~= "-" and #args - i <= 2 then
		addsApi = true
		given = args[i + 1]
		programArgs = { args[i + 2] }
		break
	elseif command == "add" and arg == "mcp" and args[i + 1] and args[i + 1]:sub(1, 1) ~= "-" then
		-- The rest is the server's command, whatever it looks like.
		given = args[i + 1]
		programArgs = table.move(args, i + 2, #args, 1, {})
		break
	elseif arg == "--help" or arg == "-h" then
		stdio.write(usage)
		process.exit(0)
	elseif arg == "--version" then
		stdio.write("taro " .. version .. "\n")
		process.exit(0)
	elseif arg == "--native" and command ~= "fmt" and command ~= "new" and command ~= "guide" then
		native = true
	elseif arg == "--quiet" and command == "task" and not quiet then
		quiet = true
	elseif arg == "--lib" and command == "new" then
		newLibrary = true
	elseif arg == "--json" and (command == "repl" or command == "check") and not json then
		json = true
	elseif arg == "--schema" and command == "check" then
		stdio.write(Diagnostics.schema)
		process.exit(0)
	elseif arg == "--unsaved" and command == "check" and not readsUnsaved then
		readsUnsaved = true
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
	elseif arg == "--auto" and command == "test" and not auto then
		auto = true
	elseif arg == "--seed" and command == "test" and tonumber(args[i + 1] or "") then
		firstSeed = tonumber(args[i + 1]) :: number
		i += 1
	elseif command == "test" and arg:sub(1, 1) ~= "-" then
		table.insert(testPaths, arg)
	elseif (command == "fmt" or command == "check") and arg:sub(1, 1) ~= "-" and given ~= "-" then
		table.insert(paths, arg)
		given = given or arg
	elseif arg == "-o" and (command == "build" or command == "print") and args[i + 1] and not output then
		output = args[i + 1]
		i += 1
	elseif arg:sub(1, 1) == "-" or given or command == "repl" or command == "tasks" or command == "add" or command == "guide" then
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
if (command ~= "repl" and command ~= "test" and command ~= "tasks" and command ~= "guide" and not given) or (command == "build" and not output)
	or (command == "new" and given == "") then
	exitWith(usage, 2)
end
-- The names that -i gives the program, which it uses without binding them.
local inputNames: {string}? = if readLines then { "lines" } else nil

local normalize, trim, join, parent = Paths.normalize, Paths.trim, Paths.join, Paths.parent
-- The working directory, from the root.
local workingDirectory = trim(process.cwd)

-- The texts that stand for files, by their paths from the root.
local unsaved: {[string]: string} = {}
local function unsavedKey(path: string): string
	local key = Paths.absolute(trim(path), workingDirectory)
	return (key:gsub("^%a:", string.upper))
end
local function isFile(path: string): boolean
	return unsaved[unsavedKey(path)] ~= nil or fs.isFile(path)
end
-- Each file that was read, which a build does not write over.
local filesRead: {[string]: boolean} = {}

local function readFile(path: string): string
	filesRead[path] = true
	return unsaved[unsavedKey(path)] or fs.readFile(path)
end

-- A file that taro wrote, as Windows tools may save it again: without their byte order mark and
-- their \r\n line endings.
local function asWritten(text: string): string
	return (Reader.unmarked(text):gsub("\r\n", "\n"))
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

-- What `test` says of a path, such as fs.isDir. Below a file, where there is nothing, Lune raises an
-- error in place of saying so.
local function holds(test: (string) -> boolean, path: string): boolean
	local read, found = pcall(test, path)
	if not read and not tostring(found):find("os error 20)", 1, true) then
		error(found, 0)
	end
	return read and found
end

-- The files that fmt and check work on: each file named, and the .taro files under each
-- directory named, in order, each once. A path that does not exist ends the command, with `stop` if
-- it is given.
local function taroFiles(roots: {string}, stop: ((message: string) -> ())?): {string}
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
		if holds(fs.isDir, root) then
			for _, relative in walk(root) do
				if relative:match("%.taro$") then
					add(join(root, relative))
				end
			end
		elseif holds(isFile, root) then
			add(root)
		else
			local message = root .. ": no such file or directory"
			if stop then
				stop(message)
			end
			exitWith(message, 1)
		end
	end
	return files
end

-- Libraries that ship with Taro, required as `@taro/<name>`: from a checkout, lib/<name>.taro
-- beside this file; in the executable, the sources scripts/bundle.luau embeds here.
local bundledLibraries: {[string]: string}? = nil -- filled in by scripts/bundle.luau
local sourceDirectory = parent(trim(debug.info(1, "s")))
local libraryDirectory = join(sourceDirectory, "lib")
-- docs/guide.md, which `taro guide` prints, in the same way.
local bundledGuide: string? = nil -- filled in by scripts/bundle.luau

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
	return if fs.isFile(file) then readFile(file) else nil
end

-- Whether a module path holds Taro source: a .taro file or a library.
local function isTaro(path: string): boolean
	return path:match("%.taro$") ~= nil or isLibrary(path)
end

-- The module file at a path without its extension, or nil: a file, or a directory's init module.
-- With `loadable`, only a file that Lune loads, which a .taro file is not.
local function moduleAt(base: string, loadable: boolean?): string?
	local suffixes = if loadable
		then { ".luau", ".lua", "/init.luau", "/init.lua" }
		else { ".taro", ".luau", ".lua", "/init.taro", "/init.luau", "/init.lua" }
	for _, suffix in suffixes do
		-- Below a file, isFile raises an error.
		local readable, found = pcall(isFile, base .. suffix)
		if readable and found then
			return base .. suffix
		end
	end
	return nil
end

-- The text of a .luaurc that gives aliases. Its first line tells a later build that it may
-- replace the file.
local configMark = "// Written by taro build."
local function aliasConfig(aliases: {[string]: string}): string
	local names: {string} = {}
	for name in aliases do
		table.insert(names, name)
	end
	table.sort(names)
	local entries: {string} = {}
	for _, name in names do
		table.insert(entries, ("%s: %s"):format(serde.encode("json", name), serde.encode("json", aliases[name])))
	end
	return configMark .. `\n\{"aliases": \{{table.concat(entries, ", ")}}}\n`
end

-- The library that an alias in .luaurc names in a require, or nil.
local findAlias = Aliases.finder({
	directory = workingDirectory,
	isFile = fs.isFile,
	readFile = readFile,
	decodeJson = function(text: string): any
		return serde.decode("json", text)
	end,
})

-- The module file a relative require names, as Luau resolves it, or nil. In an init
-- module, "./" names siblings of its directory and "@self/" names its own directory.
local function resolve(from: string, required: string, loadable: boolean?): string?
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
	return moduleAt(normalize(join(directory, required)), loadable)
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
	local alias = findAlias(from, required)
	if not alias and not required:match("^%.%.?/") then
		error("import-macros expects a relative path such as ./macros, a library such as @taro/test, or an alias from .luaurc, got "
			.. required, 0)
	end
	local base = if alias then alias.path else normalize(join(parent(from), required))
	for _, candidate in { base .. ".taro", base .. "/init.taro" } do
		if isFile(candidate) then
			return readFile(candidate), candidate
		end
	end
	return error("cannot find " .. base .. ".taro", 0)
end

-- The Luau of a file, its source map and its source. Raises "path:line:column: message" on a
-- read or compile error. With `check`, the Luau is for luau-analyze, not to run.
local function compile(path: string, check: boolean?): (string, any, string)
	local readable, source = pcall(function(): string
		if isLibrary(path) then
			return library(path) or error("no such library", 0)
		end
		return readFile(path)
	end)
	if not readable then
		error(path .. ": " .. tostring(source):split("\n")[1], 0)
	end
	local tasks = path:match("[^/]+$") == "tasks.taro"
	local code, map = taro.compileWithMap(source, path, {
		native = native,
		readModule = readModule,
		requires = if tasks then taskRequires else luneLibraries,
		macros = if tasks then { "@taro/task" } else nil,
		globals = inputNames,
		step = if auto then "do __taro_step() end" else nil,
		check = check,
	})
	return code, map, source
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

-- The file of each chunk whose name is not its path: a REPL entry, a module loaded again, or one
-- whose path is too long. Code from before keeps its own chunk name, and so its own positions.
local chunkFiles: {[string]: string} = {}

-- Luau cuts `[string "name"]` to 255 bytes, which leaves 244 for the name, and locateError does
-- not know a cut one. A longer name gets a short one here, with the end of the path: a traceback
-- and an error in a thread show it as it is. The number at its end tells two apart, and from a
-- path: no .taro file has such a name.
local shortened = 0
local function chunkName(name: string): string
	if #name <= 244 then
		return name
	end
	shortened += 1
	local tail = name:sub(-200)
	-- From a folder on, or at least from the start of a character.
	local short = ("...%s#%d"):format(tail:match("/.*$") or (tail:gsub("^[\128-\191]+", "")), shortened)
	chunkFiles[short] = chunkFiles[name] or name
	return short
end

-- Rewrites `[string "path"]:line:` in a runtime error to the .taro position of that line.
local function locateError(message: string, maps: {[string]: any}): string
	return (message:gsub('%[string "(.-)"%]:(%d+):', function(name: string, row: string)
		local map = maps[name]
		name = chunkFiles[name] or name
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

-- Loads the Luau of a compiled file. Code that passes one of Luau's limits, such as 200 locals in a
-- function, raises an error at the .taro position of the line that does, without Lune's stack trace.
local function loadGenerated(code: string, options: {[string]: any}, maps: {[string]: any}): (...any) -> ...any
	local fits, chunk = pcall(luau.load, code, options)
	if fits then
		return chunk
	end
	local message = (tostring(chunk):match("^[^\n]*") :: string):gsub("^syntax error: ", "")
	local at, text = message:match('^(%[string ".-"%]:%d+: )(.*)$')
	if not at then
		error(message, 0)
	end
	local name = text:match("^Out of local registers when trying to allocate (.-):")
	if name then
		text = "too many locals in one function"
			.. (if name:match("^__taro_tmp%d+$") then ", with those that forms such as case and let add inside an expression" else "")
			.. " (Luau's limit is 200)"
	elseif text:find("^Out of upvalue registers") then
		text = "too many names from outside in one function (Luau's limit is 200)"
	elseif text:find("^Out of registers") then
		text = "too many values at once in one function, such as the arguments of a call (Luau's limit is 255)"
	end
	error(locateError(at, maps) .. text, 0)
end

-- A `require` for code loaded from `from`. Relative requires load .taro modules, compiled
-- on first use, and .luau modules; `@taro/` requires load libraries; other paths, such as
-- @lune/fs, use Lune's require.
local loaded: {[string]: any} = {}
-- The module that made each table or function that a module gives. Another module can give the
-- same one, as (require :./other) in its last form does.
local makers: {[any]: string} = setmetatable({}, { __mode = "k" }) :: any
-- Records what a module gave, and gives the value that require returns for it.
local function keep(path: string, value: any): any
	if (type(value) == "table" or type(value) == "function") and not makers[value] then
		makers[value] = path
	end
	loaded[path] = if value == nil then true else value
	return loaded[path]
end
local loading: {[string]: boolean} = {}
local maps: {[string]: any} = {}
-- The source of each loaded chunk, by its name, for the REPL's ,doc and ,find.
local loadedSources: {[string]: string} = {}
local loadFile: (string, boolean?, string?) -> (...any) -> ...any

-- The path of the .taro or .luau module that a require names, or nil if there is none, and the
-- alias that names it. A require of anything else, such as @lune/fs, gives false.
local function modulePath(from: string, required: string, loadable: boolean?): (string? | false, Aliases.Alias?)
	if isLibrary(required) then
		return if library(required) then required else nil
	end
	-- Lune takes a backslash as a slash in a require that names a file.
	required = required:gsub("\\", "/")
	if required:match("^%.%.?/") or required:match("^@self/") or required:lower() == "@self" then
		return resolve(from, required, loadable)
	end
	local alias = findAlias(from, required)
	if alias then
		return moduleAt(alias.path, loadable), alias
	end
	return false
end

-- Whether a require names no module that the program could load, where `path` is what modulePath
-- gives for it. What is not a module file must be one of Lune's modules.
local function isMissing(path: string? | false, required: string): boolean
	if path ~= false then
		return path == nil
	end
	return required:lower():match("^@lune/") == nil or not pcall(require, required)
end

-- The line and column of a byte in a text.
local function lineColumn(text: string, offset: number): (number, number)
	local line, start = 1, 0
	for newline in text:sub(1, offset):gmatch("()\n") do
		line, start = line + 1, newline
	end
	return line, offset - start
end

-- Where a module names the module that `entry` of its Luau requires: at the path of the require form
-- that the compiler made the call from, and otherwise at that form, as a call that a macro gave.
local function requirePlace(path: string, source: string, code: string, map: any, entry: Aliases.Require): (number, number)
	local generatedLine, generatedColumn = lineColumn(code, entry.first)
	local line, column = taro.locate(map, generatedLine, generatedColumn)
	local named: {any} = {}
	local function visit(node: any)
		local head, target = node.items[1], node.items[2]
		if node.kind == "list" and #node.items == 2 and head.kind == "symbol" and head.value == "require"
			and ((target.kind == "string" and target.value == entry.name)
				or (target.kind == "symbol" and target.value == ":" .. entry.name))
		then
			table.insert(named, { form = node, path = target })
		end
		for _, item in node.items do
			visit(item)
		end
	end
	for _, node in Reader.read(source, path, function() end) do
		visit(node)
	end
	for _, found in named do
		if found.form.line == line and found.form.column == column then
			return found.path.line, found.path.column
		end
	end
	return line or 1, column or 1
end

-- The code of the init module at the top of an output, which finds the output's modules with
-- @self/. `placed` gives where each module is, and `leftOut` says which files of the directory the
-- output does not have. Moves the columns of the source map along.
local function selfRequires(from: string, code: string, placed: {[string]: string}, map: any, leftOut: ((within: string) -> boolean)?): string
	local found = Aliases.requires(code)
	for at = #found, 1, -1 do
		local entry = found[at]
		local path = modulePath(from, entry.name)
		local target = if not path then nil elseif isLibrary(path) then ".taro/" .. path:sub(7) .. ".luau" else placed[path]
		-- A file system that takes other spellings of a name reaches the output's file by this one too.
		if path and not target then
			local within = Paths.below(Paths.absolute(path, workingDirectory), Paths.absolute(parent(from), workingDirectory))
			target = if within and not (leftOut and leftOut(within)) then luauName(within) else nil
		end
		if target then
			local literal = ("%q"):format(Aliases.selfName(target))
			if map then
				local line, start = 1, 0
				for newline in code:sub(1, entry.first):gmatch("()\n") do
					line, start = line + 1, newline
				end
				for _, mark in map.lines[line] do
					if mark.column > entry.first - start then
						mark.column += #literal - (entry.last - entry.first + 1)
					end
				end
			end
			code = code:sub(1, entry.first - 1) .. literal .. code:sub(entry.last + 1)
		end
	end
	return code
end

-- With repl --json, standard output holds the replies, so what a program writes goes to these, for
-- the next reply, and the Lune modules that write or read the terminal are replaced.
local printed: {out: {string}, err: {string}} = { out = {}, err = {} }
local hostModules: {[string]: any} = {}
local printers: {[string]: (...any) -> ()} = {}
-- Gives `print` and `warn` other places to write to. Macros run with this script's globals, and
-- loaded code gets the same two functions. The globals are set by code that assigns them, since
-- getfenv would turn off Luau's fast calls.
local function replacePrinters(writers: {[string]: (text: string) -> ()})
	for name, write in writers do
		printers[name] = function(...: any)
			local shown: {string} = {}
			for at = 1, select("#", ...) do
				table.insert(shown, stdio.format((select(at, ...))))
			end
			write(table.concat(shown, " ") .. "\n")
		end
	end
	luau.load("print, warn = ...", { debugName = "taro" })(printers.print, printers.warn)
end
if json and command == "check" then
	-- Standard output holds the result, so what a macro prints goes to standard error.
	replacePrinters({ print = stdio.ewrite, warn = stdio.ewrite })
elseif json then
	local function push(stream: {string}): (text: any) -> ()
		return function(text: any)
			if type(text) ~= "string" and type(text) ~= "number" then
				error("expected a string, got " .. type(text), 2)
			end
			table.insert(stream, tostring(text))
		end
	end
	local function unavailable()
		error("standard input holds the editor's requests", 2)
	end
	replacePrinters({ print = push(printed.out), warn = push(printed.err) })
	local terminal: any = table.clone(stdio :: any)
	terminal.write, terminal.ewrite = push(printed.out), push(printed.err)
	terminal.readLine, terminal.readToEnd, terminal.prompt = unavailable, unavailable, unavailable
	hostModules["@lune/stdio"] = terminal
	local programs: any = table.clone(process :: any)
	programs.exec = function(program: string, arguments: {string}?, options: any): any
		local given = if options then options.stdio else nil
		local streams: any = if type(given) == "table" then table.clone(given) else { stdout = given, stderr = given }
		local kinds = { stdout = streams.stdout, stderr = streams.stderr }
		for name, kind in kinds do
			if kind == "forward" or kind == "inherit" then
				streams[name] = "default"
			end
		end
		local settings: any = table.clone(options or {})
		settings.stdio = streams
		local result: any = table.clone(process.exec(program, arguments, settings) :: any)
		for name, stream in { stdout = printed.out, stderr = printed.err } do
			if kinds[name] == "forward" or kinds[name] == "inherit" then
				table.insert(stream, result[name])
				result[name] = if kinds[name] == "forward" then "" else result[name]
			end
		end
		return result
	end
	programs.exit = function()
		error("process.exit would end the editor's session", 2)
	end
	hostModules["@lune/process"] = programs
end

-- For `taro test --auto`, which calls functions with random arguments: what loaded code has in place
-- of everything that reaches a file, a program, the network or the terminal.
local Trial = {
	-- The module that the call needed and could not have.
	touched = nil :: string?,
	-- Whether the error on its way out is one that the code raised with error or assert.
	raised = false,
	-- The steps that the call may still take, or nil outside a call.
	left = nil :: number?,
	-- The schemas that each file defined, by name.
	schemas = {} :: {[string]: {[string]: any}},
}
-- Modules of Lune that only compute.
local harmless: {[string]: boolean} = { ["@lune/serde"] = true, ["@lune/regex"] = true, ["@lune/datetime"] = true }
function Trial.refuse(name: string): (...any) -> never
	return function(): never
		Trial.touched = name
		return error("uses " .. name, 0)
	end
end
function Trial.module(name: string): any
	local known: {[string]: any} = {}
	if name == "@lune/process" then
		known = { args = {}, env = {}, os = process.os, arch = process.arch, cwd = process.cwd }
	end
	return setmetatable(known, { __index = function()
		return Trial.refuse(name)
	end })
end
Trial.names = {
	__taro_step = function()
		local left = Trial.left
		if left then
			Trial.left = left - 1
			if left <= 0 then
				error("does not end", 0)
			end
		end
	end,
	error = function(message: any, level: number?): never
		-- A value that no clause of a case matches raises through this too. The compiler puts that
		-- call on a line that no form of the source is on: it is a failure of the function, not an
		-- argument that the function refuses.
		local unmatched = false
		if message == "no case matched" and level == nil then
			-- There is no caller to look at where error is itself a coroutine's function.
			local source, line = debug.info(2, "sl")
			local map = if source then maps[source:match('^%[string "(.*)"%]$') or ""] else nil
			local marks = if map then map.lines[line] else nil
			unmatched = marks ~= nil and #marks == 0
		end
		Trial.raised = not unmatched
		-- One level more, for this function.
		return error(message, if level == 0 then 0 else (level or 1) + 1)
	end,
	assert = function(...: any): ...any
		if not (...) then
			Trial.raised = true
		end
		return assert(...)
	end,
	print = function() end,
	warn = function() end,
	getfenv = Trial.refuse("getfenv"),
	setfenv = Trial.refuse("setfenv"),
	loadstring = Trial.refuse("loadstring"),
	_G = {},
	shared = {},
	coroutine = table.clone(coroutine),
} :: {[string]: any}
-- As pcall does, coroutine.resume catches an error.
function Trial.names.coroutine.resume(thread: thread, ...: any): ...any
	local results = table.pack(coroutine.resume(thread, ...))
	if not results[1] then
		Trial.raised = false
	end
	return table.unpack(results, 1, results.n)
end

-- What a module gives when it runs. (script-args) gives the program's arguments, where Lune's
-- process.args holds taro's own.
local function loadModule(path: string, chunk: string?): any
	local result = (loadFile(path, false, chunk)())
	if path == "@taro/script" then
		result["set-script-args"](programArgs)
	end
	return result
end

local function requireFrom(from: string): (string) -> any
	return function(required: string): any
		local path = modulePath(from, required)
		if path == false and auto and not harmless[required:lower()] then
			return Trial.module(required:lower())
		elseif path == false then
			-- Lune ignores case in the names of its modules.
			return hostModules[required:lower()] or require(required)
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
			local ran, result = pcall(function(): any
				return loadModule(path)
			end)
			loading[path] = nil
			if not ran then
				error(result, 0)
			end
			keep(path, result)
		end
		if auto and path == "@taro/schema" then
			-- defschema gives each schema's name to declare.
			local library = table.clone(loaded[path])
			local made: {[string]: any} = Trial.schemas[from] or {}
			Trial.schemas[from] = made
			library.declare = function(name: string): any
				made[name] = loaded[path].declare(name)
				return made[name]
			end
			return library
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
		Trial.raised = false
		results[2] = located(results[2])
	end
	return table.unpack(results, 1, results.n)
end
local function locatingXpcall(f: (...any) -> ...any, handler: (any) -> ...any, ...: any): ...any
	local results = table.pack(xpcall(f, function(message: any): ...any
		return handler(located(message))
	end, ...))
	if not results[1] then
		Trial.raised = false
	end
	return table.unpack(results, 1, results.n)
end
-- The names that loaded code has beside Luau's globals, or in place of them, added to `names`.
local function runtimeNames(names: {[string]: any}, from: string): {[string]: any}
	names.require = requireFrom(from)
	if json then
		names.print, names.warn = printers.print, printers.warn
	end
	if auto then
		for name, value in Trial.names do
			names[name] = value
		end
	end
	names.pcall = locatingPcall
	names.xpcall = locatingXpcall
	return names
end

-- Values for the code being loaded, which takes them with __taro_names, a global that Taro code
-- cannot name.
local handedOver: {[number]: {any}} = {}
local handed = 0
luau.load("__taro_names = ...", { debugName = "taro" })(function(at: number): ...any
	local values = handedOver[at]
	handedOver[at] = nil
	return table.unpack(values)
end)

-- Loads the Luau that Taro compiled, with `names` in scope, for one run. Code with an environment
-- of its own loses Luau's fast calls of built-in functions, and Lune does not compile it to native
-- code, so the names are locals at the top of the code instead. They are not arguments, since
-- `...` holds the program's, and there is no function around the code, since that would change
-- which closures Luau shares. Taro code cannot assign a global, so files stay separate.
-- `interpreted` skips the native code, which takes a few milliseconds to compile.
local function loadCompiled(code: string, debugName: string, names: {[string]: any}, interpreted: boolean?): (...any) -> ...any
	local function uses(name: string): boolean
		return code:find("%f[%w_]" .. name .. "%f[^%w_]") ~= nil
	end
	local keys: {string} = {}
	local values: {any} = {}
	for key, value in names do
		if uses(key) then
			table.insert(keys, key)
			table.insert(values, value)
		end
	end
	-- Code that names getfenv or setfenv can read or replace its environment, so it gets one.
	if not uses("getfenv") and not uses("setfenv") then
		local options = { debugName = debugName, codegenEnabled = not interpreted }
		if #keys == 0 then
			return loadGenerated(code, options, maps)
		end
		-- After --!strict and --!native, which Luau reads only at the start, and on the line of
		-- the first statement, so that the source map's lines hold.
		local start = 1
		while code:sub(start, start + 2) == "--!" do
			start = (code:find("\n", start, true) or #code) + 1
		end
		handed += 1
		local fits, chunk = pcall(luau.load, code:sub(1, start - 1)
			.. ("local %s = __taro_names(%d); "):format(table.concat(keys, ", "), handed) .. code:sub(start), options)
		if fits then
			handedOver[handed] = values
			return chunk
		end
		-- The code has as many locals as a function can hold, or an error that it has without them.
	end
	return loadGenerated(code, { debugName = debugName, environment = names }, maps)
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
-- .lua, so a script run through a #! line needs no extension. `chunk` names the chunk, by
-- default as the file.
loadFile = function(path: string, script: boolean?, chunk: string?): (...any) -> ...any
	local name = chunkName(chunk or path)
	local code: string
	if isTaro(path) or (script and not path:match("%.luau?$")) then
		code, maps[name], loadedSources[name] = compile(path)
	else
		code = fs.readFile(path)
		loadedSources[name] = code
	end
	local names = runtimeNames(if script then inputGlobals() else {}, path)
	-- "=" shows the rest as it is. Without it, Luau shows a name that starts with "@", such as
	-- @taro/core, without the [string "..."] that locateError looks for.
	local debugName = ('=[string "%s"]'):format(name)
	if maps[name] then
		-- @taro/core is called in loops; the other libraries run programs, tasks and tests.
		return loadCompiled(code, debugName, names, isLibrary(path) and path ~= "@taro/core")
	end
	-- Luau code can assign globals, which an environment keeps to the file.
	return luau.load(code, { debugName = debugName, environment = names })
end

-- Values from `first` on, as the REPL shows them: strings quoted.
local function shownValues(values: {n: number, [number]: any}, first: number): {string}
	local shown: {string} = {}
	for at = first, values.n do
		table.insert(shown, if type(values[at]) == "string" then ("%q"):format(values[at]) else stdio.format(values[at]))
	end
	return shown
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

-- Whether an error from compiling `path` only says that the input stopped early, and not that a
-- module it imports macros from does.
local function incomplete(message: string, path: string): boolean
	if message:sub(1, #path + 1) ~= path .. ":" then
		return false
	end
	for _, problem in Recover.split(message) do
		if not (problem:find(": unclosed ", 1, true) or problem:find(": unterminated string", 1, true)
			or problem:find(": expected a form after ", 1, true)) then
			return false
		end
	end
	return true
end

-- Runs code of the program and gives what pcall gives. Its error ends the process at once, whatever
-- is pending, and `context` says where it happened. After the program has run, this script returns,
-- since process.exit would drop its pending timers, threads and servers: Lune goes on while there
-- are any, and gives the exit code.
local function runProgram(context: string, code: (...any) -> ...any, ...: any): {n: number, [number]: any}
	local results = table.pack(pcall(code, ...))
	if not results[1] then
		exitWith(context .. locateError(tostring(results[2]), maps), 1)
	end
	return results
end

if command == "guide" then
	local text = bundledGuide or fs.readFile(join(sourceDirectory, "docs/guide.md"))
	-- Without what is for the tests, and with links that work away from the repository.
	text = text:gsub("<!%-%- doctest: .- %-%->\n", "")
	text = text:gsub("%]%(reference%.md", "](https://github.com/fino-run/taro/blob/v" .. version .. "/docs/reference.md")
	stdio.write(text)
	process.exit(0)
end

if command == "new" then
	local directory = trim(given :: string)
	local function refuse(reason: string): never
		return exitWith("taro new: " .. reason, 1)
	end
	local name = Paths.absolute(directory, workingDirectory):match("[^/]*$") :: string
	if not name:match("^[%w_%-][%w._%-]*$") then
		refuse(name .. " cannot name a project; use letters, digits, -, _ and .")
	elseif newLibrary and table.find({ "taro", "lune", "self", "init" }, name:lower()) then
		-- The library's README uses the name as an alias, which these cannot be.
		refuse(name .. " cannot name a library")
	end
	-- Lune's errors do not name the path, and hold a stack trace.
	local path = directory
	local written, problem = pcall(function()
		if fs.isFile(directory) then
			refuse(directory .. " is a file")
		elseif fs.isDir(directory) then
			for _, entry in fs.readDir(directory) do
				if entry ~= ".git" then
					refuse(directory .. " is not empty")
				end
			end
		end
		for _, file in Scaffold.files(name, if newLibrary then "lib" else "app", version) do
			path = join(directory, file.path)
			fs.writeDir(parent(path))
			fs.writeFile(path, file.text)
			stdio.write("created " .. path .. "\n")
		end
	end)
	if not written then
		refuse("cannot write " .. path .. ": " .. (tostring(problem):match("^[^\n]*") :: string))
	end
	process.exit(0)
end

if command == "add" and addsApi then
	local directory = normalize(given :: string)
	local function refuse(reason: string): never
		return exitWith("taro add api: " .. reason, 1)
	end
	if fs.isFile(directory) then
		refuse(directory .. " is a file; name a directory")
	end
	-- The modules that are there already, by the name of the file.
	local before: {[string]: string}, found: {string} = {}, {}
	for _, name in if fs.isDir(directory) then fs.readDir(directory) else {} do
		local path = join(directory, name)
		if name:match("%.taro$") and fs.isFile(path) then
			before[name] = asWritten(fs.readFile(path))
			table.insert(found, name)
		end
	end
	table.sort(found)
	local from: string? = programArgs[1]
	for _, name in found do
		from = from or (if OpenApi.isGenerated(before[name]) then OpenApi.sourceOf(before[name]) else nil)
	end
	if not from then
		refuse("give the OpenAPI description, a file or its address, after the directory")
	end
	local text: string
	if (from :: string):match("^https?://") then
		local reached, answer = pcall(function(): any
			return requireFrom("taro add api")("@taro/http").request({ url = from :: string, method = "GET", headers = {} })
		end)
		if not reached or not answer.ok then
			refuse(("cannot get %s: %s"):format(from :: string,
				if reached then answer.status .. " " .. answer.message else tostring(answer):split("\n")[1]))
		end
		text = answer.body
	elseif fs.isFile(from :: string) then
		text = fs.readFile(from :: string)
	else
		refuse("cannot read " .. from :: string)
	end
	text = Reader.unmarked(text)
	-- JSON is YAML too, but much faster to read as JSON. Lune 0.10.4 reads a quoted "null", "true" or
	-- "1" in YAML as if it had no quotes, so those get a mark that is taken off again.
	local decoded, description: any
	if text:match("^%s*{") then
		decoded, description = pcall(serde.decode, "json", text)
	else
		local mark = "\u{E000}"
		local function unmarked(value: any): any
			if type(value) == "string" then
				return (value:gsub(mark, ""))
			elseif type(value) ~= "table" then
				return value
			end
			local plain: any = {}
			for key, item in value do
				plain[unmarked(key)] = unmarked(item)
			end
			return plain
		end
		decoded, description = pcall(serde.decode, "yaml", (text:gsub("(['\"])([%w%.%+%-~]*)%1", "%1" .. mark .. "%2%1")))
		description = unmarked(description)
	end
	if not decoded or type(description) ~= "table" then
		refuse(from :: string .. " is not JSON or YAML")
	elseif not tostring(description.openapi):match("^3%.") then
		refuse(from :: string .. (if description.swagger then " is a Swagger 2 description; convert it to OpenAPI 3 first" else " is not an OpenAPI 3 description"))
	end
	local modules, left = OpenApi.generate({ path = directory, from = from :: string, description = description })
	if #modules == 0 then
		refuse(from :: string .. " has no endpoints")
	end
	for _, module in modules do
		if before[module.name] and not OpenApi.isGenerated(before[module.name]) then
			refuse(join(directory, module.name) .. " was not written by taro add api; name another directory")
		end
	end
	local functions, lines = 0, {}
	local totals = { 0, 0, 0 }
	for _, module in modules do
		functions += module.functions
		local path = join(directory, module.name)
		if before[module.name] == nil and next(before) ~= nil then
			table.insert(lines, "new: " .. path)
		elseif before[module.name] then
			local changes, added, gone, changed = Mcp.compare(before[module.name], module.text)
			for at, count in { added, gone, changed } do
				totals[at] += count
			end
			if #changes > 0 then
				table.insert(lines, path)
				table.move(changes, 1, #changes, #lines + 1, lines)
			end
		end
	end
	for _, name in found do
		local kept = false
		for _, module in modules do
			kept = kept or module.name == name
		end
		if not kept and OpenApi.isGenerated(before[name]) then
			table.insert(lines, "not in the description any more: " .. join(directory, name))
		end
	end
	local saved = pcall(function()
		fs.writeDir(directory)
		for _, module in modules do
			if before[module.name] ~= module.text then
				fs.writeFile(join(directory, module.name), module.text)
			end
		end
	end)
	if not saved then
		refuse("cannot write to " .. directory)
	end
	stdio.write(("%s: %d %s, %d %s%s\n"):format(directory, #modules, if #modules == 1 then "module" else "modules",
		functions, if functions == 1 then "function" else "functions",
		if next(before) == nil then "" elseif #lines == 0 then ", no changes"
			else (", %d new, %d gone, %d changed"):format(totals[1], totals[2], totals[3])))
	for _, line in lines do
		stdio.write(line .. "\n")
	end
	for _, reason in left do
		stdio.write("left out: " .. reason .. "\n")
	end
	process.exit(0)
end

if command == "add" then
	local path = normalize(given :: string)
	local function refuse(reason: string): never
		return exitWith("taro add mcp: " .. reason, 1)
	end
	if not path:match("%.taro$") then
		refuse(path .. " is not the name of a .taro file")
	end
	local readable, before = pcall(function(): string?
		return if fs.isFile(path) then asWritten(fs.readFile(path)) else nil
	end)
	if not readable then
		refuse("cannot read " .. path)
	elseif before and not Mcp.isGenerated(before) then
		refuse(path .. " was not written by taro add mcp; name another file")
	end
	local start: Mcp.Command? = nil
	-- Headers for this run. They can hold a key, so the module does not get them.
	local headers: {[string]: string} = {}
	local function readHeaders(from: number)
		for at = from, #programArgs, 2 do
			local name, value = (programArgs[at + 1] or ""):match("^([^:%s]+):%s*(.*)$")
			if programArgs[at] ~= "--header" or not name then
				refuse('after the address, only --header "name: value" can follow')
			end
			headers[name] = value
		end
	end
	if (programArgs[1] or ""):match("^https?://") then
		start = { command = "", args = {}, url = programArgs[1] }
		readHeaders(2)
	elseif programArgs[1] == "--header" then
		start = if before then Mcp.command(before, path) else nil
		if not start or not start.url then
			refuse("--header is for a server at an address; give the address before it")
		end
		readHeaders(1)
	elseif programArgs[1] then
		start = { command = programArgs[1], args = table.move(programArgs, 2, #programArgs, 1, {}) }
	elseif before then
		start = Mcp.command(before, path)
	end
	if not start then
		refuse(if before then path .. " does not say how to reach the server; give its command or its address after the file"
			else "give the command that starts the server, or its address, after the file")
	end
	local text, count
	local asked, problem = pcall(function()
		requireFrom("taro add mcp")("@taro/mcp")["with-client"](if start.url then { url = start.url, headers = headers } else start, function(client: any)
			local tools = client["list-tools"]()
			count = #tools
			text = Mcp.generate({
				path = path, command = start :: Mcp.Command, name = client.name, version = client.version, tools = tools,
				encode = function(value: any): string
					return serde.encode("json", value)
				end,
			})
		end)
	end)
	if not asked then
		refuse((tostring(problem):match("^(.-)\nstack traceback:") or tostring(problem)) :: string)
	end
	local saved = pcall(function()
		fs.writeDir(parent(path))
		fs.writeFile(path, text)
	end)
	if not saved then
		refuse("cannot write " .. path)
	end
	local summary = ("%s: %d %s"):format(path, count, if count == 1 then "tool" else "tools")
	if before then
		local lines, added, gone, changed = Mcp.compare(before, text)
		stdio.write(summary .. (if #lines == 0 then ", no changes" else (", %d new, %d gone, %d changed"):format(added, gone, changed)) .. "\n")
		for _, line in lines do
			stdio.write(line .. "\n")
		end
	else
		stdio.write(summary .. "\n")
	end
	process.exit(0)
end

if command == "repl" then
	local state: taro.Repl = { bindings = {}, macros = {} }
	-- The values of top-level names, in each scope: one for each file that entries come
	-- from, since a relative require starts there.
	local values: {[string]: any} = {}
	local scopes: {[string]: any} = {}
	local inputs = 0
	-- Compiles an entry and gives a function that runs it. Each has its own chunk name, since a
	-- later entry can call a function from an earlier one. locateError shows the name of its file,
	-- "repl" for what was typed.
	local function enter(source: string, file: string?): () -> ...any
		local path = if file then Paths.trim(file) else "repl"
		local code, map = taro.compileWithMap(source, path,
			{ native = native, readModule = readModule, repl = state, requires = luneLibraries })
		inputs += 1
		local name = "repl#" .. inputs
		maps[name], loadedSources[name], chunkFiles[name] = map, source, path
		scopes[path] = scopes[path] or runtimeNames({ __taro_repl = values }, path)
		return loadCompiled(code, name, scopes[path])
	end
	-- Gives a table the contents and metatable of another, so that names bound to it see them.
	-- false, with no change, if either is not a table that allows this.
	local function replace(old: any, new: any): boolean
		if type(old) ~= "table" or type(new) ~= "table" or table.isfrozen(old) then
			return false
		end
		-- A locked metatable cannot be moved: setmetatable raises an error for one.
		local meta = getmetatable(new)
		if not pcall(setmetatable, new, meta) or not pcall(setmetatable, old, nil) then
			return false
		end
		table.clear(old)
		for key, item in next, new do
			old[key] = item
		end
		setmetatable(old, meta)
		return true
	end
	local reloads = 0
	local names = taro.globalNames()
	for name in luneLibraries do
		table.insert(names, name)
	end
	local host: Repl.Host = {
		state = state,
		globals = names,
		evaluate = function(source: string): any
			return (enter(source)())
		end,
		compile = function(source: string, file: string?): string
			local code = taro.compile(source, if file then Paths.trim(file) else "repl", {
				native = native,
				readModule = readModule,
				repl = { bindings = state.bindings, macros = state.macros, session = state.session, preview = true },
				requires = luneLibraries,
			})
			return (code:gsub("^%-%-!strict\n", ""):gsub("\n$", ""))
		end,
		locate = function(chunk: string, line: number): {Repl.Place}
			local name = chunk:match('^%[string "(.*)"%]$') or ""
			local source = loadedSources[name]
			if not source then
				return {}
			end
			local path = chunkFiles[name] or name
			local places: {Repl.Place} = {}
			for _, position in if maps[name] then taro.positions(maps[name], line) else { { line = line, column = 1 } } do
				table.insert(places, { path = path, source = source, line = position.line, column = position.column })
			end
			return places
		end,
		reload = function(path: string?, value: any): string?
			local file = if path then modulePath("repl", path) or nil elseif value ~= nil then makers[value] else nil
			if not file or loaded[file] == nil then
				return nil
			end
			assert(file)
			reloads += 1
			local chunk = file .. "#" .. reloads
			chunkFiles[chunk] = file
			local old = loaded[file]
			local new = loadModule(file, chunk)
			if rawequal(old, new) or (makers[old] == file and replace(old, new)) then
				return "reloaded " .. file
			end
			keep(file, new)
			return "reloaded " .. file .. "; require it again to use the new value"
		end,
		reset = function()
			table.clear(state.bindings)
			table.clear(state.macros)
			table.clear(loaded)
			table.clear(values)
		end,
	}
	if json then
		local editorHost: any = table.clone(host :: any)
		editorHost.version = version
		editorHost.decodeJson = function(text: string): any
			return serde.decode("json", text)
		end
		editorHost.load = function(source: string, file: string?): () -> {string}
			local chunk = enter(source, file)
			return function(): {string}
				return shownValues(table.pack(chunk()), 1)
			end
		end
		editorHost.printed = function(): (string, string)
			local out, err = table.concat(printed.out), table.concat(printed.err)
			table.clear(printed.out)
			table.clear(printed.err)
			return out, err
		end
		editorHost.describe = function(problem: any): string
			return locateError(tostring(problem), maps)
		end
		editorHost.incomplete = function(problem: string, file: string?): boolean
			return incomplete(problem, if file then Paths.trim(file) else "repl")
		end
		while true do
			-- A line that is not UTF-8 raises an error, and the next call reads the next line.
			local read, line = pcall(stdio.readLine)
			if line == "" then
				break
			elseif not read or line:find("%S") then
				stdio.write(Protocol.reply(editorHost :: Protocol.Host, line) .. "\n")
			end
		end
		process.exit(0)
	end
	stdio.write("Taro " .. version .. " (Ctrl-D to exit, ,help for commands)\n")
	local buffer = ""
	while true do
		stdio.write(if buffer == "" then "taro> " else "  ... ")
		-- readLine keeps the newline, so it returns "" only at the end of input.
		local line = stdio.readLine()
		if line == "" then
			stdio.write("\n")
			break
		end
		buffer ..= line
		if not buffer:find("%S") then
			buffer = ""
			continue
		end
		if Repl.parse(buffer) then
			local ran, text = pcall(Repl.run, host, buffer)
			if not ran and Repl.parse(buffer) == "compile" and incomplete(tostring(text), "repl") then
				continue
			end
			buffer = ""
			if not ran then
				stdio.ewrite(locateError(tostring(text), maps) .. "\n")
			elseif text then
				stdio.write(text .. "\n")
			end
			continue
		end
		local compiled, chunk = pcall(enter, buffer)
		if not compiled and incomplete(tostring(chunk), "repl") then
			continue
		end
		buffer = ""
		if not compiled then
			stdio.ewrite(Diagnostics.briefText(tostring(chunk)) .. "\n")
			continue
		end
		local results = table.pack(pcall(chunk))
		if not results[1] then
			stdio.ewrite(locateError(tostring(results[2]), maps) .. "\n")
		elseif results.n > 1 then
			stdio.write(table.concat(shownValues(results, 2), "\t") .. "\n")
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
	local chunk = attempt(function()
		return loadCompiled(code, name, runtimeNames(inputGlobals(), name))
	end)
	local results = runProgram("", chunk, table.unpack(programArgs))
	if writeLines then
		printLines(results)
	elseif command == "eval" and (results.n > 2 or (results.n == 2 and results[2] ~= nil)) then
		stdio.write(table.concat(shownValues(results, 2), "\t") .. "\n")
	end
	return
end

-- How long a test may stand in a coroutine.yield of its own before the run says where.
local stuckAfter = 2

-- One thread loads the files and runs the tests, so that what a file keeps under (coroutine.running)
-- is the thread of its tests. handOver marks a resume with the next piece: a test may resume it too.
local worker: thread? = nil
local handOver = {}
local function serve(mark: any, piece: any)
	while true do
		if mark == handOver then
			piece()
		end
		mark, piece = coroutine.yield()
	end
end

-- Runs `work` in that thread and gives what pcall gives of it. While the thread stands in a yield of
-- the test's own, another raises an error, once: Lune prints it, and exits with 1 if the run ends there.
local function watched(what: string, work: (...any) -> ...any, ...: any): (boolean, ...any)
	local here, waits = coroutine.running(), false
	local results: any, arguments = nil, table.pack(...)
	if not worker or coroutine.status(worker) == "dead" then
		worker = coroutine.create(serve)
	end
	local thread = worker :: thread
	task.spawn(thread, handOver, function()
		results = table.pack(pcall(work, table.unpack(arguments, 1, arguments.n)))
		if waits then
			task.defer(here) -- once the thread waits for its next piece
		end
	end)
	if not results then
		waits = true
		task.spawn(function()
			local since: number? = nil
			while not results do
				-- A thread that finishes sets its result first, so a dead one without was cancelled.
				if coroutine.status(thread) == "dead" then
					table.clear(loading) -- of the requires that it was in
					pcall(function() loaded["@taro/test"]["reset-testing"]() end) -- and of testing
					results = table.pack(false, "its thread was cancelled")
					task.spawn(here)
					return
				end
				local yields = coroutine.status(thread) == "suspended" and debug.info(thread, 0, "f") == coroutine.yield
				if yields then
					-- Not a call of Lune, which has this mark, nor within of @taro/mcp, which has a timer.
					local source = debug.info(thread, 1, "s")
					yields = source ~= "__mlua_async_poll"
						and not (source == '[string "@taro/mcp"]' and debug.info(thread, 1, "n") == "within")
				end
				if not yields then
					since = nil
				elseif not since then
					since = os.clock()
				elseif os.clock() - since >= stuckAfter then
					-- The place is the first frame of loaded code that is no library, where there is one.
					local place, level = "", 1
					repeat
						local source, line = debug.info(thread, level, "sl")
						level += 1
						if source and source:find('^%[string "') and not source:find('^%[string "@taro/') then
							place = ("%s:%d: "):format(source, line)
						end
					until place ~= "" or not source
					task.spawn(error, locateError(("%s%s waits in coroutine.yield. Where nothing resumes it, the run ends here, and the tests after it do not run")
						:format(place, what), maps), 0)
					return
				end
				task.wait(0.05)
			end
		end)
		coroutine.yield()
	end
	return table.unpack(results, 1, results.n)
end

if command == "test" and auto then
	local autoTests = requireFrom("test")("@taro/auto")
	local files = attempt(function()
		return taroFiles(if #testPaths > 0 then testPaths else { "." })
	end)
	local ran, failed, skipped, broken = 0, 0, 0, 0
	-- Text of an error for a report: its first line, at its place in the .taro file.
	local function text(problem: any): string
		return (locateError(tostring(problem), maps):match("^[^\n]*"))
	end
	for _, file in files do
		if file:match("[_%-]test%.taro$") or file:match("[^/]+$") == "tasks.taro" then
			continue
		end
		-- Nothing that another file did stays.
		Trial.touched, Trial.schemas = nil, {}
		table.clear(loaded)
		local ok, module, cases, others = watched("loading " .. file, function(): (any, {Auto.Case}, {Auto.Skipped})
			local module = loadModule(file)
			local cases, others = Auto.casesOf(file, fs.readFile(file), {
				read = readModule,
				schema = function(path: string, name: string): any
					return if Trial.schemas[path] then Trial.schemas[path][name] else nil
				end,
			})
			return module, cases, others
		end)
		if not ok then
			if Trial.touched then
				stdio.write(("skipped %s: uses %s when it loads\n"):format(file, Trial.touched :: string))
			else
				broken += 1
				stdio.write(("ERROR %s\n  %s\n"):format(file, text(module)))
			end
			continue
		end
		for _, case in cases do
			if testMatch and not case.name:find(testMatch, 1, true) then
				continue
			end
			local f = module[case.name]
			local reported, report = watched("a call of " .. case.name, autoTests["test-function"], case, function(given: {any}, count: number): any
				Trial.touched, Trial.raised, Trial.left = nil, false, 5000000
				local results = table.pack(pcall(f, table.unpack(given, 1, count)))
				local ended = Trial.left :: number > 0
				Trial.left = nil
				if Trial.touched then
					return { kind = "touched", message = "uses " .. Trial.touched :: string, results = {} }
				elseif not ended then
					return { kind = "endless", message = "", results = {} }
				elseif results[1] then
					return { kind = "gave", message = "", results = table.move(results, 2, results.n, 1, {}) }
				end
				local problem = results[2]
				return { kind = if Trial.raised then "raised" else "failed", message = text(problem), results = {} }
			end, firstSeed, 300)
			if not reported then
				error(report, 0)
			end
			if report.skipped then
				table.insert(others, { name = case.name, reason = report.skipped })
			else
				ran += 1
			end
			if report.call then
				failed += 1
				stdio.write(("FAIL %s: %s\n  %s\n"):format(file, report.call, report.message))
			end
		end
		for _, other in others do
			if not testMatch or other.name:find(testMatch, 1, true) then
				skipped += 1
				stdio.write(("skipped %s: %s %s\n"):format(file, other.name, other.reason))
			end
		end
	end
	stdio.write(("%d function%s, %d passed, %d failed, %d skipped%s; seed %d\n"):format(ran, if ran == 1 then "" else "s",
		ran - failed, failed, skipped, if broken > 0 then (", %d did not load"):format(broken) else "", firstSeed))
	process.exit(if failed > 0 or broken > 0 or ran == 0 then 1 else 0)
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
		local loaded, problem = watched("loading " .. file, function()
			loadFile(file)()
		end)
		if not loaded then
			broken += 1
			local text = Diagnostics.briefText(locateError(tostring(problem), maps))
			stdio.write(("ERROR %s\n  %s\n"):format(file, (text:gsub("\n", "\n  "))))
			continue
		end
		for at = first, #tests do
			local entry = tests[at]
			if testMatch and not entry.name:find(testMatch, 1, true) then
				continue
			end
			ran += 1
			local ok, err = watched("the test " .. entry.name, entry.test)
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
	runProgram("", chunk)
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
		local context = ("task %s: "):format(entry.name)
		if index == #order then
			runProgram(context, entry.run, table.unpack(programArgs))
		else
			runProgram(context, entry.run)
		end
	end
	return
end

local input = trim(given :: string)
local isDirectory = holds(fs.isDir, input)

-- Notes a directory in `set` by what is the same however its path is spelled, its times and what is
-- in it, and gives the path under which it was noted before. `path` is noted where `note` is true.
local function noted(set: {[string]: {{any}}}, path: string, note: boolean?): string?
	-- fs.metadata of a device writes a panic to standard error.
	if not holds(fs.isDir, path) then
		return nil
	end
	local read, names, modified, created = pcall(function(): (string, any, any)
		local metadata = fs.metadata(path)
		local names = fs.readDir(path)
		table.sort(names)
		return table.concat(names, "/"), metadata.modifiedAt or false, metadata.createdAt or false
	end)
	if not read then
		return nil
	end
	local bucket = set[names] or {}
	for _, entry in bucket do
		if entry[1] == modified and entry[2] == created then
			return entry[3]
		end
	end
	if note then
		table.insert(bucket, { modified, created, path })
		set[names] = bucket
	end
	return nil
end

local function fileName(path: string): string
	return path:match("[^/]*$") :: string
end

-- Whether two paths name one file, whatever link leads to it. Lune does not say which file a path
-- names, so files with the same times and contents are taken for one, as are files of one name in
-- directories that look the same.
local function sameFile(first: string, second: string): boolean
	-- A path below a file is an error, and names no file. Lune writes a panic to standard error
	-- where metadata meets a device or a pipe, so only files are asked for theirs.
	local read, files = pcall(function(): boolean
		return fs.isFile(first) and fs.isFile(second)
	end)
	if not read or not files then
		return false
	end
	local compared, alike = pcall(function(): boolean
		local one, other = fs.metadata(first), fs.metadata(second)
		-- A DateTime is compared at the full precision of the file system.
		return one.modifiedAt == other.modifiedAt and one.createdAt == other.createdAt
			and fs.readFile(first) == fs.readFile(second)
	end)
	if compared and alike then
		return true
	end
	local directories: {[string]: {{any}}} = {}
	noted(directories, parent(first), true)
	return fileName(first) == fileName(second) and noted(directories, parent(second)) ~= nil
end

-- Whether two paths name one directory. Lune does not say which directory a path names, so two
-- that look the same, with the same entries, modification time and creation time, are taken for
-- one, as sameFile takes two files alike for one: a copy that keeps all three is refused too.
local function sameDirectory(first: string, second: string): boolean
	if Paths.absolute(first, workingDirectory) == Paths.absolute(second, workingDirectory) then
		return true
	end
	local directories: {[string]: {{any}}} = {}
	noted(directories, first, true)
	return noted(directories, second) ~= nil
end

-- Every file below `root`, hidden ones too, but for those below the path of `out`. A directory that
-- cannot be read holds none, and one that `root` is in is not entered: a link can lead back up.
-- A link can make the output a directory of the source, which is then entered like any other.
local function everyFile(root: string, out: string): {string}
	local skipped = Paths.absolute(out, workingDirectory)
	local visited: {[string]: {{any}}} = {}
	local above = Paths.absolute(root, workingDirectory)
	while parent(above) ~= above and parent(above) ~= "." do
		above = parent(above)
		noted(visited, if above == "" then "/" else above, true)
	end
	local found: {string} = {}
	local function visit(directory: string)
		local listed, names = pcall(fs.readDir, directory)
		if not listed or noted(visited, directory, true) then
			return
		end
		for _, name in names do
			local below = join(directory, name)
			local read, deeper = pcall(fs.isDir, below)
			if read and deeper then
				if Paths.absolute(below, workingDirectory) ~= skipped then
					visit(below)
				end
			else
				table.insert(found, below)
			end
		end
	end
	visit(root)
	return found
end

-- Decides, before anything is written or removed, what a build may do. It ends the command where
-- a planned path is a file of the source whose bytes would change, and gives the planned files
-- that hold their bytes already, which are left. `sources` is asked only where a file would change.
local function unchanged(writes: {{path: string, text: string}}, removals: {string}, sources: () -> {string}): {[string]: boolean}
	local left: {[string]: boolean} = {}
	local changes: {{path: string, verb: string}} = {}
	local function isThere(path: string): boolean
		local read, found = pcall(fs.isFile, path)
		return read and found
	end
	for _, file in writes do
		-- Only a file is read: a device or a pipe is written to.
		if isThere(file.path) then
			local read, text = pcall(fs.readFile, file.path)
			if read and text == file.text then
				left[file.path] = true
			else
				table.insert(changes, { path = file.path, verb = "replace" })
			end
		end
	end
	for _, path in removals do
		table.insert(changes, { path = path, verb = "remove" })
	end
	if #changes == 0 then
		return left
	end
	local function modified(path: string): number
		local read, at = pcall(function(): number
			return fs.metadata(path).modifiedAt.unixTimestampMillis
		end)
		return if read then at else -1
	end
	local named: {[string]: {string}} = {}
	local timed: {[number]: {string}} = {}
	local listed = sources()
	table.sort(listed)
	for _, source in listed do
		if not isThere(source) then
			continue
		end
		local name, at = fileName(source), modified(source)
		named[name] = named[name] or {}
		table.insert(named[name], source)
		timed[at] = timed[at] or {}
		table.insert(timed[at], source)
	end
	for _, change in changes do
		for _, candidates in { timed[modified(change.path)] or {}, named[fileName(change.path)] or {} } do
			for _, source in candidates do
				if sameFile(change.path, source) then
					exitWith(("%s: the output would %s %s, a file of the source; choose another path")
						:format(change.path, change.verb, source), 1)
				end
			end
		end
	end
	return left
end

local function sourcesRead(): {string}
	local sources: {string} = {}
	for path in filesRead do
		-- A .luaurc that a build wrote is output, wherever it is read from. One in the source
		-- directory is found there as any file of it.
		local read, text = pcall(fs.readFile, path)
		if not (read and fileName(path) == ".luaurc" and Reader.unmarked(text):sub(1, #configMark) == configMark) then
			table.insert(sources, path)
		end
	end
	return sources
end

-- Writes the file of a build of one file, or of -c -o.
local function writeOutput(path: string, text: string)
	if not unchanged({ { path = path, text = text } }, {}, sourcesRead)[path] then
		fs.writeDir(parent(path))
		fs.writeFile(path, text)
	end
end

-- Ends the command, before it writes, where the output would replace Taro source. A directory that
-- is built writes into its output, whatever the name of that is.
local function refuseSource(out: string)
	if sameFile(input, out) then
		exitWith(out .. ": the output is the input file; choose another path", 1)
	elseif isDirectory and sameDirectory(input, out) then
		exitWith(out .. ": the output is the input directory; choose another path", 1)
	-- Windows drops the dots and spaces that end a name.
	elseif not isDirectory and out:lower():gsub("[. ]+$", ""):match("%.taro$") then
		exitWith(out .. ": an output that ends in .taro would be Taro source; choose another path", 1)
	end
end

if command == "print" then
	if output then
		refuseSource(trim(output))
	end
	local code = attempt(function()
		return (compile(input))
	end)
	if output then
		attempt(function()
			writeOutput(trim(output), code)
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
	local results = runProgram("", chunk, table.unpack(programArgs))
	if writeLines then
		printLines(results)
	end
	return
end


if command == "build" then
	local out = trim(output :: string)
	refuseSource(out)
	-- `...` holds a script's arguments under `taro file.taro`, but Lune passes a file none.
	local warnings: {string} = {}
	-- The source and source map of each .taro module that is compiled, by its path.
	local compiled: {[string]: {source: string, map: any}} = {}
	-- The requires that the output cannot keep.
	local lost: {string} = {}
	local function lose(from: string, code: string, entry: Aliases.Require, why: string)
		local module = compiled[from]
		local line, column = requirePlace(from, module.source, code, module.map, entry)
		table.insert(lost, ("%s:%d:%d: %s"):format(from, line, column, why))
	end
	local function refuseLost()
		if #lost > 0 then
			error(table.concat(lost, "\n"), 0)
		end
	end
	local function compileScript(path: string): string
		local code, map, source = compile(path)
		compiled[path] = { source = source, map = map }
		local at = map.arguments
		if at then
			-- A build of one file cannot include the library.
			table.insert(warnings, ("%s:%d:%d: warning: ... is empty when Lune runs the built file; use (script-args) from @taro/script%s\n")
				:format(path, at.line, at.column, if isDirectory then "" else " and build the file's directory"))
		end
		return code
	end
	local built = attempt(function()
		if not isDirectory then
			local code = compileScript(input)
			for _, entry in if Aliases.bindsRequire(compiled[input].source, input) then {} else Aliases.requires(code) do
				local required = entry.name
				-- A require may name a module that the output reaches and the source does not, such as one
				-- beside the output or in its .luaurc.
				if isMissing((modulePath(input, required)), required) and isMissing((modulePath(out, required, true)), required) then
					lose(input, code, entry, "cannot find module " .. required)
				end
			end
			refuseLost()
			for _, entry in Aliases.requires(code) do
				local required = entry.name
				local path, alias = modulePath(input, required)
				if path and (alias or isLibrary(required)) then
					error(("%s: requires %s; build its directory to include the library"):format(input, required), 0)
				end
			end
			writeOutput(out, code)
			return 1
		end
		-- Compile everything before writing, so a compile error leaves no partial build.
		-- Luau files are copied, so that the output tree runs on its own.
		local files: {{path: string, target: string, code: string}} = {}
		local origins: {[string]: string} = {}
		local count = 0
		-- Where each module goes, relative to out, by its path.
		local placed: {[string]: string} = {}
		local function add(source: string, target: string, code: string)
			if origins[target] then
				error(("%s: %s would also be written by %s"):format(source, join(out, target), origins[target]), 0)
			end
			origins[target] = source
			table.insert(files, { path = source, target = target, code = code })
		end
		-- Where `out` is inside the directory that is built, which is not among its files.
		local skipped = Paths.below(Paths.absolute(out, workingDirectory), Paths.absolute(input, workingDirectory))
		for _, relative in walk(input, if skipped then join(input, skipped) else out) do
			local source = join(input, relative)
			if relative:match("%.taro$") then
				placed[source] = luauName(relative)
				add(source, luauName(relative), compileScript(source))
				count += 1
			elseif relative:match("%.luau?$") then
				placed[source] = relative
				add(source, relative, readFile(source))
			end
		end
		-- The modules outside the directory that an alias reaches, and the requires that reach them.
		local copies: {{path: string, code: string}} = {}
		local edges: {Aliases.Edge} = {}
		local reached: {[string]: boolean} = {}
		-- Libraries the output requires go in out/.taro, reached through an alias in out/.luaurc.
		local libraries: {[string]: boolean} = {}
		-- Whether walk leaves out a file, by its path below `input`: one that is hidden, or in `out`.
		local function leftOut(within: string): boolean
			for _, part in within:split("/") do
				if part:sub(1, 1) == "." then
					return true
				end
			end
			return skipped ~= nil and Paths.below(within, skipped) ~= nil
		end
		local function follow(from: string, code: string, copied: boolean)
			-- A module that binds require may call what it bound: nothing that it names is missing.
			local module = compiled[from]
			local imports = module ~= nil and not Aliases.bindsRequire(module.source, from)
			for _, entry in Aliases.requires(code) do
				local required = entry.name
				local path, alias = modulePath(from, required)
				-- Luau code may expect a module to be missing, as an optional dependency.
				if imports then
					local why: string? = nil
					if isMissing(path, required) then
						why = "cannot find module " .. required
					elseif path and not copied and not alias and not isLibrary(path) then
						-- A relative path has to name the same module from where this one goes. The one at the
						-- top reaches the others through @self/; see selfRequires.
						local within = Paths.below(Paths.absolute(path, workingDirectory), Paths.absolute(input, workingDirectory))
						local named = if placed[from] == "init.luau" then "" else Aliases.relativeStem(placed[from], required)
						if not within or named == ".." or named:sub(1, 3) == "../" then
							why = ("the path %s leaves %s"):format(required, input)
						elseif leftOut(within) then
							why = required .. " is not among the files that build compiles"
						end
					end
					if why then
						lose(from, code, entry, why)
						continue
					end
				end
				if isLibrary(required) then
					if path and not libraries[required] then
						libraries[required] = true
						add(required, ".taro/" .. required:sub(7) .. ".luau", (compile(required)))
					end
				elseif alias or (copied and path ~= false) then
					if not path then
						continue -- From Luau code, or a module that binds require.
					end
					table.insert(edges, { from = from, required = required, to = path, alias = alias })
					if not placed[path] and not reached[path] then
						reached[path] = true
						table.insert(copies, { path = path, code = if isTaro(path) then compileScript(path) else readFile(path) })
					end
				end
			end
		end
		local at, copiesAt = 1, 1
		while at <= #files or copiesAt <= #copies do
			if at <= #files then
				follow(files[at].path, files[at].code, false)
				at += 1
			else
				follow(copies[copiesAt].path, copies[copiesAt].code, true)
				copiesAt += 1
			end
		end
		refuseLost()
		local configs = Aliases.place(workingDirectory, edges, placed)
		for _, copy in copies do
			add(copy.path, placed[copy.path], copy.code)
		end
		for _, file in files do
			if file.target == "init.luau" then
				file.code = selfRequires(file.path, file.code, placed, nil, leftOut)
			end
		end
		if next(libraries) then
			configs["."] = configs["."] or {}
			configs["."].taro = "./.taro"
		end
		-- Directories of the output, whose .luaurc from an earlier build would count for the code
		-- in them.
		local directories: {[string]: boolean} = {}
		for _, file in files do
			local directory = parent(file.target)
			while not directories[directory] do
				directories[directory] = true
				directory = parent(directory)
			end
		end
		local stale: {string} = {}
		for directory in directories do
			local target = join(directory, ".luaurc")
			local path = join(out, target)
			local aliases = configs[directory]
			local text = if fs.isFile(path) then asWritten(fs.readFile(path)) else nil
			-- Taro 0.2.0 wrote this file without the first line.
			local written = text and (text:sub(1, #configMark) == configMark or text == '{"aliases": {"taro": "./.taro"}}\n')
			if aliases and text and not written then
				error(("%s: build would replace this file, which it did not write; choose another output directory"):format(path), 0)
			elseif aliases then
				add(target, target, aliasConfig(aliases))
			elseif written then
				table.insert(stale, path)
			end
		end
		local writes: {{path: string, text: string}} = {}
		for _, file in files do
			table.insert(writes, { path = join(out, file.target), text = file.code })
		end
		local left = unchanged(writes, stale, function(): {string}
			local sources = sourcesRead()
			for _, path in everyFile(input, out) do
				table.insert(sources, path)
			end
			return sources
		end)
		for _, path in stale do
			fs.removeFile(path)
		end
		for _, file in files do
			local target = join(out, file.target)
			if not left[target] then
				fs.writeDir(parent(target))
				fs.writeFile(target, file.code)
			end
		end
		return count
	end)
	for _, warning in warnings do
		stdio.ewrite(warning)
	end
	stdio.ewrite(("compiled %d .taro file%s to %s\n"):format(built, if built == 1 then "" else "s", out))
	process.exit(0)
end

-- check: compile the checked files and every module they reach through relative requires
-- into a mirror, so that requires between .taro modules resolve, and analyze them in one
-- luau-analyze run. The mirror is a temporary directory outside the project: an editor checks while
-- a terminal does, and would see files beside the sources come and go.

local problems: {Diagnostics.Problem} = {}
-- The given files whose types are not checked, since they or a module they reach do not compile.
local unchecked: {string} = {}

-- Prints what was found and ends with `code`. `failure` says why the check did not finish.
local function finish(code: number, failure: string?): never
	problems = Diagnostics.distinct(problems)
	if json then
		stdio.write(Diagnostics.encode(problems, unchecked, failure) .. "\n")
		return process.exit(code)
	end
	for _, problem in Diagnostics.brief(problems) do
		stdio.ewrite(Diagnostics.show(problem) .. "\n")
	end
	if failure then
		stdio.ewrite(failure .. "\n")
	end
	return process.exit(code)
end

-- The given files, for a check that ends before it reads them: none of them is checked. A path
-- that does not exist, or that cannot be listed, stays as it is.
local function givenFiles(): {string}
	local files: {string} = {}
	for _, root in paths do
		root = trim(root)
		-- An error here would take the place of the failure that ends the check.
		local listed, found = pcall(function(): {string}
			return if fs.isDir(root) then taroFiles({ root }) else { root }
		end)
		for _, path in if listed then found else { root } do
			if not table.find(files, path) then
				table.insert(files, path)
			end
		end
	end
	return files
end

if readsUnsaved then
	local decoded, texts = pcall(serde.decode, "json", stdio.readToEnd())
	local valid = decoded and type(texts) == "table"
	for path, text in if valid then texts else {} do
		valid = valid and type(path) == "string" and type(text) == "string"
		if valid then
			unsaved[unsavedKey(path)] = text
		end
	end
	if not valid then
		unchecked = givenFiles()
		finish(2, "taro check --unsaved reads a JSON object of paths and texts from standard input")
	end
end

local seeds = taroFiles(paths, function(message)
	unchecked = givenFiles()
	finish(1, message)
end)
if #seeds == 0 then
	finish(1, table.concat(paths, " ") .. ": no .taro files to check")
end

-- Compile each seed and follow requires from the generated and copied code.
local modules: {{path: string, code: string, map: any}} = {}
local seen: {[string]: boolean} = {}
local edges: {Aliases.Edge} = {}
-- luau-analyze does not compile the code, so it does not report Luau's limits. Raises an error
-- where `path` passes one. The code for the type checker holds more locals than the code that runs.
local function checkLimits(path: string, code: string, map: any)
	local function load(text: string, positions: any)
		local name = chunkName(path)
		loadGenerated(text, { debugName = ('=[string "%s"]'):format(name), codegenEnabled = false }, { [name] = positions })
	end
	if not pcall(load, code, map) then
		load(compile(path))
	end
end
-- The names that each .taro module requires and that no module has, by its path.
local missing: {[string]: {[string]: boolean}} = {}
-- Modules that do not compile, and then also those that reach one, and those that no file left to
-- check reaches.
local broken: {[string]: boolean} = {}
do
	local queue = table.clone(seeds)
	local function visit(path: string)
		local code, map, source
		if isTaro(path) then
			code, map, source = compile(path, not isLibrary(path))
			if not isLibrary(path) then
				checkLimits(path, code, map)
			end
		else
			code = readFile(path)
		end
		table.insert(modules, { path = path, code = code, map = map })
		local imports = source ~= nil and not isLibrary(path) and not Aliases.bindsRequire(source, path)
		for _, entry in Aliases.requires(code) do
			local required = entry.name
			local found, alias = modulePath(path, required)
			if imports and isMissing(found, required) then
				local line, column = requirePlace(path, source, code, map, entry)
				table.insert(problems, { file = path, line = line, column = column, kind = "CompileError",
					text = "cannot find module " .. required })
				missing[path] = missing[path] or {}
				missing[path][required] = true
			end
			if found then
				table.insert(queue, found)
				if not isLibrary(required) then
					table.insert(edges, { from = path, required = required, to = found, alias = alias })
				end
			end
		end
	end
	while #queue > 0 do
		local path = table.remove(queue, 1) :: string
		if seen[path] then
			continue
		end
		seen[path] = true
		local compiled, problem = pcall(visit, path)
		if not compiled then
			broken[path] = true
			local found = Diagnostics.parseAll(tostring(problem))
			table.move(found, 1, #found, #problems + 1, problems)
		end
	end
	local settled = false
	while not settled do
		settled = true
		for _, edge in edges do
			if broken[edge.to] and not broken[edge.from] then
				broken[edge.from] = true
				settled = false
			end
		end
	end
	for _, seed in seeds do
		if broken[seed] then
			table.insert(unchecked, seed)
		end
	end
	local reached: {[string]: boolean} = {}
	local function reach(path: string)
		if reached[path] or broken[path] then
			return
		end
		reached[path] = true
		for _, edge in edges do
			if edge.from == path then
				reach(edge.to)
			end
		end
	end
	for _, seed in seeds do
		reach(seed)
	end
	for _, module in modules do
		if not reached[module.path] and not isLibrary(module.path) then
			broken[module.path] = true
		end
	end
	local function keep(items: {any}, pathOf: (item: any) -> string)
		for at = #items, 1, -1 do
			if broken[pathOf(items[at])] then
				table.remove(items, at)
			end
		end
	end
	keep(seeds, function(seed: string)
		return seed
	end)
	keep(modules, function(module: {path: string})
		return module.path
	end)
	keep(edges, function(edge: Aliases.Edge)
		return edge.from
	end)
end
if #seeds == 0 then
	finish(1)
end

-- The deepest directory holding every module and the checked directory, found from
-- absolute paths so that relative paths climbing above the working directory work.
local function absolute(path: string): string
	return Paths.absolute(path, workingDirectory)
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
for _, path in paths do
	if fs.isDir(path) then
		include(trim(path))
	end
end
-- Modules that only an alias reaches are the program's own if they are in that directory, as
-- are the modules they reach through relative requires; the others are copied beside it.
local own: {[string]: boolean} = {}
local function includeOwn(path: string)
	if own[path] or isLibrary(path) then
		return
	end
	own[path] = true
	include(parent(path))
	for _, edge in edges do
		if edge.from == path and not edge.alias then
			includeOwn(edge.to)
		end
	end
end
for _, seed in seeds do
	includeOwn(seed)
end
local settled = false
while not settled do
	settled = true
	for _, edge in edges do
		local root = table.concat(common :: {string}, "/")
		root = if root == "" then "/" else root
		local alias = edge.alias
		if alias and own[edge.to] and root ~= alias.base and Paths.below(root, alias.base) then
			-- An alias for a directory around the program, such as the project's.
			include(alias.base)
			settled = false
		elseif not own[edge.to] and Paths.below(absolute(edge.to), root) then
			includeOwn(edge.to)
			settled = false
		end
	end
end
local root = table.concat(common :: {string}, "/")
if root == "" then
	root = "/"
end
-- A new directory that only this user can read, as the sources may be private.
local function newDirectory(): string
	if process.os ~= "windows" then
		local made, result = pcall(process.exec, "mktemp", { "-d" })
		if made and result.ok then
			return trim((result.stdout:gsub("\n$", "")))
		end
	end
	local base = trim(process.env.TMPDIR or process.env.TEMP or "/tmp")
	return join(base, ("taro-check-%08x%08x"):format(math.random(0, 2 ^ 31 - 1), math.random(0, 2 ^ 31 - 1)))
end
local temporary = newDirectory()
local function cleanup()
	if fs.isDir(temporary) then
		fs.removeDir(temporary)
	end
end
-- Nothing says that the types of the remaining files are right.
local function uncheckedSeeds()
	table.move(seeds, 1, #seeds, #unchecked + 1, unchecked)
end
-- Ends with a failure of `f`, which comes after the temporary directory was made.
local function settle<T...>(f: () -> T...): T...
	local result = table.pack(pcall(f))
	if not result[1] then
		cleanup()
		uncheckedSeeds()
		table.insert(problems, Diagnostics.parse(tostring(result[2])))
		finish(1)
	end
	return table.unpack(result, 2, result.n)
end
-- luau-analyze reads the configuration files in the directories above a module, the closest last.
-- Above the mirror, those of `root` and of the directories that hold it are the same, in order.
local mirror = temporary
settle(function()
	fs.writeDir(temporary)
	local above: {string} = {}
	local directory = root
	while true do
		table.insert(above, 1, directory)
		local nextUp = if directory:match("^/[^/]+$") then "/" else parent(directory)
		if directory == "/" or nextUp == "." then
			break
		end
		directory = nextUp
	end
	for _, holder in above do
		for _, name in { ".luaurc", ".config.luau" } do
			local file = (if holder == "/" then "" else holder) .. "/" .. name
			if fs.isFile(file) then
				mirror = join(mirror, "config")
				fs.writeDir(mirror)
				-- luau-analyze does not read one that starts with a byte order mark.
				fs.writeFile(join(mirror, name), Reader.unmarked(fs.readFile(file)))
			end
		end
	end
	mirror = join(mirror, ".taro-check")
end)

-- Where each module goes, relative to the mirror, by its path, and what each alias stands for.
local placed: {[string]: string} = {}
for path in own do
	placed[path] = luauName(Paths.below(absolute(path), root) :: string)
end
local mirrorConfigs = settle(function()
	return Aliases.place(workingDirectory, edges, placed)
end)

-- `missing` holds where the Luau of a module calls require for what no module has.
local sources: {[string]: {path: string, map: any, lines: {string}, written: string,
	missing: {{line: number, column: number}}}} = {}
local targets: {string} = {}
local checked: {[string]: boolean} = {}
for _, seed in seeds do
	checked[seed] = true
end
local function writeModules()
	for _, module in modules do
		-- Targets are relative to the mirror, where luau-analyze runs: on Windows it cannot
		-- resolve requires from a module given by an absolute path.
		local target = if isLibrary(module.path)
			then ".taro/" .. module.path:sub(7) .. ".luau"
			else placed[module.path]
		fs.writeDir(parent(join(mirror, target)))
		local written = if target == "init.luau"
			then selfRequires(module.path, module.code, placed, module.map)
			else module.code
		fs.writeFile(join(mirror, target), written)
		local names = missing[module.path]
		local at: {{line: number, column: number}} = {}
		for _, entry in if names then Aliases.requires(written) else {} do
			if (names :: {[string]: boolean})[entry.name] then
				-- Where the call starts, which is where luau-analyze reports it.
				local call = written:sub(1, entry.first - 1):find("require%s*%(?%s*$") :: number
				local line, column = lineColumn(written, call)
				table.insert(at, { line = line, column = column })
			end
		end
		sources[target] = { path = module.path, map = module.map, lines = module.code:split("\n"), written = written,
			missing = at }
		if checked[module.path] and not table.find(targets, target) then
			table.insert(targets, target)
		end
	end
end
settle(writeModules)

-- Aliases in the mirror, relative to it, since luau-analyze on Windows does not resolve absolute
-- ones: `@taro/` requires resolve to the compiled libraries in .taro-check/.taro, and `@lune/`
-- requires to a copy of the type definitions `lune setup` writes for the running Lune version.
local usesLune = false
local rootAliases = mirrorConfigs["."] or {}
mirrorConfigs["."] = rootAliases
for _, module in modules do
	for _, entry in Aliases.requires(module.code) do
		usesLune = usesLune or entry.name:sub(1, 6) == "@lune/"
	end
	if isLibrary(module.path) then
		rootAliases.taro = "./.taro"
	end
end
settle(function()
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
		rootAliases.lune = "./.lune"
	end
	for directory, aliases in mirrorConfigs do
		if next(aliases) then
			fs.writeFile(join(mirror, join(directory, ".luaurc")), aliasConfig(aliases))
		end
	end
end)

local analyzerArgs = { "--formatter=gnu" }
for _, target in targets do
	-- luau-analyze reads a name that starts with "-" as an option.
	table.insert(analyzerArgs, if target:sub(1, 1) == "-" then "./" .. target else target)
end
-- Not process.exec: for a program that a signal ended, it gives the code 0 when the program wrote
-- nothing to standard error, as if every file passed. process.create gives 9. It leaves standard
-- input open, which luau-analyze does not read.
local function analyze(): {code: number, stdout: string, stderr: string}
	local child = process.create("luau-analyze", analyzerArgs, { cwd = mirror })
	-- Both at once, since a program that fills one pipe waits until it is read.
	local errors: string? = nil
	task.spawn(function()
		local _, text = pcall(function(): string
			return child.stderr:readToEnd()
		end)
		errors = tostring(text)
	end)
	local out = child.stdout:readToEnd()
	local code = child:status().code
	while not errors do
		task.wait()
	end
	return { code = code, stdout = out, stderr = errors :: string }
end
local ok, analyzed = pcall(analyze)
-- The target that luau-analyze names in a diagnostic: as it was given, or by its absolute path.
local function targetOf(file: string): string
	local name = file:gsub("\\", "/"):gsub("^%./", "")
	local _, last = name:find(".*/%.taro%-check/")
	return if last then name:sub(last + 1) else name
end
-- What to say of a cycle of requires that the require at a place of a written module closes. Luau
-- lists its files in order, from the required one to that module, by where check put them, and may
-- leave one out, or give the cycle of another require of the module. The list is used only where
-- its first file is what the require there names, each step of it is a require that check followed,
-- and the last one is the module.
local function cycleAt(path: string, written: string, row: number, column: number, message: string): string
	local named: string? = nil
	for _, entry in Aliases.requires(written) do
		local call = written:sub(1, entry.first - 1):find("require%s*%(?%s*$") :: number
		local line, at = lineColumn(written, call)
		if line == row and at == column then
			named = modulePath(path, entry.name)
		end
	end
	local cycle, whole = { path }, true
	for _, name in (message:match("use 'export': (.*)$") or ""):split(", ") do
		local source = sources[targetOf(name)]
		local to, followed = if source then source.path else "", false
		for _, edge in edges do
			followed = followed or (edge.from == cycle[#cycle] and edge.to == to)
		end
		whole = whole and followed
		table.insert(cycle, to)
	end
	return if not whole or cycle[2] ~= named or cycle[#cycle] ~= path then path .. " is in a cycle of requires"
		elseif #cycle == 2 then path .. " requires itself"
		elseif #cycle == 3 then ("%s and %s require each other"):format(path, cycle[2])
		else table.concat(cycle, " requires ")
end
if ok then
	-- Luau gives up on a module above a size, and the checks of case add to it: try such a module
	-- without them.
	local large: {[string]: boolean} = {}
	for line in (analyzed.stdout .. "\n" .. analyzed.stderr):gmatch("[^\r\n]+") do
		local file = line:match("^(.-):%d+%.%d+%-%d+%.%d+: .*too complex to typecheck")
		local source = if file then sources[targetOf(file)] else nil
		if source and source.map then
			large[source.path] = true
		end
	end
	if next(large) then
		settle(function()
			for _, module in modules do
				if large[module.path] then
					module.code, module.map = compile(module.path)
				end
			end
			writeModules()
		end)
		ok, analyzed = pcall(analyze)
	end
end
cleanup()
if not ok then
	uncheckedSeeds()
	finish(2, "taro check could not run luau-analyze; put it on PATH (install Luau or run `rokit install` in a checkout)")
end

-- luau-analyze --formatter=gnu prints "file:line.column-line.column: Kind: message", and a
-- long message continues on the lines after it. It names a target as it was given, and a
-- module that a target requires by its absolute path in the mirror. When the two are both
-- analyzed, a diagnostic comes once for each, so each is reported once.
local report = analyzed.stdout .. analyzed.stderr
-- How many of the problems are from compiling.
local uncompiled = #problems
-- A report about the type function that check adds gives its own lines, or says nothing of the
-- program and is left out. When nothing but lints remains, every file passed.
local code = analyzed.code
local errors, dropped = 0, 0
local ownReport: {path: string}? = nil
for _, line in report:split("\n") do
	line = line:gsub("\r$", "")
	local file, row, column, message = line:match("^(.-):(%d+)%.(%d+)%-%d+%.%d+: (.*)$")
	-- A require that is reported above as a module that cannot be found.
	local source = if file then sources[targetOf(file)] else nil
	local reported = false
	if source and message:find("^TypeError: Unknown require") then
		for _, at in source.missing do
			reported = reported or (tonumber(row) == at.line and tonumber(column) == at.column)
		end
	end
	if reported then
		dropped += 1
		ownReport = nil
	elseif file then
		local name = targetOf(file)
		local sourceLine: number?, sourceColumn: number?
		-- Before the wrapper of a type-fn goes: an error that a type-fn raises can start the same way.
		local cyclic = source ~= nil and message:find("^TypeError: Cyclic dependencies ") ~= nil
		if source and not source.map then
			sourceLine, sourceColumn = tonumber(row), tonumber(column)
		elseif source then
			sourceLine, sourceColumn = taro.locate(source.map, tonumber(row) :: number, tonumber(column) :: number)
			-- A lint such as LocalShadow names another line of the generated code.
			message = message:gsub(" line (%d+)$", function(other)
				local at = taro.locate(source.map, tonumber(other) :: number, 1)
				return if at then " line " .. at else nil
			end)
			-- An error that a type-fn raises is a type error with its message.
			message = message:gsub("^TypeError: '[%w_.]+' type function errored at runtime: ", "TypeError: ")
		end
		ownReport = nil
		if source and source.map and Tags.isCheck(source.lines[tonumber(row) :: number]) then
			dropped += 1
			ownReport = { path = if source then source.path else name }
		else
			errors += if message:find("^%a+Error: ") then 1 else 0
			-- Luau names the files of a cycle where check put them, and speaks of its export.
			local kind: string? = nil
			if source and cyclic then
				kind = "TypeError"
				message = cycleAt(source.path, source.written, tonumber(row) :: number, tonumber(column) :: number, message)
			end
			table.insert(problems, if source
				then { file = source.path, line = sourceLine, column = sourceColumn, kind = kind, text = message }
				else { text = line })
		end
	elseif ownReport then
		local atLine, atColumn, text = line:match("^ *(%d+): *(%d+) (.*)$")
		if text then
			errors += 1
			table.insert(problems, { file = ownReport.path, line = tonumber(atLine), column = tonumber(atColumn), text = "TypeError: " .. text })
		end
	elseif line ~= "" then
		local last = problems[#problems]
		if #problems > uncompiled then
			last.text ..= "\n" .. line
		else
			table.insert(problems, { text = line })
		end
	end
end
-- Luau gives a value of type any that a test has narrowed the type *error-type*, and a type function
-- cannot take it. A report of that, and one about the result it did not give, says nothing of the
-- program: Luau accepts such a value everywhere else.
local typeFunctions: {[string]: boolean} = {}
for _, module in modules do
	for name in module.code:gmatch("type function ([%w_]+)") do
		typeFunctions[name] = true
	end
end
-- A report has the name alone, without its module. Where another type has it too, the report can be
-- about that one, and stays.
for _, module in modules do
	for line in module.code:gmatch("[^\n]+") do
		local name = line:match("^%s*type ([%w_]+)%s*[<=]") or line:match("^%s*export type ([%w_]+)%s*[<=]")
		if name then
			typeFunctions[name] = nil
		end
	end
end
-- Whether a report names the result of a type function that got such a value.
local function unresolved(text: string): boolean
	for name, after in text:gmatch("([%w_]+)<()") do
		if typeFunctions[name] and text:find("*error-type*", after :: any, true) then
			return true
		end
	end
	return false
end
for at = #problems, uncompiled + 1, -1 do
	local text = problems[at].text
	if text:find("TypeError: Type functions do not currently support types of the form '*error-type*'", 1, true)
		or (text:find("TypeError: ", 1, true) and unresolved(text)) then
		table.remove(problems, at)
		errors -= 1
		dropped += 1
	end
end
-- luau-analyze reports required modules in an order that depends on the temporary directory's name.
-- Give the files in the order they were found in, the given ones first, each with its problems as
-- they came.
do
	local order: {[string]: number} = {}
	for at, module in modules do
		order[module.path] = at
	end
	local ranks: {[Diagnostics.Problem]: number} = {}
	for at = uncompiled + 1, #problems do
		ranks[problems[at]] = (order[problems[at].file or ""] or 0) * (#problems + 1) + at
	end
	local analyzerProblems = table.move(problems, uncompiled + 1, #problems, 1, {})
	table.sort(analyzerProblems, function(a, b)
		return ranks[a] < ranks[b]
	end)
	table.move(analyzerProblems, 1, #analyzerProblems, uncompiled + 1, problems)
end
-- luau-analyze exits with 0, or with 1 after it reports something. After anything else, some
-- files may not have been checked.
local unfinished: string? = nil
if analyzed.code == 9 then
	unfinished = "it crashed, was killed or ran out of memory"
elseif analyzed.code == 1 and dropped > 0 and errors == 0 then
	code = 0
elseif analyzed.code == 1 and #problems == uncompiled then
	unfinished = "it exited with code 1 and reported nothing"
elseif analyzed.code ~= 0 and analyzed.code ~= 1 then
	unfinished = "it exited with code " .. analyzed.code
end
if unfinished then
	uncheckedSeeds()
	finish(2, "taro check: luau-analyze did not finish: " .. unfinished)
end
finish(if uncompiled > 0 then 1 else code)
