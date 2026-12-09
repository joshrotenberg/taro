#!/usr/bin/env sh
# Run every check that CI runs.
set -eu
cd "$(dirname "$0")/.."
luau-analyze src/taro.luau src/reader.luau src/types.luau
luau tests/unit.luau
python3 tests/codegen.py
