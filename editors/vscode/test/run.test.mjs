// Runs the formatter the extension calls, through the repository's own CLI.
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
const { runFormatter } = require("../src/run.js");
const root = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const command = ["lune", "run", join(root, "cli.luau")];
const skip = spawnSync("lune", ["--version"]).error ? "lune is not installed" : false;

test("formats text through fmt -", { skip }, async () => {
  assert.equal(await runFormatter(command, "(fn f [x]\nx\n)", { cwd: root }), "(fn f [x]\n  x)\n");
});

test("keeps formatted text as it is", { skip }, async () => {
  assert.equal(await runFormatter(command, "(print 1)\n", { cwd: root }), "(print 1)\n");
});

test("rejects with the reader's error", { skip }, async () => {
  await assert.rejects(runFormatter(command, "(fn f [x]", { cwd: root }), {
    message: "stdin:1:1: unclosed list, expected )",
  });
});

test("names the setting when the command is missing", async () => {
  await assert.rejects(runFormatter(["taro-command-that-does-not-exist"], "(x)"), {
    message: "cannot run taro-command-that-does-not-exist: set taro.command to the Taro command line",
  });
});

test("rejects an empty command", async () => {
  await assert.rejects(runFormatter([], "(x)"), /non-empty array/);
});
