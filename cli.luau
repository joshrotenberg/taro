local fs = require("@lune/fs")
local process = require("@lune/process")
local stdio = require("@lune/stdio")
local taro = require("./src/taro")

local usage = [[
Usage:
  lune run cli.luau [--native] <file.taro>        Print the compiled Luau module
  lune run cli.luau check [--native] <file.taro>  Type-check with luau-analyze, reporting .taro positions
]]

local args = table.clone(process.args)
if #args == 1 and args[1] == "--help" then
	stdio.write(usage)
	return
end
local command = "build"
if args[1] == "check" then
	command = "check"
	table.remove(args, 1)
end
local native = args[1] == "--native"
if native then
	table.remove(args, 1)
end
local path = args[1]
if #args ~= 1 or path:sub(1, 2) == "--" then
	stdio.ewrite(usage)
	process.exit(2)
end
local readable, source = pcall(fs.readFile, path)
if not readable then
	stdio.ewrite(path .. ": " .. tostring(source):split("\n")[1] .. "\n")
	process.exit(1)
end
local ok, result, map = pcall(taro.compileWithMap, source, path, { native = native })
if not ok then
	stdio.ewrite(tostring(result) .. "\n")
	process.exit(1)
end
if command == "build" then
	stdio.write(result)
	return
end

-- Analyze the output beside the source, so relative requires and .luaurc files still apply.
local directory, name = path:match("^(.-)([^/\\]+)$")
local target = (directory or "") .. "." .. (name or path) .. ".check.luau"
fs.writeFile(target, result)
local analyzed = process.exec("luau-analyze", { "--formatter=gnu", target })
pcall(fs.removeFile, target)

-- luau-analyze --formatter=gnu prints "file:line.column-line.column: Kind: message".
local base = target:match("[^/\\]+$") :: string
local report = analyzed.stdout .. analyzed.stderr
for _, line in report:split("\n") do
	local file, row, column, message = line:match("^(.-):(%d+)%.(%d+)%-%d+%.%d+: (.*)$")
	if file and row and column and message and file:sub(-#base) == base then
		local sourceLine, sourceColumn = taro.locate(map, tonumber(row) :: number, tonumber(column) :: number)
		if sourceLine then
			line = ("%s:%d:%d: %s"):format(path, sourceLine, sourceColumn, message)
		else
			line = ("%s: %s"):format(path, message)
		end
	end
	if line ~= "" then
		stdio.ewrite(line .. "\n")
	end
end
process.exit(analyzed.code)
