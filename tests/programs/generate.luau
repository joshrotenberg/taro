-- Writes random Taro programs for run.luau. A program has types, compiles, ends and
-- gives one right value. It avoids what docs/reference.md leaves open: the order of `pairs`, and
-- an operand that reads a var which a function called beside it sets.
--
-- Names hide each other on purpose, and some are names that the generated Luau uses. `(t 3 x)`
-- records a number and gives x, so that the value of a program shows the order it ran in.
local PRELUDE = [[
(type-alias Point {:x number :y number})
(type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number} {:kind :dot}))
(local seen: [any] [])
(local push table.insert)
(local spread table.unpack)
(local amount select)
(fn t<T> [n: number x: T] -> T (push seen n) x)
(fn shape [s: Shape] -> Shape s)
(fn both [f: (-> [number number] number) a: number b: number] -> number (f a b))
(macro same [form] form)
(macro sum [a b] `(let [x# ,a y# ,b] (+ x# y#)))
(macro choose [test a b] `(if ,test ,a ,b))
(macro swap! [a b] `(let [x# ,a] (set ,a ,b) (set ,b x#)))
]]

local plainNames = ("a b c x y n v xs p s"):split(" ")
-- `ipairs`, `pcall` and `tostring` are left out, since the programs call them. Generated code uses
-- the first four, which come up more often.
local otherNames = ([[error math type table error math type table error math type table select unpack string next typeof print pairs rawlen rawget
	assert setmetatable require os bit32 buffer coroutine utf8 vector _G self end local2 then
	function return not2 my-x my_x a? a-p b! b_bang __taro_tmp1]]):gsub("%s+", " "):split(" ")

local valueTypes = { "number", "number", "number", "boolean", "string", "[number]", "Point", "Shape", "number?", "[Point]" }
local PAIR = "(values number number)"

-- With `checked`, the program is a small one that `taro check` has to pass. It leaves out shapes
-- whose types Luau does not infer, though about 1 in 5,000 still has one.
local function generate(seed: number, checked: boolean?): string
	math.randomseed(seed)
	-- About how many expressions are left to write.
	local fuel = if checked then 8 else 60 + math.random(140)
	local traces = 0
	-- The names bound so far: { name, type }, and for some `mutable`, `shared` (functions set the
	-- var, so it is read through `t`), `level` and `fn` = { parameters, result, variadic, effects }.
	local scope = {}
	-- How many functions the code is in; how many loops of the same function, in statements only.
	local level, loops = 0, 0
	-- Whether the code is a guard, which must not change what the pattern was matched against.
	local guard = false
	-- Counts what a function does that a guard must not.
	local effects = 0
	local expr, block, pair, leafOf

	local function chance(p)
		return math.random() < p
	end
	local function pick(items)
		return items[math.random(#items)]
	end
	local function list(count, make)
		local out = {}
		for index = 1, count do out[index] = make(index) end
		return table.concat(out, " ")
	end

	local function newName(taken)
		while true do
			local name = if chance(0.75) then pick(plainNames) else pick(otherNames)
			if not (taken and taken[name]) then
				if taken then taken[name] = true end
				return name
			end
		end
	end
	local function declare(name, kind, options)
		local entry = table.clone(options or {})
		entry.name, entry.type, entry.level = name, kind, level
		table.insert(scope, entry)
		return entry
	end
	-- The names in scope that pass `test`, innermost first. `M.f` is hidden with `M`.
	local function visible(test)
		local out, hidden = {}, {}
		for index = #scope, 1, -1 do
			local entry = scope[index]
			if not hidden[entry.name] and not hidden[entry.name:match("^[^.:]*")] then
				hidden[entry.name] = true
				if test(entry) then table.insert(out, entry) end
			end
		end
		return out
	end
	local function within(make)
		local before = #scope
		local result, other = make()
		for index = #scope, before + 1, -1 do scope[index] = nil end
		return result, other
	end
	-- Runs `make` for the inside of a function.
	local function inFunction(make)
		local outer = loops
		level, loops = level + 1, 0
		local result = within(make)
		level, loops = level - 1, outer
		return result
	end

	local function trace(text)
		traces += 1
		return ("(t %d %s)"):format(traces, text)
	end
	local function named(kind)
		local found = visible(function(entry) return entry.type == kind and not entry.fn end)
		if #found == 0 then return nil end
		-- The names bound last are used most, such as those of the pattern around the code.
		local entry = found[math.random(math.random(#found))]
		return if entry.shared then trace(entry.name) else entry.name
	end
	local function number()
		return pick({ "0", "1", "2", "3", "5", "-1", "0.5", "10", ".5", "1e1", "0x10" })
	end
	local function annotated(name, kind)
		return if kind ~= "number" or chance(0.5) then name .. ": " .. kind else name
	end
	-- Two names that are bound together, such as by (a b).
	local function twoNames(kind, options)
		local taken = {}
		local a, b = newName(taken), newName(taken)
		declare(a, "number", options)
		declare(b, kind or "number", options)
		return a, b
	end

	-- What follows `fn` and a name: the parameters, the result and the body.
	local function functionText(parameters, result, depth, variadic, method)
		return inFunction(function()
			local taken, texts = { self = method }, {}
			for index, kind in parameters do
				if kind == "Point" and chance(0.3) then
					local a, b = newName(taken), newName(taken)
					texts[index] = ("{:x %s :y %s}: Point"):format(a, b)
					declare(a, "number")
					declare(b, "number")
				else
					local name = newName(taken)
					texts[index] = name .. ": " .. kind
					declare(name, kind)
				end
			end
			declare("...", if variadic then "..." else "none")
			if variadic then table.insert(texts, "...: number") end
			return ("[%s] -> %s %s"):format(table.concat(texts, " "), result, block(result, depth))
		end)
	end
	local function functions(result)
		return visible(function(entry)
			return entry.fn and entry.fn.result == result and not (guard and entry.fn.effects)
		end)
	end
	local function call(entry, depth)
		local texts = { entry.name }
		for _, kind in entry.fn.parameters do table.insert(texts, expr(kind, depth)) end
		if entry.fn.variadic then
			for _ = 1, math.random(0, 3) do table.insert(texts, expr("number", depth)) end
			if chance(0.3) then
				table.insert(texts, ("(spread %s)"):format(expr("[number]", depth)))
			elseif #visible(function(other) return other.type == "..." end) > 0 and chance(0.5) then
				table.insert(texts, "...")
			end
		end
		if entry.fn.effects then effects += 1 end
		return ("(%s)"):format(table.concat(texts, " "))
	end

	-- A pattern for a value of a type, and what it matches when it has no guard: "all", "name" for
	-- all but nil, or tags. The names it binds go in `found`, and it binds none if that is `blank`.
	local function pattern(kind, depth, found)
		local function name(of)
			if found.blank or chance(0.15) then return "_", "all" end
			local text = found.subject
			if text and not found[text] and chance(0.3) then found[text] = true else text = newName(found) end
			if found.match then
				-- In `match`, a local is compared with.
				for _, entry in visible(function(entry) return entry.name == text end) do
					if entry.type == of and not entry.fn and not entry.shared then return text end
					return "_", "all"
				end
			end
			table.insert(found, { text, of })
			return text, "name"
		end
		local function inner(of)
			return (pattern(of, depth - 1, found))
		end
		if kind == "number" then
			if chance(if depth < 1 then 0.15 else 0.3) then return number() end
			return name("number")
		elseif kind == "string" then
			if chance(0.4) then return unpack(pick({ { ":a", ":a" }, { ":b", ":b" } })) end
			return name("string")
		elseif kind == "number?" then
			if found.blank or chance(0.3) then return pick({ "nil", number() }) end
			if chance(0.3) and not found.match then
				local text = name("number?")
				return if text == "_" then text else "?" .. text, "all"
			end
			return (name("number"))
		elseif kind == "Shape" then
			return pick({
				function() return ("{:kind :circle :r %s}"):format((name("number"))), ":circle" end,
				function() return ("{:kind :rect :w %s :h %s}"):format((name("number")), (name("number"))), ":rect" end,
				function() return ("{:kind :rect :w %s :h %s}"):format((name("number")), number()) end,
				function() return "{:kind :dot}", ":dot" end,
				function() return "{:kind (or :circle :rect)}", ":circle :rect" end,
				function() return name("Shape") end,
			})()
		elseif kind == "Point" then
			if chance(0.2) then return name("Point") end
			local x, y = inner("number"), inner("number")
			-- Without a number in it, every Point matches.
			return ("{:x %s :y %s}"):format(x, y), if (x .. y):find("%d") then nil else "last"
		end
		if chance(0.15) then return name(kind) end
		local item = kind:match("^%[(.*)%]$")
		if item == "number" and not found.blank and not found.match and chance(0.2) then
			local text = newName(found)
			table.insert(found, { text, "number" })
			return (pick({ "(or [%s 2] [_ %s])", "(or [1 %s] [%s])", "(or [3 _ %s] [_ & [%s]])", "[%s %s]" }):format(text, text))
		end
		local out = {}
		-- Where no item is tested, Luau has no type for the value in the clauses after this one.
		for index = 1, math.random(if checked then 1 else 0, 3) do out[index] = inner(item) end
		if chance(0.4) then
			table.insert(out, "& " .. (if depth > 0 and chance(0.3) then inner(kind) else (name(kind))))
		elseif chance(0.15) then
			local whole = name(kind)
			if whole ~= "_" then table.insert(out, "&as " .. whole) end
		end
		local text = "[" .. table.concat(out, " ") .. "]"
		-- An array of this length always matches a pattern that has neither numbers nor names.
		return text, if checked and not text:find("[%w]") then "last" else nil
	end

	-- A `case` on a value of some type, with a body from `make` for each clause. `complete` adds a
	-- clause for the rest where the others leave something out.
	local function case(depth, make, complete)
		local kind = pick({ "number", "string", "[number]", "[number]", "Shape", "Shape", "Point", "number?", "[Point]" })
		local subject = (chance(0.7) and named(kind)) or expr(kind, depth)
		local head = if chance(0.2) then "match" else "case"
		return (within(function()
			local form = "%s"
			-- Luau takes a string written here for a value that no other can equal, and can
			-- lose the type of a value that has no name.
			if subject:find("^[%(%[{]") and (checked or chance(0.5)) or subject:find('^[:"]') or subject == "nil"
				or checked and kind == "number?" then
				-- A name for the value, which the patterns can bind again.
				local name = newName()
				form = ("(let [%s: %s %s] %%s)"):format(name, kind, subject:gsub("%%", "%%%%"))
				subject = name
				declare(name, kind)
			end
			local clauses, started, handled = {}, {}, ""
			local guarded = false
			local tagPattern = if kind == "string" then ":%l" elseif kind == "Shape" then ":%l%l%l+" else "^$"
			local function handles(tag)
				return handled:find(tag, 1, true) ~= nil
			end
			for _ = 1, math.random(1, 3) do
				local tested = ""
				local clause, covers = within(function()
					local found = { match = head == "match" }
					if subject:find("^[%a_]") and subject ~= "nil" then found.subject = subject end
					local text, matched = pattern(kind, 1, found)
					if #found == 0 and not (matched and matched:find("^%a")) and not found.match and chance(0.3) then
						local other, all = pattern(kind, 0, { blank = true })
						-- An alternative that repeats a tag can never match.
						local again = other == text
						for tag in text:gmatch(tagPattern) do again = again or (tag ~= ":kind" and other:find(tag, 1, true) ~= nil) end
						if not (all and all:find("^%a")) and not again then
							text = ("(or %s %s)"):format(text, other)
							matched = if matched and all then matched .. " " .. all else nil
						end
					end
					tested = text
					-- Luau cannot always use a value whose tag it knows as a Shape again.
					if checked and kind == "Shape" and found.subject then declare(subject, "none") end
					for _, entry in ipairs(found) do
						declare(entry[1], if checked and entry[2] == "Shape" then "none" else entry[2])
					end
					if chance(0.3) then
						local outer = guard
						guard = true
						text = ("(where %s %s)"):format(text, expr("boolean", math.min(depth - 1, 1)))
						guard = outer
						-- Luau takes a tag as handled, even if the guard is false.
						matched = if checked and matched and matched:find("^:") then matched else nil
						guarded = guarded or matched ~= nil
					end
					local body = make()
					if #found > 0 and chance(0.4) then
						-- Every name of the pattern, whether the body uses it or not.
						local shown = list(#found, function(index) return trace(found[index][1]) end)
						body = ("(do %s %s)"):format(shown, body)
					end
					return text .. " " .. body, matched
				end)
				-- `check` reports a clause that nothing can reach.
				local new = covers == nil
				for tag in (covers or ""):gmatch("%S+") do new = new or not handles(tag) end
				for tag in tested:gmatch(tagPattern) do new = new and not handles(tag) end
				if new and not started[clause:match("^%S+")] then
					started[clause:match("^%S+")] = true
					table.insert(clauses, clause)
					handled ..= covers or ""
				end
				if handles("all") or handles("name") or handles("last") then break end
			end
			-- No type here but `number?` has nil, which is all that a name does not match.
			local tags = handles(":circle") and handles(":rect") and handles(":dot") and not guarded
			local whole = handles("all") or (handles("name") and kind ~= "number?") or tags
			if not complete and kind ~= "Shape" and chance(0.02) then clauses = {} end
			-- A Shape is always handled in full, since `check` reports a tag that is left out.
			if not whole and (complete or kind == "Shape" and not handles("name")) then
				table.insert(clauses, "_ " .. within(function()
					if checked then declare(subject, "none") end
					return make()
				end))
			end
			return form:format(("(%s %s %s)"):format(head, subject, table.concat(clauses, " ")))
		end))
	end

	local function until_()
		return if chance(0.25) then " &until " .. expr("boolean", 0) else ""
	end
	-- What a loop's vector holds, over a range or over the items of an array.
	local function range()
		local name = newName()
		local from, to, step = math.random(0, 2), math.random(1, 4), pick({ "", "", " 2" })
		if to < from and step == "" then step = " -1" elseif to < from then to = from end
		declare(name, "number")
		return ("%s %d %d%s%s"):format(name, from, to, step, until_())
	end
	local function items(depth)
		local kind = pick({ "number", "number", "Point" })
		local source = expr("[" .. kind .. "]", depth - 1)
		-- #192: check does not know the items of a comprehension in the same function.
		if checked and source:find("^%(") then source = ("(:: %s [%s])"):format(source, kind) end
		local taken = {}
		local key, name = if chance(0.5) then "_" else newName(taken), newName(taken)
		local other = kind == "Point" and chance(0.5) and newName(taken)
		if key ~= "_" then declare(key, "number") end
		declare(name, if other then "number" else kind)
		if other then declare(other, "number") end
		return ("%s %s (ipairs %s)%s"):format(key, if other then ("{:x %s :y %s}"):format(name, other) else name, source, until_())
	end

	-- A value to index, with its type where Luau would have to work it out.
	local function indexed(kind, depth)
		local text = expr(kind, depth)
		return if checked and text:find("^%(") then ("(:: %s %s)"):format(text, kind) else text
	end

	-- Forms that can give a value of any type.
	local anyForms = {
		function(kind, d) return trace(expr(kind, d)) end,
		function(kind, d) return ("(same %s)"):format(expr(kind, d)) end,
		function(kind, d) return ("(%s %s %s %s)"):format(pick({ "if", "if", "choose" }), expr("boolean", d), expr(kind, d), expr(kind, d)) end,
		function(kind, d)
			local first, value, second = expr("boolean", d), expr(kind, d), expr("boolean", d)
			-- Luau gives a name that was false already a type that no value has.
			if checked and second == first then second = trace(second) end
			return ("(if %s %s %s %s %s)"):format(first, value, second, expr(kind, d), expr(kind, d))
		end,
		function(kind, d) return ("(do %s)"):format(block(kind, d)) end,
		function(kind, d)
			return within(function()
				local bindings = list(math.random(1, 3), function()
					if chance(0.15) then
						local value = pair(d)
						local a, b = twoNames()
						return ("(%s %s) %s"):format(a, b, value)
					end
					local of = pick(valueTypes)
					local value = expr(of, d)
					local name = newName()
					declare(name, of)
					return annotated(name, of) .. " " .. value
				end)
				return ("(let [%s] %s)"):format(bindings, block(kind, d))
			end)
		end,
		function(kind, d) return case(d, function() return expr(kind, d) end, true) end,
		function(kind, d) return case(d, function() return expr(kind, d) end, true) end,
		function(kind, d) return case(d, function() return expr(kind, d) end, true) end,
		function(kind, d) return ("((fn %s))"):format(functionText({}, kind, d)) end,
		function(kind, d)
			-- Each step can use the names of the patterns before it.
			return within(function()
				local first = expr("number?", d)
				local a = newName()
				declare(a, "number")
				local second = expr("number?", d)
				local b = newName()
				declare(b, "number")
				return ("(case-try %s %s %s %s %s (catch _ %s))"):format(first, a, second, b, expr(kind, d), leafOf(kind))
			end)
		end,
		function(kind, d)
			local found = functions(kind)
			return if #found > 0 then call(pick(found), d) else trace(expr(kind, d))
		end,
	}
	table.insert(anyForms, anyForms[#anyForms])

	local makers
	function leafOf(kind)
		return makers[kind].leaf()
	end
	makers = {
		number = {
			leaf = number,
			function(d) return ("(%s %s)"):format(pick({ "+", "-", "*" }), list(math.random(1, 3), function() return expr("number", d) end)) end,
			function(d) return ("(%s %s %s)"):format(pick({ "//", "%", "/" }), expr("number", d), pick({ "2", "3", "7" })) end,
			function(d) return ("(sum %s %s)"):format(expr("number", d), expr("number", d)) end,
			function(d) return ("(# %s)"):format(indexed(pick({ "[number]", "string" }), d)) end,
			function(d) return ("(. %s %s)"):format(indexed("Point", d), pick({ ":x", ":y" })) end,
			function(d) return ("(or (. %s %s) %s)"):format(indexed("[number]", d), pick({ "1", "2", "3" }), expr("number", d)) end,
			function(d)
				local first, second = expr("number?", d), expr("number", d)
				-- Luau takes a number that is never false to have no type in the second part.
				if checked then first = ("(:: %s number?)"):format(first) end
				return ("(or %s %s)"):format(first, second)
			end,
			function(d)
				return within(function()
					local start = expr("number", d)
					local name = newName()
					declare(name, "number")
					local head, vector
					if chance(0.5) then head, vector = "accumulate", items(d) else head, vector = "faccumulate", range() end
					return ("(%s [%s %s %s] %s)"):format(head, annotated(name, "number"), start, vector, expr("number", d))
				end)
			end,
			function(d)
				return within(function()
					local start = pair(d)
					local a, b = twoNames()
					local form = ("(accumulate [(%s %s) %s %s] %s)"):format(a, b, start, items(d), pair(d))
					local text = (pick({ "(pick-values 1 %s)", "(+ %s 1)", "(# [%s 2])", "(let [(one two) %s] (- one two))" })):gsub("%%s", function() return form end)
					return if checked then ("(:: %s number)"):format(text) else text
				end)
			end,
			function(d)
				return inFunction(function()
					local a, b = expr("number", d), expr("number", d)
					declare("$1", "number")
					declare("$2", "number")
					declare("...", "none")
					return ("(both #(+ $1 $2 %s) %s %s)"):format(expr("number", d), a, b)
				end)
			end,
			function(d)
				local step = pick({ "(+ %s)", "(- %s)", "(* %s)" }):format(expr("number", d))
				return ("(%s %s %s %s)"):format(pick({ "->", "->>" }), expr("number", d), step, pick({ "(- 1)", "(+ 2)", "-" }))
			end,
			function(d)
				local found = functions(PAIR)
				if #found == 0 then return number() end
				local text = call(pick(found), d)
				return pick({
					function() return ("(+ %s %s)"):format(text, expr("number", d)) end,
					function() return ("(# [%s %s])"):format(expr("number", d), text) end,
					function() return ("(pick-values 1 %s)"):format(text) end,
					function() return ("(# [%s (pick-values %d %s)])"):format(number(), math.random(0, 3), text) end,
					function() return ("(amount :# (pick-values %d %s))"):format(math.random(0, 3), text) end,
					function() return ("(case %s (1 _) 1 (_ 2) %s _ 2)"):format(text, expr("number", d)) end,
				})()
			end,
			function()
				if #visible(function(entry) return entry.type == "..." end) == 0 then return number() end
				return pick({ "(amount :# ...)", "(or ... 0)", "(# [...])", "(accumulate [total 0 _ item (ipairs [...])] (+ total item))" })
			end,
			function(d)
				-- A function in which no clause may match, which is an error since it cannot give nil.
				return inFunction(function()
					local argument = number()
					local name = newName()
					declare(name, "number")
					declare("...", "none")
					local text = case(d, function() return expr("number", d) end, false)
					return ("(case (pcall (fn [%s: number] -> number %s) %s) (true result) (or result 0) _ -7)"):format(name, text, argument)
				end)
			end,
			function(d)
				-- Functions made in a loop, each with names of its own.
				return within(function()
					local vector = range()
					local name = newName()
					local start = expr("number", d)
					declare(name, "number", { mutable = true, shared = true })
					local body = inFunction(function()
						declare("...", "none")
						return ("(fn [] -> number (set %s (+ %s 1)) %s)"):format(name, name, expr("number", d))
					end)
					return ("(let [made: [(-> [] number)] []] (for [%s] (var %s: number %s) (push made %s)) (accumulate [total 0 _ f (ipairs made)] (+ total (f) (f))))"):format(vector, name, start, body)
				end)
			end,
			function(d)
				return within(function()
					local vector = items(d)
					return ("(or (. (collect [%s] (tostring %s) %s) \"1\") 0)"):format(vector, expr("number", d), expr("number", d))
				end)
			end,
		},
		boolean = {
			leaf = function() return pick({ "true", "false" }) end,
			function(d) return ("(%s %s)"):format(pick({ "<", "<=", ">", ">=", "=", "not=" }), list(math.random(2, 3), function() return expr("number", d) end)) end,
			function(d) return ("(%s %s)"):format(pick({ "and", "or" }), list(math.random(2, 3), function() return expr("boolean", d) end)) end,
			function(d) return ("(not %s)"):format(expr("boolean", d)) end,
			function(d) return ("(= %s %s)"):format(expr("string", d), expr("string", d)) end,
			function(d) return ("(= %s nil)"):format(expr("number?", d)) end,
			function(d) return ("(< %s %s %s)"):format("-.inf", expr("number", d), ".inf") end,
		},
		string = {
			leaf = function() return pick({ ":a", ":b", '"c d"', '""', '"\\n\\"\\\\"' }) end,
			function(d) return ("(.. %s)"):format(list(math.random(2, 3), function() return expr(pick({ "string", "string", "number" }), d) end)) end,
			function(d) return ("(tostring %s)"):format(expr(pick({ "number", "boolean" }), d)) end,
			function(d) return ("(: %s :rep 2)"):format(indexed("string", d)) end,
		},
		["[number]"] = {
			leaf = function() return if chance(0.15) then "(:: [] [number])" else ("[%s]"):format(list(math.random(1, 3), number)) end,
			function(d) return ("[%s]"):format(list(math.random(1, 3), function() return expr("number", d) end)) end,
			function(d)
				return within(function()
					local into = if chance(0.2) then " &into " .. expr("[number]", d) else ""
					local head, vector
					if chance(0.5) then head, vector = "icollect", items(d) else head, vector = "fcollect", range() end
					local text = expr("number", d)
					if chance(0.3) then text = ("(when %s %s)"):format(expr("boolean", d), text) end
					return ("(%s [%s%s] %s)"):format(head, vector, into, text)
				end)
			end,
			function(d)
				local found = functions(PAIR)
				if #found == 0 then return "[1 2]" end
				return ("[%s %s]"):format(expr("number", d), call(pick(found), d))
			end,
			function(d) return ("(doto [%s] (push %s))"):format(expr("number", d), expr("number", d)) end,
		},
		["[Point]"] = {
			leaf = function() return ("[{:x %s :y 2}]"):format(number()) end,
			function(d) return ("[%s]"):format(list(math.random(1, 2), function() return expr("Point", d) end)) end,
		},
		Point = {
			leaf = function() return ("{:x %s :y %s}"):format(number(), number()) end,
			function(d) return ("{:x %s :y %s}"):format(expr("number", d), expr("number", d)) end,
			function(d) return ("{:y %s :x %s}"):format(expr("number", d), expr("number", d)) end,
		},
		Shape = {
			leaf = function() return pick({ "(shape {:kind :circle :r 2})", "(shape {:kind :rect :w 1 :h 3})", "(shape {:kind :dot})" }) end,
			function(d) return ("(shape {:kind :circle :r %s})"):format(expr("number", d)) end,
			function(d) return ("(shape {:kind :rect :w %s :h %s})"):format(expr("number", d), expr("number", d)) end,
		},
		["number?"] = {
			leaf = function() return pick({ if checked then "(:: nil number?)" else "nil", number() }) end,
			function(d) return expr("number", d) end,
			function(d) return ("(when %s %s)"):format(expr("boolean", d), block("number", d)) end,
			function(d) return ("(. %s %s)"):format(indexed("[number]", d), pick({ "1", "2", "4" })) end,
			function(d) return ("(%s %s (- %s))"):format(pick({ "-?>", "-?>>" }), expr("number?", d), expr("number", d)) end,
			function(d) return ("(?. %s 1 :x)"):format(indexed("[Point]", d)) end,
			function(d) return case(d, function() return expr("number", d) end, false) end,
		},
	}

	function expr(kind, depth)
		fuel -= 1
		-- `break` and `continue` cannot be in an expression.
		local outer = loops
		loops = 0
		local maker = makers[kind]
		local text
		if depth <= 0 or fuel <= 0 or chance(0.15) then
			text = (chance(0.85) and named(kind)) or maker.leaf()
		elseif chance(0.35) then
			text = pick(anyForms)(kind, depth - 1)
		else
			text = maker[math.random(#maker)](depth - 1)
		end
		loops = outer
		return text
	end
	-- Two numbers, where several values count.
	function pair(depth)
		local found = functions(PAIR)
		local text = if #found > 0 and chance(0.6) then call(pick(found), depth)
			else ("(values %s %s)"):format(expr("number", depth), expr("number", depth))
		-- values as the last item of values gives all its values (#341).
		if chance(0.2) then
			local first, second = expr("number", depth), expr("number", depth)
			return (pick({
				"(values %s (values %s))", "(values %s (values (values %s)))",
			}):format(first, second))
		end
		-- values in a branch of if gives every value, also around a call (#297).
		if chance(0.2) then
			if not text:find("^%(values") then text = ("(values %s)"):format(text) end
			return ("(if %s %s (values %s %s))"):format(expr("boolean", depth), text, number(), number())
		end
		return text
	end

	local function settable(kind)
		return visible(function(entry)
			return entry.mutable and (kind == nil or entry.type == kind) and (entry.shared or entry.level == level)
		end)
	end
	local function functionStatement(name, depth)
		local parameters = {}
		for index = 1, math.random(0, 3) do parameters[index] = pick(valueTypes) end
		local result = pick({ "number", "number", "string", "boolean", "[number]", "Point", "Shape", PAIR, "number?" })
		local variadic = chance(0.25)
		local before = effects
		local text = within(function()
			-- The function's own name hides others in its body, which does not call it.
			declare(name, "function")
			local method = name:find(":") ~= nil
			if method then declare("self", "self") end
			return ("(fn %s %s)"):format(name, functionText(parameters, result, depth, variadic, method))
		end)
		declare(name, "function", { fn = { parameters = parameters, result = result, variadic = variadic, effects = effects > before } })
		return text
	end

	-- Statements, or nil for one that cannot be made here, such as a `set` with no var in scope.
	local statements = {
		function(d)
			local kind = pick(valueTypes)
			local value = expr(kind, d)
			local name = newName()
			declare(name, kind)
			return ("(local %s %s)"):format(annotated(name, kind), value)
		end,
		function(d)
			local kind = pick({ "number", "number", "string", "boolean" })
			local value = expr(kind, d)
			local name = newName()
			declare(name, kind, { mutable = true, shared = chance(0.3) })
			return ("(var %s: %s %s)"):format(name, kind, value)
		end,
		function(d)
			local found = settable()
			if #found == 0 then return nil end
			local entry = pick(found)
			if entry.shared then effects += 1 end
			return ("(set %s %s)"):format(entry.name, expr(entry.type, d))
		end,
		function(d)
			local found = settable("number")
			if #found < 2 then return nil end
			effects += 1
			if chance(0.3) and not found[1].shared and not found[2].shared then
				return ("(swap! %s %s)"):format(found[1].name, found[2].name)
			end
			return ("(set (%s %s) %s)"):format(found[1].name, found[2].name, pair(d))
		end,
		function(d)
			local point = named("Point")
			if not point then return nil end
			effects += 1
			return pick({
				function() return ("(set %s.x %s)"):format(point, expr("number", d)) end,
				function() return ("(tset %s :y %s)"):format(point, expr("number", d)) end,
				function() return ("(set (%s.x %s.y) %s)"):format(point, point, pair(d)) end,
			})()
		end,
		function(d)
			local array = named("[number]")
			if not array then return nil end
			effects += 1
			if chance(0.3) then return ("(set (. %s %s) %s)"):format(trace(array), trace("1"), expr("number", d)) end
			return ("(push %s %s)"):format(array, expr("number", d))
		end,
		function(d)
			local value = pair(d)
			local head = pick({ "local", "var" })
			local a, b = twoNames("number", { mutable = head == "var" })
			return ("(%s (%s %s) %s)"):format(head, a, b, value)
		end,
		function(d)
			local value = list(3, function() return expr("number", d) end)
			local rest = chance(0.5)
			local a, b = twoNames(if rest then "[number]" else "number")
			return ("(local [%s %s %s] [%s])"):format(a, if rest then "&" else "_", b, value)
		end,
		function(d)
			local value = expr("Point", d)
			local a, b = twoNames()
			return ("(local {:x %s :y %s} %s)"):format(a, b, value)
		end,
		function(d)
			return within(function()
				local head, vector
				if chance(0.5) then head, vector = "for", range() else head, vector = "each", items(d) end
				loops += 1
				local text = ("(%s [%s] %s)"):format(head, vector, block(nil, d))
				loops -= 1
				return text
			end)
		end,
		function(d)
			return within(function()
				local name = newName()
				declare(name, "number")
				loops += 1
				local text = ("(do (var %s 0) (while (and (< %s 3) %s) (set %s (+ %s 1)) %s))"):format(name, name, expr("boolean", d), name, name, block(nil, d))
				loops -= 1
				return text
			end)
		end,
		function(d) return ("(when %s %s)"):format(expr("boolean", d), block(nil, d)) end,
		function(d) return ("(if %s (do %s) (do %s))"):format(expr("boolean", d), block(nil, d), block(nil, d)) end,
		function(d) return ("(do %s)"):format(block(nil, d)) end,
		function(d) return case(d, function() return ("(do %s)"):format(block(nil, d)) end, chance(0.5)) end,
		function(d) return trace(expr(pick(valueTypes), d)) end,
		function(d)
			-- A table with a function and a method in it.
			local name = newName()
			declare(name, "table")
			return ("(local %s {}) %s %s"):format(name, functionStatement(name .. ".one", d), functionStatement(name .. ":two", d))
		end,
		function() return "(comment (not code) at all)" end,
		function(d) return functionStatement(newName(), d) end,
		function(d) return functionStatement(newName(), d) end,
	}

	local function statement(depth)
		local text
		repeat text = pick(statements)(depth) until text
		return text
	end
	-- Statements in a scope of their own, and then a value if there is a type.
	function block(kind, depth)
		return within(function()
			local out = {}
			for _ = 1, if depth <= 0 or fuel <= 0 or guard then 0 else math.random(0, 2) do
				table.insert(out, statement(depth - 1))
			end
			if kind == PAIR then
				local last = pair(depth - 1)
				if last:find("^%(values") and chance(0.3) then
					last = ("(if %s %s %s)"):format(expr("boolean", depth - 1), last, ("(values %s %s)"):format(number(), number()))
				end
				table.insert(out, last)
			elseif kind then
				table.insert(out, expr(kind, depth))
			elseif loops > 0 and chance(0.3) then
				table.insert(out, pick({ "(break)", "(continue)", ("(when %s (break))"):format(expr("boolean", 0)), ("(when %s %s (continue))"):format(expr("boolean", 0), trace(number())) }))
			elseif #out == 0 then
				table.insert(out, trace(number()))
			end
			return table.concat(out, " ")
		end)
	end

	local lines = {}
	repeat
		table.insert(lines, statement(3))
	until fuel <= 0 and #lines > (if checked then 1 else 4) or #lines > 14
	-- The value of the program: what `t` recorded, and every name still in scope.
	local results = {}
	for index, entry in visible(function(entry) return makers[entry.type] ~= nil end) do
		results[index] = (":r%d %s"):format(index, entry.name)
	end
	return ("%s%s\n{: seen %s}\n"):format(PRELUDE, table.concat(lines, "\n"), table.concat(results, " "))
end

return generate
