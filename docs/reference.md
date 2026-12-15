# Taro language reference

Taro compiles to a standalone [Luau](https://luau.org) module with `--!strict`. This page lists every form the compiler accepts. For planned features, see the [roadmap issues](https://github.com/joshrotenberg/taro/issues). If you know Fennel, Clojure or Luau, read [Coming from Fennel, Clojure or Luau](#coming-from-fennel-clojure-or-luau) first: it lists the guesses from those languages that compile to something else, or fail with an error that does not say what to write.

## Compiler API

```luau
local taro = require("./src/taro")
local luau = taro.compile(source, "file.taro", { native = false })

-- With a map from generated positions back to the source:
local luau, map = taro.compileWithMap(source, "file.taro")
local line, column = taro.locate(map, generatedLine, generatedColumn)
```

Taro reports syntax and form errors as `file:line:column: message`, with byte columns.

| Option | Effect |
| --- | --- |
| `native` | Start the module with `--!native` |
| `readModule` | `function(path, from)` giving the source and file name of an `import-macros` module |
| `repl` | State shared by REPL entries; see [Command line](#command-line) |
| `requires` | Names a module may use without binding them, such as `{ fs = "@lune/fs" }`: a module that uses `fs` starts with `local fs = require("@lune/fs")`. A table such as `{ module = "@taro/script", field = "sh!" }` binds one field of a module |
| `macros` | Macro modules imported before the file's first form, such as `{ "@taro/task" }`; not passed on to the modules the file imports macros from |
| `globals` | Globals the host provides beyond Luau's, such as `{ "game", "workspace" }`. Any other name that is not bound is a compile error; see [Names](#names) |

## Command line

The `taro` executable from a release and `lune run cli.luau` from a checkout take the same arguments.

| Command | Effect |
| --- | --- |
| `taro file.taro args...` | Compile and run the file in [Lune](https://github.com/lune-org/lune), passing `args` as `...` |
| `taro - args...` | Compile and run standard input |
| `taro -e code args...` | Compile and run `code` in Lune, passing `args` as `...`, and print its values as `repl` does. `taro -e -` reads the code from standard input |
| `taro -i -e code`, `taro -i file.taro` | Run with `lines` bound to an array of the lines of standard input, without their line breaks |
| `taro -o -e code`, `taro -o file.taro`, `taro -o -` | Print each value the program gives on its own line, and each item of an array value on its own line, with strings unquoted, in place of what `-e` prints |
| `taro -c file.taro`, `taro --compile file.taro` | Print the compiled module |
| `taro -c file.taro -o file.luau` | Write the compiled module to a file, creating its directory |
| `taro`, `taro repl` | Start an interactive session |
| `taro run file.taro args...` | The same as `taro file.taro args...` |
| `taro build src -o out` | Compile each `.taro` file under `src` to the same path under `out`, with a `.luau` extension. Copies `.luau` and `.lua` files, so `out` runs on its own. Skips hidden entries and `out`. Writes nothing if any file fails to compile |
| `taro build file.taro -o file.luau` | Compile one file |
| `taro check paths...` | Type-check each file, and every `.taro` file under each directory, with [`luau-analyze`](https://github.com/luau-lang/luau) |
| `taro fmt paths...` | Format each file, and every `.taro` file under each directory, in place |
| `taro fmt --check paths...` | List the files that formatting would change, with exit code 1 if there are any |
| `taro fmt -` | Format standard input to standard output |
| `taro test paths...` | Run the tests in each `*_test.taro` and `*-test.taro` file under `paths`, by default `.`. See [Tests](#tests) |
| `taro tasks` | List the tasks in `tasks.taro`, found in the current directory or the closest parent that has one. See [Tasks](#tasks) |
| `taro task name args...` | Run a task after its dependencies, passing `args` to it. `--quiet` before `name` stops it naming each task and command on standard error |
| `taro --version` | Print the version |

A command name wins over a file of the same name: `taro test` runs the tests, while `taro ./test` runs a file named `test`. The file to run is compiled as Taro whatever its extension, unless it ends in `.luau` or `.lua`. Each command except `fmt` and `--version` takes `--native`, before the file. `test` also takes `--match text`, which runs only the tests whose names contain `text`. Errors and diagnostics go to stderr.

A file can start with a `#!` line, which the compiler and the formatter skip, so a script can run directly:

```sh
#!/usr/bin/env taro
(print "hello" ...)
```

After `chmod +x hello`, `./hello a b` prints `hello a b`. Script arguments arrive in `...`; Lune's `process.args` holds `taro`'s own arguments, starting with the script's path.

Running a file loads the program with Lune's `@lune/luau`. A relative `require` loads a `.taro` module, compiled on first use, or a `.luau` or `.lua` module, resolved as `check` resolves them. Each module loads once. Other requires, such as `@lune/fs`, go to Lune. A runtime error reports the `.taro` line of the statement that raised it, and the exit code is 1. An error message that the program catches with `pcall` or `xpcall` names that line too, such as `main.taro:4:14: attempt to concatenate string with nil`, under `taro file.taro`, `-e`, `test` and `task`; an error value that is not a string is passed on unchanged. Code that `build` writes runs without the `.taro` positions, so there its messages hold lines of the generated Luau.

Lune's libraries `fs`, `process`, `net`, `serde`, `stdio`, `regex` and `datetime` need no `require`. A module that uses one of these names without binding it starts with the require, such as `local fs = require("@lune/fs")`, in every command, so `check` types the calls and `build` output runs in Lune. A local or parameter of the same name takes precedence:

```clojure
(each [_ name (ipairs (fs.readDir "."))]
  (print name))
(print (serde.encode :json {:args process.args}))
```

`-e` runs as `run` does, with relative requires resolved from the current directory. Errors read `-e:line:column`; nothing is printed when the code returns no values or only `nil`.

`repl` reads forms from standard input and prints each entry's values, with strings quoted. An entry can span lines: input that ends inside a form or string waits for more. Top-level `local`, `var`, `fn` and macro definitions persist between entries; a function from an earlier entry sees later `set`s of a `var`. Ctrl-D ends the session. The compiler option `repl` provides this to other hosts: pass the same `{ bindings = {}, macros = {} }` table for each entry, and run each compiled entry with a global `__taro_repl` table, which holds the top-level names.

`fmt` keeps comments and line breaks as written, except line breaks before a closing bracket. It indents each line by the forms open at its start: two spaces for the body of `fn`, `let`, `when`, `each`, `case`, `local` and other binding and body forms, aligned with the first argument for a call or `if` whose first argument is on the head's line, and one column inside `[` and `{`. It puts one space between tokens on a line, moves closing brackets at the start of a line to the end of the line before, and keeps at most one blank line in a row. Strings are kept verbatim. A file the reader rejects is reported and left unchanged.

`check` and `fmt` take any number of files and directories, such as `taro check src tests tasks.taro`, and work on each file once. A path that does not exist is an error, with exit code 1, before anything is changed or checked.

For strict type diagnostics, run `lune run cli.luau check file.taro`. It compiles the files and every module they reach through relative requires into a temporary `.taro-check` directory, analyzes the result with one `luau-analyze` run, removes the directory, and rewrites each diagnostic's position to the `.taro` file, including one in a module that the files only reach through a `require`. Each diagnostic is reported once. The temporary directory sits in the deepest directory that holds all of those modules, so `.luaurc` files there and above apply. Positions resolve to the nearest enclosing form: each statement, call, operator, string, number and table literal is mapped, while a name resolves to the form around it. The exit code is `luau-analyze`'s.

A `@lune/...` require checks against the type definitions that `lune setup` writes to `~/.lune/.typedefs/<version>`, for the Lune version running `taro`. `check` runs `lune setup` if they are missing, copies them into `.taro-check/.lune`, and points a `.luaurc` alias there.

## Libraries

Libraries that ship with Taro are required as `@taro/<name>`, in `require` and `import-macros`. They are Taro modules, embedded in the `taro` executable and kept in `lib/` in the repository.

| Command | `@taro/` requires |
| --- | --- |
| `run`, `-e`, `repl` | Compile and load the library on first use |
| `check` | Compile the libraries a program reaches into `.taro-check/.taro`, reached through an alias in `.taro-check/.luaurc`, so callers are type-checked |
| `build src -o out` | Write the libraries the output requires to `out/.taro`, and an alias for them to `out/.luaurc`, so `out` runs on its own in Lune |
| `build file.taro -o file.luau` | Report an error: build the file's directory instead |

### Tests

`taro test` loads each test file, which registers its tests with `deftest`, and then runs the tests in order. It prints each failure with its `.taro` position, then a summary, and exits with code 1 if a test failed, a file did not load, or no test ran. Test files import the macros from `@taro/test`:

```clojure
(import-macros :@taro/test)
(local calc (require :../src/calc))

(deftest doubles
  (testing "small numbers"
    (assert-eq 4 (calc.double 2))
    (assert-is (> (calc.double 2) 3))))
```

| Macro | Meaning |
| --- | --- |
| `(deftest name body ...)` | Register a test. A failed assertion or an error ends it |
| `(testing "description" body ...)` | Run the body, adding the description to the messages of assertions that fail in it |
| `(assert-eq expected actual message)` | `actual` equals `expected`, comparing tables by their contents |
| `(assert-ne unexpected actual message)` | `actual` differs from `unexpected` |
| `(assert-is value message)` | `value` is neither `nil` nor `false` |
| `(assert-not value message)` | `value` is `nil` or `false` |
| `(assert-match pattern value message)` | `value` matches the `case` pattern |

`message` is optional and defaults to the source of the tested form, so a failure reads:

```
FAIL doubles
  test/calc_test.taro:5:5: small numbers: (calc.double 2): expected 4, got 5
```

The names follow [fennel-test](https://gitlab.com/andreyorst/fennel-test). `taro check` checks test files like any other. Running a test file with `taro file.taro` only registers its tests.

The assertions are also functions of the module, for use without macros. Each raises an error at the line that called it, prefixed with the optional `message`:

| Function | Fails unless |
| --- | --- |
| `(eq expected actual message)` | `actual` equals `expected`, comparing tables by their contents |
| `(ne unexpected actual message)` | `actual` differs from `unexpected` |
| `(truthy value message)` | `value` is neither `nil` nor `false` |
| `(falsy value message)` | `value` is `nil` or `false` |
| `(equal? a b)` | Not an assertion: whether `a` and `b` are equal, comparing tables by their contents |
| `(view value)` | Not an assertion: text for a value, with strings quoted and table keys sorted |
| `(no-match pattern value message)` | Always fails, reporting that `value` does not match the pattern text `pattern` |

```clojure
(local t (require :@taro/test))
(t.eq [1 2] [1 3] "pair")
```

This fails with `pair: expected [1 2], got [1 3]`.

### Scripts

`@taro/script` runs other programs:

```clojure
(local {: sh : sh!} (require :@taro/script))
(local branch (sh "git" "branch" "--show-current"))
(sh! "git" "push" "origin" branch)
(print (sh "sort" {:stdin "b\na\n"}))
```

| Function | Effect |
| --- | --- |
| `(sh program arg ... options)` | Run `program` with the arguments and give its output, without a final line break. If it exits with a code other than 0, raise an error such as `git push exited with code 1: ...`, holding the program's error output |
| `(sh! program arg ... options)` | Run `program` as `sh` does, with its output and error output going straight to the terminal; give `nil` |
| `(set-echo on)` | Set whether `sh!` writes each command to standard error before running it, as `$ git push origin main`. Off, except under `taro task` |

The arguments are passed as they are, with no shell; run `(sh "sh" "-c" "...")` for one. The optional table at the end sets `:cwd`, the directory to run in, `:env`, a table of environment variables to add, and `:stdin`, text for the program's standard input. Lune 0.10 cannot pass that text to a program on Windows, so there `:stdin` raises an error instead of running the program with no input. A program that cannot start raises an error such as `sh: cannot run gti: No such file or directory`.

`(parse-args args spec)` splits command-line arguments, such as `[...]` in a script, into options and the other arguments, as [babashka.cli](https://github.com/babashka/cli) does:

```clojure
(local {: parse-args} (require :@taro/script))
(local {: opts : args} (parse-args [...] {:alias {:v :verbose} :flags [:verbose] :coerce {:count :number}}))
(when opts.verbose
  (print "counting" (or opts.count 1) "of" (table.concat args " ")))
```

| Argument | Gives |
| --- | --- |
| `--name value`, `--name=value` | `name` set to the string `"value"` |
| `--name` before another option or last, or a name in `:flags` | `name` set to `true`; a flag never takes the next argument |
| `--no-name` | `name` set to `false` |
| `-n value`, `-n` | The option that `:alias` maps `n` to, or `n`, read as a long option |
| `-abc` | `a`, `b` and `c` set to `true`, each through `:alias` |
| `--` | Ends the options: the arguments after it are plain arguments |
| `-`, and any argument not starting with `-` | A plain argument, in `args` |

A value that starts with `-` followed by a digit, such as `-5`, is a value, not an option. `:coerce` maps an option to `"number"` to convert its value, raising an error such as `--count expects a number, got many` for a value that is not one. A later option of the same name replaces an earlier one.

### Tasks

`taro task name` runs a task defined in `tasks.taro`, looked for in the current directory and then in each parent, as [Babashka tasks](https://book.babashka.org/#tasks) and [just](https://just.systems) do. The tasks are written in Taro:

```clojure
; tasks.taro
(task :clean "Remove build output"
  (when (fs.isDir "out")
    (fs.removeDir "out")))

(task :build {:depends [:clean]} "Compile src to out"
  (sh! "taro" "build" "src" "-o" "out"))

(task :greet "Greet the people named after the task"
  (local {: opts : args} (parse-args [...] {:flags [:loud]}))
  (print (if opts.loud "HELLO" "hello") (table.concat args " ")))
```

```sh
$ taro tasks
clean  Remove build output
build  Compile src to out
greet  Greet the people named after the task
$ taro task greet --loud ana bo
task: greet
HELLO ana bo
```

`(task name options doc body ...)` defines a task. `name` is a string such as `:build`. `options`, a table, is optional; its `:depends` lists the tasks to run first. `doc` is an optional string, shown by `taro tasks`. The body runs with the arguments given after the task name as `...`. A file named `tasks.taro` needs no import for `task`, for `task-root`, or for `sh`, `sh!` and `parse-args` from [`@taro/script`](#scripts), in any command, so `taro check tasks.taro` type-checks it. Elsewhere, import the macro with `(import-macros :@taro/task)`.

`taro task` runs the dependencies first, each once, in the order `:depends` lists them, depth first, then the task. Only the task named on the command line receives the arguments. Before anything runs, it reports a dependency cycle, such as `task cycle: a -> b -> a`, an unknown task, or a dependency that is not defined, with exit code 1. An error in a task stops the run with exit code 1, reporting the task and its `.taro` position; `sh!` raises one when a program fails.

To keep logs readable, `taro task` writes `task: name` to standard error before each task it runs, and `sh!` writes each command, as `$ program args`, before running it; `sh` does not, since its output is a value. `taro task --quiet name` writes neither. An option after the task name goes to the task.

```text
$ taro task build
task: clean
task: build
$ taro build src -o out
src/main.taro:3:2: unknown name pritn
task build: tasks.taro:7:3: taro build src -o out exited with code 1
```

Tasks run in the directory `taro` was started in, which may be below the one holding `tasks.taro`. `(task-root)` gives the absolute path of the directory holding `tasks.taro`; pass `{:cwd (task-root)}` to `sh` and `sh!`, or join paths to it, to work from there. Lune cannot change its own working directory, so relative paths in `fs` calls stay relative to where `taro` started.

The functions of `@taro/task` are for `taro task`, and for testing tasks:

| Function | Effect |
| --- | --- |
| `(task-root)` | The directory holding `tasks.taro` |
| `(plan name)` | The tasks `taro task name` would run, in order, raising an error for a cycle or an unknown task |
| `(run name args ...)` | Run the tasks of `(plan name)`, passing the arguments to the last |
| `tasks` | The tasks defined so far, in order, each a table with `:name`, `:doc`, `:depends` and `:run` |

### Core

`@taro/core` holds the functions most programs need for arrays, tables, strings and sets. It is written in Taro, versioned with the compiler, and typed with generics, so `taro check` checks the calls. Every function is eager, a function that gives a table gives a new one, and none changes its arguments. Collection functions take the function first and the array last, as in Clojure. A set is a table whose keys are its members, each mapped to `true`.

```clojure
(local c (require :@taro/core))
(local words (c.split "the cat and the hat" " "))
(print (c.join "," (c.distinct words)))
(print (. (c.frequencies words) :the))
(print (c.get-in {:a {:b 1}} [:a :b]))
```

| Function | Gives |
| --- | --- |
| `(map f xs)` | An array of `(f x)` for each `x` in `xs` |
| `(filter pred xs)` | The items for which `(pred x)` is truthy |
| `(keep f xs)` | The values of `(f x)`, leaving out `nil` |
| `(reduce f init xs)` | `(f (f init x1) x2)` and so on; `init` is required |
| `(some f xs)` | The first truthy value of `(f x)`, or `nil` |
| `(every? pred xs)` | Whether `(pred x)` is truthy for every item; `true` for an empty array |
| `(group-by f xs)` | A table from each value of `(f x)` to the items that gave it, in order |
| `(frequencies xs)` | A table from each distinct item to the number of times it occurs |
| `(partition n xs)` | Arrays of `n` items each; items left over at the end are dropped |
| `(sort-by key xs)` | The items ordered by `(key x)` with `<`; items with equal keys keep their order |
| `(distinct xs)` | The items without repeats, each where it first occurs |
| `(keys t)`, `(vals t)` | The keys or values of a table, in the order `pairs` gives them |
| `(merge t ...)` | A table with the entries of each table; a later table's value for a key wins |
| `(get-in t path default)` | The value found by looking up each key of `path` in turn, or `default` (optional) where there is none |
| `(assoc-in t path value)` | A copy of `t` with `value` at `path`. Copies each table along the path, starts a new one where a key is missing, and raises an error where a value on the path is not a table |
| `(update-in t path f)` | A copy of `t` with the value at `path` replaced by `(f value)` |
| `(count x)` | The entries in a table, the bytes in a string, or 0 for `nil` |
| `(empty? x)` | Whether `x` is a table with no entries, an empty string, or `nil` |
| `(split s separator)` | The parts of `s` between occurrences of `separator`, which is plain text, not a pattern |
| `(join separator xs)` | The items as text, with `separator` between them |
| `(trim s)` | `s` without whitespace at either end |
| `(starts-with? s prefix)`, `(ends-with? s suffix)`, `(includes? s text)` | Whether `s` begins with, ends with or contains the text |
| `(lines s)` | The lines of `s`, split at `\n` or `\r\n`; a final line break does not add an empty line |
| `(set xs)` | A set of the items |
| `(union a b)`, `(intersection a b)`, `(difference a b)` | The members of either set, of both, or of `a` only |
| `(identity x)` | `x` |
| `(comp f g)` | A function that gives `(f (g x))`; nest calls to compose more |
| `(partial f arg ...)` | A function that calls `f` with these arguments, followed by its own |
| `(inc x)`, `(dec x)` | `x` plus or minus 1 |

`set` is a special form, so destructuring the module as `(local {: set} ...)` does not work; call it as `c.set`.

A function passed to `map`, `filter`, `reduce`, `sort-by` and the others needs typed parameters to pass `taro check` when it applies arithmetic or `..` to them: write `(c.map (fn [x: Item] (* 2 x.n)) xs)`, not `(c.map #(* 2 $.n) xs)`. Luau does not infer a function literal's parameters from the array passed with it. Typed parameters always work, and a function that is already typed, such as `c.inc`, needs nothing.

## Language

| Source | Meaning |
| --- | --- |
| `(fn f [x: number] (+ x 1))` | Local recursive function with an optional Luau type name on the parameter |
| `(fn [x] (+ x 1))` | Anonymous function |
| `#(+ $1 1)`, `#(print $...)`, `#[$1 $2]` | Hash function: an anonymous function of its arguments `$1` to `$9`, or `$...` |
| `(fn f [a ...] (g ...))` | Variable arguments. `...` must be the last parameter |
| `(fn f [x] "Doubles x." (* x 2))` | A docstring: a string before other body forms, after the parameters and any return type |
| `(local x value)` | Bind an immutable name for the rest of the enclosing body |
| `(var x value)` | Bind a mutable name. Only `var` names can be targets of `set` |
| `(set x v)`, `(set t.field v)`, `(set (. t k) v)` | Assign to a `var` or a table field. Fields of any table can be set, including a global's: `(set _G.answer 42)`, `(set math.tau (* 2 math.pi))` |
| `(tset t k v)`, `(tset t k1 k2 v)` | [Fennel](https://fennel-lang.org)'s name for `(set (. t k1 k2) v)` |
| `(let [x 2 y (+ x 1)] (* x y))` | Sequential bindings in a new scope |
| `(do expr ... last)` | Evaluate in order and return the final value |
| `(if test yes no)` | Evaluate one branch. Omitting the else yields `nil` |
| `(if a x b y z)` | Multiple clauses compile to `elseif` |
| `(when test body ...)` | Run the body when `test` is truthy. Yields `nil` otherwise |
| `(while test body ...)` | Loop while `test` is truthy |
| `(for [i 1 10 2] body ...)` | Numeric loop with an optional step |
| `(each [k v (pairs t)] body ...)` | Generic loop. The last item is the iterator; a plain table uses Luau's generalized iteration |
| `(each [(k v) (pairs t)] body ...)` | The same loop, with the names in parentheses as in Fennel. Also in `icollect`, `collect` and `accumulate` |
| `(break)`, `(continue)` | Leave the loop, or skip to its next iteration |
| `(for [i 1 10 &until (> i n)] ...)`, `(each [k v t &until done] ...)` | Stop the loop before the body when the condition is truthy |
| `[10 20]`, `{:name "Taro"}` | One-based arrays and tables, with `:name` denoting the string `"name"`. A string key that is a Luau identifier compiles to `{name = "Taro"}`, others to `{["full name"] = "Taro"}` |
| `{: name : size}` | Shorthand for `{:name name :size size}`: a `:` key takes the text of the local name after it. It mixes with other pairs, as in `{: name :size 3}` |
| `(. data :items 1)`, `data.items` | Index a table. Each extra key indexes the previous result. An identifier key compiles to a field: `data.items[1]` |
| `(?. data :items 1)` | Like `.`, but gives `nil` when the table or any value along the way is `nil`. Each level is tested against `nil`, so Luau narrows it |
| `(table.concat xs ", ")` | Call a Luau function |
| `(s:upper)`, `(: s :upper)` | Method call |
| `(: obj name x)`, `(: obj :my-method)` | Method call by a computed or non-identifier name: `obj[name](obj, x)`, with `obj` evaluated once. Strict Luau types such a call only on tables whose type allows the key |
| `(fn M.add [a b] ...)`, `(fn M:get [] self.n)` | Define a table field or method (`self` is implicit). A name that is not a Luau identifier keeps its text: `(fn M.starts-with? ...)` compiles to `M["starts-with?"] = function(...)`; call it as `(M.starts-with? s p)`, or a method as `(: M :add! 1)` |
| `(-> x (f a) g)` | Insert the previous result as the first argument, giving `(g (f x a))` |
| `(->> x (f a) g)` | Insert the previous result as the last argument, giving `(g (f a x))` |
| `(-?> x (. :a) (. :b))`, `(-?>> ...)` | Like `->` and `->>`, but stop with `nil` when a step gives `nil`. Each result is saved and tested, so Luau narrows it to a non-nil type |
| `(doto (make) (: :init) (table.insert 1))` | Evaluate a value once, call each form with it as the first argument, and give the value |

The last expression of a file or function supplies its return value. Loops and `set` yield `nil`. Loop variables and parameters are immutable; bind a `var` inside the loop to change a copy. Loop bindings take type annotations, such as `(for [i: number 1 3] ...)`.

A hash function `#form` is `(fn [$1 ... $n] form)`, where `$n` is the highest argument the form uses, so `#(+ $2 1)` takes two arguments and ignores the first. `$` means `$1`, `$1.name` and `($:upper)` index it, and `#(g $...)` takes any number of arguments, which cannot be combined with numbered ones. A hash function inside another has its own arguments. `#` followed by space or a closing bracket is still the length operator, `(# xs)`. Hash function arguments cannot be annotated; give the function a typed place, such as `(local inc: (-> [number] number) #(+ $1 1))` or a typed parameter, and Luau infers them:

```clojure
(fn apply [f: (-> [number] number) x: number] -> number (f x))
(print (apply #(* $ 2) 5))
```
```luau
print(apply((function(__taro_arg1)
	return (__taro_arg1 * 2)
end), 5))
```

A parameter of a generic function, such as `map`'s in `@taro/core`, is not such a place: Luau does not infer the arguments of a function passed there. See [Writing code that passes `check`](#writing-code-that-passes-check).

A named function keeps its docstring as `---` comment lines above the generated function, where Luau tooling shows them as documentation. Lines after the first lose the indentation they share. An anonymous function's docstring is dropped, and a body that is only a string returns it.

```clojure
(fn area [w: number h: number] -> number
  "The area of a w by h rectangle.
  Both sides are in meters."
  (* w h))
```
```luau
--- The area of a w by h rectangle.
--- Both sides are in meters.
local function area(w: number, h: number): number
```

`(break)` and `(continue)` are statements. They must be the last form of their body, they must appear in a `while`, `for` or `each` body of the same function, and they cannot appear inside an expression. They can appear inside `when`, `if`, `do`, `let` and `case` within the loop body. `&until cond` comes last in a `for` or `each` binding vector, can use the loop's bindings, and compiles to `if cond then break end` at the top of the body.

## Literals

| Literal | Examples |
| --- | --- |
| Decimal | `42`, `-3.5`, `.5`, `1e-3`, `1_000_000` |
| Hexadecimal | `0xff`, `0XFF_FF` |
| Binary | `0b1010`, `0B1111_0000` |
| String | `"text"`, with the escapes below |
| Keyword | `:name`, the string `"name"` |
| Infinity, NaN | `.inf`, `-.inf`, `.nan` |
| Other | `true`, `false`, `nil` |

As in Luau, `_` can appear among a number's digits, and the literal is emitted as written. `.inf`, `-.inf` and `.nan` are Fennel's names for infinity and NaN, and compile to `math.huge`, `(-math.huge)` and `(0 / 0)`. NaN never equals itself, so a `.nan` pattern in `case` never matches. `view` in a macro prints these values with the same names.

| Escape | Meaning |
| --- | --- |
| `\n` `\r` `\t` `\a` `\b` `\f` `\v` | Control characters |
| `\"` `\'` `\\` | Quote, apostrophe, backslash |
| `\xNN` | Byte with two hex digits |
| `\d`, `\dd`, `\ddd` | Byte with up to three decimal digits, at most 255 |
| `\u{XXXX}` | UTF-8 encoding of a code point, at most `10FFFF` |
| `\z` | Skips the following whitespace, including newlines |
| `\` before a newline | A newline |

Unlike Luau, Taro rejects an unknown escape such as `\q`. Strings that are valid UTF-8 are emitted as written; others have their high bytes escaped. A string must be followed by whitespace, a bracket, a comment or a quote prefix: `"a"b` and `"a""b"` are errors, since they are most likely typos.

## Names

A local name can contain `-`, `?` and `!`, which Luau identifiers cannot. In the generated Luau, `-` becomes `_`, `?` becomes `_p` and `!` becomes `_bang`:

| Taro | Luau |
| --- | --- |
| `(fn make-xs [n] [n])` | `local function make_xs(n)` |
| `(local empty? true)` | `local empty_p = true` |
| `(var count! 0)` | `local count_bang = 0` |
| `(local my-value 1) (local my_value 2)` | `local __taro_6d792d76616c7565 = 1` |

A name keeps an encoded form, `__taro_` and the hex of its bytes, when its readable name is written anywhere in the module, as `my_value` is in the last row, or when two names would share one, such as `a?` and `a-p`. So a readable name never refers to or hides a name the module writes, including a global. Names that start with `__taro_`, and the names `type` and `table`, are always encoded. Top-level names in the REPL are always encoded, since later entries can write any name. Only local names change: string keys such as `{:first-name n}` and fields such as `t.my-key` and `t.empty?` keep their text.

A name must be bound before it is used, as a local, a parameter or a pattern name, or by an earlier entry in the REPL, unless it is one of these globals:

| Globals | Where they come from |
| --- | --- |
| `_G`, `_VERSION`, `assert`, `error`, `gcinfo`, `getfenv`, `getmetatable`, `ipairs`, `newproxy`, `next`, `pairs`, `pcall`, `print`, `rawequal`, `rawget`, `rawlen`, `rawset`, `require`, `select`, `setfenv`, `setmetatable`, `tonumber`, `tostring`, `type`, `typeof`, `unpack`, `xpcall`, `bit32`, `buffer`, `coroutine`, `debug`, `math`, `os`, `string`, `table`, `utf8`, `vector` | Luau, as `luau-analyze` knows them |
| `fs`, `process`, `net`, `serde`, `stdio`, `regex`, `datetime` | Lune, through the `requires` option that `taro` passes; see [Command line](#command-line) |
| `lines` | `taro -i` |
| Any name in the `globals` compiler option | The host, such as `game` on Roblox |

Any other name is a compile error, with a hint where it is a form from another language:

```text
e.taro:1:2: unknown name defn; define a function with (fn name [params] ...)
```

Reach any other global through `_G`, as in `(set _G.answer 42)` and `(print _G.answer)`. A function that calls one defined after it needs a `var` declared first; see [Coming from Fennel, Clojure or Luau](#coming-from-fennel-clojure-or-luau).

## Destructuring

`let`, `local`, `var`, function parameters and `each` accept patterns wherever they accept a name.

| Pattern | Binds |
| --- | --- |
| `[a b]` | `a = t[1]`, `b = t[2]` |
| `[a _ c]` | `_` skips a position |
| `[a & rest]` | `rest = {table.unpack(t, 2)}` |
| `[a b &as all]` | `all = t` |
| `{:name n}`, `{"key" k}`, `{1 first}` | `n = t.name`, `k = t["key"]`, `first = t[1]` |
| `{: name}` | `name = t.name` |
| `{:x x &as p}` | `p = t` |
| `{:pos [x y]}` | Patterns nest |

Annotate a name inside a pattern as usual, `[x: number y]`, or the whole pattern with a separate colon: `(fn len [{: x : y}: Point] ...)`. A pattern compiles to a temporary local followed by one `local` per name, so it adds no function calls.

Forms in statement or tail position compile to Luau statements. A statement form used inside an expression, such as `(+ 1 (do ... x))`, runs as statements before the enclosing statement and leaves its value in a temporary; see [Statement forms in expressions](#statement-forms-in-expressions). A call produces a single value, except in tail position, as the value of a multiple binding, or as the last argument of a call or the last item of an array; see [Multiple values](#multiple-values). Literals are described under [Literals](#literals). A semicolon starts a line comment. The prefix operators are `+`, `-`, `*`, `/`, `//`, `%`, `^`, `..`, `=`, `~=`, `<`, `<=`, `>`, `>=`, `and`, `or`, `not`, and `#`. Fennel's names `not=` and `length` mean `~=` and `#`. `(comment ...)` compiles to no code, and its value is `nil`.

| Form | Result |
| --- | --- |
| `(+)`, `(*)`, `(..)`, `(and)`, `(or)` | `0`, `1`, `""`, `true`, `false` |
| `(+ x)`, `(* x)`, `(.. x)`, `(and x)`, `(or x)` | `x` |
| `(- x)`, `(/ x)` | `-x`, `1 / x` |
| `(< a b c)`, `(= a b c)`, `(not= a b c)` | `a < b and b < c`, and so on: a chain of comparisons that stops at the first one that fails |

A comparison chain evaluates each operand once, in order: a middle operand that is not a name or a literal is bound to a local first, along with the operands before it. `-`, `/`, `//`, `%`, `^` and the comparisons need at least the operands shown.

## Statement forms in expressions

A statement form, such as `do`, `let`, `when`, `case` or a named `fn`, can appear inside an expression. Its statements are hoisted before the statement that contains the expression, and its value is assigned to a temporary:

```clojure
(print (+ 1 (do (print :one) 2)))
```
```luau
local __taro_tmp1
do
	print("one")
	__taro_tmp1 = 2
end
```

Evaluation order is kept:

- Operands to the left of a hoisted one are saved to temporaries first, unless they are literals, names other than `var`s, or anonymous functions.
- A later operand of `and` or `or` runs inside an `if` that tests the operands before it.
- A later condition of `if` runs in an `else` branch, and a `while` condition with statements becomes `while true do ... if not cond then break end ... end`.
- `set` evaluates the tables and keys of its targets before its value.

The one exception is a `case` or `match` guard containing a statement form, which compiles to an immediately called function that yields one value. `break` and `continue` inside an expression are still a compile error.

## Comprehensions

| Form | Result |
| --- | --- |
| `(icollect [_ v (ipairs xs)] (* v 2))` | An array of the body's values, skipping `nil` |
| `(fcollect [i 1 10 2] (* i i))` | The same over a numeric range, as `for` takes it |
| `(collect [k v (pairs t)] (values v k))`, `(collect [k v (pairs t)] v k)` | A table of key/value pairs, skipping pairs where either is `nil` |
| `(accumulate [sum 0 _ v (ipairs xs)] (+ sum v))` | The accumulator after the body has replaced it on each step |
| `(faccumulate [n 1 i 1 5] (* n i))` | The same over a numeric range |

The binding vector is the one `each` or `for` takes, with `&until cond` to stop early. `icollect`, `fcollect` and `collect` take `&into table` to add to an existing table. Each form has one body form (`collect` may have two, the key and the value); wrap several in `do`. A `collect` body can be a statement form whose branches give both, such as `(when ok (values k v))`. `accumulate` and `faccumulate` take one accumulator, which can be annotated: `(accumulate [sum: number 0 ...] ...)`. A list of names takes several: the initial value is a call, `...` or `(values ...)`, as in a multiple binding, and the body gives each new value. The form gives every accumulator in tail position and as the value of a multiple binding, and the first anywhere else:

```clojure
(fn range [xs: [number]] -> (values number number)
  (accumulate [(lo hi) (values math.huge (- math.huge)) _ x (ipairs xs)]
    (values (math.min lo x) (math.max hi x))))
```
```luau
local function range(xs: {number}): (number, number)
	local __taro_tmp1, __taro_tmp2 = math.huge, (- math.huge)
	for _, x in ipairs(xs) do
		__taro_tmp1, __taro_tmp2 = (math.min(__taro_tmp1, x)), math.max(__taro_tmp2, x)
	end
	return __taro_tmp1, __taro_tmp2
end
```

Each form compiles to a loop over temporaries, with no function calls, so Luau infers the result: `{number}` for an `icollect` of numbers, `{[string]: number}` for a `collect` of string keys and number values.

```clojure
(fn total [xs: [number]] -> number
  (accumulate [sum 0 _ x (ipairs xs)] (+ sum x)))
```
```luau
local function total(xs: {number}): number
	local __taro_tmp1 = 0
	for _, x in ipairs(xs) do
		__taro_tmp1 = (__taro_tmp1 + x)
	end
	return __taro_tmp1
end
```

## Varargs

A function whose last parameter is `...` receives any further arguments. Annotate them with `...: Type`.

`_` can repeat among the parameters of a function and the bindings of `each`. A local named `type` or `table` compiles to an encoded Luau name, so generated pattern tests and rest patterns still reach the global functions.

<!-- doctest: (local a 1) (local g print) -->
| Taro | Luau | Values |
| --- | --- | --- |
| `(g a ...)` | `g(a, ...)` | All of them, as the last argument |
| `[...]` | `{...}` | All of them, as the last element |
| `...` in tail position | `return ...` | All of them |
| `(select "#" ...)` | `select("#", ...)` | The count |
| `(+ ... 1)` | `(... + 1)` | The first one |

`...` is available at the top level of a module, where it holds the module's arguments, and in functions that declare it. Using it anywhere else is a compile error, including in a nested function that does not declare its own `...`. A statement form inside an expression runs in the same function, so `...` works there too.

A call that is the last argument keeps every result, so `(g (select 2 ...))` passes the arguments from the second on. See [Multiple values](#multiple-values).

## Multiple values

<!-- doctest: (var a 1) (var b 2) (local x 1) (local f print) (local g print) (fn divmod [m n] (values (// m n) (% m n))) -->
| Taro | Luau |
| --- | --- |
| `(values a b)` in tail position | `return a, b` |
| `(values)` in tail position | `return` |
| `(f x)` in tail position | `return f(x)`, with every result |
| `(local (q r) (divmod 7 2))` | `local q, r = divmod(7, 2)` |
| `(let [(ok err) (pcall f)] ...)`, `(var (a b) ...)` | The same, in a let or as mutable names |
| `(set (a b) (values b a))` | `a, b = b, a` |
| `(local (_ second) (f))` | `_` takes a position without binding it |
| `(local (ok [x y]: [number]) (pcall f))` | Items can be patterns and take types |
| `(pick-values 2 (f x))` in tail position | `local ... = f(x)`, then those two names are returned |
| `(pick-values 1 (f x))` in tail position | `return (f(x))` |
| `(pick-values 0 (f x))` in tail position | `f(x)`, then `return` |
| `(g a (f x))` | `g(a, f(x))`, with every result of `f` |
| `(g (f x) a)` | `g((f(x)), a)`, with the first result of `f` |
| `[a (f x)]` | `{a, f(x)}`, with every result of `f` |
| `(g a (values b (f x)))` | `g(a, b, f(x))` |
| `(g (pick-values 1 (f x)))` | `g((f(x)))` |

The value of a multiple binding or `set` can be a call, `...`, or `(values ...)`. As in Luau, only the last expression in `(values ...)` contributes more than one value. Missing values are `nil`; extra values are dropped.

`(pick-values n expr)` gives exactly the first `n` values of `expr`, padded with `nil`, where several values count: in tail position, as the value of a multiple binding or `set`, last in `(values ...)`, and as the last argument of a call or the last item of an array. `n` must be a non-negative integer literal. Where one value is wanted, such as an argument, it gives the first value, or `nil` for `0`; as a statement it runs `expr`. The temporaries take inferred types, so `luau-analyze` still checks the values.

In tail position, only a call directly there keeps every result. A tail `if` or `when` whose branches are all plain expressions compiles to one Luau `if` expression, which yields one value; write `(values ...)` in a branch, or bind the results first, to return several.

As in Luau, the last argument of a call and the last item of an array keep every value of a call or of `(values ...)`. So `(math.max (table.unpack xs))` passes each item of `xs`, `[(f)]` collects the results of `f`, and `(string.format fmt (table.unpack args))` formats them. This holds for method calls too, and for a threading form in that place, which is the call it expands to. To pass one value, write `(pick-values 1 (f))`. A statement form there, such as `(do ... (f))`, gives one value, and so does the value of a table key, `{:a (f)}`.

Anywhere else, `(values x)` with one value is just `x`, and `(values a b)` is a compile error. A call that is an earlier argument, an earlier item, or an operand produces one value. `values` and `pick-values` are reserved and cannot be local names.

Declare several results with a type pack: `(fn divmod [a: number b: number] -> (values number number) ...)` gives `: (number, number)`. The last type in a pack or in a function type's arguments can be variadic: `(-> [number ...string] (values ...number))` gives `((number, ...string) -> (...number))`.

## Pattern matching

<!-- doctest: (local shape {:kind :circle :r 1}) -->
```clojure
(case shape
  {:kind :circle : r} (* 3 r r)
  {:kind :rect : w : h} (* w h)
  _ 0)
```

`case` tries each pattern in order and evaluates the body of the first that matches, with the pattern's names bound. Each clause is one pattern and one body form. With no match the result is `nil`.

| Pattern | Matches | Binds |
| --- | --- | --- |
| `1`, `"s"`, `:kw`, `true`, `false`, `nil` | An equal value | |
| `_` | Anything | |
| `x` | Any value except `nil` | `x` |
| `?x` | Anything, including `nil` | `x` |
| `[a b & rest]`, `[a &as all]` | A table whose elements match. Extra elements are allowed | The names inside |
| `{:k p}`, `{: name}` | A table whose fields match | The names inside |
| `[x x]` | A name repeated within one pattern must match equal values | `x` |
| `(= y)` | A value equal to the expression `y` | |
| `(where pattern guard ...)` | `pattern`, when every guard is truthy. Guards can use the pattern's names | The pattern's names |
| `(ok value)` | At the top of a clause, matches several values, such as the results of `pcall` | Per value |
| `(or p1 p2 ...)` | Any alternative, tried in order. Every alternative must bind the same names | The names inside |

`match` is the same as `case`, except that a name already bound as a local compares against that local instead of binding a new one: `(match x y :same _ :other)` tests `x == y`.

A list pattern such as `(a b)` sees several values only when the subject is a call, `...` or `(values ...)`. Any other subject gives one value, as a call inside another form does, so `(case (do (g)) (a b) ...)` matches `a` against the first result of `(g)` and `b` against `nil`.

<!-- doctest: (fn risky [n: number] n) (local n 1) -->
```clojure
(case (pcall risky n)
  (true v) (.. "ok " v)
  (_ ?err) (.. "failed: " (tostring err)))
```

The whole form compiles to `if` statements with no closures. Consecutive clauses that start with the same tests, such as `type(shape) == "table"`, share them in one outer `if`, so each test runs once; when none of those clauses matches, the clauses after them are tried. A clause that tests a field against a literal and binds other fields, such as `{:kind :circle : r}`, tests the literal in one `if` and that the bound fields are not `nil` in an `if` inside it, so Luau narrows a union by the tag first. Where such a clause can fail outside tail position, each clause is its own `if`, and a local records that one matched. A guard refers to pattern names by the paths they were matched at, so a failing guard moves on to the next clause. It also means that a guard that changes the subject, such as a `var` it `set`s or a field of the matched table, sees the new value in the names after the change, and so does the clause body. A clause whose pattern always matches, such as `_` or `?err`, becomes the final `else`. A pattern name that the body does not use is not bound to a local.

Luau refines types through the generated tests, so matching `{:kind :circle}` on a union of tables with singleton `kind` fields narrows the type (see `examples/shapes.taro`). Luau does not check that the clauses cover every member of the union. So in a function whose declared result type rules out `nil`, such as `-> number`, a `case` or `match` in tail position that no clause matches raises the error `no case matched` instead of returning `nil`, and the function checks under strict `luau-analyze`:

```clojure
(type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number}))
(fn area [shape: Shape] -> number
  (case shape
    {:kind :circle : r} (* 3 r r)
    {:kind :rect : w : h} (* w h)))
```

With an optional result type, such as `-> number?`, or none, a value that no clause matches gives `nil`.

An `or` whose alternatives bind no names compiles to one test, `(x == "a" or x == "b")`. When they bind names, which come from a different place in each alternative, the clause compiles to one `elseif` branch per alternative, each repeating the guards and body:

<!-- doctest: (local result [:ok 1]) -->
```clojure
(case result
  (where (or [:ok v] [:done v]) (> v 0)) v
  (or (false _) (nil _)) :failed
  _ nil)
```

`case-try` runs a pipeline of steps. It matches a value against the first pattern; when it matches, the next form runs with the pattern's names bound and its value is matched against the next pattern, and so on. The form after the last pattern is the result:

<!-- doctest: (local path "notes.txt") (fn parse [text: string] (text:split "\n")) -->
```clojure
(case-try (pcall fs.readFile path)
  (true text) (parse text)
  lines (# lines)
  (catch (false err) (print err)))
```

The first value that fails to match is matched against the clauses of `(catch pattern body ...)`, which comes last; with no catch clause matching, the result is `nil`. Without `catch`, the result is the value that failed to match, as many values as the failed pattern looks at: one for `x`, two for `(true v)`. Fennel gives back all of them. `match-try` is `case-try` with `match` patterns, which compare against existing locals.

`case-try` expands to nested `case` forms, each holding a copy of the catch clauses. In a function that returns several values, end the catch clauses with one that always matches, such as `_ (values nil nil)`, so that every branch gives the same number of values under strict `luau-analyze`. `catch` is not reserved outside `case-try`.

## Modules

A file is a module: its last form is the value that `require` returns. Require another module by the path to its compiled `.luau` file, without the extension, as Luau resolves it:

```taro
; item.taro
(export-type Item {:name string :price number})
(local M {})
(fn M.total [items: [Item]] -> number
  (var sum 0)
  (each [_ i (ipairs items)] (set sum (+ sum i.price)))
  sum)
M
```

```taro
; main.taro
(local item (require :./item))
(local pen: item.Item {:name :pen :price 2})
(print (item.total [pen]))
```

| Taro | Luau |
| --- | --- |
| `(require :./item)` | `require("./item")` |
| `(export-type Item {:name string})` | `export type Item = {name: string}` |
| `item.Item`, `(of item.Box number)` | `item.Item`, `item.Box<number>` |

A module that `require` loads must return exactly one value, so end it with a value such as a table. A module whose last form returns nothing, such as `(print ...)`, compiles, but `check` of a module that requires it fails with "Module does not return exactly 1 value".

A `require` call compiles without the surrounding parentheses that other calls get, because `luau-analyze` only sees a module's exported types through a bare `require("path")`. The local that holds a module must be a Luau identifier for its types to be named, such as `item.Item`. In an `init.taro` module, `./` names siblings of its directory and `@self/` names files inside it, as with `init.luau`.

## Types and native code

```taro
(type-alias Box<T> {:value T})
(fn unbox<T> [box: (of Box T)] -> T box.value)
(local answer: number (unbox {:value 42}))
```

A generic function or type alias lists its type parameters in the name, separated by commas without spaces: `(fn pair<A,B> [a: A b: B] -> (values A B) (values a b))`.

Write `name: Type` for a parameter, a `local` or a `let` binding. Write `-> Type` after the parameter vector to declare a return type. Omitted annotations use Luau’s inference.

<!-- doctest: (local x 1) -->
| Taro type or expression | Generated Luau |
| --- | --- |
| `number?` | `number?` |
| `[number]` | `{number}` |
| `(\| [number] nil)` | `({number} \| nil)` |
| `{:label string :values [number]}` | `{label: string, values: {number}}` |
| `{[string] number}` | `{[string]: number}` |
| `"circle"`, `:circle` | `"circle"` (singleton type) |
| `(\| number string)` | `(number \| string)` |
| `(& Left Right)` | `(Left & Right)` |
| `(-> [number number] number)` | `((number, number) -> number)` |
| `(of Box number)` | `Box<number>` |
| `(:: x number)` | `(x :: number)` |

`?` makes a type name optional, as in `number?`. An optional array, record or type form is a union with `nil`, such as `(| [number] nil)`; `[number]?` is an error, `unexpected ? after ]`.

`(fn @native ...)` marks one named or anonymous function. Put `(native)` first in a file to emit `--!native` for the whole module. The CLI flag `--native` and the compiler option `{native = true}` request the same module directive. These markers request native compilation when the host enables it. To inspect assembly, run `luau-compile --codegenasm -t1 out.luau`. [Luau function attributes](https://luau.org/attributes/)

## Writing code that passes `check`

Some programs that run correctly fail `taro check` because of how Luau infers types, not because of a bug in the program. Each row gives the diagnostic, shortened to its key part where it spans several lines, the source that causes it, and a fix. `tests/codegen.py` checks every row against the Luau version in `rokit.toml`, so a row goes when an upgrade fixes it. Forward references ([#123](https://github.com/joshrotenberg/taro/issues/123)) and a tail `case` whose branches give no values ([#106](https://github.com/joshrotenberg/taro/issues/106)) have issues of their own.

| Diagnostic | Source | Fix |
| --- | --- | --- |
| `Expected this to be 'string', but got 'nil'` | A function that gives a string in one branch and `nil` in another, such as `(case x :a "one" _ nil)` or a `when` whose body has several forms. Luau takes the first `return` as the result type | Declare the result: `(fn f [x: string] -> string? ...)` |
| `Expected this to be '()', but got 'nil'` | A function with no declared result type that ends in a `case` or `match`, or an `if` or `when` with a branch of several forms, whose branches end in calls that return nothing, such as `(case x 1 (print "one") 2 (print "two"))`. Where no branch may run, the function also gets `return nil`, and Luau does not accept that next to the empty result of `return print(...)`. A catch-all `_ nil` or a declared `-> nil` gives the same error | End the function with `nil` after the form, so that its branches run as statements: `(fn f [x: number] (case x 1 (print "one") 2 (print "two")) nil)` ([#106](https://github.com/joshrotenberg/taro/issues/106)) |
| `Expected the indexer result to be exactly { kind: string, value: number }` | `(table.insert toks {:kind :num :value 1})`, where `toks` is `[Token]` and `Token` is a union of tables with a singleton `kind`. Luau infers `kind: string` for the literal | Give the literal a typed place first: `(local t: Token {:kind :num :value 1})`, or pass it to `(fn push [t: Token] (table.insert toks t))` |
| `Operator '+' could not be applied` to an `unknown` operand, `Consider annotating the return`, `Consider placing the following annotations on the arguments` | A hash function that applies arithmetic or `..` to its arguments, passed to a generic function, such as `(c.map #(* 2 $.n) xs)`, `(c.reduce #(+ $1 $2.n) 0 xs)` or `(c.sort-by #(- $.n) xs)`. Luau does not infer a function literal's parameters from the generic function's other arguments | Type the parameters: `(c.map (fn [x: Item] (* 2 x.n)) xs)` |
| `Operator '#' could not be applied to operand of type unknown` | `(local empty? #(= 0 (# $)))`: a hash function without a typed place | Type the local, `(local empty?: (-> [[any]] boolean) #(= 0 (# $)))`, or write `(fn empty? [xs: [any]] ...)` |
| `Operator '+' could not be applied to operands of types unknown and number` | The values of a table that starts empty and is filled later, such as `(local m {})` followed by `(set m.a 1)`, or `(doto {} (tset :a 1))` | Type the table: `(local m: {[string] number} {})` |
| `Cannot iterate over a table without indexer` | `(each [k v {:a 1}] ...)`: a table literal has no indexer type | `(each [k v (pairs {:a 1})] ...)`, or a table typed with an indexer, such as `{[string] number}` |
| `` op: string & ~"=" `` in a type that `is not a subtype of` the declared one | `(set lhs {:kind :bin : op ...})` where a test such as `(= op :=)` has narrowed `op`: the table takes the narrowed type | Bind the table to a typed local first, `(local node: Node {:kind :bin : op ...})`, then `(set lhs node)` |
| `Cannot add indexer to table 'table'`, or `Expected this to be '{unknown}', but got 'table'` | A `type` test on a field typed `any`, such as `(if (= (type s.e) "table") (. s.e 1) nil)` where `s` is `{[string] any}`, as when walking decoded JSON. The test narrows the field to `table`, which Luau cannot index or pass as an array, as to `(c.map tostring s.e)`. | Bind the field to a local before the test: `(local e s.e)`, then `(if (= (type e) "table") (. e 1) nil)`. Or cast it: `(. (:: s.e [any]) 1)` |
| `Expected this to be 'T', but got 't'`, with no reason after it | `(local t {:a 1})`, then `t` where a `T` is expected, such as `(local xs: [T] [t])`, where `T` is `{:a number :b (\| string nil)}`. A table literal bound to a local without an optional field does not take the record type; written in place, it does | Annotate the local, `(local t: T {:a 1})`, or give the field as a typed `nil`, `:b (:: nil (\| string nil))`. A plain `:b nil` fails with ``Expected property `b` to be exactly `string`, but got `nil` `` |
| `Expected this to be`, with `Stack<number>` and `Stack<unknown>` on the lines after it | `(local s: (of Stack number) (Stack.new))`, where `Stack.new<T>` takes no argument of type `T` | Cast the call: `(local s (:: (Stack.new) (of Stack number)))` |

## Macros

A macro is a function that runs at compile time. It receives its arguments as unevaluated forms and returns the form to compile in place of the call.

```clojure
(var x 1)
(var y 2)

(macro unless [test ...]
  `(when (not ,test) ,@...))

(macro swap! [a b]
  `(let [tmp# ,a]
     (set ,a ,b)
     (set ,b tmp#)))

(unless (> x 100) (swap! x y))
(print x y)
```

compiles to:

```luau
if (not (x > 100)) then
	do
		local __taro_g1_tmp = x
		x = y
		y = __taro_g1_tmp
	end
end
```

| Syntax | Meaning |
| --- | --- |
| `(macro name [params] body ...)` | Define a macro for the rest of the file. Only at the top level |
| `(macros {:name (fn [params] body ...) ...})` | Define several macros. Only at the top level |
| `(macrodebug form)` | The expansion of `form`, with every macro call expanded, as a string |
| `(macrodebug form true)` | The same string, as in Fennel |
| `(macrodebug form false)` | `print` the expansion, as Fennel's `(macrodebug form)` does. `nil` works as `false` |
| `` `form `` | Quasiquote: build `form` as data. Only in a macro body |
| `,x` | Unquote: insert the value of `x`, a form, number, string, boolean or `nil` |
| `,@xs` | Insert each item of the array `xs`. `,@...` inserts the macro's extra arguments. A `nil` in `xs` is skipped, so `,@[1 nil 3]` inserts `1` and `3` |
| `name#` | In a quasiquote, a fresh name, the same within one evaluation of the quasiquote |
| `'form` | Quote: build `form` as data, without unquoting |
| `(import-macros :./file)` | Make the macros defined in `file.taro` available, relative to this file. Importing a file again, directly or through another macro module, is allowed; a different macro with a name already defined is an error |
| `(import-macros {: unless :swap! swap} :./file)` | Import only the named macros, `swap!` under the name `swap`. A name the file does not define is an error |
| `(import-macros c :./file)` | Bind the file's macros to `c`: `(c.unless ...)` expands `unless`, and `unless` alone stays free |
| `(import-macros {: a} :./x c :./y)` | Several binding and path pairs |

A form is a table `{kind = "symbol", value = "x", items = {}}`, where `kind` is `"list"`, `"vector"`, `"map"`, `"symbol"`, `"string"` or `"number"`. Lists, vectors and tables keep their elements in `items`, so destructure with `(macro m [{:items [a b]}] ...)`. A macro can also build a form as a table, such as `{:kind :map :items ["a" 1]}`: `items` defaults to `[]` and `value` to `""`. A number form's `value` is a number, such as `(/ 1 0)`, or text the reader reads as one, such as `"1e3"`. A form of another kind, or whose `value` or `items` does not fit, is an error at the macro call. The compiler copies such a table rather than changing it, so a macro may return the same one from several calls. Macro bodies are ordinary Taro and can use Luau's standard library, plus:

| Function | Result |
| --- | --- |
| `(sym "name")` | A symbol |
| `(gensym "base")` | A symbol with a fresh name |
| `(list a b ...)` | A list form |
| `(sym? x)`, `(list? x)`, `(vector? x)`, `(map? x)` | Whether `x` is that kind of form |
| `(assert-compile ok "message" form)` | A compile error at `form` when `ok` is falsy |
| `(table? x)`, `(sequence? x)` | Whether `x` is a table or vector form. `table?` is also true for a table that is not a form |
| `(varg? x)` | Whether `x` is the symbol `...` |
| `(multi-sym? x)` | The parts of a symbol such as `a.b.c` or `obj:method`, as an array of strings, or `false` |
| `(macroexpand form)` | `form` with every macro call in it expanded. Only while a macro call is expanded |
| `(view x)` | Source text for a form, or for a string, number, boolean, `nil` or table |

`(macros ...)` evaluates its argument at compile time, like a macro body, and defines a macro for each function in the resulting table. Functions defined around the table are shared by the macros, also in a file read with `import-macros`:

```clojure
(macros
  (let [wrap (fn [op x] `(,(sym op) ,x 1))]
    {:inc (fn [x] (wrap :+ x))
     :dec (fn [x] (wrap :- x))}))

(print (inc 1) (dec 1))
(print (macrodebug (inc (dec 5))))
```

`macrodebug` gives a string, so print it or evaluate it in the REPL to see the expansion. It prints `(+ (- 5 1) 1)` here. Fennel's `(macrodebug form)` compiles to a `print` of the expansion instead; in Taro, write `(macrodebug form false)` for that. A second argument other than `true`, `false` or `nil` is a compile error.

**Hygiene.** Names in a quasiquote mean whatever they mean where the macro is called. A macro that binds a name from a template, such as `` `(let [x 1] ...) ``, is a compile error, so it cannot capture the caller's `x`. Write `x#` or `(gensym)` for a private name, or `(sym :x)` to bind a name the caller can see on purpose. A local cannot have the name of a macro. A list in a template whose head names a macro of the file that defines the template expands that macro, even when the calling file does not import it; a name made with `sym` refers to what is visible where the macro is called.

**Positions.** Forms built by a macro, with a template, a helper or as a table, carry the position of the macro call, and arguments keep their own, so compile errors and `check` diagnostics point at the call or at the argument.

**How it works.** The compiler expands each top-level form after the macros defined before it, then compiles the result. A macro body compiles with the Taro compiler and runs through `loadstring`, which the Luau CLI and Lune provide. `import-macros` reads the other file through `options.readModule`, which the CLI supplies, and keeps only the macros it defines with `macro` and `macros`. The macros it imports are not passed on, though its templates can use them. That file still builds as a module that returns `nil`. To share helper functions between macros, define them with `(macros ...)`. `in-scope?` is not available, because macros are expanded before any local is compiled.

## Coming from Fennel, Clojure or Luau

Each row gives the Taro to write, the Luau it compiles to, the guess it replaces, and what the guess does. `taro check` reports many of the guesses that compile, as a call of a value that is not a function. A row with an issue goes when that issue is fixed; [Taro and Fennel](fennel.md) compares the two form by form.

### From Clojure and Fennel

<!-- doctest: (local xs [10 20]) (local person {:name "Ada"}) (local n 1) (local M {}) -->
| Taro | Luau | Instead of | What the guess does |
| --- | --- | --- | --- |
| `(fn add [a b] (+ a b))` | `local function add(a, b)` | `(defn add [a b] ...)`, `(lambda [a b] ...)` | `unknown name defn; define a function with (fn name [params] ...)`. Any name that is not bound and not a global is a compile error; see [Names](#names) |
| `(.. "n=" (tostring n))`, `(string.format "n=%d" n)` | `("n=" .. tostring(n))`, `string.format("n=%d", n)` | `(str "n=" n)` | `unknown name str; join strings with (.. a (tostring b))` |
| `(if (> n 0) :pos (< n 0) :neg :zero)` | `if (n > 0) then "pos" elseif (n < 0) then "neg" else "zero"` | `(cond ...)` | `unknown name cond; test several conditions with (if a x b y z)` |
| `(. xs 1)` | `xs[1]` | `(first xs)`, `(nth xs 0)` | `unknown name first; index with (. xs 1); arrays start at 1` |
| `person.name`, `(. person :name)` | `person.name` | `(:name person)` | Calls the string `"name"`: `attempt to call a string value` |
| `{:a 1 :b 2}` | `{a = 1, b = 2}` | `{:a 1, :b 2}` | `,` is unquote, not whitespace: `unquote must be inside a quasiquote` |
| `{:a true :b true}` | `{a = true, b = true}` | `#{:a :b}` | There is no set literal: `#` makes a hash function, here one that returns `{:a :b}` |
| `#(+ $ 1)` | `function(__taro_arg1)` | `#(+ % 1)` | `invalid or unbound symbol %`. A hash function's arguments are `$`, `$1` to `$9` and `$...` |
| `(fn f [a ...] [...])` | `local function f(a, ...)` | `(fn f [a & rest] ...)` | `expected a binding name`. `&` belongs to destructuring patterns, such as `(let [[a & rest] xs] ...)` |
| `(each [_ x (ipairs xs)] (print x))` | `for _, x in ipairs(xs) do` | `(each [x xs] ...)` | Over a plain table, `each` binds the key first, so `x` is each index |
| `(set _G.answer 42)` | `_G.answer = 42` | `(global answer 42)` | `unknown name global; set a global with (set _G.name value)` |
| `(bit32.lshift 1 2)` | `bit32.lshift(1, 2)` | `(lshift 1 2)`, `(band a b)` | `unknown name lshift; use bit32.lshift` |
| `(var f: (-> [number] number) (:: nil any))` | `local f: ((number) -> number) = (nil :: any)` | `(var f)`, `(var f: T)` for a function defined later | `var expects a name and a value`, or `var expects exactly one value` with a type. Set `f` once the function exists ([#123](https://github.com/joshrotenberg/taro/issues/123)) |

`=` compares tables by identity, as in Fennel and Luau, so `(= [1] [1])` is `false`.

A keyword such as `:name` reaches a macro as a symbol whose name starts with `:`, not as a string form ([#112](https://github.com/joshrotenberg/taro/issues/112)):

```clojure
(macro key-name [k]
  (assert-compile (and (sym? k) (= (k.value:sub 1 1) ":")) "expected a keyword" k)
  (k.value:sub 2))
(print (key-name :clean))
```

A script reads its arguments from `...` when `taro file.taro` runs it, but `...` is empty when Lune runs the file that `taro build` made, so run scripts with `taro` ([#125](https://github.com/joshrotenberg/taro/issues/125)).

### From Luau

<!-- doctest: (local xs [10 20]) (local n 1) -->
| Taro | Luau | Instead of | What the guess does |
| --- | --- | --- | --- |
| `[number]` | `{number}` | `{number}` | `record type expects field/type pairs` ([#128](https://github.com/joshrotenberg/taro/issues/128)) |
| `{:name string}` | `{name: string}` | `{name: string}` | `expected a record field such as :name` |
| `{[string] number}` | `{[string]: number}` | `{[string]: number}` | `record type expects field/type pairs` ([#128](https://github.com/joshrotenberg/taro/issues/128)) |
| `(\| number string)` | `(number \| string)` | `number \| string` | `local expects exactly one value` ([#128](https://github.com/joshrotenberg/taro/issues/128)) |
| `(\| [number] nil)` | `({number} \| nil)` | `[number]?` | `unexpected ? after ]; write an optional array, record or type form as (\| T nil)` |
| `(-> [number] string)` | `((number) -> string)` | `(number) -> string` | `invalid type form number` ([#128](https://github.com/joshrotenberg/taro/issues/128)) |
| `(of Box number)` | `Box<number>` | `Box<number>` | `expected a Luau type name`. `<T>` only declares type parameters, as in `(type-alias Box<T> ...)` |
| `(fn f [x: number] -> number x)` | `local function f(x: number): number` | `(fn f [x: number]: number ...)` | `invalid or unbound symbol :` |
| `(:: n number)` | `(n :: number)` | `(n :: number)` | Calls `n`: `::` reads as the keyword `:` |
| `(# xs)` | `(# xs)` | `#xs` | A hash function that returns `xs` |
| `(. xs 1)` | `xs[1]` | `xs[1]` | Two values, `xs` and the array `[1]` |
| `(.. "n=" (tostring n))` | `("n=" .. tostring(n))` | `` `n={n}` `` | `` ` `` is quasiquote; there is no string interpolation |
