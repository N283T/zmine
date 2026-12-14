#!/usr/bin/env bash
# End-to-end test of `zmine mcp`: load the fixtures into a schema of their
# own, start the MCP server as a role that may only read, and call every tool
# over stdio.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-mcp-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
work=$(cd "$work" && pwd -L)

zig build
zmine=$root/zig-out/bin/zmine
schema=zmine_mcp_test
chem=zmine_mcp_chem
reader=zmine_mcp_reader
q() { psql -X -Atqc "$1"; }

ls tests/fixtures/pdb/*.cif.gz >"$work/manifest.txt"
sed -i.bak "s|^|$root/|" "$work/manifest.txt"
"$zmine" load --manifest "$work/manifest.txt" --schema "$schema" >/dev/null
for name in components prdcc prd family chem_comp_model; do
    printf '%s\n' "$root/tests/fixtures/chem/$name.cif"
done >"$work/chem.txt"
"$zmine" load --manifest "$work/chem.txt" --profile chem-v1 --schema "$chem" >/dev/null

q "drop role if exists $reader"
q "create role $reader login"
for name in "$schema" "$chem"; do
    q "grant usage on schema $name to $reader"
    q "grant select on all tables in schema $name to $reader"
done

call() { # id tool arguments-json
    printf '{"jsonrpc":"2.0","id":%s,"method":"tools/call","params":{"name":"%s","arguments":%s}}\n' "$1" "$2" "$3"
}
{
    echo '{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}'
    echo '{"jsonrpc":"2.0","method":"notifications/initialized"}'
    echo '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'
    call 2 zmine_info '{}'
    call 3 search_entries '{"text":"crambin"}'
    call 4 search_entries '{"query":{"type":"terminal","attribute":"exptl.method","operator":"exact_match","value":"SOLUTION NMR"},"sort":"id","facets":true}'
    call 5 get_entry '{"pdbid":"1CRN"}'
    call 6 get_entry_category '{"pdbid":"4hhb","category":"entity","limit":2}'
    call 7 describe_category '{"category":"exptl"}'
    call 8 list_attributes '{"match":"crystal grow ph"}'
    call 9 search_compounds '{"mode":"text","query":"alanine"}'
    call 10 get_compound '{"id":"ala"}'
    call 11 sql_catalog '{"schema":"'"$schema"'"}'
    call 12 run_sql '{"sql":"select pdbid from entity order by pdbid, id","max_rows":3}'
    call 13 run_sql '{"sql":"delete from entity"}'
    call 14 run_sql '{"sql":"select set_config('"'"'default_transaction_read_only'"'"', '"'"'off'"'"', false)"}'
    call 15 run_sql '{"sql":"insert into entity (pdbid) values ('"'"'x'"'"')"}'
    call 16 get_entry '{"pdbid":"9zzz"}'
    call 17 get_entry '{"pdbid":"../x"}'
    call 18 run_sql '{"sql":"select 1","max_rows":5000}'
    call 19 run_sql '{"sql":"select repeat('"'"'x'"'"', 100) from generate_series(1, 1000)","max_rows":1000}'
    echo '{"jsonrpc":"2.0","id":20,"method":"nope"}'
} >"$work/requests.jsonl"

PGUSER=$reader "$zmine" mcp --schema "$schema" --chem-schema "$chem" --max-rows 1000 --max-output-bytes 30000 \
    <"$work/requests.jsonl" >"$work/out.jsonl" 2>"$work/stderr.txt"

line() { grep -E "^\{\"jsonrpc\":\"2.0\",\"id\":$1," "$work/out.jsonl"; }
has() { line "$1" | grep -qF -- "$2" || { echo "missing in answer $1: $2" >&2; line "$1" >&2; fail; }; }
ok() { has "$1" '"isError":false'; }
err() { has "$1" '"isError":true'; }

# One answer per request, notifications left out.
[[ $(wc -l <"$work/out.jsonl") -eq 21 ]] || fail
has 0 '"protocolVersion":"2025-06-18"'
has 0 '"serverInfo":{"name":"zmine"'
has 1 '"name":"run_sql"'
ok 2; has 2 "\\\"schema\\\":\\\"$schema\\\""
ok 3; has 3 '\"pdbid\":\"1crn\"'
ok 4; has 4 '\"total\":1'; has 4 '\"pdbid\":\"1d3z\"'; has 4 '\"facets\":'
ok 5; has 5 'CRAMBIN'
ok 6; has 6 '\"total\":'; has 6 '\"rows\":['
ok 7; has 7 '\"category\":\"exptl\"'
ok 8; has 8 'exptl_crystal_grow.ph'
ok 9; has 9 '\"compound_id\":\"ALA\"'
ok 10; has 10 '\"name\":\"ALANINE\"'
ok 11; has 11 '\"name\":\"entity\"'
ok 12; has 12 '\"row_count\":3'; has 12 '\"truncated\":true'
# Nothing writes: the transaction is read only, and the role may not write
# even after a statement turns read-only off (the transaction is rolled back).
err 13; has 13 'read-only transaction'
ok 14
err 15; has 15 'read-only transaction'
[[ $(q "select count(*) from $schema.entity where pdbid = 'x'") == 0 ]] || fail
err 16; has 16 'not_found'
err 17; has 17 'pdbid must be letters, digits, and underscores'
err 18; has 18 'max_rows is not an integer in its range'
# Over --max-output-bytes: the rows are cut to fit.
ok 19; has 19 '\"truncated\":true'; has 19 '\"rows_shown\":'
has 20 '"code":-32601'

# The reader role gives no warning; a role that may write does.
if grep -q . "$work/stderr.txt"; then cat "$work/stderr.txt" >&2; fail; fi
echo '{"jsonrpc":"2.0","id":1,"method":"ping"}' | "$zmine" mcp --schema "$schema" >"$work/ping.jsonl" 2>"$work/stderr.txt"
grep -qF '"result":{}' "$work/ping.jsonl" || fail
grep -qF 'warning: the database role may write' "$work/stderr.txt" || fail

# A schema that is not a zmine schema is refused before any message is read.
q "create schema if not exists zmine_mcp_empty"
if "$zmine" mcp --schema zmine_mcp_empty </dev/null >/dev/null 2>"$work/refused.txt"; then fail; else status=$?; fi
[[ $status == 5 ]] || fail
grep -qF 'error: zmine_mcp_empty is not a zmine schema' "$work/refused.txt" || fail
if "$zmine" mcp --max-output-bytes 10 >/dev/null 2>&1; then fail; else status=$?; fi
[[ $status == 2 ]] || fail

echo "mcp test passed"
