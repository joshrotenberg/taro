# Taro for VS Code

Syntax highlighting, formatting, bracket matching and comment toggling for [Taro](https://github.com/joshrotenberg/taro) `.taro` files in [VS Code](https://code.visualstudio.com).

## Install

The extension is not on the Marketplace yet. Install it from a checkout of the Taro repository, either way:

- Copy or link this folder into your extensions directory and restart VS Code:

  ```sh
  ln -s "$PWD/editors/vscode" ~/.vscode/extensions/taro
  ```

- Or build a `.vsix` package and install it:

  ```sh
  cd editors/vscode
  npx @vscode/vsce package
  code --install-extension taro-0.1.0.vsix
  ```

## Formatting

Format Document (and format on save, with `editor.formatOnSave`) runs `taro fmt -` on the document. The `taro.command` setting names the command line, as an array; the default is `["taro"]`, an installed release. From a checkout:

```json
{ "taro.command": ["lune", "run", "/path/to/taro/cli.luau"] }
```

The command runs in the document's workspace folder. If the document does not parse, the formatter's error, such as `stdin:3:1: unclosed list, expected )`, is shown and the document is left as it is.

## What it highlights

| Source | Scope |
| --- | --- |
| `fn`, `local`, `var`, `macro`, `type-alias`, `export-type` and the name they define | `storage.type.*`, `entity.name.*`, `variable.other.definition` |
| Special forms at the head of a list: `if`, `let`, `each`, `case`, ... | `keyword.control` |
| Operators at the head of a list: `+`, `..`, `=`, `->`, `.`, `:`, ... | `keyword.operator` |
| The function called by a list, with [Luau](https://luau.org) builtins and library functions marked | `entity.name.function.call`, `support.function.*` |
| Type annotations: `x: number`, `[{: x}: Point]`, `-> string` | `entity.name.type` |
| Keyword strings `:name`, strings and escapes, invalid escapes such as `\q` | `constant.other.keyword`, `string.quoted.double`, `constant.character.escape`, `invalid.illegal` |
| Numbers, `true`, `false`, `nil`, `...`, `self` | `constant.numeric`, `constant.language`, `variable.language` |
| `@native`, `&`, `&as`, `&into`, `&until`, quote and unquote | `storage.modifier.attribute`, `keyword.other`, `keyword.operator.macro` |
| `#` before a hash function, and its arguments `$`, `$1` to `$9`, `$...` | `keyword.operator.macro`, `variable.parameter.hash` |
| `; comments` | `comment.line.semicolon` |

The grammar is a [TextMate grammar](https://macromates.com/manual/en/language_grammars), `syntaxes/taro.tmLanguage.json`, so editors that read TextMate grammars, such as [Sublime Text](https://www.sublimetext.com), can use it too.

## Tests

`npm ci && npm test` runs the formatter through the repository's `cli.luau`, when [`lune`](https://github.com/lune-org/lune) is installed, and tokenizes example forms with [`vscode-textmate`](https://github.com/microsoft/vscode-textmate), the engine VS Code uses, and checks their scopes. It also checks that every `.taro` file under `examples/` and `bench/`, and every Taro block in the docs, tokenizes with no invalid token and every bracket closed. `./scripts/test.sh` runs these tests when `npm` is installed.
