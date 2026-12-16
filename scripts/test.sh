#!/usr/bin/env sh
# Run every check that CI runs. With TARO_BIN set to a taro executable, such as the one built
# from runner/, the checks that run the CLI use it in place of `lune run cli.luau`.
set -eu
cd "$(dirname "$0")/.."
taro() {
	if [ -n "${TARO_BIN:-}" ]; then
		"$TARO_BIN" "$@"
	else
		lune run cli.luau "$@"
	fi
}
luau-analyze src/*.luau
luau tests/unit.luau
"${PYTHON:-python3}" tests/codegen.py
taro check tests/lib tasks.taro
taro test tests/lib
lune run tests/docs.luau
lune run tests/format.luau
sh tests/commit-msg.sh
if command -v npm >/dev/null 2>&1; then
	(cd editors/vscode && npm ci --silent && npm test --silent)
else
	echo "Skipping the editors/vscode grammar tests: npm is not installed"
fi
