#!/usr/bin/env bash
# Write the release files of a zmine database (docs/DUMP.md) into OUT:
#
#   zmine-pdb-vSCHEMA-DATE.tar    the entry schema, pg_dump directory format
#   zmine-chem-vSCHEMA-DATE.dump  the chem schema, pg_dump custom format
#   SHA256SUMS                    the checksums of both
#
# The PG* variables name the database. Usage:
#   scripts/make-dump.sh OUT [ENTRY_SCHEMA [CHEM_SCHEMA]]

set -euo pipefail

out=${1:?usage: make-dump.sh OUT [ENTRY_SCHEMA [CHEM_SCHEMA]]}
entry_schema=${2:-pdb}
chem_schema=${3:-chem}
jobs=${JOBS:-8}

q() { psql -X -Atqc "$1"; }
version=$(q "select schema_version from \"$entry_schema\".zmine_schema_metadata")
date=$(date +%Y%m%d)
pdb_name=zmine-pdb-v$version-$date
chem_name=zmine-chem-v$version-$date

mkdir -p "$out"
cd "$out"
[[ ! -e $pdb_name.tar && ! -e $pdb_name ]] || { echo "error: $out/$pdb_name exists" >&2; exit 1; }

# zstd level 9: the entry schema of December 2026 (264,050 entries) is
# 1.8 GiB, under the 2 GiB a GitHub release file may be.
pg_dump -n "$entry_schema" -Fd -j "$jobs" --compress=zstd:9 -f "$pdb_name"
# The files are compressed already; the tar only makes them one file.
tar -cf "$pdb_name.tar" "$pdb_name"
rm -r "$pdb_name"

if [[ -n $(q "select 1 from pg_namespace where nspname = '$chem_schema'") ]]; then
    pg_dump -n "$chem_schema" -Fc --compress=zstd:9 -f "$chem_name.dump"
fi

shasum -a 256 zmine-*-v$version-$date.* >SHA256SUMS
ls -l zmine-*-v$version-$date.* SHA256SUMS
