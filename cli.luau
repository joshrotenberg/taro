local fs = require("@lune/fs")
local process = require("@lune/process")
local stdio = require("@lune/stdio")
local taro = require("./src/taro")

local usage = "Usage: lune run cli.luau [--native] <file.taro>\n"
if #process.args == 1 and process.args[1] == "--help" then
	stdio.write(usage)
	return
end
local native = process.args[1] == "--native"
local index = if native then 2 else 1
local path = process.args[index]
if #process.args ~= index or path:sub(1, 2) == "--" then
	stdio.ewrite(usage)
	process.exit(2)
end
local readable, source = pcall(fs.readFile, path)
if not readable then
	stdio.ewrite(path .. ": " .. tostring(source):split("\n")[1] .. "\n")
	process.exit(1)
end
local ok, result = pcall(taro.compile, source, path, { native = native })
if not ok then
	stdio.ewrite(tostring(result) .. "\n")
	process.exit(1)
end
stdio.write(result)
