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

"$zmine" profile show >"$tmp_root/profile.json"
grep -q '"type":"resolved_profile","name":"core-summary-v0"' "$tmp_root/profile.json"

# Profile resolution must happen before trying to open an input or database.
expect_profile_input="$tmp_root/does-not-exist.cif"
set +e
"$zmine" inspect "$expect_profile_input" --profile does-not-exist \
    >"$tmp_root/unknown-profile.out" 2>"$tmp_root/unknown-profile.err"
unknown_profile_exit=$?
set -e
[[ $unknown_profile_exit -eq 2 ]]
grep -q "unknown profile 'does-not-exist'" "$tmp_root/unknown-profile.err"
! grep -q 'input:' "$tmp_root/unknown-profile.err"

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

cat >"$tmp_root/mixed.txt" <<EOF
# manifest order must control output and diagnostics
$root/tests/fixtures/synthetic/valid/scalars.cif
$root/tests/fixtures/synthetic/invalid/incomplete_loop_row.cif
EOF
set +e
"$zmine" inspect --jobs 2 --manifest "$tmp_root/mixed.txt" \
    >"$tmp_root/batch.ndjson" 2>"$tmp_root/batch.err"
batch_exit=$?
set -e
[[ $batch_exit -eq 4 ]]
sed -n '1p' "$tmp_root/batch.ndjson" | grep -q '"type":"inspect_result","ordinal":0'
sed -n '2p' "$tmp_root/batch.ndjson" | grep -q '"type":"batch_summary"'
sed -n '2p' "$tmp_root/batch.ndjson" | grep -q '"succeeded":1.*"data_failed":1'
grep -q 'batch\[1\]' "$tmp_root/batch.err"

: >"$tmp_root/empty.txt"
expect_exit 3 "$zmine" inspect --manifest "$tmp_root/empty.txt"
