#!/usr/bin/env sh
# Run every check that CI runs.
set -eu
cd "$(dirname "$0")/.."
luau-analyze src/*.luau
luau tests/unit.luau
"${PYTHON:-python3}" tests/codegen.py
lune run cli.luau check tests/lib
lune run cli.luau check tasks.taro
lune run cli.luau test tests/lib
lune run tests/docs.luau
lune run tests/format.luau
sh tests/commit-msg.sh
if command -v npm >/dev/null 2>&1; then
	(cd editors/vscode && npm ci --silent && npm test --silent)
else
	echo "Skipping the editors/vscode grammar tests: npm is not installed"
fi
