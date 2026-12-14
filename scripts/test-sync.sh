#!/usr/bin/env bash
# End-to-end test of `zmine sync` against a small mirror built from the
# fixtures, in its own PostgreSQL schema.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-sync-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT
# The mirror path as zmine records it: absolute and normalized, symbolic
# links unresolved (TMPDIR may end in a slash).
work=$(cd "$work" && pwd -L)
mirror=$work/mirror

zig build
zmine=./zig-out/bin/zmine
schema=zmine_sync_test
export PGOPTIONS="-c search_path=$schema"
q() { psql -X -Atqc "$1"; }
sync() { "$zmine" sync "$mirror" --schema "$schema" --jobs 2 "$@"; }

mkdir -p "$mirror/divided/cr" "$mirror/divided/ub"
cp tests/fixtures/pdb/1crn.cif.gz "$mirror/divided/cr/"
cp tests/fixtures/pdb/1ubq.cif.gz "$mirror/divided/ub/"
# Files that are not entry files are ignored.
printf 'not an entry\n' >"$mirror/divided/cr/README.txt"
cp tests/fixtures/pdb/1crn.cif.gz "$mirror/divided/cr/1crn-assembly1.cif.gz"

# A dry run reports and changes nothing but the empty schema.
sync --dry-run >"$work/dry.txt"
grep -q '^Found 2 entry files\.$' "$work/dry.txt"
grep -q '^  new entries to add:      2$' "$work/dry.txt"
grep -q '^Would add: 1crn 1ubq$' "$work/dry.txt"
grep -q 'nothing was changed' "$work/dry.txt"
[[ $(q 'select count(*) from zmine_block') == 0 ]] || fail
[[ $(q 'select count(*) from zmine_sync_run') == 0 ]] || fail

# The first sync adds both entries and logs them.
sync >"$work/first.txt"
grep -q '^  added:     2$' "$work/first.txt"
grep -q '^This sync is recorded as sync 1\.' "$work/first.txt"
[[ $(q "select string_agg(pdbid || '=' || source_path, ',' order by pdbid) from zmine_block_source") == "1crn=$mirror/divided/cr/1crn.cif.gz,1ubq=$mirror/divided/ub/1ubq.cif.gz" ]] || fail
[[ $(q "select string_agg(pdbid || ':' || action, ',' order by pdbid) from zmine_sync_change where sync_id = 1") == '1crn:added,1ubq:added' ]] || fail
[[ $(q "select file_count || '|' || added || '|' || updated || '|' || removed || '|' || unchanged || '|' || failed || '|' || cancelled || '|' || (finished_at >= started_at) from zmine_sync_run where sync_id = 1") == '2|2|0|0|0|0|false|true' ]] || fail
[[ $(q "select count(*) from entity where pdbid = '1ubq'") -gt 0 ]] || fail

# Nothing changed: nothing is loaded.
runs_before=$(q 'select count(*) from zmine_import_run')
sync >"$work/second.txt"
grep -q '^  unchanged:               2$' "$work/second.txt"
[[ $(q 'select count(*) from zmine_import_run') == "$runs_before" ]] || fail
[[ $(q 'select count(*) from zmine_sync_change where sync_id = 2') == 0 ]] || fail

# A file with a new modification time is loaded again.
touch -t 203001010000 "$mirror/divided/ub/1ubq.cif.gz"
sync >"$work/touched.txt"
grep -q '^  updated:   1$' "$work/touched.txt"
[[ $(q "select pdbid || ':' || action from zmine_sync_change where sync_id = 3") == '1ubq:updated' ]] || fail
[[ $(q "select extract(year from source_modified_at at time zone 'UTC')::int from zmine_block_source where pdbid = '1ubq'") -ge 2029 ]] || fail

# The beta-archive file of 1crn is preferred to the current-archive one,
# and the validation report next to it is merged into the entry.
mkdir -p "$mirror/entries/cr/pdb_00001crn/structures" "$mirror/entries/cr/pdb_00001crn/validation_reports"
cp tests/fixtures/pdb-beta/pdb_00001crn.cif.gz "$mirror/entries/cr/pdb_00001crn/structures/"
cp tests/fixtures/pdb-beta/pdb_00001crn_validation.cif.gz "$mirror/entries/cr/pdb_00001crn/validation_reports/"
sync --json >"$work/beta.json"
grep -q '^{"schema_version":1,"type":"sync_result","result":{"root":"'"$mirror"'","dry_run":false,"sync_id":4,"files":2,"duplicates":1,"new":0,"changed":1,"gone":0,"unchanged":1,"added":0,"updated":1,"removed":0,"failures":\[\],"cancelled":false,"compare":"path,size,time,merged","reload_all":false,"fetch":null}}$' "$work/beta.json"
[[ $(q "select source_path from zmine_block_source where pdbid = '1crn'") == "$mirror/entries/cr/pdb_00001crn/structures/pdb_00001crn.cif.gz" ]] || fail
[[ $(q "select block_name || '|' || extended_pdbid from zmine_block where pdbid = '1crn'") == 'pdb_00001crn|pdb_00001crn' ]] || fail
[[ $(q "select pdbid || '|' || entry_id from pdbx_vrpt_summary") == '1crn|1CRN' ]] || fail
[[ $(q "select f.role || '|' || f.path from zmine_import_run_file f join zmine_block b on b.current_run_id = f.run_id where b.pdbid = '1crn'") == "validation|$mirror/entries/cr/pdb_00001crn/validation_reports/pdb_00001crn_validation.cif.gz" ]] || fail
# Only the report's pdbx_vrpt_* categories are taken, not its entry copy.
[[ $(q "select id from entry where pdbid = '1crn'") == 'pdb_00001crn' ]] || fail

# A new validation report alone makes the entry load again.
touch -t 203001010000 "$mirror/entries/cr/pdb_00001crn/validation_reports/pdb_00001crn_validation.cif.gz"
sync >"$work/report.txt"
grep -q '^  updated:   1$' "$work/report.txt"
sync >"$work/report-again.txt"
grep -q '^  unchanged: 2$' "$work/report-again.txt"

# An entry loaded from somewhere else is left alone.
"$zmine" load tests/fixtures/pdb/5pti.cif.gz --schema "$schema" >/dev/null

# A removed file removes its entry and its category rows; a broken file is
# reported, logged, and leaves the rest of the sync in place.
rm "$mirror/divided/ub/1ubq.cif.gz"
printf 'not gzip' >"$mirror/divided/ub/4hhb.cif.gz"
set +e
sync >"$work/broken.txt" 2>"$work/broken.err"
status=$?
set -e
[[ $status -eq 3 ]] || fail
grep -q '^  removed:   1$' "$work/broken.txt"
grep -q '^  failed:    1$' "$work/broken.txt"
grep -q "^  $mirror/divided/ub/4hhb.cif.gz: the file is not a complete gzip file" "$work/broken.txt"
[[ $(q "select count(*) from zmine_block where pdbid = '1ubq'") == 0 ]] || fail
[[ $(q "select count(*) from entity where pdbid = '1ubq'") == 0 ]] || fail
[[ $(q "select count(*) from zmine_block where pdbid = '5pti'") == 1 ]] || fail
[[ $(q "select string_agg(pdbid || ':' || action, ',' order by pdbid) from zmine_sync_change where sync_id = 7") == '1ubq:removed,4hhb:failed' ]] || fail
[[ $(q "select removed || '|' || failed from zmine_sync_run where sync_id = 7") == '1|1' ]] || fail

# --keep-removed keeps an entry whose file is gone.
rm "$mirror/divided/ub/4hhb.cif.gz"
rm "$mirror/divided/cr/1crn.cif.gz"
mv "$mirror/entries/cr/pdb_00001crn/structures/pdb_00001crn.cif.gz" "$work/"
cp tests/fixtures/pdb/1ubq.cif.gz "$mirror/divided/ub/"
sync --keep-removed >"$work/keep.txt"
grep -q '^  entries whose file is gone: 1 (kept, --keep-removed)$' "$work/keep.txt"
[[ $(q "select count(*) from zmine_block where pdbid = '1crn'") == 1 ]] || fail

# A folder without entry files changes nothing.
mkdir "$work/empty"
set +e
"$zmine" sync "$work/empty" --schema "$schema" >"$work/empty.txt"
status=$?
set -e
[[ $status -eq 3 ]] || fail
grep -q '^No entry files' "$work/empty.txt"

# One sync of a schema at a time: while another session holds the lock, a
# sync changes nothing and says why. A dry run needs no lock.
psql -X -q -c "select pg_advisory_lock(hashtext('zmine sync'), hashtext(current_schema()))" -c "select pg_sleep(30)" >/dev/null &
holder=$!
for _ in $(seq 100); do
    if [[ $(q "select count(*) from pg_locks where locktype = 'advisory' and granted") == 1 ]]; then break; fi
    sleep 0.1
done
set +e
sync >"$work/locked.txt"
status=$?
set -e
[[ $status -eq 2 ]] || fail
grep -q '^Another sync of this schema is running' "$work/locked.txt" || fail
sync --dry-run >/dev/null
kill "$holder" 2>/dev/null || true
wait "$holder" 2>/dev/null || true
q "select pg_terminate_backend(pid) from pg_stat_activity where query like '%pg_sleep(30)%' and pid <> pg_backend_pid()" >/dev/null

# --fetch brings the folder up to date with rsync first and records what it
# fetched; a local folder stands in for a site.
fetched=$work/fetched
upstream=$work/upstream
mkdir -p "$upstream/cr" "$upstream/ub"
cp tests/fixtures/pdb/1crn.cif.gz "$upstream/cr/"
cp tests/fixtures/pdb/1ubq.cif.gz "$upstream/ub/"
fsync() { "$zmine" sync "$fetched" --schema zmine_fetch_test "$@"; }
export PGOPTIONS="-c search_path=zmine_fetch_test"
fsync --fetch "$upstream" --json >"$work/fetch.json"
grep -q '"added":2,' "$work/fetch.json"
grep -q '"fetch":{"source":"'"$upstream"'","entries":{"files":2,"created":2,"deleted":0,"bytes":[0-9]*},"validation":null}' "$work/fetch.json"
[[ $(q "select fetch_source || '|' || fetched_files || '|' || fetch_deleted || '|' || (fetched_bytes > 0) || '|' || compare from zmine_sync_run") == "$upstream|2|0|true|path,size,time,merged" ]] || fail
# The times rsync keeps make the next sync see nothing new.
fsync --fetch "$upstream" >"$work/fetch-again.txt"
grep -q '^  0 new and 0 changed files fetched' "$work/fetch-again.txt"
grep -q '^  unchanged:               2$' "$work/fetch-again.txt"
# A dry run fetches nothing.
cp tests/fixtures/pdb-beta/pdb_00001crn.cif.gz "$upstream/cr/"
fsync --fetch "$upstream" --dry-run >"$work/fetch-dry.txt"
grep -q '^  1 new and 0 changed files would be fetched' "$work/fetch-dry.txt"
grep -q '^This was a dry run, so nothing was fetched' "$work/fetch-dry.txt"
[[ ! -e $fetched/cr/pdb_00001crn.cif.gz ]] || fail
rm "$upstream/cr/pdb_00001crn.cif.gz"
# A file gone upstream is deleted and its entry removed.
rm "$upstream/ub/1ubq.cif.gz"
fsync --fetch "$upstream" >"$work/fetch-gone.txt"
grep -q ', 1 deleted, in' "$work/fetch-gone.txt"
grep -q '^  removed:   1$' "$work/fetch-gone.txt"
# Without rsync nothing is fetched and nothing recorded.
runs=$(q 'select count(*) from zmine_sync_run')
set +e
fsync --fetch "$upstream" --rsync /nonexistent/rsync >"$work/no-rsync.txt"
status=$?
set -e
[[ $status -eq 3 ]] || fail
grep -q '^rsync could not be started' "$work/no-rsync.txt"
[[ $(q 'select count(*) from zmine_sync_run') == "$runs" ]] || fail
# --reload-all loads every entry again, and is recorded so.
fsync --reload-all >"$work/reload.txt"
grep -q '^  updated:   1$' "$work/reload.txt"
[[ $(q 'select compare from zmine_sync_run order by sync_id desc limit 1') == all ]] || fail
# relocate moves the recorded paths with the mirror: a copy that keeps the
# times is then unchanged, and its entries are under the new folder.
moved=$work/moved
cp -Rp "$fetched" "$moved"
"$zmine" relocate --from "$fetched/" --to "$moved" --schema zmine_fetch_test --dry-run >"$work/relocate-dry.json"
grep -q '"dry_run":true,"runs":[1-9][0-9]*,"merged_files":0}' "$work/relocate-dry.json"
[[ $(q "select count(*) from zmine_block_source where starts_with(source_path, '$moved/')") == 0 ]] || fail
"$zmine" relocate --from "$fetched" --to "$moved" --schema zmine_fetch_test >"$work/relocate.json"
grep -q '"from":"'"$fetched"'","to":"'"$moved"'","dry_run":false,"runs":[1-9]' "$work/relocate.json"
[[ $(q "select count(*) from zmine_block_source where not starts_with(source_path, '$moved/')") == 0 ]] || fail
"$zmine" sync "$moved" --schema zmine_fetch_test >"$work/relocated-sync.txt"
grep -q '^  unchanged: *1$' "$work/relocated-sync.txt"
grep -q '^  removed:   0$' "$work/relocated-sync.txt" || ! grep -q '^  removed' "$work/relocated-sync.txt"
# A folder that is a prefix of another name is not that folder.
"$zmine" relocate --from "${moved%ed}" --to /elsewhere --schema zmine_fetch_test >"$work/relocate-prefix.json"
grep -q '"runs":0,"merged_files":0}' "$work/relocate-prefix.json"
set +e
"$zmine" relocate --from relative --to /b >/dev/null 2>&1
status=$?
set -e
[[ $status -eq 2 ]] || fail
export PGOPTIONS="-c search_path=$schema"
q "drop schema zmine_fetch_test cascade" >/dev/null

# load --validation finds a report in a tree laid out as the current
# archive's validation reports.
PGOPTIONS="-c search_path=zmine_validation_test" "$zmine" load tests/fixtures/pdb/1crn.cif.gz \
    --schema zmine_validation_test --validation tests/fixtures/validation >/dev/null
[[ $(PGOPTIONS="-c search_path=zmine_validation_test" q "select pdbid || '|' || pdb_deposition_date from pdbx_vrpt_summary") == '1crn|1981-04-30' ]] || fail
[[ $(PGOPTIONS="-c search_path=zmine_validation_test" q "select role || '|' || path from zmine_import_run_file") == "validation|$root/tests/fixtures/validation/cr/1crn/1crn_validation.cif.gz" ]] || fail
# relocate moves the merged files too.
"$zmine" relocate --from "$root/tests/fixtures" --to /data/fixtures --schema zmine_validation_test >"$work/relocate-merged.json"
grep -q '"runs":1,"merged_files":1}' "$work/relocate-merged.json"
[[ $(PGOPTIONS="-c search_path=zmine_validation_test" q "select path from zmine_import_run_file") == "/data/fixtures/validation/cr/1crn/1crn_validation.cif.gz" ]] || fail

q "drop schema zmine_validation_test cascade" >/dev/null
q "drop schema $schema cascade" >/dev/null
