# Taro language reference

Taro compiles to a standalone [Luau](https://luau.org) module with `--!strict`. This page lists every form the compiler accepts. For planned features, see the [roadmap issues](https://github.com/fino-run/taro/issues). If you know Fennel, Clojure or Luau, read [Coming from Fennel, Clojure or Luau](#coming-from-fennel-clojure-or-luau) first: it lists the guesses from those languages that compile to something else, or fail with an error that does not say what to write.

## Compiler API

```luau
local taro = require("./src/taro")
local luau = taro.compile(source, "file.taro", { native = false })

-- With a map from generated positions back to the source:
local luau, map = taro.compileWithMap(source, "file.taro")
local line, column = taro.locate(map, generatedLine, generatedColumn)
```

`compile` raises a string with every error in the source, each on a line of its own as `file:line:column: message`, with byte columns. See [Errors](#errors).

| Option | Effect |
| --- | --- |
| `native` | Start the module with `--!native` |
| `readModule` | `function(path, from)` giving the source and file name of an `import-macros` module, or of a required one whose functions' types the compiler reads |
| `repl` | State shared by REPL entries; see [Command line](#command-line) |
| `requires` | Names a module may use without binding them, such as `{ fs = "@lune/fs" }`: a module that uses `fs` starts with `local fs = require("@lune/fs")`. A table such as `{ module = "@taro/script", field = "sh!" }` binds one field of a module |
| `macros` | Macro modules imported before the file's first form, such as `{ "@taro/task" }`; not passed on to the modules the file imports macros from |
| `globals` | Globals the host provides beyond Luau's, such as `{ "game", "workspace" }`. Any other name that is not bound is a compile error; see [Names](#names) |
| `check` | Emit code for `luau-analyze`, not to run: the code also contains types that report mistakes, as `taro check` shows them: tags of `case` and `match` that do not fit the type of the value (see [Pattern matching](#pattern-matching)), a loop over the indexes of an array, and a type written as a parameter |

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
| `taro repl --json` | Start a session for an editor, with a JSON request and reply on each line; see [Editor protocol](#editor-protocol) |
| `taro run file.taro args...` | The same as `taro file.taro args...` |
| `taro build src -o out` | Compile each `.taro` file under `src` to the same path under `out`, with a `.luau` extension. Copies `.luau` and `.lua` files, so `out` runs on its own. Skips hidden entries and `out`. Writes nothing if any file fails to compile |
| `taro build file.taro -o file.luau` | Compile one file |
| `taro check paths...` | Type-check each file, and every `.taro` file under each directory, with [`luau-analyze`](https://github.com/luau-lang/luau), and compare the tags in `case` patterns with the type of the value; see [Pattern matching](#pattern-matching) |
| `taro check --json paths...` | Print the result as JSON, for an editor or an agent; see [Check results as JSON](#check-results-as-json) |
| `taro fmt paths...` | Format each file, and every `.taro` file under each directory, in place |
| `taro fmt --check paths...` | List the files that formatting would change, with exit code 1 if there are any |
| `taro fmt -` | Format standard input to standard output |
| `taro test paths...` | Run the tests in each `*_test.taro` and `*-test.taro` file under `paths`, by default `.`. See [Tests](#tests) |
| `taro tasks` | List the tasks in `tasks.taro`, found in the current directory or the closest parent that has one. See [Tasks](#tasks) |
| `taro task name args...` | Run a task after its dependencies, passing `args` to it. `--quiet` before `name` stops it naming each task and command on standard error |
| `taro new name`, `taro new --lib name` | Create a project in the directory `name`: an application, or a library. See [Projects](#projects) |
| `taro guide` | Print [Taro on one page](guide.md), for a coding agent or a person, with links to this reference for the same version |
| `taro --version` | Print the version |

`build` and `-c` do not write an output that is the input file, and for one file, not one whose name ends in `.taro`. They write nothing and report an error where the output would change a file of the source. For a directory, those are the files that the build reads and every file that a path in the directory reaches, also through a link, without going into the output directory. For one file, it is only what the build reads, so a `.luau` module that the input requires, or a module that only another module requires, can be written over.

A command name wins over a file of the same name: `taro test` runs the tests, while `taro ./test` runs a file named `test`. The file to run is compiled as Taro whatever its extension, unless it ends in `.luau` or `.lua`. Each command except `fmt`, `new`, `guide` and `--version` takes `--native`, before the file. `test` also takes `--match text`, which runs only the tests whose names contain `text`. Errors and diagnostics go to stderr.

A file can start with a `#!` line, which the compiler and the formatter skip, so a script can run directly:

```sh
#!/usr/bin/env taro
(print "hello" ...)
```

After `chmod +x hello`, `./hello a b` prints `hello a b`. Script arguments arrive in `...`, and [`(script-args)`](#scripts) gives them as an array; Lune's `process.args` holds `taro`'s own arguments, starting with the script's path. In a file that `taro build` made, `...` is empty, so a script that is also built reads `(script-args)`. `build` warns about each module that uses `...` outside a function. To include `@taro/script`, build the script's directory, not the file alone.

A UTF-8 byte order mark at the start of a file is skipped, also before a `#!` line. Positions do not count it, and `taro fmt` leaves it out.

Running a file loads the program with Lune's `@lune/luau`. A relative `require` loads a `.taro` module, compiled on first use, or a `.luau` or `.lua` module, resolved as `check` resolves them. Each module loads once. Other requires, such as `@lune/fs`, go to Lune. Taro code runs as native code where Lune supports it. A `.luau` or `.lua` module does not, and neither does a module that names `getfenv` or `setfenv`: these get an environment of their own, which keeps the globals they assign to themselves and makes Luau run them several times slower. A runtime error reports the `.taro` line of the statement that raised it, and the exit code is 1. An error message that the program catches with `pcall` or `xpcall` names that line too, such as `main.taro:4:14: attempt to concatenate string with nil`, under `taro file.taro`, `-e`, `test` and `task`; an error value that is not a string is passed on unchanged. Code that `build` writes runs without the `.taro` positions, so there its messages hold lines of the generated Luau.

Lune's libraries `fs`, `process`, `net`, `serde`, `stdio`, `regex` and `datetime` need no `require`. A module that uses one of these names without binding it starts with the require, such as `local fs = require("@lune/fs")`, in every command, so `check` types the calls and `build` output runs in Lune. A local or parameter of the same name takes precedence:

```clojure
(each [_ name (ipairs (fs.readDir "."))]
  (print name))
(print (serde.encode :json {:args process.args}))
```

Lune's `task` library does need `(require :@lune/task)`. In `tasks.taro`, where `task` defines a task, bind it to another name, such as `threads`. Do not stop a thread that waits with `task.cancel`: Lune 0.10 may then never exit. Let the thread end by itself, with a variable that it checks. `(process.exit)` ends a program in which threads still wait.

```clojure
(local task (require :@lune/task))
(var stop false)
(task.spawn (fn [] (while (not stop) (print "tick") (task.wait 0.1)) nil))
(task.wait 0.35)
(set stop true)
```

A JSON `null` is read as `nil`, and Lune's `serde` has no value that stands for it:

```clojure
(local data (serde.decode :json "{\"a\":null,\"b\":[1,null,3],\"c\":[4,null]}"))
(each [i x (ipairs data.b)]
  (print i x))
(print (serde.encode :json data))
```

```text
1 1
{"b":[1,null,3],"c":[4]}
```

- A field that is `null` and a field that is missing look the same: both are `nil`.
- An array with a `null` has a gap. `ipairs`, and so `icollect` over it, stops there, and `#` can count the items up to the gap or all of them. `pairs` gives the other items, with their positions.
- `encode` writes no field for `nil`. It writes `null` only for a gap between items that `#` counts, so a script that reads a file and writes it back drops its `null` fields and the `null`s at the end of an array. An array of `null`s alone comes back as `{}`.

`-e` runs as `run` does, with relative requires resolved from the current directory. Errors read `-e:line:column`; nothing is printed when the code returns no values or only `nil`.

`repl` reads forms from standard input and prints each entry's values, with strings quoted. An entry can span lines: input that ends inside a form or string waits for more. Top-level `local`, `var`, `fn` and macro definitions persist between entries; a function from an earlier entry sees later `set`s of a `var`. A macro can be defined again, as a function can. Ctrl-D ends the session. An entry that starts with a comma is a command; see [REPL commands](#repl-commands). The compiler option `repl` provides this to other hosts: pass the same `{ bindings = {}, macros = {} }` table for each entry, and run each compiled entry with a global `__taro_repl` table, which holds the top-level names. With `preview = true` in the table, an entry compiles as a module that can use the session's names, and changes nothing in the session.

`fmt` keeps comments and line breaks as written, except line breaks before a closing bracket. It indents each line by the forms open at its start: two spaces for the body of `fn`, `let`, `when`, `each`, `case`, `local` and other binding and body forms, aligned with the first argument for a call or `if` whose first argument is on the head's line, and one column inside `[` and `{`. A form whose name starts with `def` or `with-` and has no `.` or `:`, such as a `deftool` macro, gets a two-space body too. `fmt` goes by the name alone: a function named `default-port` is indented the same way, and your own macros with other names align like calls. It puts one space between tokens on a line, except that it adds none between a `]` and a keyword, moves closing brackets at the start of a line to the end of the line before, and keeps at most one blank line in a row. Strings are kept verbatim. It writes the types `{number}` and `{[string]: number}`, which are Luau's spelling, as `[number]` and `{[string] number}`, except in quoted forms, in `comment`, and in calls of macros that the file defines or imports from a module outside `@taro`. A file the reader rejects is reported and left unchanged.

`check` and `fmt` take any number of files and directories, such as `taro check src tests tasks.taro`, and work on each file once. A path that does not exist is an error, with exit code 1, before anything is changed or checked.

For strict type diagnostics, run `lune run cli.luau check file.taro`. It compiles the files and every module they reach through relative requires into a temporary directory, analyzes the result with one `luau-analyze` run, removes the directory, and rewrites each diagnostic's position to the `.taro` file, including one in a module that the files only reach through a `require`. Each diagnostic is reported once. The temporary directory is outside the project, in the system's directory for such files, so a check writes nothing beside the sources and two checks can run at once. The `.luaurc` files in the deepest directory that holds all of those modules, and above it, apply. The types of a file with a [compile error](#errors), and of the files that reach it, are not checked; the other files are. Positions resolve to the nearest enclosing form: each statement, call, operator, string, number and table literal is mapped, while a name resolves to the form around it. The exit code is 0, or 1 if the analyzer reports anything. Code that passes one of Luau's limits, such as 200 locals in a function, is an error at its position too, as it is when the file runs. If the analyzer cannot be started, `check` reports its dependency on `luau-analyze` on PATH and exits with code 2, after removing the temporary directory. It also exits with code 2, after printing what the analyzer reported, if the analyzer does not finish: it crashed, was killed or ran out of memory, or gave another exit code or no reason for a failure.

A `@lune/...` require checks against the type definitions that `lune setup` writes to `~/.lune/.typedefs/<version>`, for the Lune version running `taro`. `check` runs `lune setup` if they are missing, copies them into the temporary directory, and points a `.luaurc` alias there.

### Errors

Every command that compiles gives all compile errors of a file at once, in the order of the source. This `main.taro` has three:

```text
(fn total [orders: [number]?] -> number
  (accumulate [sum 0 _ n (ipairs order)] (+ sum n)))

(print (totl [1 2]))
```

```text
main.taro:1:28: unexpected ? after ]; write an optional array, record or type form as (| T nil)
main.taro:2:34: unknown name order
main.taro:4:9: unknown name totl
```

An error that would only follow from another is left out, so a mistake can show up once the ones before it are fixed:

- **An unknown name** is reported where it is first used, not at each use. What an unknown name is called with is not checked, since the name may be a form of another language, such as `defn`.
- **Brackets and quotes.** Nothing else is reported for a top-level form whose brackets or quotes do not match, or for the names it may define. Reading goes on at the next form that starts in column 1. After a form that is not closed, that form also has to be a definition, such as `(fn` or `(local`, or come after an indented line. Otherwise it counts as part of the form that is not closed. A `)` too many says where the form before it ended, which is often where the mistake is.
- **Macros.** Where a macro has an error, its calls are not checked.

The search stops at 1,000 errors. A terminal shows the first 50 of a file and how many more were found, and [`--json`](#check-results-as-json) gives all of them. Errors that a program raises while it runs still come one at a time.

`check` and `build` report a `require` of a module that does not exist as `file:line:column: cannot find module name`, at the name; where a macro makes the `require`, the position is that of the macro call. `build` also reports a relative path that leaves the directory it builds, and then writes nothing; a build of one file also takes a module that is beside the output. Neither looks at `(pcall require path)`, so that is how to require a module that may be missing, and neither gives these reports for a module that binds the name `require` in its source, not through a macro. A name that is not written out, as in `(require name)`, is for `check` to report. `build` does not check the requires of Luau modules.

A build of one file does not compile the modules that it requires. Where such a module is a `.taro` file, build the directory, or put the Luau module beside the output.

### Check results as JSON

`taro check --json` prints one JSON object on standard output, on one line, in place of the text on standard error. Exit codes are the same. What a macro prints goes to standard error.

```text
$ taro check --json src
{"diagnostics":[{"file":"src/main.taro","line":2,"column":18,"severity":"error","kind":"TypeError","message":"Expected this to be 'number', but got 'string'"}],"unchecked":[]}
```

| Field | Value |
| --- | --- |
| `diagnostics` | An array of what was found, empty if every file passed |
| `unchecked` | An array of the given files whose types were not checked, since they or a module they reach do not compile, or since the check did not finish |
| `failure` | Why the check did not finish, such as a missing `luau-analyze`. Left out when it did |

Each diagnostic has:

| Field | Value |
| --- | --- |
| `file` | The path, with `/`, relative to the working directory if the given path is. Left out, with `line` and `column`, if the analyzer names no file |
| `line`, `column` | The position, from 1, as in the text. Columns count bytes of UTF-8. Left out where it is not known |
| `severity` | `error`, or `warning` for a lint |
| `kind` | `CompileError` for an error from Taro's compiler, or the analyzer's name for it, such as `TypeError` or `LocalUnused`. `AnalyzerError` for text from the analyzer without one |
| `message` | The text, which can have several lines |

`taro check --schema` prints this as a [JSON Schema](https://json-schema.org). Ignore fields you do not know.

With `--unsaved`, standard input is a JSON object of paths and texts, and `check` reads each text in place of the file at that path, which does not have to exist. Requires and macro imports find the texts too. This is how an editor checks files that are not saved:

```sh
echo '{"src/calc.taro": "{:double (fn [x: number] -> number (* x 2))}"}' | taro check --json --unsaved src/main.taro
```

### REPL commands

| Command | Effect |
| --- | --- |
| `,doc name` | Show how to use a form, macro or function, and its docstring |
| `,find name` | Show the position and first line of a function's or macro's definition |
| `,complete prefix` | List the names that start with `prefix`: forms, macros, the session's names and globals. `t.na` lists the fields of `t`, and `s:up` the methods of `s` |
| `,compile form` | Show the Luau that a form compiles to, without running it. The form can span lines |
| `,reload module` | Load a module again, by its path, such as `./calc`, or the name it is bound to |
| `,reset` | Forget the session's names, macros and loaded modules |
| `,help` | List the commands |

```text
taro> (local c (require :@taro/core))
nil
taro> ,doc c.map
(fn map<T,U> [f: (-> [T] U) xs: [T]] -> [U])
  An array of (f x) for each x in xs.
taro> ,compile (icollect [_ x (ipairs [1 2])] (* x x))
local __taro_tmp1 = {}
...
```

`,reload` changes the module's table in place, so every name bound to the table sees the new functions; a name bound to one of its functions keeps the old one. Where the table cannot be changed, because it is frozen or another module made it, `,reload` says to require the module again. If the file does not load, the module stays as it was. A function in the module that sets a field of the module's own table sets it in the new table, not in the one the names are bound to. The modules it requires are not loaded again. For a module of macros, run the `import-macros` again.

### Editor protocol

`taro repl --json` serves a REPL session to an editor or another program. Each line on standard input is a JSON object, the request, and gets one line on standard output, the reply, in order. Blank lines are skipped. The session ends when standard input closes.

```text
{"id":1,"op":"eval","code":"(fn half [x] (/ x 2)) (print :hi) (half 5)"}
{"id":1,"values":["2.5"],"out":"hi\n"}
{"id":2,"op":"eval","code":"(half :a)","file":"src/main.taro","line":12,"column":3}
{"id":2,"error":{"message":"attempt to perform arithmetic (div) on string and number","file":"repl","line":1,"column":14}}
{"id":3,"op":"complete","code":"hal"}
{"id":3,"names":["half"]}
```

A request has an `op` and, for most operations, `code`. Each operation from `doc` to `reset` does what the [REPL command](#repl-commands) of that name does.

| `op` | `code` | Reply |
| --- | --- | --- |
| `eval` | Any number of forms | `values`, an array of the values of the last form as the REPL shows them |
| `doc` | A name | `doc`, the text |
| `find` | A name | `file`, `line` and `column` of its definition |
| `complete` | The start of a name | `names`, an array |
| `compile` | Forms | `luau`, the generated code |
| `reload` | A module's path or the name it is bound to | `result`, what was reloaded |
| `reset` | | |
| `describe` | | `protocol`, which is `1`; `version`, Taro's; and `ops`, an array of these operations |

- `id`, a string or a number up to 2^53, is copied to the reply.
- `eval` and `compile` take `file`, `line` and `column`, which say where the code is from, so that errors and `find` give positions in that file. `file` is relative to the directory `taro` runs in, and the code's relative requires start from it. Without them the code is at `repl:1:1`. Lines and columns count from 1, and columns count bytes of UTF-8. Replies write paths with `/` and without `./`.
- A request that fails has `error` in its reply in place of a result: a `message` and, where they are known, the `file`, `line` and `column`; an error in a `.luau` module has no `column`. Of several compile errors, it has the first. `incomplete` is `true` when the code only stops early, inside a form or a string.
- `out` and `err` hold what the program wrote to standard output and standard error since the last reply, when there is any. Commands it runs with `stdio` set to `"forward"` or `"inherit"` count too.
- The program cannot read standard input, which holds the requests, or end the session: `stdio.readLine`, `readToEnd` and `prompt`, and `process.exit`, raise an error.
- Ignore fields you do not know. A change that would break a client gives `protocol` a new number.
- A request runs to its end before the next is read, so the way to stop an endless loop is to end the process.

### Projects

`taro new name` creates an application in the directory `name`, and `taro new --lib name` a library. The directory must not exist, or be empty apart from `.git`. The project's name is the directory's, made of letters, digits, `-`, `_` and `.`, and does not start with `.`. A library cannot be named `taro`, `lune`, `self` or `init`, which cannot be its alias.

| File | Content |
| --- | --- |
| `src/main.taro`, `src/greeting.taro` | An application: a program and a module it uses |
| `src/init.taro` | A library: its main module, which an [alias](#libraries-from-elsewhere) for `src` gives |
| `tests/` | Tests, run by `taro test` |
| `tasks.taro` | [Tasks](#tasks): `taro task check` checks types and formatting and runs the tests, and `taro task build` compiles `src` to `out` |
| `rokit.toml` | The versions of Taro, Lune and Luau, for [Rokit](https://github.com/rojo-rbx/rokit). Taro's is the version that created the project |
| `.github/workflows/test.yml` | A GitHub Actions workflow that installs those versions and runs `taro task check` |
| `README.md`, `AGENTS.md` | The commands above, for people and for coding agents, with links to this reference. `AGENTS.md` tells an agent to run `taro guide` before it writes Taro |
| `.gitignore`, `.gitattributes` | Ignore `out`; keep `\n` line endings, which `taro fmt` expects |

```sh
$ taro new hello
$ cd hello
$ taro src/main.taro
Hello, world!
$ taro task check
```

## Libraries

Libraries that ship with Taro are required as `@taro/<name>`, in `require` and `import-macros`. They are Taro modules, embedded in the `taro` executable and kept in `lib/` in the repository.

| Command | `@taro/` requires |
| --- | --- |
| `run`, `-e`, `repl` | Compile and load the library on first use |
| `check` | Compile the libraries a program reaches into the temporary directory, reached through an alias in a `.luaurc` there, so callers are type-checked |
| `build src -o out` | Write the libraries the output requires to `out/.taro`, and an alias for them to `out/.luaurc`, so `out` runs on its own in Lune |
| `build file.taro -o file.luau` | Report an error: build the file's directory instead |

### Libraries from elsewhere

A library that does not ship with Taro is a directory of modules that the project holds a copy of, such as a git submodule. An alias in `.luaurc`, [as in Luau](https://luau.org/require), names it:

```json
{"aliases": {"geo": "./vendor/geo/src"}}
```

```text
(import-macros :@geo/macros)
(local geo (require :@geo))
(local shapes (require :@geo/shapes))
```

`@geo/shapes` is `vendor/geo/src/shapes.taro`, or a `.luau` file or an `init` module there, and `@geo` alone is the `init` module of the directory. An alias can also stand for one file, without its extension. The path is relative to the `.luaurc` that gives it, and the closest one above the requiring module that has the alias counts. Case does not matter in the name. `taro`, `lune` and `self` cannot be given another meaning.

| Command | A library with an alias |
| --- | --- |
| `run`, `-e`, `repl`, `test`, `task` | Compiled and loaded on first use |
| `check` | Checked with the code that uses it, with errors at the library's `.taro` positions |
| `build src -o out` | The modules that `out` needs are copied to `out/.taro/aliases`, and `out/.luaurc` points there, so `out` runs on its own. An alias for a directory inside `src` points at its output. `build` reports an error rather than replace a `.luaurc` that it did not write |
| `build file.taro -o file.luau` | Report an error: build the file's directory instead |

A library's modules can require each other with relative paths within the directory that holds the library, here `vendor/geo`; `build` reports a path that leaves it. An alias stands for one directory of the output, so `build` also reports one that covers both `src` and a library outside it, such as an alias for the whole project. In Luau modules, `build` and `check` see a `require` of a literal name.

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
| `(assert-match pattern value message)` | `value` matches the `case` pattern. A list pattern such as `(true 5)` matches every value of a call, as `(pcall f)` gives; a failure shows them as `(values true 6)` |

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

#### Tests from types

`taro test --auto src` needs no test files. For each function that a module gives, it makes 300 sets of random arguments from the declared types, calls the function, and looks for three things: an error that the function does not raise itself, a call that does not end, and a result that is not of the declared type. It prints the smallest call that it finds for each:

```text
FAIL src/stats.taro: (best [])
  src/stats.taro:12:3: attempt to index nil with 'name'
FAIL src/stats.taro: (countdown -1)
  does not end
FAIL src/stats.taro: (raise {:name "" :points 10})
  gives {:name "" :points 11}
  points: expected an integer of 0 to 10, got 11
skipped src/stats.taro: save uses @lune/fs
9 functions, 6 passed, 3 failed, 1 skipped; seed 1
```

Turn a call that it reports into a test, or make the types say what the function takes: with a [schema](#schemas), `(defschema Page (where int {:min 1}))` and `[n: Page]`, the arguments are whole numbers from 1. An error that the function raises with `error` or `assert` is not reported, since that is how a function refuses an argument.

- **The arguments:** a `number` can be negative, a fraction or NaN. A type parameter such as `T` is a few whole numbers or NaN. A function that is an argument gives random values of its result's type.
- **Skipped:** functions with a parameter that has no type or is `any`, that take a table holding functions, or whose types a type function works out.
- **Nothing outside is touched:** the code runs without `@lune/fs`, `@lune/process`, `@lune/net` and every other module but `@lune/serde`, `@lune/regex` and `@lune/datetime`, and without `getfenv`. This holds for the modules it requires too, and for the code that runs when a module loads. A function that asks for more is skipped, and `print` prints nothing.
- **Does not end** means more than 5,000,000 turns of loops and calls of functions, counted in Taro code. A loop in a `.luau` module is not counted.

A value that no clause of a `case` or `match` matches is such an error, where the function's result type makes it one.

The arguments are the same in each run. `--seed 2` gives others, and `--match` takes functions whose names contain a text. The exit code is 1 if a call failed, a file did not load or no function was called.

### Scripts

`@taro/script` runs other programs and reads the script's arguments:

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
| `(script-args)` | Give the arguments after the script's name as an array of strings, the same under `taro file.taro` as when Lune runs the file that `taro build` made. Under `taro task`, the arguments after the task's name, in its dependencies too |
| `(set-echo on)` | Set whether `sh!` writes each command to standard error before running it, as `$ git push origin main`. Off, except under `taro task` |

`sh` and `sh!` pass the arguments as they are: no shell expands or splits them. Run `(sh "sh" "-c" "...")` for a command line with shell syntax. The optional table at the end sets `:cwd`, the directory to run in, `:env`, a table of environment variables to add, and `:stdin`, text for the program's standard input. Lune 0.10 cannot pass that text to a program on Windows, so there `:stdin` raises an error instead of running the program with no input. A program that cannot start raises an error such as `sh: cannot run gti: No such file or directory`.

A program that a signal ends, such as one the system kills when memory runs out, raises an error with 128 plus the signal's number, such as `exited with code 137`. This holds for `sh` and `sh!` on Linux and macOS, for a file that starts with a `#!` line or is a binary in the system's own format. They start such a file through `/bin/sh`, which reports the signal and adds one or two milliseconds to each call. The shell sets variables of its own for the program, such as `PWD` and `IFS`, and some shells leave out variables whose names are not letters, digits and `_`.

Any other file starts without the shell, as `process.exec` starts it, so on Linux an executable text file with no `#!` line is an error, not a shell script. It does run as a shell script if its name is found through a `PATH` in `:env`. A file that `taro` cannot read and a name that starts with `-` also start without the shell. When a signal ends one of these and it wrote no error output, `sh` and `sh!` return as if it had passed.

`(parse-args args spec)` splits command-line arguments, such as `(script-args)`, into options and the other arguments, as [babashka.cli](https://github.com/babashka/cli) does:

```clojure
(local {: script-args : parse-args} (require :@taro/script))
(local {: opts : args} (parse-args (script-args) {:alias {:v :verbose} :flags [:verbose] :coerce {:count :number}}))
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
| `-`, any argument not starting with `-`, and one where a digit follows the `-`, such as `-5` | A plain argument, in `args` |

A value that starts with `-` followed by a digit, such as `-5`, is a value, not an option. `:coerce` maps an option to `"number"` to convert its value, raising an error such as `--count expects a number, got many` for a value that is not one, and `--count expects a number, got no value` for an option without a value. An option that is also in `:flags` may have none: `--count` is then `true` and `--count=3` is 3. `--no-count` is `false` either way. A later option of the same name replaces an earlier one.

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
| `(group-by f xs)` | A table from each value of `(f x)` to the items that gave it, in order; items for which it is `nil` are left out |
| `(frequencies xs)` | A table from each distinct item to the number of times it occurs |
| `(partition n xs)` | Arrays of `n` items each; items left over at the end are dropped |
| `(sort-by key xs)` | The items ordered by `(key x)` with `<`; items with equal keys keep their order |
| `(distinct xs)` | The items without repeats, each where it first occurs. Every NaN is kept, since NaN does not equal itself |
| `(first xs)`, `(last xs)` | The first or last item, or `nil` when `xs` is empty |
| `(rest xs)`, `(butlast xs)` | The items after the first, or before the last |
| `(take n xs)`, `(drop n xs)` | The first `n` items, or those after them |
| `(take-while pred xs)`, `(drop-while pred xs)` | The items before the first for which `(pred x)` is not truthy, or from it on |
| `(concat xs ...)`, `(conj xs x ...)` | The items of each array, or of `xs` and then each `x` |
| `(reverse xs)`, `(sort xs)` | The items from last to first, or numbers or strings ordered with `<` |
| `(mapcat f xs)` | The items of each array `(f x)` |
| `(map-indexed f xs)` | An array of `(f i x)`, where `i` is the index of `x`, from 1 |
| `(remove pred xs)`, `(find pred xs)` | The items for which `(pred x)` is not truthy, or the first for which it is |
| `(min-by f xs)`, `(max-by f xs)` | The item with the least or greatest `(f x)`, the first of equals, or `nil` when `xs` is empty |
| `(sum xs)` | The sum of the numbers |
| `(partition-all n xs)` | Arrays of `n` items each; the last has the items left over |
| `(partition-by f xs)` | Arrays of neighboring items with the same `(f x)` |
| `(index-by f xs)` | A table from each value of `(f x)` to the last item that gave it; items for which it is `nil` are left out |
| `(zipmap ks vs)` | A table from each item of `ks` to the item of `vs` at the same place |
| `(keys t)`, `(vals t)` | The keys or values of a table, in the order `pairs` gives them |
| `(assoc t key value)` | A copy of `t` with `value` at `key`. `nil` as `t` gives a new table |
| `(dissoc t key ...)` | A copy of `t` without the keys |
| `(select-keys t [key ...])` | A table with the entries of `t` at these keys |
| `(update t key f)` | A copy of `t` with the value at `key` replaced by `(f value)` |
| `(update-vals t f)`, `(update-keys t f)` | A table with each value, or each key, replaced by what `f` gives for it |
| `(entries t)` | An array of `{:key k :value v}` for the entries of `t`, in the order `pairs` gives them |
| `(invert t)` | A table from each value of `t` to its key |
| `(equal? a b)` | Whether `a` and `b` are equal, comparing tables by what they hold |
| `(merge t ...)` | A table with the entries of each table; a later table's value for a key wins |
| `(get-in t path default)` | The value found by looking up each key of `path` in turn, or `default` (optional) where there is none |
| `(assoc-in t path value)` | A copy of `t` with `value` at `path`. Copies each table along the path, starts a new one where a key is missing, and raises an error where a value on the path is not a table |
| `(update-in t path f)` | A copy of `t` with the value at `path` replaced by `(f value)` |
| `(count x)` | The entries in a table, the bytes in a string, or 0 for `nil` |
| `(empty? x)` | Whether `x` is a table with no entries, an empty string, or `nil` |
| `(split s separator)` | The parts of `s` between occurrences of `separator`, which is plain text, not a pattern |
| `(join separator xs)` | The items as text, with `separator` between them |
| `(trim s)` | `s` without whitespace at either end |
| `(blank? s)` | Whether `s` is `nil`, empty or only whitespace |
| `(replace s text with)` | `s` with each `text`, which is plain text, not a pattern, replaced by `with` |
| `(capitalize s)` | `s` with its first letter in upper case and the others in lower case, for ASCII letters |
| `(starts-with? s prefix)`, `(ends-with? s suffix)`, `(includes? s text)` | Whether `s` begins with, ends with or contains the text |
| `(lines s)` | The lines of `s`, split at `\n` or `\r\n`; a final line break does not add an empty line |
| `(set xs)` | A set of the items |
| `(union a b)`, `(intersection a b)`, `(difference a b)` | The members of either set, of both, or of `a` only |
| `(identity x)` | `x` |
| `(comp f g)` | A function that gives `(f (g x))`; nest calls to compose more |
| `(partial f arg ...)` | A function that calls `f` with these arguments, followed by its own |
| `(complement pred)` | A function that gives `true` where `pred` gives `false` or `nil`, and `false` elsewhere |
| `(constantly x)` | A function that gives `x` for any arguments |
| `(juxt f g ...)` | A function that gives `[(f x) (g x) ...]` |
| `(memoize f)` | A function of one argument that calls `f` once for each value and keeps the result |
| `(inc x)`, `(dec x)` | `x` plus or minus 1 |
| `(even? n)`, `(odd? n)` | Whether `n` is a multiple of 2, or a whole number that is not |

`(fcollect [i 1 n] ...)` gives a range, and `string.upper`, `table.find`, `math.max` and the others are Luau's.

A table cannot hold NaN as a key, so `group-by`, `frequencies`, `set`, `assoc`, `assoc-in`, `update`, `update-in`, `update-keys`, `index-by`, `zipmap` and `invert` raise an error such as `frequencies: NaN cannot be a key` for one.

`check` follows the type of a record through `assoc`, `dissoc`, `select-keys`, `update`, `merge`, `get-in`, `assoc-in` and `update-in`:

```clojure
(local c (require :@taro/core))
(type-alias Item {:sku string :qty number})
(type-alias Order {:id number :status (| :open :paid) :items [Item] :note string?})
(local order: Order {:id 1 :status :open :items [{:sku "pen" :qty 2}]})

(local paid: Order (c.assoc order :status :paid))
(local gift: Order (c.merge order {:note "gift"}))
(local more: Order (c.update-in order [:items 1 :qty] c.inc))
(local sku: string (c.get-in order [:items 1 :sku]))
(local priced (c.assoc order :total 12))
(print paid.status gift.note (. more.items 1 :qty) sku (+ priced.total 1))
```

| Call | Report |
| --- | --- |
| `(c.assoc order :status :payd)` | `assoc: field :status is (\| :open :paid), got :payd` |
| `(c.merge order {:note 1})` | `merge: field :note is (\| string nil), got number` |
| `(c.update-in order [:items 1 :qty] tostring)` | `update-in: field :qty is number, got string` |
| `(c.get-in order [:itms 1])` | `get-in: no field :itms; the table has :id :items :note :status` |

`merge` of five tables or more, and `dissoc` of five keys or more, give `any`. A field that the type does not have is allowed in `assoc`, `merge` and `assoc-in`, and the result's type has it, so a misspelled new field is not reported. In `get-in` it is an error, also with a default, and in `dissoc`, `select-keys` and `update`. Cast the table, `(c.get-in (:: config any) [:retries] 3)`, where the type leaves out fields that the data can have. A value of type `any`, such as decoded JSON, gives `any`. So does a table that a loop fills, until the function ends, and an accumulator that starts as `{}` or `[]`: `(c.reduce #(c.update-in $1 [$2.kind] ...) {} xs)`. A path must be written in the call for its fields to be checked.

`set` is a special form, so destructuring the module as `(local {: set} ...)` does not work; call it as `c.set`.

A function literal passed to `map`, `filter`, `reduce`, `sort-by` and the others takes its parameters' types from the other arguments, as [Language](#language) describes: `(c.map #(* 2 $.n) xs)` passes `taro check` when the type of `xs` is known.

### Schemas

`@taro/schema` gives data from outside, such as decoded JSON, a type that has been checked. `defschema` defines a type and a value of the same name from one form:

```clojure
(import-macros {: defschema} :@taro/schema)
(local s (require :@taro/schema))

(defschema Item
  {:sku string
   :qty (where int {:min 1})})

(defschema Order
  {:id     (where int {:min 1 :doc "Order number"})
   :status (| :open :paid :shipped)
   :items  (where [Item] {:min 1})
   :tags   {[string] boolean}
   :note   string?})

(fn first-sku [order: Order] -> string
  (. order.items 1 :sku))

(local raw: any {:id 1 :status "open" :items [{:sku "pen" :qty 2}] :tags {}})
(print (first-sku (s.check Order raw)))
```

| Call | Gives |
| --- | --- |
| `(s.valid? Order x)` | Whether `x` fits the schema |
| `(s.check Order x)` | `x`, typed as an `Order`. An error that lists every problem where it does not fit |
| `(s.problems Order x)` | An array of `{:path [:items 2 :qty] :message "expected an integer of at least 1, got 0"}`, empty where `x` fits |
| `(s.report problems)` | The problems as text, one to a line |
| `(s.decode Order x)` | `x` with the defaults of the fields it leaves out, typed as an `Order`, or `nil` and the problems. `x` itself does not change |
| `(s.json-schema Order)` | The schema as [JSON Schema](https://json-schema.org) 2020-12, in a table |
| `(s.generate Order seed)` | A random value that fits, the same for the same `seed`, a number |

```text
id: expected an integer of at least 1, got 0
status: expected :open, :paid or :shipped, got "shiped"
items.2.sku: missing; expected a string
```

A schema is a type in Taro's [syntax](#types-and-native-code), except for functions, `(of ...)` and `(& ...)`. Three things are added:

- `int` is a number without a fraction. Its type is `number`.
- A number stands for itself, as in `(| 1 2 3)`. Its type is `number`.
- `(where schema {...})` adds what a type cannot say:

| Option | Applies to | Meaning |
| --- | --- | --- |
| `:min`, `:max` | `number`, `int`, `string`, arrays | The limits of the value, of the length in characters, or of the number of items |
| `:pattern` | `string` | A Luau pattern that matches in the string. Anchor it with `^` and `$` to match all of it |
| `:closed` | A record | `true` allows no fields but those listed. Otherwise other fields are allowed and kept |
| `:test` | Any | A function that gives a truthy value for a valid one. It runs only for a value that fits the rest |
| `:doc` | Any | What the value is, for JSON Schema's `description`. Where `:test` fails, the message is `expected` with this text |
| `:default` | Any | What `decode` gives a field that is left out. The field is still in the type, and `valid?` still needs it |
| `:examples` | Any | An array of valid values, for JSON Schema. `generate` chooses from them |

A field can be left out when its schema allows `nil`, as `string?` does. NaN is not a valid `number`. An array has the keys 1 to n and no other. For a union of records with a field that tells them apart, as `:kind` in `(| {:kind :key :code int} {:kind :click :x number})`, the problems are those of the record that the field names.

A schema can name itself and the schemas before it, also those of other modules, as `shop.Item`. Schemas that refer to each other go in one form: `(defschema Husband {:wife Wife?} Wife {:husband Husband?})`. To use a schema in another file, return its value from the module; its type comes with it.

`decode` is for what a JSON decoder gives. With `case`, its two results are two branches:

```clojure
(import-macros {: defschema} :@taro/schema)
(local s (require :@taro/schema))
(local serde: any (require :@lune/serde))

(defschema Search
  {:query (where string {:min 1 :doc "Words to look for"})
   :limit (where int {:min 1 :max 50 :default 10})})

(fn answer [text: string] -> string
  (case (s.decode Search (serde.decode :json text))
    (nil problems) (.. "Bad arguments:\n" (s.report problems))
    search (.. search.query " " (tostring search.limit))))

(print (answer "{\"query\": \"taro\"}"))
(print (serde.encode :json (s.json-schema Search)))
```

`json-schema` writes the schema itself at the top, as an MCP tool's `inputSchema` needs it, and the schemas it refers to under `$defs`. A Luau `:pattern` and a `:test` have no form there, so give them a `:doc`. A field with a `:default` is not required. An empty table in Luau is an empty array and an empty object, so `valid?` takes `{}` for both.

`generate` tries 200 random values where there is a `:pattern` or a `:test`, and raises an error that asks for `:examples` when none fits.

`valid?` runs code that `defschema` generates for the schema, about as fast as a test written by hand. The problems are found by a second, slower walk, and only where a value does not fit.

#### Arguments with no other fields

A misspelled optional field passes `check`, since Luau accepts a table with more fields than the type has. `Exact`, a [type function](#functions-on-types) of `@taro/schema`, reports it, for a function that takes a table of options:

```clojure
(local s (require :@taro/schema))
(type-alias Options {:path string :limit number? :order (| :up :down nil)})

(fn files<A> [given: (| A Options)] -> (of s.Exact Options A [string])
  (local options: Options (:: given any))
  (:: [options.path] any))

(print (# (files {:path "src" :order :down})))
```

| Call | Report |
| --- | --- |
| `(files {:path "src" :limt 5})` | `unknown field :limt; did you mean :limit?` |
| `(files {:path "src" :order :left})` | `field :order is (\| :up :down nil), got :left` |
| `(files {:limit 5})` | `missing field :path, string` |

`(| A Options)` accepts any argument and gives `A` its type, with the keywords and the tables inside it. `A` comes first: Luau 0.749 drops some of the reports for `(| Options A)`. `(of s.Exact Options A Result)` compares the two, reports what differs at the call, and is `Result` where nothing does. The body casts its argument and its result, since `A` is not known there. A value of type `any` passes. A call with an `any` that a test has narrowed, as in `{:path (or config.path "src")}`, is not checked: Luau 0.749 cannot give the type of such a value to a type function.

Where the items of an array have different fields, Luau can leave a field that only one of them has out of the array's type, so a misspelled field there may not be reported.

### MCP servers

`taro add mcp` asks a server of the [Model Context Protocol](https://modelcontextprotocol.io) for its tools and writes a module with a typed function for each:

```sh
$ taro add mcp src/files.taro npx -y @modelcontextprotocol/server-filesystem .
src/files.taro: 14 tools
```

```text
(local files (require :./files))

(files.with-client
  (fn [client]
    (print (. (files.read_text_file client {:path "notes.txt" :head 5}) :content))))
```

`taro check` checks each call against the tool's JSON Schema, so a wrong one fails before anything is sent:

```text
main.taro:5:15: TypeError: unknown field :haed; did you mean :head?
main.taro:6:5: TypeError: missing field :path, string
```

The words after the file are the command that starts the server, which talks over its standard input and output. They are passed as they are: a shell's `*` or `$HOME` has no effect. The module holds that command, so give a key that the server needs in an environment variable, not as an argument.

For a server at an address, give the address in place of the command, and each header that it needs to list its tools after `--header`:

```sh
$ taro add mcp src/docs.taro https://docs.example.com/mcp --header "authorization: Bearer $DOCS_TOKEN"
src/docs.taro: 6 tools
```

The module holds the address and not the headers, so a program gives them:

```text
(docs.with-client
  (fn [client] (docs.search client {:query "arrays"}))
  {:headers {:authorization (.. "Bearer " token)}})
```

| The module has | |
| --- | --- |
| `(with-client use options)` | Starts the server or connects to it, gives what `(use client)` gives, one value or several, and stops the server or ends the session, also when `use` raises an error |
| `(tool client args)` | One function for each tool, with the tool's name and its description as the docstring. A tool without arguments takes only the client. `args` can be left out where all of them are optional |

- **Schemas:** each tool has a [schema](#schemas) for its arguments, such as `ReadTextFileArgs`, and one for its result where the server declares it. Another module can name the types, as in `[file: files.ReadTextFileResult]`, unless the module has more than 180 schemas; each tool is then in a block of its own.
- **Names** are the server's. A character that a Taro name cannot have, such as `/`, becomes `-`, and a number follows a name that another tool has.
- **Arguments** are also checked when the program runs, for what a type cannot say, such as a smallest number, and for values of type `any`.
- **Results:** where the tool declares the schema of its result, the function gives a table of that type, checked. Most tools do not, and theirs is an `mcp.Reply`: `:text`, the text of the answer, and `:content`, all its parts as the server sent them, typed `any`.
- **Errors:** a tool that reports a failure raises an error with its text, such as `read_text_file: no such file`. So does a server that stops or does not answer in time, with the last of what it wrote to its error output.
- **An empty table** is sent as `[]` where the schema asks for an array, and as `{}` elsewhere, also where it allows both. Where a value fits several members of a union, the one that names most of its fields decides, and the first of equals. A field that is `nil` is left out, so `null` cannot be sent.
- **What a schema says and a type cannot**, such as a regular expression, is left to the server. A part of a schema that Taro cannot express is `any`.

`options` in `with-client` is a table. Its fields are optional:

| Option | Meaning |
| --- | --- |
| `:args` | For a command: its arguments, in place of those in the module |
| `:env`, `:cwd` | For a command: environment variables to add, and the directory to start the server in |
| `:url` | For an address: the one to use in place of that in the module |
| `:headers` | For an address: headers to send with each request, such as `authorization` |
| `:timeout` | Seconds to wait for each answer, 60 unless given. The paragraph below says what a timeout does to the program |

A timeout that nothing catches ends a program that `taro` runs; a stdio server is closed first, which can take a few seconds. After a caught timeout the program can keep running, except under `taro test`, which ends when its tests have run. A file that `build` wrote can also keep running after an uncaught one. This happens while a server at an address sends nothing and holds the connection, while an `https://` server has not completed its answer, and, except on Windows, while a process that a stdio server started holds the server's error output. `(process.exit)` ends the program.

Run `taro add mcp src/files.taro` again, without the command, when the server has changed. It asks the same server, writes the module again and shows what differs:

```text
src/files.taro: 14 tools, 1 new, 1 gone, 1 changed
new: read_media_file
gone: read_file
changed: read_text_file
  -    :head number?})
  +    :head int?
  +    :tail int?})
```

It replaces a file only if `taro add mcp` wrote it. Edits to the module are lost, except to the command or the address in `server`. Give the headers again: `taro add mcp src/docs.taro --header "authorization: Bearer $DOCS_TOKEN"`.

`@taro/mcp` is the library under it, for a server that has no module:

```clojure
(local mcp (require :@taro/mcp))

(fn tool-names [command: string args: [string]] -> [string]
  (mcp.with-client {: command : args}
    (fn [client]
      (icollect [_ tool (ipairs (client.list-tools))] tool.name))))
(print tool-names)
```

| Function | Gives |
| --- | --- |
| `(mcp.with-client server use)` | What `(use client)` gives. `server` has `:command` or `:url`, and the options above |
| `(client.list-tools)` | The tools, as `{:name :description :inputSchema :outputSchema}` |
| `client.name`, `client.version` | What the server calls itself |
| `(client.call-tool name args)` | An `mcp.Reply`, also when the tool failed: `:failed` is then `true`. `:structured` has the result of a tool that declares one |

A server is started through `/bin/sh`, except on Windows, since Lune cannot end the input of a program it started. A server that does not stop within two seconds of the end of its input is killed. On Windows it is killed at once.

A server at an address is asked in the protocol of 2026-07-28 first, which has no sessions, and then in the older one with a handshake. It has to answer each request in full, as the protocol's Streamable HTTP does; the older HTTP with SSE, with two addresses, is not supported. Signing in with OAuth is up to the program, which gives the token in a header. At an `https` address, Lune follows a redirect and sends it the same headers, also to another host. At an `http` one a redirect is an error, and a proxy is not used. A tool that asks for more input while it runs raises an error.

### HTTP APIs

`taro add api` reads an [OpenAPI](https://www.openapis.org) 3 description, a JSON or YAML file or its address, and writes a directory of modules with a typed function for each endpoint:

```sh
$ taro add api src/github api.github.com.json
src/github: 44 modules, 1234 functions
```

```text
(local api (require :@taro/api))
(local issues (require :./github/issues))

(local github (api.client {:url "https://api.github.com" :headers {:authorization (.. "Bearer " token)}}))
(each [_ issue (ipairs (issues.list-for-repo github {:owner "fino-run" :repo "taro" :state :open}))]
  (print issue.number issue.title))
```

`taro check` checks each call against the description, so a wrong one fails before anything is sent:

```text
main.taro:5:24: TypeError: field :state is (| :open :closed :all nil), got :opened
main.taro:7:1: TypeError: unknown field :lables; did you mean :labels?
```

- **Modules** are the description's tags, such as `code-scanning.taro`. An endpoint without a tag is in the module of the first part of its path that is not a version. Luau 0.749 checks a module of 200 functions, and gives up on one of 400.
- **Functions** have the names of the description, `operationId`, without the module's name in front: `issues/create` is `issues.create`. The path and method that FastAPI adds to a name are left out: `read_item_items__id__get` is `read_item`. An endpoint without a name gets that of its method and path, as in `get-users-by-id`.
- **Arguments** are one table, for the path, the query, the headers and the fields of a JSON body or a form. A field that only the server sets, `readOnly`, is not among them. The body is a field of its own, `:body`, where it is not a table with named fields, where one of its names is also in the path or the query, or where the body can be left out and has a field that cannot.
- **Files** are values of the type `api.File`, which `(api.file "path/logo.png")` makes from a file: its `:name`, its `:content` and its `:type`, a media type that comes from the end of the name. A program can also write the table itself, `{:name "notes.txt" :content text}`. A form with files is sent as `multipart/form-data`, and an endpoint that takes the bytes of a file as its body takes a string or an `api.File` as `:body`.
- **Results** have the type that the description gives. They are not checked when the program runs, since descriptions are often wrong in small ways: a field that is typed `string` can be `nil`. An answer without a body is `nil`, and one that is not JSON is its text.
- **Types** can be named by other modules, such as `issues.Issue`, and `issues.CreateArgs` for the arguments of `issues.create`.
- **Errors:** an answer with a status that is not 200 to 299, or no answer, raises an error, such as `issues.create: 404 Not Found: No such repository`.
- **An empty table** is sent as `[]` where the description asks for an array, and as `{}` elsewhere, also where it allows both. Between several schemas the rest of the value decides, as for [MCP servers](#mcp-servers). Where one of them has an array and another a map, `check` takes a map whose keys it does not know, such as a variable, for either. It can report a correct empty map as an array where that place is more than six levels down, or where two fields have the array and the map the opposite way round; give the table its type there, as in `(:: {} {[string] string})`. A field that is `nil` is left out, so `null` cannot be sent.

The modules hold no address and no keys. `(api.client options)` takes them:

| Option | Meaning |
| --- | --- |
| `:url` | The address that the paths of the description follow, such as `https://api.github.com`. The first lines of each module name the servers in the description. An endpoint for which the description names another server, as GitHub's does for uploads, uses that one if `:url` is the first server of the description |
| `:headers` | Headers to send with each request, such as `authorization`, also to an endpoint's other server |

To upload a file to a GitHub release:

```text
(repos.upload-release-asset github {:owner "fino-run" :repo "taro" :release_id id :name "taro.zip" :body (api.file "taro.zip")})
```

A file is read into memory as a whole, and so is an answer.

`api.all` reads a list that comes in pages. It takes a function that makes the request, with the client that the function gets, and gives the items of one page:

```text
(each [_ issue (ipairs (api.all github #(issues.list-for-repo $ {:owner "fino-run" :repo "taro" :per_page 100})))]
  (print issue.number issue.title))

(local runs (api.all github #(. (actions.list-workflow-runs-for-repo $ {:owner "fino-run" :repo "taro"}) :workflow_runs) {:limit 50}))
```

It asks for one page after the other and gives all items as one array, or the first `:limit` of them. The next page is at the address in the `link` header of the answer, with `rel="next"`, as at GitHub and GitLab; one at another host is an error, since the headers of the client can hold a key. So is a page that came before. An answer without the header is the last page, so for an API that says it another way, such as a cursor in the body, `api.all` gives the first page only; write a loop for it.

At an `https` address, Lune follows a redirect and sends it the same headers, also to another host. At an `http` one a redirect is an error, and a proxy is not used.

Run `taro add api src/github` again, without the file, to read the same description again. It writes the modules again and shows what differs, as [`taro add mcp`](#mcp-servers) does. It replaces a file only if `taro add api` wrote it, and does not delete the module of a tag that is gone.

Endpoints that take a form without named fields are left out, and cookies are not sent. Retries and OAuth are up to the program.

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
| `(var f: T)` | Declare a mutable name of type `T` with no value yet, `local f: T`, for a function that code before its definition calls. `set` it before it is used |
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

A hash function `#form` is `(fn [$1 ... $n] form)`, where `$n` is the highest argument the form uses, so `#(+ $2 1)` takes two arguments and ignores the first. `$` means `$1`, `$1.name` and `($:upper)` index it, and `#(g $...)` takes any number of arguments, which cannot be combined with numbered ones. A hash function inside another has its own arguments. `#` followed by space or a closing bracket is still the length operator, `(# xs)`. `#` and a name, as in `#xs`, is an error, since it is most likely meant as the length; a function that gives the value of a name is `(fn [] xs)`. Hash function arguments cannot be annotated; give the function a typed place, such as `(local inc: (-> [number] number) #(+ $1 1))` or a typed parameter, and Luau infers them:

```clojure
(fn apply [f: (-> [number] number) x: number] -> number (f x))
(print (apply #(* $ 2) 5))
```
```luau
print(apply((function(__taro_arg1)
	return (__taro_arg1 * 2)
end), 5))
```

In a call of a generic function, Taro writes the types of a function literal's parameters, since Luau does not infer them there. They come from the declared type of the function called, which can be in this file or in a `.taro` module it requires, and from the other arguments:

```clojure
(fn best<T> [score: (-> [T] number) xs: [T]] -> T?
  (accumulate [top nil _ x (ipairs xs)]
    (if (or (= top nil) (> (score x) (score top))) x top)))
(local words: [string] ["a" "abc"])
(print (best #(# $) words))
```
```luau
print(best((function(__taro_arg1: typeof(words[1]))
	return (# __taro_arg1)
end), words))
```

This needs arguments whose types Luau knows at the call: a local or parameter with a type, a literal, a call of a function with a declared result, or an operator on those. A `var`, an empty table, a table that a loop fills and an unannotated parameter do not say enough. Neither does the initial value of an accumulator that changes its type, as in `(c.reduce #(tostring $1) 0 xs)`. Where nothing says the type of a parameter, `check` takes it as `any`, so it accepts what the literal does with it and does not see a misspelled field there. Type the argument, `(local big: [Item] (icollect ...))`, to have it checked. See [Writing code that passes `check`](#writing-code-that-passes-check).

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

Unlike Luau, Taro rejects an unknown escape such as `\q`. Strings that are valid UTF-8 are emitted as written; others have their high bytes escaped. A string must be followed by whitespace, a bracket, a comment or a quote prefix: `"a"b` and `"a""b"` are errors, since they are most likely typos. A name cannot be followed directly by `[`, so `(fn f [x] x)` needs its space: `xs[1]` is Luau for `(. xs 1)`, and would read here as `xs` and an array.

## Names

A local name can contain `-`, `?` and `!`, which Luau identifiers cannot. In the generated Luau, `-` becomes `_`, `?` becomes `_p` and `!` becomes `_bang`:

| Taro | Luau |
| --- | --- |
| `(fn make-xs [n] [n])` | `local function make_xs(n)` |
| `(local empty? true)` | `local empty_p = true` |
| `(var count! 0)` | `local count_bang = 0` |
| `(local my-value 1) (local my_value 2)` | `local __taro_6d792d76616c7565 = 1` |

A name keeps an encoded form, `__taro_` and the hex of its bytes, when its readable name is written anywhere in the module, as `my_value` is in the last row, or when two names would share one, such as `a?` and `a-p`. So a readable name never refers to or hides a name the module writes, including a global. Names that start with `__taro_`, and the names `type`, `table`, `error` and `math`, which generated code uses, are always encoded. Top-level names in the REPL are always encoded, since later entries can write any name. Only local names change: string keys such as `{:first-name n}` and fields such as `t.my-key` and `t.empty?` keep their text.

A name must be bound before it is used, as a local, a parameter or a pattern name, or by an earlier entry in the REPL, unless it is one of these globals:

| Globals | Where they come from |
| --- | --- |
| `_G`, `_VERSION`, `assert`, `error`, `gcinfo`, `getfenv`, `getmetatable`, `ipairs`, `newproxy`, `next`, `pairs`, `pcall`, `print`, `rawequal`, `rawget`, `rawlen`, `rawset`, `require`, `select`, `setfenv`, `setmetatable`, `tonumber`, `tostring`, `type`, `typeof`, `unpack`, `xpcall`, `bit32`, `buffer`, `coroutine`, `debug`, `math`, `os`, `string`, `table`, `utf8`, `vector` | Luau, as `luau-analyze` knows them |
| `fs`, `process`, `net`, `serde`, `stdio`, `regex`, `datetime` | Lune, through the `requires` option that `taro` passes; see [Command line](#command-line) |
| `lines` | `taro -i` |
| Any name in the `globals` compiler option | The host, such as `game` on Roblox |

Any other name is a compile error, with a hint where it is a form from another language or a function of [`@taro/core`](#core):

```text
e.taro:1:2: unknown name defn; define a function with (fn name [params] ...)
e.taro:1:2: unknown name map; it is in @taro/core: (local {: map} (require :@taro/core))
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
| `(g (pick-values 2 (f x)))` | `local ... = f(x)`, then `g` is called with those two names |
| `(g 1 (pick-values 0 (f x)))` | `f(x)` in a `do` block, then `g(1)` |

The value of a multiple binding or `set` can be a call, `...`, or `(values ...)`. As in Luau, only the last expression in `(values ...)` contributes more than one value. Missing values are `nil`; extra values are dropped.

`(pick-values n expr)` gives exactly the first `n` values of `expr`, padded with `nil`, where several values count: in tail position, as the value of a multiple binding or `set`, last in `(values ...)`, and as the last argument of a call or the last item of an array. `n` must be a non-negative integer literal. Where one value is wanted, such as an operand or an earlier argument, it gives the first value, or `nil` for `0`; as a statement it runs `expr`. The temporaries take inferred types, so `luau-analyze` still checks the values.

In tail position, only a call directly there keeps every result. A tail `if` or `when` whose branches are all plain expressions compiles to one Luau `if` expression, which yields one value; write `(values ...)` or `(pick-values n ...)` in a branch, or bind the results first, to return several. `(values (f))` and `(values ...)` in a branch give every value of the call or of `...`. Once one branch gives several this way, a call alone in another branch keeps all its results too, as it does beside `(values a b)`. `(values (f))` has this effect also where `f` gives exactly one value, and `(pick-values 1 (f))` in its place keeps one. The same holds where the `if` or `when` is the value of a multiple binding or `set`: `(local (a b) (if ok (values (f)) nil))` binds both results of `f`.

As in Luau, the last argument of a call and the last item of an array keep every value of a call or of `(values ...)`. So `(math.max (table.unpack xs))` passes each item of `xs`, `[(f)]` collects the results of `f`, and `(string.format fmt (table.unpack args))` formats them. This holds for method calls too, and for a threading form in that place, which is the call it expands to. To pass one value, write `(pick-values 1 (f))`. A statement form there, such as `(do ... (f))`, gives one value, and so does the value of a table key, `{:a (f)}`.

Anywhere else, `(values x)` with one value is just `x`, and `(values a b)` is a compile error. A call that is an earlier argument, an earlier item, or an operand produces one value. `values` and `pick-values` are reserved and cannot be local names.

Declare several results with a type pack: `(fn divmod [a: number b: number] -> (values number number) ...)` gives `: (number, number)`. The last type in a pack or in a function type's arguments can be variadic: `(-> [number ...string] (values ...number))` gives `((number, ...string) -> (...number))`. The empty pack `(values)` is the result of a function that returns nothing: `(-> [number] (values))` gives `((number) -> ())`.

Where a function with a declared pack yields no value, such as one that ends in `each`, `while`, `set` or an `if` without `else`, the compiler returns a `nil` for each type of the pack, not counting a variadic one, and nothing for `(values)`. A pack with a generic pack, such as `(values T...)` or `(values number T...)`, gets a `nil` for each type before `T...`, or one `nil` where there is none. Since `T...` may stand for values, `taro check` reports this, unless one of the types before `T...` is `any` and all of them allow `nil`. With two or more types, a call in a branch of such a `when` or `if` keeps every result. A `case` or `match` that no clause matches in a function declared `-> (values)` gives nothing too, and does not raise.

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

Luau refines types through the generated tests, so matching `{:kind :circle}` on a union of tables with singleton `kind` fields narrows the type (see `examples/shapes.taro`). Compiling does not check that the clauses cover every member of the union; `taro check` does, as described below. So in a function whose declared result type rules out `nil`, such as `-> number`, a `case` or `match` in tail position that no clause matches raises the error `no case matched` instead of returning `nil`, and the function checks under strict `luau-analyze`:

```clojure
(type-alias Shape (| {:kind :circle :r number} {:kind :rect :w number :h number}))
(fn area [shape: Shape] -> number
  (case shape
    {:kind :circle : r} (* 3 r r)
    {:kind :rect : w : h} (* w h)))
```

With an optional result type, such as `-> number?`, or none, a value that no clause matches gives `nil`. So does a type pack whose types all allow `nil`, such as `(values number? string?)`, where a variadic type such as `...number` rules nothing out.

The name of a type alias rules `nil` out unless it is written with `?`, such as `Found?`. In a union, write `nil` first or last: `(| number nil string)` and `(| number string?)` still raise.

`taro check` compares the tags in the patterns with the type of the value. A tag is a keyword, a string, `true` or `false`, as the pattern itself or as a field of a record pattern. With `:rct` in place of `:rect` above, it reports:

```text
shapes.taro:3:3: TypeError: case does not handle {:kind :rect}
shapes.taro:5:12: TypeError: no value here is :rct; the type has :circle :rect
```

| Report | When |
| --- | --- |
| `no value here is :rct` | The type at that place has only literals, such as `(\| :a :b)` or the `:kind` fields of a union of records, and none is the tag. `nil` in the type does not matter |
| `case does not handle {:kind :rect}` | The value of the `case` is used, no clause is `_` or a name, and no clause matches every value with the tag. The type is a union of literals, or of records that one field tells apart by its literals. A `nil` in the union is not reported |

A clause with a guard, a list pattern, `(= x)`, a number or a compared name may not match every value with its tag, so it does not count as handling it; clauses that test another field of the record count when they have all its literals. Fields bound to names count, also when they can be `nil`. End the `case` with `_ nil` to say that the rest gives `nil`.

The value counts as used where it is assigned, passed to a call or returned from a function, unless `nil` has a use there: as an operand of `or`, `and`, `not`, `=` or `not=`, a condition, the value another `case` matches, the body of `icollect`, `collect` or `fcollect`, a step of `-?>`, or the result of a function literal without a declared result type that is passed to a call. The last form of a module, a function declared `-> nil` or `-> (values)`, and a `case` whose clauses are all forms such as `set` and `each` do not use it either.

Nothing is reported where the type may leave out values that the program has: for a name bound to the value of a `var` that `set` changes to a literal or another name, for a `case` inside a clause of a `case` on the same value, and in a function that also compares a field of the value, as in `(= s.kind :rect)`. The same goes for tags that a macro template writes, for `catch` clauses of `case-try`, and for tags inside `[...]` patterns.

Where the clauses handle every value of such a type, `taro check` takes the result to be a value of a clause and never `nil`, so `(+ 1 (case key :a 1 :b 2))` passes for a `key` of type `(| :a :b)`. Where it cannot tell, such as for a `nil` in the union, a guard, a field that can be `nil` bound to a name, or a `var`, the result is optional.

`taro check` also gives the fields bound beside an `or` of tags, as in `{:op (or :add :mul) : args}`, the types they have under those tags.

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

The first value that fails to match is matched against the clauses of `(catch pattern body ...)`, which comes last; with no catch clause matching, the result is `nil`. Without `catch`, the result is the value that failed to match, as many values as the failed pattern looks at: one for `x`, two for `(true v)`. Fennel gives back all of them. A function declared `-> (values)` gives none of them. `match-try` is `case-try` with `match` patterns, which compare against existing locals.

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

A type parameter written `T...` stands for any number of values, none included. It goes after the others, and is used as a result, last in the arguments of a function type or in `(values ...)`, and as the type of `...`:

```clojure
(fn timed<T...> [use: (-> [number] T...)] -> (values number T...)
  (local start (os.clock))
  (values (- (os.clock) start) (use 2)))
(local (seconds a b) (timed #(values $ "two")))
(timed #(print $))
(print (< seconds 1) (+ a 1) (string.upper b))
```
```luau
local function timed<T...>(use: ((number) -> T...)): (number, T...)
```

Write `name: Type` for a parameter, a `local` or a `let` binding. Write `-> Type` after the parameter vector to declare a return type. Omitted annotations use Luau’s inference.

<!-- doctest: (local x 1) -->
| Taro type or expression | Generated Luau |
| --- | --- |
| `number?` | `number?` |
| `[number]` | `{number}` |
| `(\| [number] nil)` | `({number} \| nil)` |
| `{:label string :values [number]}` | `{label: string, values: {number}}` |
| `{"$ref" string}` | `{["$ref"]: string}` |
| `{[string] number}` | `{[string]: number}` |
| `"circle"`, `:circle` | `"circle"` (singleton type) |
| `(\| number string)` | `(number \| string)` |
| `(& Left Right)` | `(Left & Right)` |
| `(-> [number number] number)` | `((number, number) -> number)` |
| `(of Box number)` | `Box<number>` |
| `(:: x number)` | `(x :: number)` |

Two types can also be written as in Luau: `{number}` is `[number]`, and `{[string]: number}` is `{[string] number}`. `taro fmt` changes them to Taro's spelling, which this page uses. The space before a colon matters: in `{[string] :circle}`, `:circle` is a singleton type, while `{[string]:number}` is the same as `{[string]: number}`. The schemas of `defschema` take only Taro's spelling.

`?` makes a type name optional, as in `number?`. An optional array, record or type form is a union with `nil`, such as `(| [number] nil)`; `[number]?` is an error, `unexpected ? after ]`.

### Functions on types

`(type-fn Name [param ...] body ...)` defines a function that computes a type from types. `check` runs it wherever a type names it, `(of Name A B)`, and the program does not contain it when it runs. `export-type-fn` lets modules that require this one use it, as `export-type` does for a type:

```clojure
(type-fn Field [t key]
  "The type of the field key of the record t."
  (let [found (and (t:is :table) (t:readproperty key))]
    (or found (error (.. "no field " (tostring (key:value))) 0))))

(fn pick<T,K> [t: T key: (| K "")] -> (of Field T K)
  (. (:: t any) key))

(local point {:x 1 :label "a"})
(print (+ (pick point :x) 1))
```
```luau
--- The type of the field key of the record t.
type function Field(t: type, key: type)
	local found = ((t:is("table")) and (t:readproperty(key)))
	return (found or (error(("no field " .. tostring(key:value())), 0)))
end
```

`(pick point :z)` in this file is a type error:

```text
point.taro:11:8: TypeError: no field z
```

It compiles to a Luau [type function](https://luau.org/types/type-functions/), which has the methods of the values and of the `types` library.

- A parameter without a type is a `type`. A type function that only others call can take and give other values: `(type-fn fits? ...)` is not a Luau name, but `(type-fn fits [a b depth: number] -> boolean ...)` is one.
- The body sees its parameters, `types`, the file's other type functions, also later ones, and Luau's globals. Luau runs it apart from the program, so any other name of the file is `unknown name`.
- `(error message 0)` is a type error with that message, where the type is used. Without the `0`, Luau puts the type function's name and line before the message.
- `key: (| K "")` keeps the string itself as the type of a keyword argument, `"x"`. For `key: K`, Luau infers `string`.
- `type-fn` stands at the top level of a file.

`path: (path P)` is for a parameter that takes an array of keys. For an array literal, `P` is a table type with the type of each item under `"1"`, `"2"` and so on, so that a type function can follow the path; `[:items 1 :sku]` gives `{["1"]: "items", ["2"]: number, ["3"]: "sku"}`. `get-in` in `@taro/core` is `(fn get-in<T,P,D> [t: T path: (path P) default: D?] -> (of GetOr T P D) ...)`.

### Native code

`(fn @native ...)` marks one named or anonymous function. Put `(native)` first in a file to emit `--!native` for the whole module. The CLI flag `--native` and the compiler option `{native = true}` request the same module directive. These markers request native compilation when the host enables it. `taro` runs all Taro code as native code without them; with the module directive, Luau also optimizes more, such as by inlining small functions. To inspect assembly, run `luau-compile --codegenasm -t1 out.luau`. [Luau function attributes](https://luau.org/attributes/)

## Writing code that passes `check`

Some programs that run correctly fail `taro check` because of how Luau infers types, not because of a bug in the program. Each row gives the diagnostic, shortened to its key part where it spans several lines, the source that causes it, and a fix. `tests/codegen.py` checks every row against the Luau version in `rokit.toml`, so a row goes when an upgrade fixes it.

| Diagnostic | Source | Fix |
| --- | --- | --- |
| `Expected this to be 'string', but got 'nil'` | A function that gives a string in one branch and `nil` in another, such as `(case x :a "one" _ nil)` or a `when` whose body has several forms. Luau takes the first `return` as the result type | Declare the result: `(fn f [x: string] -> string? ...)` |
| `Expected this to be '()', but got 'nil'` | A function with no declared result type that ends in a `case`, `match`, `if` or `when` whose branches end in calls of your own functions that return nothing, such as `(case x 1 (say "one") 2 (say "two"))` after `(fn say [x: string] (print x))`. Where no branch may run, the function also gets `return nil`, and Luau does not accept that next to the empty result of `return say(...)`. Branches that end in `print`, `warn`, `table.insert`, `table.sort`, `table.clear`, `stdio.write` or an `fs` function that gives nothing pass, unless another branch gives a value. Branches that end in `process.exit` or `error` pass beside any other | End the function with `nil` after the form, so that its branches run as statements: `(fn f [x: number] (case x 1 (say "one") 2 (say "two")) nil)`. Where a function type gives the result `(values)`, as in `(local f: (-> [string] (values)) ...)`, declare it on the function too: `(fn [x: string] -> (values) ...)` ([#106](https://github.com/fino-run/taro/issues/106)) |
| `Expected this to be 'string', but got 'string?'` | A capture passed to a `string` parameter: one of `string.match` or `string.find`, or the second or a later one of `string.gmatch`, such as `text` in `(each [op text (string.gmatch s "([+-])(%w*)")] (add op text))`. Luau types it as possibly `nil`, whatever the pattern | Where the pattern always gives it, `(or text "")`. Otherwise test the capture itself, `(when text (add op text))`: a test of the position that `string.find` gives first says nothing about it |
| `Expected this to be 'nil', but got '()'` | A result declared as `nil` for a function that ends in a call that returns nothing, such as `(local push: (-> [number] nil) (fn [x: number] (table.insert items x)))` or `(fn f [x: number] -> nil (print x))` | Declare the empty pack: `(-> [number] (values))`, `(fn f [x: number] -> (values) (print x))`. Or keep `nil` and end the function with `nil` |
| `Expected the indexer result to be exactly { kind: string, value: number }` | `(table.insert toks {:kind :num :value 1})`, where `toks` is `[Token]` and `Token` is a union of tables with a singleton `kind`. Luau infers `kind: string` for the literal | Give the literal a typed place first: `(local t: Token {:kind :num :value 1})`, or pass it to `(fn push [t: Token] (table.insert toks t))` |
| `Operator '#' could not be applied to operand of type unknown` | `(local empty? #(= 0 (# $)))`: a hash function without a typed place | Type the local, `(local empty?: (-> [[any]] boolean) #(= 0 (# $)))`, or write `(fn empty? [xs: [any]] ...)` |
| `Expected this to be 'number', but got 'unknown'` | A hash function without a typed place that indexes an array with its argument, such as `(local name #(. names $))` or the table field `{:name #(. names $)}` | Cast the argument, `{:name #(. names (:: $ number))}`, or write `(fn [i: number] (. names i))` |
| `Operator '+' could not be applied to operands of types unknown and number` | The values of a table that starts empty and is filled later, such as `(local m {})` followed by `(set m.a 1)`, or `(doto {} (tset :a 1))` | Type the table: `(local m: {[string] number} {})` |
| `Cannot iterate over a table without indexer` | `(each [k v {:a 1}] ...)`: a table literal has no indexer type | `(each [k v (pairs {:a 1})] ...)`, or a table typed with an indexer, such as `{[string] number}` |
| `` op: string & ~"=" `` in a type that `is not a subtype of` the declared one | `(set lhs {:kind :bin : op ...})` where a test such as `(= op :=)` has narrowed `op`: the table takes the narrowed type | Bind the table to a typed local first, `(local node: Node {:kind :bin : op ...})`, then `(set lhs node)` |
| `Cannot add indexer to table 'table'`, or `Expected this to be '{unknown}', but got 'table'` | A `type` test on a field typed `any`, such as `(if (= (type s.e) "table") (. s.e 1) nil)` where `s` is `{[string] any}`, as when walking decoded JSON. The test narrows the field to `table`, which Luau cannot index or pass as an array, as to `(c.map tostring s.e)`. | Bind the field to a local before the test: `(local e s.e)`, then `(if (= (type e) "table") (. e 1) nil)`. Or cast it: `(. (:: s.e [any]) 1)` |
| `Expected this to be 'T', but got 't'`, with no reason after it | `(local t {:a 1})`, then `t` where a `T` is expected, such as `(local xs: [T] [t])`, where `T` is `{:a number :b (\| string nil)}`. A table literal bound to a local without an optional field does not take the record type; written in place, it does | Annotate the local, `(local t: T {:a 1})`, or give the field as a typed `nil`, `:b (:: nil (\| string nil))`. A plain `:b nil` fails with ``Expected property `b` to be exactly `string`, but got `nil` `` |
| `Expected this to be`, with `Stack<number>` and `Stack<unknown>` on the lines after it | `(local s: (of Stack number) (Stack.new))`, where `Stack.new<T>` takes no argument of type `T` | Cast the call: `(local s (:: (Stack.new) (of Stack number)))` |

## Macros

A macro is a function that runs at compile time. It receives its arguments as unevaluated forms and returns the form to compile in place of the call. With `splice` it can give several; see **Several forms** below.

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
| `(splice form ...)` | Compile the forms in place of the `splice`, as if written there. Only at the top level or in a body; see **Several forms** below |
| `(macrodebug form)` | The expansion of `form`, with every macro call expanded, as a string |
| `(macrodebug form true)` | The same string, as in Fennel |
| `(macrodebug form false)` | `print` the expansion, as Fennel's `(macrodebug form)` does. `nil` works as `false` |
| `` `form `` | Quasiquote: build `form` as data. Only in a macro body |
| `,x` | Unquote: insert the value of `x`, a form, number, string, boolean or `nil` |
| `,@xs` | Insert each item of the array `xs`. `,@...` inserts the macro's extra arguments. A `nil` in `xs` is skipped, so `,@[1 nil 3]` inserts `1` and `3` |
| `name#` | In a quasiquote, a fresh name, the same within one evaluation of the quasiquote. Where it is bound it can take a type, as in `` `(fn [n#: number] (+ n# 1)) `` |
| `'form` | Quote: build `form` as data, without unquoting |
| `(import-macros :./file)` | Make the macros defined in `file.taro` available, relative to this file. An alias works too, as in `(import-macros :@geo/macros)`; see [Libraries from elsewhere](#libraries-from-elsewhere). Importing a file again, directly or through another macro module, is allowed; a different macro with a name already defined is an error |
| `(import-macros {: unless :swap! swap} :./file)` | Import only the named macros, `swap!` under the name `swap`. A name the file does not define is an error |
| `(import-macros c :./file)` | Bind the file's macros to `c`: `(c.unless ...)` expands `unless`, and `unless` alone stays free |
| `(import-macros {: a} :./x c :./y)` | Several binding and path pairs |

A form is a table `{kind = "symbol", value = "x", items = {}}`, where `kind` is `"list"`, `"vector"`, `"map"`, `"symbol"`, `"string"` or `"number"`. Lists, vectors and tables keep their elements in `items`, so destructure with `(macro m [{:items [a b]}] ...)`. A macro can also build a form as a table, such as `{:kind :map :items ["a" 1]}`: `items` defaults to `[]` and `value` to `""`. A number form's `value` is a number, such as `(/ 1 0)`, or text the reader reads as one, such as `"1e3"`. `items` is an array with no `nil` before its last item; write `(sym :nil)` for a `nil` in the form. A form of another kind, or whose `value` or `items` does not fit, is an error at the macro call. `macroexpand` checks and completes a form in the same way. The compiler copies such a table rather than changing it, so a macro may return the same one from several calls. Macro bodies are ordinary Taro and can use Luau's standard library, plus:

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

**Source as forms.** A macro sees source as these forms. `x.kind` and `(view x)` in a macro body show what any other source gives:

| Source | Form |
| --- | --- |
| `name`, `x.y`, `obj:method`, `...` | One symbol with that text. `multi-sym?` splits `x.y` and `obj:method` |
| `:name` | A symbol whose `value` is `":name"`, not a string form |
| `"name"` | A string form whose `value` is `name` |
| `true`, `false`, `nil` | A symbol, so a written `false` or `nil` is truthy in the macro body; compare `x.value`. A parameter with no argument is `nil` itself |
| `1.5`, `1e3`, `0x10` | A number form whose `value` is the text, such as `"1e3"` |
| `name: string` | Two forms, the symbol `name:` and the type form `string`, so `[a: number b]` has three items. Without the space, `a:number` is one symbol |
| `number?` | One symbol, `number?` |
| `[number]`, `(\| :a :b)` | As outside a type: a vector, and a list whose head is the symbol `\|` |
| `{:x number}` | A map form whose `items` alternate keys and values |
| `{: x}` | A map form whose `items` are the symbols `:` and `x` |
| `#(+ $ 1)`, `'x`, `` `x ``, `,x`, `,@x` | Lists headed by `hashfn`, `quote`, `quasiquote`, `unquote` and `unquote-splicing` |

There is no `keyword?` helper: a keyword is a symbol whose name is `:` and at least one more character. To test for one keyword, compare `value` with its text, colon included. To put a Luau array in a template, splice it into a vector, `[,@xs]`, or into a table when it alternates keys and values, `{,@items}`; `,xs` is an error, because an array is not a form.

```clojure
(macros
  (let [keyword? (fn [x] (and (sym? x) (not= (x.value:match "^:.") nil)))]
    {:tags (fn [...]
             (let [names []]
               (each [_ k (ipairs [...])]
                 (assert-compile (keyword? k) "tags expects keywords" k)
                 (table.insert names (k.value:sub 2)))
               `[,@names]))
     :choose (fn [test value other default]
               (assert-compile (and (sym? other) (= other.value ":else")) "expected :else" other)
               `(if ,test ,value ,default))}))

(local labels (tags :draft :docs))
(print (choose (> (# labels) 1) "many" :else "one"))
```

compiles to:

```luau
local labels = {"draft", "docs"}
return print((if ((# labels) > 1) then "many" else "one"))
```

**Several forms.** `(splice form ...)` stands for its forms, so a macro can define a type and a value, or several functions, with one call:

```clojure
(macro defpoint [name]
  `(splice
     (export-type ,name {:x number :y number})
     (fn ,(sym (.. "make-" name.value)) [x#: number y#: number] -> ,name
       {:x x# :y y#})))

(defpoint Point)
(print (. (make-Point 1 2) :x))
```

compiles to:

```luau
export type Point = {x: number, y: number}
local function make_Point(__taro_g1_x: number, __taro_g2_y: number): Point
	return {x = __taro_g1_x, y = __taro_g2_y}
end
return print((make_Point(1, 2)).x)
```

At the top level its forms can be anything that the file can hold there, including `macro`, `import-macros` and another `splice`, and a macro that one form defines expands in the forms after it. In the body of `fn`, `let`, `do`, `when`, `while`, `for` or `each`, names bound in the `splice` stay bound for the rest of the body, unlike those in a `do`. In both, the last form gives the value when the `splice` comes last, and `(splice)` stands for nothing. Where one form is expected, such as an argument, the value of a `local`, an `if` branch or a `case` clause, `splice` is a compile error; write `do` there. `splice` is a reserved form, so a function or local of that name needs another, such as `splice-items`.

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
| `(each [_ x (ipairs xs)] (print x))` | `for _, x in ipairs(xs) do` | `(each [x xs] ...)` | Over a plain table, `each` binds the key first, so `x` is each index. For an array, `taro check` reports `x is each index of the array, not each item` |
| `(set _G.answer 42)` | `_G.answer = 42` | `(global answer 42)` | `unknown name global; set a global with (set _G.name value)` |
| `(bit32.lshift 1 2)` | `bit32.lshift(1, 2)` | `(lshift 1 2)`, `(band a b)` | `unknown name lshift; use bit32.lshift` |
| `(var f: (-> [number] number))` | `local f: ((number) -> number)` | `(var f)` for a function defined later | `var expects a name and a value`. Give the type instead of a value, and set `f` once the function exists |

`=` compares tables by identity, as in Fennel and Luau, so `(= [1] [1])` is `false`.

A keyword such as `:name` reaches a macro as a symbol whose name starts with `:`, not as a string form; see **Source as forms** in [Macros](#macros).

A script reads its arguments from `...` when `taro file.taro` runs it, but `...` is empty when Lune runs the file that `taro build` made. [`(script-args)`](#scripts) works in both.

### From Luau

<!-- doctest: (local xs [10 20]) (local n 1) -->
| Taro | Luau | Instead of | What the guess does |
| --- | --- | --- | --- |
| `[number]` | `{number}` | `number[]` | `unexpected [ after number; write [number] for the type of an array, or put a space before [` |
| `[number]` | `{number}` | `{number}` | Works, as a type. `taro fmt` writes `[number]` |
| `{:name string}` | `{name: string}` | `{name: string}` | `expected a record field such as :name; a field is written :name string` |
| `{[string] number}` | `{[string]: number}` | `{[string]: number}` | Works, also as `{[string]:number}`. `taro fmt` writes `{[string] number}`. With a space before the colon, `{[string] :number}` is a table whose values are the string `"number"` |
| `(\| number string)` | `(number \| string)` | `number \| string` | `a union is written (\| number string)` |
| `(\| [number] nil)` | `({number} \| nil)` | `[number]?` | `unexpected ? after ]; write an optional array, record or type form as (\| T nil)` |
| `(fn f [x: number] x)` | `local function f(x: number)` | `(fn f [x number] x)` | Declares two parameters, `x` and `number`. Where the function does not use the second, `taro check` reports `number is a parameter of its own here, not the type of x; write x: number` |
| `(-> [number] string)` | `((number) -> string)` | `(number) -> string` | `a function type is written (-> [number] string)` |
| `(of Box number)` | `Box<number>` | `Box<number>` | `expected a Luau type name; a generic type is written (of Box number)`. `<T>` only declares type parameters, as in `(type-alias Box<T> ...)` |
| `(fn f [x: number] -> number x)` | `local function f(x: number): number` | `(fn f [x: number]: number ...)` | `invalid or unbound symbol :` |
| `(:: n number)` | `(n :: number)` | `(n :: number)` | Calls `n`: `::` reads as the keyword `:` |
| `(# xs)` | `(# xs)` | `#xs` | `#xs is a function that gives xs; write (# xs) for the length, or (fn [] xs) for the function` |
| `(fn half [n: number] (if (= n 0) 0 (/ n 2)))` | `return (if (n == 0) then 0 else (n / 2))` | `(when (= n 0) (return 0))` before the rest | `unknown name return; a function gives its last form, so put the rest in the other branch of an if` |
| `(. xs 1)` | `xs[1]` | `xs[1]` | `unexpected [ after xs; write (. xs 1) for an item, or put a space before [` |
| `(.. "n=" (tostring n))` | `("n=" .. tostring(n))` | `` `n={n}` `` | `` ` `` is quasiquote; there is no string interpolation |
