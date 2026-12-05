#!/usr/bin/env bash
# Build the zchem PostgreSQL extension against Pixi's PostgreSQL. The zchem
# package that `zig build` fetches holds the library only, so the extension
# comes from a checkout: ZCHEM_DIR, default ../zchem. The files end up in
# $ZCHEM_DIR/zig-out/pg; the path is printed on standard output.

set -euo pipefail

zchem_dir=${ZCHEM_DIR:-../zchem}
if [[ ! -f $zchem_dir/pg/zchem.control ]]; then
    echo "$0: no zchem checkout at $zchem_dir (set ZCHEM_DIR)" >&2
    exit 1
fi
pg_config=${CONDA_PREFIX:?run through pixi}/bin/pg_config
(cd "$zchem_dir" && zig build pg -Doptimize=ReleaseSafe -Dpg-config="$pg_config")
(cd "$zchem_dir/zig-out/pg" && pwd)
