-- A program for tests/lib/script_test.taro to run with sh: `lune run tests/lib/child.luau mode ...`.
local fs = require("@lune/fs")
local process = require("@lune/process")
local stdio = require("@lune/stdio")

local mode = process.args[1]
if mode == "echo" then
	stdio.write(table.concat(process.args, " ", 2) .. "\n")
elseif mode == "lines" then
	stdio.write("a\n\nb\n")
elseif mode == "env" then
	stdio.write(tostring(process.env.TARO_TEST) .. "\n")
elseif mode == "file" then
	stdio.write(tostring(fs.isFile(process.args[2])) .. "\n")
elseif mode == "stdin" then
	stdio.write(stdio.readToEnd())
elseif mode == "exit" then
	process.exit(tonumber(process.args[2]) or 1)
elseif mode == "fail" then
	stdio.ewrite("boom\n")
	process.exit(tonumber(process.args[2]) or 1)
end
