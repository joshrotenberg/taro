// Tokenizes Taro with the grammar through vscode-textmate, the engine VS Code uses.
import assert from "node:assert/strict";
import { readFileSync, readdirSync, statSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";
import oniguruma from "vscode-oniguruma";
import textmate from "vscode-textmate";

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, "../../..");
const require = createRequire(import.meta.url);

await oniguruma.loadWASM(readFileSync(require.resolve("vscode-oniguruma/release/onig.wasm")).buffer);
const registry = new textmate.Registry({
  onigLib: Promise.resolve({
    createOnigScanner: (patterns) => new oniguruma.OnigScanner(patterns),
    createOnigString: (text) => new oniguruma.OnigString(text),
  }),
  loadGrammar: async () =>
    textmate.parseRawGrammar(readFileSync(join(here, "../syntaxes/taro.tmLanguage.json"), "utf8"), "taro.tmLanguage.json"),
});
const grammar = await registry.loadGrammar("source.taro");

// Each token as { text, scopes }, and whether every bracket and string was closed.
function tokenize(source) {
  const tokens = [];
  let stack = textmate.INITIAL;
  for (const line of source.split("\n")) {
    const result = grammar.tokenizeLine(line, stack);
    for (const token of result.tokens) {
      tokens.push({ text: line.slice(token.startIndex, token.endIndex), scopes: token.scopes });
    }
    stack = result.ruleStack;
  }
  return { tokens, closed: stack.depth === 1 };
}

// [source, token text, scope the token has]. The first token with that text is checked.
const cases = [
  ["; a comment", " a comment", "comment.line.semicolon.taro"],
  ["; a comment", ";", "punctuation.definition.comment.taro"],
  ['(print "hi\\n")', "\\n", "constant.character.escape.taro"],
  ['(print "\\q")', "\\q", "invalid.illegal.escape.taro"],
  ['(print "a\\u{48}")', "\\u{48}", "constant.character.escape.taro"],
  ["(fn add [a b] (+ a b))", "fn", "storage.type.function.taro"],
  ["(fn add [a b] (+ a b))", "add", "entity.name.function.taro"],
  ["(fn add [a b] (+ a b))", "+", "keyword.operator.taro"],
  ["(fn M:get [] self.n)", "M:get", "entity.name.function.taro"],
  ["(fn M:get [] self.n)", "self", "variable.language.self.taro"],
  ["(fn @native f [x] x)", "@native", "storage.modifier.attribute.taro"],
  ["(fn @native f [x] x)", "f", "entity.name.function.taro"],
  ["(fn [x: number] x)", ":", "punctuation.separator.type.taro"],
  ["(fn [x: number] x)", "number", "entity.name.type.taro"],
  ["(fn [x: number?] x)", "number?", "entity.name.type.taro"],
  ["(fn len [{: x : y}: Point] x)", "Point", "entity.name.type.taro"],
  ["(fn len [{: x : y}: Point] x)", ":", "keyword.operator.colon.taro"],
  ["(print {: x :y 2})", ":", "keyword.operator.colon.taro"],
  ["(fn f [] -> string (g))", "->", "keyword.operator.arrow.taro"],
  ["(fn f [] -> string (g))", "string", "entity.name.type.taro"],
  ["(fn f [] -> string (g))", "g", "entity.name.function.call.taro"],
  ["(-> x (f a) g)", "->", "keyword.operator.taro"],
  ["(-?>> x f)", "-?>>", "keyword.operator.taro"],
  ["(local x: number 1)", "local", "storage.type.taro"],
  ["(local x: number 1)", "x", "variable.other.definition.taro"],
  ["(local x: number 1)", "number", "entity.name.type.taro"],
  ["(var count 0)", "count", "variable.other.definition.taro"],
  ["(var count 0)", "0", "constant.numeric.taro"],
  ["(type-alias Shape {:kind :circle})", "Shape", "entity.name.type.taro"],
  ["(type-alias Shape {:kind :circle})", "kind", "constant.other.keyword.taro"],
  ["(export-type Item {:name string})", "Item", "entity.name.type.taro"],
  ["(macro unless [c ...] `(when (not ,c) ,@...))", "unless", "entity.name.function.macro.taro"],
  ["(macro unless [c ...] `(when (not ,c) ,@...))", "`", "keyword.operator.macro.taro"],
  ["(macro unless [c ...] `(when (not ,c) ,@...))", ",@", "keyword.operator.macro.taro"],
  ["(macro unless [c ...] `(when (not ,c) ,@...))", "...", "variable.language.vararg.taro"],
  ["(macro unless [c ...] `(when (not ,c) ,@...))", "when", "keyword.control.taro"],
  ["(each [k v (pairs t)] (print k))", "each", "keyword.control.taro"],
  ["(each [k v (pairs t)] (print k))", "pairs", "support.function.builtin.taro"],
  ["(string.format \"%d\" 1)", "string.format", "support.function.library.taro"],
  ["(each [_ x xs &until (> x 3)] x)", "&until", "keyword.other.taro"],
  ["(let [[a & rest] xs] a)", "&", "keyword.other.taro"],
  ["(case r (true v) v (_ ?err) err)", "true", "constant.language.taro"],
  ["(case r (true v) v (_ ?err) err)", "case", "keyword.control.taro"],
  ["(: s :upper)", ":", "keyword.operator.taro"],
  ["(: s :upper)", "upper", "constant.other.keyword.taro"],
  ["(s:upper)", "s:upper", "entity.name.function.call.taro"],
  ["(local t {1 0xff 2 1_000 3 -3.5e2 4 .5})", "0xff", "constant.numeric.taro"],
  ["(local t {1 0xff 2 1_000 3 -3.5e2 4 .5})", "1_000", "constant.numeric.taro"],
  ["(local t {1 0xff 2 1_000 3 -3.5e2 4 .5})", "-3.5e2", "constant.numeric.taro"],
  ["(local t {1 0xff 2 1_000 3 -3.5e2 4 .5})", ".5", "constant.numeric.taro"],
  ["(print .inf -.inf .nan)", ".inf", "constant.numeric.taro"],
  ["(print .inf -.inf .nan)", "-.inf", "constant.numeric.taro"],
  ["(print .inf -.inf .nan)", ".nan", "constant.numeric.taro"],
  ["(fn f [] -> (values number number) (values 1 2))", "values", "keyword.control.taro"],
  ["(pick-values 2 (f))", "pick-values", "keyword.control.taro"],
  ["(local f: (-> [number] number) g)", "->", "keyword.operator.taro"],
  ["(type-alias U (| A B))", "|", "keyword.operator.type.taro"],
  ["(local b: (of Box number) x)", "of", "keyword.operator.type.taro"],
  ["(map #(+ $1 1) xs)", "#", "keyword.operator.macro.taro"],
  ["(map #(+ $1 1) xs)", "$1", "variable.parameter.hash.taro"],
  ["(map #(+ $1 1) xs)", "+", "keyword.operator.taro"],
  ["(f #$.name)", "$", "variable.parameter.hash.taro"],
  ["(f #(g $...))", "$...", "variable.parameter.hash.taro"],
  ["(# xs)", "#", "keyword.operator.taro"],
  ["(#(* $ 2) x)", "#", "keyword.operator.macro.taro"],
  ["(#(* $ 2) x)", "*", "keyword.operator.taro"],
];

for (const [source, text, scope] of cases) {
  test(`${source} :: ${text}`, () => {
    const { tokens, closed } = tokenize(source);
    const token = tokens.find((t) => t.text === text);
    assert.ok(token, `no token ${JSON.stringify(text)} in ${JSON.stringify(tokens.map((t) => t.text))}`);
    assert.ok(token.scopes.includes(scope), `${JSON.stringify(text)} has ${token.scopes.join(" ")}`);
    assert.ok(closed);
  });
}

// Names that contain a keyword, number or constant are plain symbols.
for (const [source, text] of [
  ["(print untrue x1 a-1 nil?)", "untrue"],
  ["(print untrue x1 a-1 nil?)", "x1"],
  ["(print untrue x1 a-1 nil?)", "a-1"],
  ["(print untrue x1 a-1 nil?)", "nil?"],
]) {
  test(`${source} :: ${text} is a plain symbol`, () => {
    const token = tokenize(source).tokens.find((t) => t.text.includes(text));
    assert.ok(token);
    assert.deepEqual(token.scopes.slice(-1), ["meta.list.taro"]);
  });
}

// Every special form the compiler reserves is highlighted at the head of a list.
const special = readFileSync(join(root, "src/taro.luau"), "utf8").match(/for name in \("([^"]+)"\):gmatch/)[1];
for (const name of special.split(/\s+/)) {
  test(`special form ${name}`, () => {
    const token = tokenize(`(${name} x)`).tokens[1];
    assert.equal(token.text, name);
    assert.ok(token.scopes.some((s) => /^(keyword|storage)\./.test(s)), `${name} has ${token.scopes.join(" ")}`);
  });
}

// Every example program, and every Taro block in the docs, tokenizes with no invalid
// token and every bracket and string closed.
function files(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    return statSync(path).isDirectory() ? files(path) : [path];
  });
}
const sources = [...files(join(root, "examples")), ...files(join(root, "bench/taro"))]
  .filter((path) => path.endsWith(".taro"))
  .map((path) => [path.slice(root.length + 1), readFileSync(path, "utf8")]);
for (const doc of ["README.md", "docs/reference.md", "docs/fennel.md"]) {
  const text = readFileSync(join(root, doc), "utf8");
  let n = 0;
  for (const [, code] of text.matchAll(/```(?:taro|clojure)\n([\s\S]*?)```/g)) {
    sources.push([`${doc} block ${++n}`, code]);
  }
}
for (const [name, source] of sources) {
  test(name, () => {
    const { tokens, closed } = tokenize(source);
    const invalid = tokens.filter((t) => t.scopes.some((s) => s.startsWith("invalid")));
    assert.deepEqual(invalid, []);
    assert.ok(closed, "an unclosed bracket or string");
  });
}
