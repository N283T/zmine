#!/usr/bin/env bash
# Substructure and similarity search over the SMILES of a chem load with the
# zchem PostgreSQL extension. Run inside scripts/with-test-postgres.sh with
# ZMINE_TEST_EXTENSION_DIR naming a build of the extension (zig-out/pg of
# zchem after `zig build pg`).

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-chem-search-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

zig build
for name in components prdcc prd family chem_comp_model; do
    printf '%s\n' "$root/tests/fixtures/chem/$name.cif"
done >"$work/manifest.txt"
count() { psql -X -Atqc "$1"; }

# Without the extension a load builds no search table; once it is installed
# the next load builds all of it, whatever that load itself changes.
./zig-out/bin/zmine load --manifest "$work/manifest.txt" --profile chem-v1 --schema chem >"$work/first.ndjson"
grep -q '"type":"chem_molecules","molecules":null}' "$work/first.ndjson" || fail
psql -X -q -c "create extension zchem"
./zig-out/bin/zmine load --manifest "$work/manifest.txt" --profile chem-v1 --schema chem --on-conflict sync >"$work/second.ndjson"
grep -q '"type":"chem_molecules","molecules":7}' "$work/second.ndjson" || fail

# The molecules are those of `zchem ccd --lenient` on the fixtures: four of
# the seven have a benzene ring, and only PRD_002386 a sulfonic acid.
[[ $(count "select string_agg(block_id, ',' order by block_id) from chem.zmine_chem_mol where mol @> 'c1ccccc1'::mol") == '0G6,EIZ,PRDCC_000001,PRDCC_002386' ]] || fail
[[ $(count "select string_agg(block_id, ',' order by block_id) from chem.zmine_chem_mol where mol @> '[SX4](=O)(=O)[OH]'::qmol") == 'PRDCC_002386' ]] || fail
[[ $(count "select comp_id from chem.zmine_chem_mol order by morgan_fp <%> morganbv_fp('CC(N)C(=O)O'::mol) limit 1") == ALA ]] || fail
[[ $(count "select count(distinct c.compound_id) from chem.zmine_compound c join chem.zmine_chem_mol m on m.comp_id = any (c.comp_ids) where c.source = 'prd' and m.mol @> 'c1ccccc1'::mol") == 3 ]] || fail
[[ $(count "select count(*) from pg_indexes where schemaname = 'chem' and tablename = 'zmine_chem_mol' and indexdef like '%gist%'") == 2 ]] || fail
[[ $(count "select count(*) from chem.zmine_chem_mol m join chem.zmine_chem_smiles s using (block_id) where m.mol::text = s.canonical_smiles") == 7 ]] || fail

# The table follows the blocks: a load that drops a component deletes its
# row and leaves the rows of unchanged components alone.
before=$(count "select xmin::text from chem.zmine_chem_mol where block_id = '0G6'")
awk '/^data_/ { keep = ($0 != "data_ALA") } keep' tests/fixtures/chem/components.cif >"$work/components.cif"
./zig-out/bin/zmine load "$work/components.cif" --profile chem-v1 --schema chem --on-conflict replace >/dev/null
[[ $(count "select count(*) from chem.zmine_chem_mol") == 7 ]] || fail
[[ $(count "select xmin::text from chem.zmine_chem_mol where block_id = '0G6'") == "$before" ]] || fail
cp tests/fixtures/chem/components.cif "$work/components.cif"
./zig-out/bin/zmine load "$work/components.cif" --profile chem-v1 --schema chem --on-conflict replace >/dev/null
awk '/^data_/ { keep = ($0 != "data_ALA") } keep' tests/fixtures/chem/components.cif >"$work/components.cif"
./zig-out/bin/zmine load "$work/components.cif" --profile chem-v1 --schema chem --on-conflict sync >"$work/sync.out"
grep -q '"blocks_deleted":1,.*"molecules":6}' "$work/sync.out" || fail
[[ $(count "select count(*) from chem.zmine_chem_mol where block_id = 'ALA'") == 0 ]] || fail
[[ $(count "select xmin::text from chem.zmine_chem_mol where block_id = '0G6'") == "$before" ]] || fail
echo "chem search: ok"
