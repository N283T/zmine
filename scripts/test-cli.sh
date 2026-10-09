#!/usr/bin/env bash

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh

tmp_root=$(mktemp -d "${TMPDIR:-/tmp}/zmine-cli-test.XXXXXX")
cancel_pid=
cleanup() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n $cancel_pid ]] && kill -0 "$cancel_pid" 2>/dev/null; then
        kill -TERM "$cancel_pid" 2>/dev/null
        wait "$cancel_pid" 2>/dev/null
    fi
    rm -rf "$tmp_root"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

zig build

zmine=./zig-out/bin/zmine
fixture=tests/fixtures/pdb/1crn.cif.gz

# Redirect to a regular file to exercise streaming stdout semantics rather
# than the terminal/pipe fallback used interactively.
"$zmine" inspect "$fixture" >"$tmp_root/inspect.json"
[[ $(head -c 1 "$tmp_root/inspect.json") == "{" ]] || fail
[[ $(tail -c 2 "$tmp_root/inspect.json") == "}" ]] || fail
grep -q '^{"schema_version":6,"source":"tests/fixtures/pdb/1crn.cif.gz","blocks":\[{"name":"1CRN","atom_site_summary":{' "$tmp_root/inspect.json"
# 1CRN reports one sheet-order row as scalar items.
grep -q '"struct_sheet_order":{"state":"reported","row_count":1,"parallel_row_count":0,"antiparallel_row_count":1,"unknown_sense_row_count":0}' "$tmp_root/inspect.json"

"$zmine" inspect tests/fixtures/synthetic/valid/atom_identity_summary.cif \
    >"$tmp_root/identity.json"
grep -q '"has_pdb_ins_code":true,"pdb_ins_code_row_count":4' "$tmp_root/identity.json"
grep -q '"group_pdb":{"atom_row_count":2,"hetatm_row_count":2,"unknown_row_count":2}' "$tmp_root/identity.json"
grep -q '"element":{"hydrogen_row_count":1,"deuterium_row_count":1,"heavy_atom_row_count":2,"unknown_type_symbol_row_count":2}' "$tmp_root/identity.json"
grep -q '"label_asym_id_count":{"state":"present","value":3},"auth_asym_id_count":{"state":"present","value":2}' "$tmp_root/identity.json"

"$zmine" profile show >"$tmp_root/profile.json"
grep -q '"type":"resolved_profile","name":"core-summary-v5"' "$tmp_root/profile.json"

"$zmine" inspect tests/fixtures/synthetic/valid/metadata_annotations.cif \
    >"$tmp_root/metadata.json"
grep -q '"struct_conn":{"state":"reported","row_count":4' "$tmp_root/metadata.json"
grep -q '"conn_type":"metal_coordination","label_asym_id_a":"A","label_asym_id_b":"L"' "$tmp_root/metadata.json"
grep -q '"unobserved_atoms":{"state":"reported","row_count":3' "$tmp_root/metadata.json"
grep -q '"struct_sheet_order":{"state":"not_reported","row_count":null,"parallel_row_count":0,"antiparallel_row_count":0,"unknown_sense_row_count":0}' "$tmp_root/metadata.json"

"$zmine" inspect tests/fixtures/synthetic/valid/sheet_order_sense.cif \
    >"$tmp_root/sense.json"
grep -q '"struct_sheet_order":{"state":"reported","row_count":6,"parallel_row_count":1,"antiparallel_row_count":2,"unknown_sense_row_count":3}' "$tmp_root/sense.json"

# Profile resolution must happen before trying to open an input or database.
expect_profile_input="$tmp_root/does-not-exist.cif"
set +e
"$zmine" inspect "$expect_profile_input" --profile does-not-exist \
    >"$tmp_root/unknown-profile.out" 2>"$tmp_root/unknown-profile.err"
unknown_profile_exit=$?
set -e
[[ $unknown_profile_exit -eq 2 ]] || fail
grep -q "unknown profile 'does-not-exist'" "$tmp_root/unknown-profile.err"
! grep -q 'input:' "$tmp_root/unknown-profile.err" || fail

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
# A block name repeated with different letter case is one block opened twice.
expect_exit 4 "$zmine" inspect tests/fixtures/synthetic/invalid/duplicate_data_block_name.cif
grep -q 'duplicate_data_block_name' "$tmp_root/stderr"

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
[[ $batch_exit -eq 4 ]] || fail
sed -n '1p' "$tmp_root/batch.ndjson" | grep -q '"type":"inspect_result","ordinal":0'
sed -n '2p' "$tmp_root/batch.ndjson" | grep -q '"type":"batch_summary"'
sed -n '2p' "$tmp_root/batch.ndjson" | grep -q '"succeeded":1.*"data_failed":1'
grep -q 'batch\[1\]' "$tmp_root/batch.err"

set +e
"$zmine" inspect --progress --jobs 2 --manifest "$tmp_root/mixed.txt" \
    >"$tmp_root/progress.ndjson" 2>"$tmp_root/progress.err"
progress_exit=$?
set -e
[[ $progress_exit -eq 4 ]] || fail
[[ $(grep -c '"type":"progress"' "$tmp_root/progress.ndjson") == 2 ]] || fail
grep -q '"type":"progress".*"completed":1,"total":2,"succeeded":1' "$tmp_root/progress.ndjson"
grep -q '"type":"progress".*"completed":2,"total":2,"succeeded":1.*"data_failed":1' "$tmp_root/progress.ndjson"
tail -n 1 "$tmp_root/progress.ndjson" | grep -q '"type":"batch_summary".*"completed":2.*"cancelled":false'

# Once a manifest input reaches its terminal progress row, SIGINT must stop at
# a later safe input boundary and still leave one final machine-readable
# summary. Repeating a real gzip fixture keeps the child alive without sleeps
# or production-only test hooks.
awk -v path="$root/tests/fixtures/pdb/5pti.cif.gz" \
    'BEGIN { for (i = 0; i < 2000; i++) print path }' >"$tmp_root/cancel.txt"
: >"$tmp_root/cancel.ndjson"
"$zmine" inspect --manifest "$tmp_root/cancel.txt" --jobs 1 --progress \
    >"$tmp_root/cancel.ndjson" 2>"$tmp_root/cancel.err" &
cancel_pid=$!
progress_seen=false
for _ in $(seq 1 500); do
    if grep -q '"type":"progress"' "$tmp_root/cancel.ndjson"; then
        progress_seen=true
        break
    fi
    sleep 0.01
done
[[ $progress_seen == true ]] || fail
kill -INT "$cancel_pid"
set +e
wait "$cancel_pid"
cancel_exit=$?
cancel_pid=
set -e
[[ $cancel_exit -eq 130 ]] || fail
[[ ! -s "$tmp_root/cancel.err" ]] || fail
cancel_summary=$(tail -n 1 "$tmp_root/cancel.ndjson")
grep -q '"type":"batch_summary".*"cancelled":true,"cancel_signal":"SIGINT"' <<<"$cancel_summary"
cancel_completed=$(sed -E 's/.*"completed":([0-9]+).*/\1/' <<<"$cancel_summary")
[[ $cancel_completed -gt 0 && $cancel_completed -lt 2000 ]] || fail
[[ $(grep -c '"type":"progress"' "$tmp_root/cancel.ndjson") == "$cancel_completed" ]] || fail

: >"$tmp_root/empty.txt"
expect_exit 3 "$zmine" inspect --manifest "$tmp_root/empty.txt"

# A survey totals every category of a manifest and keeps going past an input
# it cannot read.
printf '%s\n' "$root/$fixture" "$root/tests/fixtures/pdb/4hhb.cif.gz" >"$tmp_root/survey.txt"
"$zmine" survey --manifest "$tmp_root/survey.txt" --jobs 2 >"$tmp_root/survey.json"
[[ $(wc -l <"$tmp_root/survey.json") -eq 1 ]] || fail
grep -q '^{"schema_version":3,"type":"category_survey","dictionary_version":"' "$tmp_root/survey.json"
grep -q '"inputs":{"total":2,"completed":2,"succeeded":2,"input_failed":0,"data_failed":0,"internal_failed":0,"cancelled":false},"blocks":2,' "$tmp_root/survey.json"
grep -q '{"name":"entity_poly_seq","key":\["entity_id","num","mon_id"\],"key_violations":{"absent_rows":0,"absent_blocks":0,"null_rows":0,"null_blocks":0,"duplicate_rows":0,"duplicate_blocks":0,"source":null},"key_max_bytes":[0-9]*,"key_max_bytes_source":"[^"]*","blocks":2,"rows":333,"max_rows":287,' "$tmp_root/survey.json"
grep -q '"unknown_items":\[\]}$' "$tmp_root/survey.json"
[[ $(grep -c '"name":"atom_site"' "$tmp_root/survey.json") -eq 0 ]] || fail

printf '%s\n' "$root/$fixture" "$tmp_root/missing.cif" >"$tmp_root/survey-missing.txt"
expect_exit 3 "$zmine" survey --manifest "$tmp_root/survey-missing.txt"
grep -q '"inputs":{"total":2,"completed":2,"succeeded":1,"input_failed":1,' "$tmp_root/stdout"
grep -q 'error: batch\[1\]: .*missing.cif: open failed' "$tmp_root/stderr"

expect_exit 2 "$zmine" survey "$fixture"
grep -q 'survey requires --manifest FILE' "$tmp_root/stderr"

# A selection file is resolved into the printed profile before any work.
printf '# two categories only\n-*\n+entity_poly\n+Entity\n' >"$tmp_root/categories.txt"
"$zmine" profile show --categories "$tmp_root/categories.txt" >"$tmp_root/profile-categories.json"
grep -q '"categories":\["entity","entity_poly"\],' "$tmp_root/profile-categories.json"
# Without a file the profile lists the default set, which leaves out the
# per-residue listings.
[[ $(grep -o '"categories":\[[^]]*\]' "$tmp_root/profile.json" | tr ',' '\n' | wc -l) -eq 224 ]] || fail
grep -q '"categories":\["atom_sites",.*"entity",.*"struct_conn",' "$tmp_root/profile.json"
[[ $(grep -c '"pdbx_poly_seq_scheme"' "$tmp_root/profile.json") -eq 0 ]] || fail
printf '+pdbx_poly_seq_scheme\n' >"$tmp_root/categories-more.txt"
"$zmine" profile show --categories "$tmp_root/categories-more.txt" >"$tmp_root/profile-more.json"
[[ $(grep -o '"categories":\[[^]]*\]' "$tmp_root/profile-more.json" | tr ',' '\n' | wc -l) -eq 225 ]] || fail
printf '+*\n-atom_site_anisotrop\n' >"$tmp_root/categories-all.txt"
"$zmine" profile show --categories "$tmp_root/categories-all.txt" >"$tmp_root/profile-all.json"
[[ $(grep -o '"categories":\[[^]]*\]' "$tmp_root/profile-all.json" | tr ',' '\n' | wc -l) -eq 602 ]] || fail

printf '+entity\n+no_such_category\n' >"$tmp_root/categories-bad.txt"
expect_exit 2 "$zmine" profile show --categories "$tmp_root/categories-bad.txt"
grep -q 'categories-bad.txt:2: the category is not in the mmCIF dictionary: +no_such_category' "$tmp_root/stderr"
printf '+atom_site\n' >"$tmp_root/categories-atoms.txt"
expect_exit 2 "$zmine" load "$fixture" --categories "$tmp_root/categories-atoms.txt"
grep -q 'categories-atoms.txt:1: the category is summarized and cannot be loaded as rows: +atom_site' "$tmp_root/stderr"
expect_exit 3 "$zmine" load "$fixture" --categories "$tmp_root/no-such-file.txt"
grep -q 'no-such-file.txt: read failed' "$tmp_root/stderr"
expect_exit 2 "$zmine" inspect "$fixture" --categories "$tmp_root/categories.txt"
grep -q -- '--categories is only valid with load and profile show' "$tmp_root/stderr"
