--!strict
type Series = {label: string, values: {number}}
@native local function triangular(n: number): number
	return (if (n <= 0) then 0 else (n + (triangular((n - 1)))))
end
local config: Series = {["label"] = "total", ["values"] = {2, 4, 6}}
local values = config.values
local result = (triangular(values[3]))
return (print((string.format("%s = %d", config.label, result))))
