#!/usr/bin/env bash

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-batch-load-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

zig build
cat >"$work/manifest.txt" <<EOF
$root/tests/fixtures/pdb/1crn.cif.gz
$root/tests/fixtures/pdb/1ubq.cif.gz
$root/tests/fixtures/pdb/1crn.cif.gz
EOF

set +e
./zig-out/bin/zmine load --manifest "$work/manifest.txt" --jobs 2 \
    >"$work/output.ndjson" 2>"$work/error"
status=$?
set -e
[[ $status -eq 5 ]]
[[ $(psql -X -Atqc 'select count(*) from zmine_block') == 2 ]]
grep -q '"type":"load_block_result".*"block":"1CRN".*"status":"loaded"' "$work/output.ndjson"
grep -q '"type":"load_block_result".*"block":"1CRN".*"status":"failed"' "$work/output.ndjson"
grep -q '"type":"load_result".*"ordinal":2.*"blocks_loaded":0,"blocks_failed":1' "$work/output.ndjson"
tail -n 1 "$work/output.ndjson" | grep -q '"type":"batch_summary".*"succeeded":2.*"database_failed":1.*"blocks_processed":2'
grep -q 'batch\[2\].*database' "$work/error"

./zig-out/bin/zmine load --manifest "$work/manifest.txt" --jobs 2 \
    --profile core-summary-v0 --on-conflict replace \
    >"$work/replace.ndjson" 2>"$work/replace.error"
[[ ! -s "$work/replace.error" ]]
[[ $(psql -X -Atqc 'select count(*) from zmine_block') == 2 ]]
[[ $(grep -c '"type":"load_block_result".*"status":"loaded".*"profile":"core-summary-v0".*"on_conflict":"replace"' "$work/replace.ndjson") == 3 ]]
tail -n 1 "$work/replace.ndjson" | grep -q '"type":"batch_summary".*"profile":"core-summary-v0".*"on_conflict":"replace".*"succeeded":3.*"database_failed":0.*"blocks_processed":3'
