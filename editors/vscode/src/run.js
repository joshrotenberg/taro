// Runs `taro fmt -` on a document's text. Kept apart from the VS Code API so it can be
// tested with plain Node.
const { spawn } = require("node:child_process");

/**
 * Formats `text` with `command` followed by `fmt -`.
 * @param {string[]} command The executable and any arguments before `fmt`, such as
 *   ["taro"] or ["lune", "run", "/path/to/taro/cli.luau"].
 * @param {string} text The document's text.
 * @param {{cwd?: string, timeout?: number}} [options]
 * @returns {Promise<string>} The formatted text. Rejects with the formatter's error
 *   message, such as a syntax error at its line and column.
 */
function runFormatter(command, text, options = {}) {
  return new Promise((resolve, reject) => {
    if (!Array.isArray(command) || command.length === 0) {
      reject(new Error("taro.command must be a non-empty array, such as [\"taro\"]"));
      return;
    }
    const [executable, ...args] = command;
    const child = spawn(executable, [...args, "fmt", "-"], {
      cwd: options.cwd,
      timeout: options.timeout ?? 10000,
      windowsHide: true,
    });
    const stdout = [];
    const stderr = [];
    child.stdout.on("data", (chunk) => stdout.push(chunk));
    child.stderr.on("data", (chunk) => stderr.push(chunk));
    child.on("error", (error) => {
      reject(new Error(
        error.code === "ENOENT"
          ? `cannot run ${executable}: set taro.command to the Taro command line`
          : `cannot run ${executable}: ${error.message}`,
      ));
    });
    child.on("close", (code, signal) => {
      if (code === 0) {
        resolve(Buffer.concat(stdout).toString("utf8"));
      } else {
        const message = Buffer.concat(stderr).toString("utf8").trim();
        reject(new Error(message || `${executable} exited with ${signal ?? `code ${code}`}`));
      }
    });
    child.stdin.on("error", () => {}); // reported through close or error
    child.stdin.end(text, "utf8");
  });
}

module.exports = { runFormatter };
