#!/usr/bin/env bash

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-batch-load-test.XXXXXX") || exit 1
cancel_pid=
cleanup() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ -n $cancel_pid ]] && kill -0 "$cancel_pid" 2>/dev/null; then
        kill -TERM "$cancel_pid" 2>/dev/null
        wait "$cancel_pid" 2>/dev/null
    fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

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
[[ $status -eq 5 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_block') == 2 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run') == 2 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run_block') == 2 ]] || fail
[[ $(psql -X -Atqc "select string_agg(input_ordinal::text, ',' order by input_ordinal) from zmine_import_run") == '0,1' ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_import_run where manifest_source = '$work/manifest.txt'") == 2 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_block b join zmine_import_run_block rb on rb.run_id = b.current_run_id and rb.block_name = b.block_name') == 2 ]] || fail
# The entry key is the block name in lower case; the name is kept as written.
[[ $(psql -X -Atqc "select string_agg(pdbid || '=' || block_name, ',' order by pdbid) from zmine_block") == '1crn=1CRN,1ubq=1UBQ' ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_composition_summary where pdbid in ('1crn', '1ubq')") == 2 ]] || fail
grep -q '"type":"load_block_result".*"block":"1CRN".*"status":"loaded"' "$work/output.ndjson"
grep -q '"type":"load_block_result".*"block":"1CRN".*"status":"failed","run_id":null' "$work/output.ndjson"
grep -q '"type":"load_result".*"ordinal":2.*"run_id":null.*"blocks_loaded":0,"blocks_failed":1' "$work/output.ndjson"
tail -n 1 "$work/output.ndjson" | grep -q '"type":"batch_summary".*"succeeded":2.*"database_failed":1.*"blocks_processed":2'
grep -q 'batch\[2\].*database' "$work/error"

cat >"$work/atomic-failure.cif" <<'EOF'
data_atomic_new
_entry.id NEW
data_1CRN
_entry.id DUPLICATE
EOF
printf '%s\n' "$work/atomic-failure.cif" >"$work/atomic-manifest.txt"
set +e
./zig-out/bin/zmine load --manifest "$work/atomic-manifest.txt" --jobs 1 \
    >"$work/atomic.ndjson" 2>"$work/atomic.error"
atomic_status=$?
set -e
[[ $atomic_status -eq 5 ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_block where pdbid = 'atomic_new'") == 0 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run') == 2 ]] || fail
[[ $(grep -c '"type":"load_block_result".*"status":"failed","run_id":null' "$work/atomic.ndjson") == 2 ]] || fail
grep -q '"type":"load_result".*"run_id":null.*"blocks_loaded":0,"blocks_failed":2' "$work/atomic.ndjson"

./zig-out/bin/zmine load --manifest "$work/manifest.txt" --jobs 2 \
    --profile core-summary-v6 --on-conflict replace \
    >"$work/replace.ndjson" 2>"$work/replace.error"
[[ ! -s "$work/replace.error" ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_block') == 2 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run') == 5 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run_block') == 5 ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_import_run_block where block_name = '1CRN'") == 3 ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_import_run_block where block_name = '1UBQ'") == 2 ]] || fail
[[ $(psql -X -Atqc 'select count(*) from zmine_block b join zmine_import_run_block rb on rb.run_id = b.current_run_id and rb.block_name = b.block_name') == 2 ]] || fail
[[ $(grep -c '"type":"load_block_result".*"status":"loaded".*"profile":"core-summary-v6".*"on_conflict":"replace"' "$work/replace.ndjson") == 3 ]] || fail
tail -n 1 "$work/replace.ndjson" | grep -q '"type":"batch_summary".*"profile":"core-summary-v6".*"on_conflict":"replace".*"succeeded":3.*"database_failed":0.*"blocks_processed":3'

single_fixture=tests/fixtures/pdb/5pti.cif.gz
./zig-out/bin/zmine load "$single_fixture" >"$work/single.json" 2>"$work/single.error"
[[ ! -s "$work/single.error" ]] || fail
single_run=$(psql -X -Atqc "select current_run_id from zmine_block where pdbid = '5pti'")
[[ -n "$single_run" ]] || fail
grep -q "\"run_id\":$single_run" "$work/single.json"
grep -q '"source":"tests/fixtures/pdb/5pti.cif.gz".*"profile":"core-summary-v6".*"on_conflict":"error".*"blocks_loaded":1' "$work/single.json"
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run') == 6 ]] || fail
[[ $(psql -X -Atqc "select source || '|' || on_conflict || '|' || block_count from zmine_import_run where run_id = $single_run") == 'tests/fixtures/pdb/5pti.cif.gz|error|1' ]] || fail
[[ $(psql -X -Atqc "select (manifest_source is null)::text || '|' || (input_ordinal is null)::text || '|' || schema_version from zmine_import_run where run_id = $single_run") == 'true|true|29' ]] || fail
# The run records the file as zmine found it: an absolute path, its size,
# and its modification time to the second at least; zmine_block_source
# shows it per block.
single_size=$(wc -c <"$single_fixture" | tr -d ' ')
# GNU stat first: its -f means the file system, and prints no error for %m.
single_mtime=$(stat -c %Y "$single_fixture" 2>/dev/null || stat -f %m "$single_fixture")
[[ $(psql -X -Atqc "select s.source_path || '|' || s.source_size || '|' || floor(extract(epoch from s.source_modified_at))::bigint || '|' || (loaded_at = r.recorded_at)::text || '|' || extended_pdbid from zmine_block_source s join zmine_import_run r using (run_id) where s.pdbid = '5pti'") == "$root/$single_fixture|$single_size|$single_mtime|true|pdb_00005pti" ]] || fail
[[ $(psql -X -Atqc "select r.tool || '|' || r.tool_version || '|' || p.profile_name || '|' || jsonb_array_length(p.resolved_profile -> 'source_items') from zmine_import_run r join zmine_profile p using (profile_id) where r.run_id = $single_run") == 'zmine|0.1.0|core-summary-v6|36' ]] || fail
# Six runs share one stored profile, identified by the SHA-256 of the JSON
# that `profile show` prints.
if command -v shasum >/dev/null 2>&1; then
    sha256() { shasum -a 256 | cut -d ' ' -f 1; }
else
    sha256() { sha256sum | cut -d ' ' -f 1; }
fi
profile_digest=$(./zig-out/bin/zmine profile show | tr -d '\n' | sha256)
[[ $(psql -X -Atqc 'select count(*) from zmine_profile') == 1 ]] || fail
[[ $(psql -X -Atqc 'select profile_digest from zmine_profile') == "$profile_digest" ]] || fail
[[ $(psql -X -Atqc "select block_name from zmine_import_run_block where run_id = $single_run") == '5PTI' ]] || fail

# Cancellation is observed only between input transactions. Every reported
# completed input must therefore have one committed run and historical mapping,
# including an input that was already inside COPY when SIGINT arrived.
awk -v path="$root/tests/fixtures/pdb/5pti.cif.gz" \
    'BEGIN { for (i = 0; i < 500; i++) print path }' >"$work/cancel-manifest.txt"
before_runs=$(psql -X -Atqc 'select count(*) from zmine_import_run')
before_run_blocks=$(psql -X -Atqc 'select count(*) from zmine_import_run_block')
: >"$work/cancel.ndjson"
./zig-out/bin/zmine load --manifest "$work/cancel-manifest.txt" --jobs 1 \
    --progress --on-conflict replace >"$work/cancel.ndjson" 2>"$work/cancel.error" &
cancel_pid=$!
progress_seen=false
for _ in $(seq 1 500); do
    if grep -q '"type":"progress"' "$work/cancel.ndjson"; then
        progress_seen=true
        break
    fi
    sleep 0.01
done
[[ $progress_seen == true ]] || fail
kill -INT "$cancel_pid"
set +e
wait "$cancel_pid"
cancel_status=$?
cancel_pid=
set -e
[[ $cancel_status -eq 130 ]] || fail
[[ ! -s "$work/cancel.error" ]] || fail
cancel_summary=$(tail -n 1 "$work/cancel.ndjson")
grep -q '"type":"batch_summary".*"cancelled":true,"cancel_signal":"SIGINT"' <<<"$cancel_summary"
cancel_completed=$(sed -E 's/.*"completed":([0-9]+).*/\1/' <<<"$cancel_summary")
[[ $cancel_completed -gt 0 && $cancel_completed -lt 500 ]] || fail
[[ $(grep -c '"type":"progress"' "$work/cancel.ndjson") == "$cancel_completed" ]] || fail
[[ $(($(psql -X -Atqc 'select count(*) from zmine_import_run') - before_runs)) == "$cancel_completed" ]] || fail
[[ $(($(psql -X -Atqc 'select count(*) from zmine_import_run_block') - before_run_blocks)) == "$cancel_completed" ]] || fail
[[ $(psql -X -Atqc "select count(*) from zmine_import_run where manifest_source = '$work/cancel-manifest.txt'") == "$cancel_completed" ]] || fail

# Category tables. The loads above used the default set.
[[ $(psql -X -Atqc "select count(*) from pg_tables where schemaname = 'public' and tablename not like 'zmine\_%'") == 249 ]] || fail
[[ $(psql -X -Atqc "select count(*) from entity where pdbid = '1crn'") == 1 ]] || fail
[[ $(psql -X -Atqc "select count(*) from struct_conn where pdbid = '1crn'") == 3 ]] || fail
[[ $(psql -X -Atqc "select title is not null from struct where pdbid = '1ubq'") == t ]] || fail
[[ $(psql -X -Atqc "select to_regclass('entity_poly_seq') is null and to_regclass('pdbx_poly_seq_scheme') is null") == t ]] || fail

# The selection of a schema is fixed when it is created, so the schema
# loaded above refuses any other selection.
cat >"$work/categories.txt" <<'SELECTION'
# polymer sequence and unit cell only
-*
+entity
+entity_poly_seq
+cell
+struct_conn
SELECTION
runs_before_mismatch=$(psql -X -Atqc 'select count(*) from zmine_import_run')
set +e
./zig-out/bin/zmine load "$root/tests/fixtures/pdb/5pti.cif.gz" --on-conflict replace \
    --categories "$work/categories.txt" >"$work/mismatch.out" 2>"$work/mismatch.error"
mismatch_status=$?
set -e
[[ $mismatch_status -eq 5 ]] || fail
grep -q 'CategorySelectionMismatch' "$work/mismatch.error"
[[ $(psql -X -Atqc 'select count(*) from zmine_import_run') == "$runs_before_mismatch" ]] || fail
[[ $(psql -X -Atqc "select to_regclass('entity_poly_seq') is null") == t ]] || fail

createdb zmine_categories
(
    export PGDATABASE=zmine_categories
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/1crn.cif.gz" \
        --categories "$work/categories.txt" >"$work/category-single.json"
    grep -q '"blocks_loaded":1,"blocks_unchanged":0,"blocks_deleted":0,"warnings":0}' "$work/category-single.json"
    cat >"$work/category-manifest.txt" <<MANIFEST
$root/tests/fixtures/pdb/4hhb.cif.gz
$root/tests/fixtures/pdb/1ubq.cif.gz
$root/tests/fixtures/pdb/1crn.cif.gz
MANIFEST
    ./zig-out/bin/zmine load --manifest "$work/category-manifest.txt" --jobs 2 \
        --categories "$work/categories.txt" --on-conflict replace >"$work/category-batch.ndjson"
    tail -n 1 "$work/category-batch.ndjson" | grep -q '"type":"batch_summary".*"succeeded":3.*"database_failed":0'

    [[ $(psql -X -Atqc "select string_agg(tablename, ',' order by tablename) from pg_tables where schemaname = 'public' and tablename not like 'zmine\_%'") == 'cell,entity,entity_poly_seq,struct_conn' ]] || fail
    [[ $(psql -X -Atqc "select string_agg(pdbid || ':' || n, ',' order by pdbid) from (select pdbid, count(*) as n from entity_poly_seq group by pdbid) counts") == '1crn:46,1ubq:76,4hhb:287' ]] || fail
    [[ $(psql -X -Atqc "select string_agg(pdbid || ':' || n, ',' order by pdbid) from (select pdbid, count(*) as n from entity group by pdbid) counts") == '1crn:1,1ubq:2,4hhb:5' ]] || fail
    [[ $(psql -X -Atqc "select length_a || '|' || angle_beta || '|' || z_pdb from cell where pdbid = '1crn'") == '40.96|90.77|2' ]] || fail
    [[ $(psql -X -Atqc "select pg_typeof(length_a) || '|' || pg_typeof(z_pdb) || '|' || pg_typeof(pdbid) from cell limit 1") == 'double precision|bigint|text' ]] || fail
    [[ $(psql -X -Atqc "select count(*) from cell where length_a_esd is not null") == 0 ]] || fail
    # 1CRN was loaded twice; replacement left one copy of its rows.
    [[ $(psql -X -Atqc "select count(*) from struct_conn where pdbid = '1crn'") == 3 ]] || fail
    [[ $(psql -X -Atqc "select count(distinct p.profile_id) || '|' || min(p.resolved_profile ->> 'categories') from zmine_import_run r join zmine_profile p using (profile_id)") == '1|["cell", "entity", "entity_poly_seq", "struct_conn"]' ]] || fail

    # The same database refuses a load with the default set.
    set +e
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/5pti.cif.gz" \
        >"$work/unselected.out" 2>"$work/unselected.error"
    unselected_status=$?
    set -e
    [[ $unselected_status -eq 5 ]] || fail
    grep -q 'CategorySelectionMismatch' "$work/unselected.error"
) || fail

# A value that does not fit its column type and a data name outside the
# dictionary are stored as warnings of the run and counted in the output.
createdb zmine_warnings
(
    export PGDATABASE=zmine_warnings
    cat >"$work/warnings.cif" <<'CIF'
data_WARN
_entry.id WARN
_cell.length_a wide
_cell.Z_PDB 2
_local_note.text hello
_cell.entry_id WARN
CIF
    ./zig-out/bin/zmine load "$work/warnings.cif" >"$work/warnings.json"
    grep -q '"blocks_loaded":1,"blocks_unchanged":0,"blocks_deleted":0,"warnings":2}' "$work/warnings.json"
    [[ $(psql -X -Atqc "select length_a is null and z_pdb = 2 from cell where pdbid = 'warn'") == t ]] || fail
    [[ $(psql -X -Atqc "select string_agg(code || '|' || pdbid || '|' || data_name || '|' || occurrences || '|' || coalesce(line_number::text, '-'), ';' order by ordinal) from zmine_import_warning") == 'invalid_float|warn|_cell.length_a|1|3;undefined_data_name|warn|_local_note.text|1|-' ]] || fail
    printf '%s\n' "$work/warnings.cif" >"$work/warnings-manifest.txt"
    ./zig-out/bin/zmine load --manifest "$work/warnings-manifest.txt" --on-conflict replace \
        >"$work/warnings.ndjson"
    grep -q '"type":"load_result".*"blocks_loaded":1,"blocks_failed":0,"warnings":2,"blocks_unchanged":0,"blocks_deleted":0}' "$work/warnings.ndjson"
) || fail

# A category key is the table's primary key. An input that repeats one is
# rejected whole, and the server's reason is shown.
(
    export PGDATABASE=zmine_warnings
    cat >"$work/duplicate-key.cif" <<'CIF'
data_DUPKEY
_entry.id DUPKEY
loop_
_entity.id
_entity.type
1 polymer
1 water
CIF
    set +e
    ./zig-out/bin/zmine load "$work/duplicate-key.cif" >"$work/duplicate-key.out" 2>"$work/duplicate-key.error"
    duplicate_status=$?
    set -e
    [[ $duplicate_status -eq 5 ]] || fail
    grep -q 'operation failed (PG): 23505 duplicate key value violates unique constraint "entity_pkey": Key (pdbid, id)=(dupkey, 1) already exists' "$work/duplicate-key.error"
    [[ $(psql -X -Atqc "select count(*) from zmine_block where pdbid = 'dupkey'") == 0 ]] || fail
    [[ $(psql -X -Atqc "select string_agg(attname, ',' order by k.ordinality) from pg_index i cross join lateral unnest(i.indkey) with ordinality as k(attnum, ordinality) join pg_attribute a on a.attrelid = i.indrelid and a.attnum = k.attnum where i.indrelid = 'struct_conn'::regclass and i.indisprimary") == 'pdbid,id' ]] || fail

    # A row that repeats an earlier row exactly is not a break of the key:
    # it is dropped with a warning and the input loads.
    cat >"$work/duplicate-row.cif" <<'CIF'
data_DUPROW
_entry.id DUPROW
loop_
_entity.id
_entity.type
1 polymer
2 water
1 polymer
1 polymer
CIF
    ./zig-out/bin/zmine load "$work/duplicate-row.cif" >"$work/duplicate-row.json"
    grep -q '"warnings":1}' "$work/duplicate-row.json"
    [[ $(psql -X -Atqc "select string_agg(id || ':' || type, ',' order by id) from entity where pdbid = 'duprow'") == '1:polymer,2:water' ]] || fail
    [[ $(psql -X -Atqc "select code || '|' || pdbid || '|' || occurrences || '|' || message from zmine_import_warning where pdbid = 'duprow'") == 'duplicate_rows|duprow|2|2 row(s) of entity repeat an earlier row exactly and were not stored' ]] || fail
) || fail

# The chem profile keeps block names as written, keys every table by
# `block_id`, loads every category by default, and has no summary tables.
# A schema is one layout: the entry profile is refused on it.
(
    createdb zmine_chem
    export PGDATABASE=zmine_chem
    cat >"$work/chem.cif" <<'CIF'
data_00A
_chem_comp.id 00A
_chem_comp.name "test component"
loop_
_chem_comp_atom.comp_id
_chem_comp_atom.atom_id
_chem_comp_atom.type_symbol
00A C1 C
00A O1 O
data_PRDCC_000001
_chem_comp.id PRD_000001
loop_
_pdbx_chem_comp_pcm.pcm_id
_pdbx_chem_comp_pcm.comp_id
1 PRD_000001
CIF
    ./zig-out/bin/zmine load "$work/chem.cif" --profile chem-v1 >"$work/chem.out"
    grep -q '"profile":"chem-v1","on_conflict":"error","blocks_loaded":2,"blocks_unchanged":0,"blocks_deleted":0,"warnings":0,"molecules":null}' "$work/chem.out" || fail
    [[ $(psql -X -Atqc "select layout from zmine_schema_metadata") == chem ]] || fail
    [[ $(psql -X -Atqc "select string_agg(block_id, ',' order by block_id) from zmine_block") == '00A,PRDCC_000001' ]] || fail
    [[ $(psql -X -Atqc "select string_agg(block_id || ':' || id, ',' order by block_id) from chem_comp") == '00A:00A,PRDCC_000001:PRD_000001' ]] || fail
    [[ $(psql -X -Atqc "select count(*) from chem_comp_atom where block_id = '00A'") == 2 ]] || fail
    [[ $(psql -X -Atqc "select count(*) from pdbx_chem_comp_pcm where block_id = 'PRDCC_000001'") == 1 ]] || fail
    [[ $(psql -X -Atqc "select count(*) from pg_class where relname like 'zmine\\_%summary' and relnamespace = 'public'::regnamespace") == 0 ]] || fail
    [[ $(psql -X -Atqc "select count(*) from information_schema.columns where table_schema = 'public' and column_name = 'pdbid'") == 0 ]] || fail

    ./zig-out/bin/zmine load "$work/chem.cif" --profile chem-v1 --on-conflict replace >/dev/null
    [[ $(psql -X -Atqc "select count(*) from chem_comp_atom") == 2 ]] || fail

    set +e
    ./zig-out/bin/zmine load "$work/chem.cif" --categories /dev/null >/dev/null 2>"$work/chem-entry.error"
    entry_status=$?
    set -e
    [[ $entry_status -eq 5 ]] || fail
    grep -q 'LayoutMismatch' "$work/chem-entry.error" || fail
) || fail

# The chem fixtures, cut from the mirror's reference files, load into one
# chem schema. Expected counts are Gemmi's (tests/fixtures/chem/README.md).
(
    createdb zmine_chem_fixtures
    export PGDATABASE=zmine_chem_fixtures
    for name in components prdcc prd family chem_comp_model; do
        printf '%s\n' "$root/tests/fixtures/chem/$name.cif"
    done >"$work/chem-manifest.txt"
    ./zig-out/bin/zmine load --manifest "$work/chem-manifest.txt" --profile chem-v1 >"$work/chem-fixtures.ndjson"
    grep -q '"succeeded":5,.*"blocks_processed":12}' "$work/chem-fixtures.ndjson" || fail
    count() { psql -X -Atqc "$1"; }
    [[ $(count "select count(*) from zmine_block") == 12 ]] || fail
    [[ $(count "select string_agg(id, ',' order by id) from chem_comp") == '0G6,3PX,ALA,EIZ,PRD_000001,PRD_002386,TH5' ]] || fail
    [[ $(count "select count(*) from chem_comp_atom") == 412 ]] || fail
    [[ $(count "select count(*) from chem_comp_bond") == 418 ]] || fail
    [[ $(count "select count(*) from pdbx_chem_comp_audit") == 25 ]] || fail
    [[ $(count "select count(*) from pdbx_chem_comp_audit where date is null") == 4 ]] || fail
    [[ $(count "select count(*) from pdbx_reference_molecule") == 3 ]] || fail
    [[ $(count "select count(*) from pdbx_reference_molecule_list where block_id = 'FAM_000001'") == 6 ]] || fail
    [[ $(count "select count(*) from pdbx_chem_comp_model_atom") == 14 ]] || fail
    [[ $(count "select count(*) from citation") == 14 ]] || fail
    [[ $(count "select sum((xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I', t), false, true, '')))[1]::text::bigint) from unnest(string_to_array((select categories from zmine_schema_metadata), ',')) as t") == 1288 ]] || fail
    [[ $(count "select count(*) from unnest(string_to_array((select categories from zmine_schema_metadata), ',')) as t where (xpath('/row/c/text()', query_to_xml(format('select count(*) as c from %I', t), false, true, '')))[1]::text::bigint > 0") == 33 ]] || fail
    [[ $(count "select string_agg(block_id || ':' || occurrences, ',' order by block_id) from zmine_import_warning where code = 'invalid_date'") == '3PX:1,TH5:3' ]] || fail
) || fail

# Every PRD of the chem fixtures resolves to its component definitions.
(
    export PGDATABASE=zmine_chem_fixtures
    [[ $(psql -X -Atqc "select string_agg(prd_id || ':' || comp_id || ':' || via, ',' order by prd_id, via) from zmine_prd_component") == 'PRD_000001:PRD_000001:prdcc,PRD_000020:0G6:ccd,PRD_002386:EIZ:ccd,PRD_002386:PRD_002386:prdcc' ]] || fail
) || fail

# --schema loads into a named PostgreSQL schema, created if missing, so that
# entries and the reference data share one database.
(
    createdb zmine_two_schemas
    export PGDATABASE=zmine_two_schemas
    ./zig-out/bin/zmine load --manifest "$work/chem-manifest.txt" --profile chem-v1 --schema 'Chem Ref' >/dev/null
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/4hhb.cif.gz" --schema pdb >/dev/null
    [[ $(psql -X -Atqc "select layout from \"Chem Ref\".zmine_schema_metadata") == chem ]] || fail
    [[ $(psql -X -Atqc "select layout from pdb.zmine_schema_metadata") == entry ]] || fail
    [[ $(psql -X -Atqc "select count(*) from pg_tables where schemaname = 'public'") == 0 ]] || fail
    [[ $(psql -X -Atqc "select string_agg(e.id || ':' || c.name, ',' order by e.id) from pdb.chem_comp e join \"Chem Ref\".chem_comp c on c.id = e.id") == 'ALA:ALANINE' ]] || fail
    set +e
    ./zig-out/bin/zmine inspect "$root/tests/fixtures/pdb/4hhb.cif.gz" --schema pdb >/dev/null 2>"$work/schema-inspect.error"
    inspect_status=$?
    set -e
    [[ $inspect_status -eq 2 ]] || fail
    grep -q -- '--schema is only valid with load' "$work/schema-inspect.error" || fail
) || fail

# A chem load writes each component's canonical SMILES, which zchem builds
# from the atoms and bonds. Expected values are those of `zchem ccd
# --lenient` on the fixtures. Without the zchem extension there is no
# search table.
(
    export PGDATABASE=zmine_two_schemas
    count() { psql -X -Atqc "$1"; }
    [[ $(count "select string_agg(block_id, ',' order by block_id) from \"Chem Ref\".zmine_chem_smiles") == '0G6,3PX,ALA,EIZ,PRDCC_000001,PRDCC_002386,TH5' ]] || fail
    [[ $(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where comp_id = 'ALA'") == 'C[C@H](N)C(=O)O' ]] || fail
    [[ $(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where comp_id = '0G6'") == 'NC(=[NH2+])NCCC[C@H](NC(=O)[C@@H]1CCCN1C(=O)[C@H](N)Cc1ccccc1)[C@H](O)CCl' ]] || fail
    [[ $(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where block_id = 'PRDCC_002386'") == 'CCCC[C@H](NC(=O)[C@H](CC(C)C)NC(=O)OCc1ccccc1)[C@@H](O)S(=O)(=O)O' ]] || fail
    [[ $(count "select comp_id from \"Chem Ref\".zmine_chem_smiles where block_id = 'PRDCC_002386'") == PRD_002386 ]] || fail
    [[ $(count "select count(*) from \"Chem Ref\".zmine_chem_smiles where warnings <> '{}' or error is not null") == 0 ]] || fail
    # Every component with a SMILES has descriptors from the same molecule.
    [[ $(count "select string_agg(block_id, ',' order by block_id) from \"Chem Ref\".zmine_chem_descriptor") == '0G6,3PX,ALA,EIZ,PRDCC_000001,PRDCC_002386,TH5' ]] || fail
    [[ $(count "select concat_ws('|', formula, round(mol_weight::numeric, 3), round(exact_mass::numeric, 4), heavy_atoms, rotatable_bonds, h_bond_donors, h_bond_acceptors, round(tpsa::numeric, 2), round(logp::numeric, 3), stereocenters, lipinski_violations) from \"Chem Ref\".zmine_chem_descriptor where comp_id = 'ALA'") == 'C3H7NO2|89.094|89.0477|6|1|2|2|63.32|-0.582|1|0' ]] || fail
    [[ $(count "select count(*) from \"Chem Ref\".zmine_chem_descriptor where qed is null or sa_score is null or logp is null") == 0 ]] || fail
    [[ $(count "select s.canonical_smiles from \"Chem Ref\".zmine_prd_component p join \"Chem Ref\".zmine_chem_smiles s on s.comp_id = p.comp_id where p.prd_id = 'PRD_000020'") == "$(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where comp_id = '0G6'")" ]] || fail
    [[ $(count "select to_regclass('\"Chem Ref\".zmine_chem_mol') is null") == t ]] || fail
) || fail

# A component whose tables give no molecule keeps a row that says why, and
# one that breaks a valence is kept as written and marked. A block's SMILES
# is replaced and deleted with the block, and a single-path load reports the
# search table as well.
(
    createdb zmine_chem_odd
    export PGDATABASE=zmine_chem_odd
    count() { psql -X -Atqc "$1"; }
    cat >"$work/odd.cif" <<'EOF'
data_ODD1
_chem_comp.id ODD1
loop_
_chem_comp_atom.comp_id
_chem_comp_atom.atom_id
_chem_comp_atom.type_symbol
ODD1 C1 C
ODD1 X1 Qq
data_ODD2
_chem_comp.id ODD2
loop_
_chem_comp_atom.comp_id
_chem_comp_atom.atom_id
_chem_comp_atom.type_symbol
ODD2 C1 C
ODD2 F1 F
ODD2 F2 F
ODD2 F3 F
ODD2 F4 F
ODD2 F5 F
loop_
_chem_comp_bond.comp_id
_chem_comp_bond.atom_id_1
_chem_comp_bond.atom_id_2
_chem_comp_bond.value_order
ODD2 C1 F1 SING
ODD2 C1 F2 SING
ODD2 C1 F3 SING
ODD2 C1 F4 SING
ODD2 C1 F5 SING
EOF
    ./zig-out/bin/zmine load "$work/odd.cif" --profile chem-v1 >"$work/odd.out"
    grep -q '"blocks_loaded":2,.*"molecules":null}' "$work/odd.out" || fail
    [[ $(count "select canonical_smiles is null, error from zmine_chem_smiles where block_id = 'ODD1'") == "t|unknown element symbol 'Qq'" ]] || fail
    [[ $(count "select canonical_smiles, warnings from zmine_chem_smiles where block_id = 'ODD2'") == 'FC(F)(F)(F)F|{over_valence}' ]] || fail
    # A block without a molecule has no descriptors; an over-valent one has.
    [[ $(count "select string_agg(block_id || ':' || formula, ',' order by block_id) from zmine_chem_descriptor") == 'ODD2:CF5' ]] || fail
    sed 's/ODD1 X1 Qq/ODD1 O1 O/' "$work/odd.cif" >"$work/odd-fixed.cif"
    ./zig-out/bin/zmine load "$work/odd-fixed.cif" --profile chem-v1 --on-conflict replace >/dev/null
    [[ $(count "select canonical_smiles, error is null from zmine_chem_smiles where block_id = 'ODD1'") == '[C].[O]|t' ]] || fail
    printf 'data_ODD2\n_chem_comp.id ODD2\n' >"$work/odd.cif"
    ./zig-out/bin/zmine load "$work/odd.cif" --profile chem-v1 --on-conflict sync >/dev/null
    [[ $(count "select string_agg(block_id || ':' || coalesce(error, ''), ',' order by block_id) from zmine_chem_smiles") == 'ODD1:,ODD2:chem_comp_atom has no rows' ]] || fail
    # The descriptors follow their blocks through replace and sync.
    [[ $(count "select string_agg(block_id || ':' || formula, ',' order by block_id) from zmine_chem_descriptor") == 'ODD1:CO' ]] || fail

    # import-smiles is gone.
    set +e
    ./zig-out/bin/zmine import-smiles x.jsonl >/dev/null 2>&1
    gone_status=$?
    set -e
    [[ $gone_status -ne 0 ]] || fail
) || fail

# zmine_compound lists every CCD component and every PRD once, with the
# SMILES of its definition.
(
    export PGDATABASE=zmine_two_schemas
    count() { psql -X -Atqc "$1"; }
    [[ $(count "select string_agg(source || ':' || compound_id, ',' order by source, compound_id) from \"Chem Ref\".zmine_compound") == 'ccd:0G6,ccd:3PX,ccd:ALA,ccd:EIZ,ccd:TH5,prd:PRD_000001,prd:PRD_000020,prd:PRD_002386' ]] || fail
    [[ $(count "select array_to_string(comp_ids, ',') from \"Chem Ref\".zmine_compound where compound_id = 'PRD_002386'") == 'PRD_002386,EIZ' ]] || fail
    [[ "$(count "select canonical_smiles from \"Chem Ref\".zmine_compound where compound_id = 'PRD_002386'")" == "$(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where block_id = 'PRDCC_002386'")" ]] || fail
    [[ "$(count "select canonical_smiles from \"Chem Ref\".zmine_compound where compound_id = 'PRD_000020'")" == "$(count "select canonical_smiles from \"Chem Ref\".zmine_chem_smiles where comp_id = '0G6'")" ]] || fail
    [[ $(count "select count(*) from \"Chem Ref\".zmine_compound where canonical_smiles is null") == 0 ]] || fail
) || fail

# --on-conflict sync makes a chem source's blocks equal the input: equal
# blocks are left alone, changed ones replaced, vanished ones deleted.
(
    createdb zmine_chem_sync
    export PGDATABASE=zmine_chem_sync
    count() { psql -X -Atqc "$1"; }
    cp "$root/tests/fixtures/chem/components.cif" "$work/ccd.cif"
    ./zig-out/bin/zmine load --manifest "$work/chem-manifest.txt" --profile chem-v1 >/dev/null
    ./zig-out/bin/zmine load "$work/ccd.cif" --profile chem-v1 --on-conflict sync >"$work/sync1.out"
    grep -q '"blocks_loaded":5,"blocks_unchanged":0,"blocks_deleted":0,' "$work/sync1.out" || fail
    ./zig-out/bin/zmine load "$work/ccd.cif" --profile chem-v1 --on-conflict sync >"$work/sync2.out"
    grep -q '"blocks_loaded":0,"blocks_unchanged":5,"blocks_deleted":0,' "$work/sync2.out" || fail

    # Drop 3PX and rename ALA.
    awk '/^data_/ { skip = ($0 == "data_3PX") } !skip' "$work/ccd.cif" |
        sed 's/^_chem_comp.name                                  ALANINE/_chem_comp.name                                  "ALANINE, RENAMED"/' >"$work/ccd-next.cif"
    mv "$work/ccd-next.cif" "$work/ccd.cif"
    grep -q 'ALANINE, RENAMED' "$work/ccd.cif" || fail
    ./zig-out/bin/zmine load "$work/ccd.cif" --profile chem-v1 --on-conflict sync >"$work/sync3.out"
    grep -q '"blocks_loaded":1,"blocks_unchanged":3,"blocks_deleted":1,' "$work/sync3.out" || fail
    [[ $(count "select name from chem_comp where id = 'ALA'") == 'ALANINE, RENAMED' ]] || fail
    [[ $(count "select count(*) from zmine_block where block_id = '3PX'") == 0 ]] || fail
    [[ $(count "select count(*) from chem_comp_atom where block_id = '3PX'") == 0 ]] || fail
    [[ $(count "select count(*) from pdbx_chem_comp_audit where block_id = '3PX'") == 0 ]] || fail
    # The other sources are untouched.
    [[ $(count "select count(*) from zmine_block") == 11 ]] || fail
    [[ $(count "select count(*) from pdbx_reference_molecule") == 3 ]] || fail

    set +e
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/1crn.cif.gz" --schema pdb --on-conflict sync >/dev/null 2>"$work/sync-entry.error"
    sync_entry_status=$?
    set -e
    [[ $sync_entry_status -eq 5 ]] || fail
    grep -q 'SyncRequiresChemLayout' "$work/sync-entry.error" || fail
) || fail

# import-sifts replaces a schema's SIFTS tables with the flat files of a
# directory, gzip or plain, in one transaction.
(
    createdb zmine_sifts
    export PGDATABASE=zmine_sifts
    count() { psql -X -Atqc "$1"; }
    ./zig-out/bin/zmine import-sifts "$root/tests/fixtures/sifts" --schema sifts >"$work/sifts.out"
    grep -q '{"table":"pdb_pubmed","source":"[^"]*/pdb_pubmed.tsv","rows":3}' "$work/sifts.out" || fail
    grep -q '"missing":\[\]}$' "$work/sifts.out" || fail
    [[ $(count "select count(*) from sifts.zmine_sifts_source") == 16 ]] || fail
    [[ $(count "select sum(row_count) from sifts.zmine_sifts_source") == 1635 ]] || fail
    [[ $(count "select comment from sifts.zmine_sifts_source where table_name = 'pdb_chain_uniprot'") == '2026/03/01 - 11:37 | PDB: 09.26 | UniProt: 2026.01' ]] || fail
    # `None` and blank insertion codes are NULL; residue numbers keep
    # their insertion codes as text.
    [[ $(count "select count(*) from sifts.pdb_chain_uniprot where pdbid = '13sh' and pdb_end is null") == 4 ]] || fail
    [[ $(count "select count(*) from sifts.pdb_pfam_mapping where auth_pdbres_start_ins_code is not null") == 0 ]] || fail
    [[ $(count "select pg_typeof(tax_id)::text from sifts.pdb_chain_taxonomy limit 1") == bigint ]] || fail
    [[ $(count "select sp_primary from sifts.pdb_chain_uniprot where pdbid = '4hhb' and chain = 'A'") == P69905 ]] || fail
    [[ $(count "select bool_and(cardinality(pdbids_arr) = array_length(string_to_array(pdbids, ';'), 1)) from sifts.uniprot_pdb") == t ]] || fail

    # A later import keeps only the tables of its files.
    mkdir "$work/sifts-subset"
    cp "$root/tests/fixtures/sifts/pdb_chain_uniprot.tsv.gz" "$work/sifts-subset/"
    ./zig-out/bin/zmine import-sifts "$work/sifts-subset" --schema sifts >"$work/sifts-subset.out"
    grep -q '"missing":\["pdb_chain_cath_uniprot",' "$work/sifts-subset.out" || fail
    [[ $(count "select count(*) from sifts.zmine_sifts_source") == 1 ]] || fail
    [[ $(count "select to_regclass('sifts.pdb_chain_go') is null") == t ]] || fail

    # A malformed file fails with its line and leaves the previous import.
    mkdir "$work/sifts-bad"
    printf '# test\nPDB\tORDINAL\tPUBMED_ID\n100d\t0\t1\n100d\tx\t2\n' >"$work/sifts-bad/pdb_pubmed.tsv"
    set +e
    ./zig-out/bin/zmine import-sifts "$work/sifts-bad" --schema sifts >/dev/null 2>"$work/sifts-bad.error"
    bad_status=$?
    ./zig-out/bin/zmine import-sifts "$work/sifts-empty-does-not-exist" --schema sifts >/dev/null 2>"$work/sifts-none.error"
    none_status=$?
    set -e
    [[ $bad_status -eq 4 ]] || fail
    grep -q 'pdb_pubmed.tsv:4: invalid_integer ORDINAL' "$work/sifts-bad.error" || fail
    [[ $none_status -eq 3 ]] || fail
    grep -q 'no SIFTS flat file found' "$work/sifts-none.error" || fail
    [[ $(count "select count(*) from sifts.pdb_chain_uniprot") == 28 ]] || fail
    [[ $(count "select to_regclass('sifts.pdb_pubmed') is null") == t ]] || fail
) || fail

# --plus adds the selected categories of each entry's mmJSON plus file, and
# refuses one the entry already has.
(
    createdb zmine_plus
    export PGDATABASE=zmine_plus
    count() { psql -X -Atqc "$1"; }
    printf '+pdbx_sifts_unp_segments\n+pdbx_sifts_xref_db_segments\n+pdbx_sifts_xref_db\n' >"$work/plus-categories.txt"
    ls "$root"/tests/fixtures/pdb/*.cif.gz >"$work/plus-manifest.txt"
    ./zig-out/bin/zmine load --manifest "$work/plus-manifest.txt" --categories "$work/plus-categories.txt" \
        --plus "$root/tests/fixtures/mmjson-plus" >"$work/plus.out"
    grep -q '"succeeded":5,' "$work/plus.out" || fail
    [[ $(count "select count(*) from pdbx_sifts_unp_segments") == 8 ]] || fail
    [[ $(count "select count(*) from pdbx_sifts_xref_db_segments") == 20 ]] || fail
    [[ $(count "select count(*) from pdbx_sifts_xref_db") == 2111 ]] || fail
    [[ $(count "select unp_acc from pdbx_sifts_unp_segments where pdbid = '4hhb' and asym_id = 'A'") == P69905 ]] || fail
    [[ $(count "select count(*) from zmine_import_warning") == 0 ]] || fail

    # The flat files' author chains reach label chains through
    # pdbx_poly_seq_scheme, as in docs/SIFTS.md, and agree with the plus
    # file's canonical segments.
    printf '+pdbx_poly_seq_scheme\n' >"$work/scheme-categories.txt"
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/4hhb.cif.gz" --categories "$work/scheme-categories.txt" \
        --schema scheme >/dev/null
    ./zig-out/bin/zmine import-sifts "$root/tests/fixtures/sifts" --schema sifts >/dev/null
    joined="select u.pdbid, c.asym_id, u.sp_primary, u.res_beg, u.res_end, u.sp_beg, u.sp_end
        from sifts.pdb_chain_uniprot u
        join (select distinct pdbid, asym_id, pdb_strand_id from scheme.pdbx_poly_seq_scheme) c
          on c.pdbid = u.pdbid and c.pdb_strand_id = u.chain"
    segments="select pdbid, asym_id, unp_acc, seq_id_start, seq_id_end, unp_start, unp_end
        from pdbx_sifts_unp_segments where pdbid = '4hhb' and unp_acc not like '%-%'"
    [[ $(count "select count(*) from ($joined) j") == 4 ]] || fail
    [[ $(count "select count(*) from (($joined) except ($segments)) d") == 0 ]] || fail
    [[ $(count "select count(*) from (($segments) except ($joined)) d") == 0 ]] || fail

    # An entry without a plus file loads as it is.
    mkdir "$work/plus-partial"
    cp "$root/tests/fixtures/mmjson-plus/4hhb-plus.json.gz" "$work/plus-partial/"
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/1crn.cif.gz" --categories "$work/plus-categories.txt" \
        --plus "$work/plus-partial" --on-conflict replace >/dev/null
    [[ $(count "select count(*) from pdbx_sifts_xref_db where pdbid = '1crn'") == 0 ]] || fail

    # A plus category the entry already has is refused.
    mkdir "$work/plus-overlap"
    printf '{"data_1CRN":{"struct":{"entry_id":["1CRN"],"title":["again"]}}}' | gzip >"$work/plus-overlap/1crn-plus.json.gz"
    set +e
    ./zig-out/bin/zmine load "$root/tests/fixtures/pdb/1crn.cif.gz" --categories "$work/plus-categories.txt" \
        --plus "$work/plus-overlap" --on-conflict replace >/dev/null 2>"$work/plus-overlap.error"
    overlap_status=$?
    set -e
    [[ $overlap_status -eq 3 ]] || fail
    grep -q 'plus failed (PlusCategoryOverlap)' "$work/plus-overlap.error" || fail
) || fail
