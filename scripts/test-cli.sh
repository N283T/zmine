#!/usr/bin/env bash

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/zmine-cli-test.XXXXXX")
trap 'rm -rf "$tmp_root"' EXIT HUP INT TERM

zig build

zmine=./zig-out/bin/zmine
fixture=tests/fixtures/pdb/1crn.cif.gz

# Redirect to a regular file to exercise streaming stdout semantics rather
# than the terminal/pipe fallback used interactively.
"$zmine" inspect "$fixture" >"$tmp_root/inspect.json"
[[ $(head -c 1 "$tmp_root/inspect.json") == "{" ]]
[[ $(tail -c 2 "$tmp_root/inspect.json") == "}" ]]
grep -q '"schema_version":1' "$tmp_root/inspect.json"

# Magic-byte detection must not depend on the suffix.
cp "$fixture" "$tmp_root/entry.bin"
"$zmine" inspect "$tmp_root/entry.bin" >/dev/null

expect_exit() {
    local expected=$1
    shift
    set +e
    "$@" >"$tmp_root/stdout" 2>"$tmp_root/stderr"
    local actual=$?
    set -e
    if [[ $actual != "$expected" ]]; then
        echo "expected exit $expected, got $actual: $*" >&2
        cat "$tmp_root/stderr" >&2
        return 1
    fi
}

size=$(wc -c <"$fixture")
dd if="$fixture" of="$tmp_root/truncated.gz" bs=1 count=$((size - 8)) status=none
cat "$fixture" >"$tmp_root/trailing.gz"
printf garbage >>"$tmp_root/trailing.gz"
cat "$fixture" "$fixture" >"$tmp_root/concatenated.gz"

expect_exit 3 "$zmine" inspect "$tmp_root/truncated.gz"
expect_exit 3 "$zmine" inspect "$tmp_root/trailing.gz"
expect_exit 3 "$zmine" inspect "$tmp_root/concatenated.gz"
expect_exit 4 "$zmine" inspect tests/fixtures/synthetic/invalid/incomplete_loop_row.cif
