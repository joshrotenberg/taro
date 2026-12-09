// Formats .taro documents through `taro fmt -`.
const path = require("node:path");
const vscode = require("vscode");
const { runFormatter } = require("./run");

function activate(context) {
  const output = vscode.window.createOutputChannel("Taro");
  context.subscriptions.push(output);
  context.subscriptions.push(
    vscode.languages.registerDocumentFormattingEditProvider("taro", {
      async provideDocumentFormattingEdits(document) {
        const command = vscode.workspace.getConfiguration("taro", document).get("command", ["taro"]);
        const folder = vscode.workspace.getWorkspaceFolder(document.uri);
        let cwd;
        if (folder) {
          cwd = folder.uri.fsPath;
        } else if (document.uri.scheme === "file") {
          cwd = path.dirname(document.uri.fsPath);
        }
        const text = document.getText();
        try {
          const formatted = await runFormatter(command, text, { cwd });
          if (formatted === text) {
            return [];
          }
          const whole = new vscode.Range(document.positionAt(0), document.positionAt(text.length));
          return [vscode.TextEdit.replace(whole, formatted)];
        } catch (error) {
          output.appendLine(error.message);
          vscode.window.showErrorMessage(`Taro: ${error.message}`);
          return [];
        }
      },
    }),
  );
}

function deactivate() {}

module.exports = { activate, deactivate };
