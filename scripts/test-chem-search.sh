#!/usr/bin/env bash
# Substructure and similarity search over imported SMILES with the RDKit
# cartridge. Run inside scripts/with-test-postgres.sh from the Pixi
# environment `search`, whose PostgreSQL has the cartridge.

set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
source scripts/assert.sh
: "${PGHOST:?}" "${PGPORT:?}" "${PGUSER:?}" "${PGDATABASE:?}"

work=$(mktemp -d "${TMPDIR:-/tmp}/zmine-chem-search-test.XXXXXX") || exit 1
trap 'rm -rf "$work"' EXIT

zig build
psql -X -q -c "create extension rdkit"
for name in components prdcc prd family chem_comp_model; do
    printf '%s\n' "$root/tests/fixtures/chem/$name.cif"
done >"$work/manifest.txt"
./zig-out/bin/zmine load --manifest "$work/manifest.txt" --profile chem-v1 --schema chem >/dev/null
./zig-out/bin/zmine import-smiles tests/fixtures/chem/smiles.jsonl --schema chem >"$work/smiles.out"
grep -q '"records":7,"molecules":7}' "$work/smiles.out" || fail

count() { psql -X -Atqc "$1"; }
# Expected matches come from Python RDKit on the same SMILES.
[[ $(count "select string_agg(block_id, ',' order by block_id) from chem.zmine_chem_mol where mol @> 'c1ccccc1'::mol") == '0G6,EIZ,PRDCC_000001,PRDCC_002386' ]] || fail
[[ $(count "select comp_id from chem.zmine_chem_mol order by tanimoto_sml(morgan_fp, morganbv_fp('CC(N)C(=O)O'::mol)) desc limit 1") == ALA ]] || fail
[[ $(count "select count(distinct c.compound_id) from chem.zmine_compound c join chem.zmine_chem_mol m on m.comp_id = any (c.comp_ids) where c.source = 'prd' and m.mol @> 'c1ccccc1'::mol") == 3 ]] || fail
[[ $(count "select count(*) from pg_indexes where schemaname = 'chem' and tablename = 'zmine_chem_mol' and indexdef like '%gist%'") == 2 ]] || fail

# A second import rebuilds the table.
./zig-out/bin/zmine import-smiles tests/fixtures/chem/smiles.jsonl --schema chem >/dev/null
[[ $(count "select count(*) from chem.zmine_chem_mol") == 7 ]] || fail
echo "chem search: ok"
