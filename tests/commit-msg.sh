#!/usr/bin/env sh
# Checks .githooks/commit-msg on sample subjects, and that its types and scopes match
# the pr-title workflow's.
set -eu
cd "$(dirname "$0")/.."
hook=.githooks/commit-msg
message=$(mktemp)
trap 'rm -f "$message"' EXIT
failures=0

check() {
	expected=$1
	shift
	printf '%s\n' "$@" > "$message"
	if sh "$hook" "$message" 2>/dev/null; then actual=accept; else actual=reject; fi
	if [ "$actual" != "$expected" ]; then
		echo "commit-msg: expected $expected for: $1" >&2
		failures=$((failures + 1))
	fi
}

check accept "feat: add pick-values"
check accept "fix(compiler): keep values in tail position"
check accept "feat(macros)!: drop the old import syntax"
check accept "refactor!: rename the CLI flags"
check accept "docs(docs): fix a link"
check accept "# a comment line first" "chore: bump Lune"
check accept "Merge branch 'main' into feature"
check accept 'Revert "feat: add pick-values"'
check accept "fixup! feat: add pick-values"
check reject "Add pick-values"
check reject "feature: add pick-values"
check reject "feat(parser): unknown scope"
check reject "feat:missing space"
check reject "feat:  two spaces"
check reject "Feat: capitalized type"
check reject "feat():empty scope"
check reject ""

# The lists in the hook and in the workflow must agree.
words() { sed -n "s/^$1=\"\(.*\)\"$/\1/p" "$hook" | tr ' ' '\n' | sort; }
block() { awk -v key="$1:" '$1 == key && $2 == "|" {on = 1; next} on && /^ +[a-z]+$/ {print $1; next} on {exit}' .github/workflows/pr-title.yml | sort; }
for list in types scopes; do
	upper=$(echo "$list" | tr '[:lower:]' '[:upper:]')
	if [ "$(words "$upper")" != "$(block "$list")" ]; then
		echo "commit-msg: $list differ between $hook and .github/workflows/pr-title.yml" >&2
		failures=$((failures + 1))
	fi
done

if [ "$failures" -gt 0 ]; then
	exit 1
fi
echo "Commit message checks passed"
