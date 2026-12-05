#!/usr/bin/env bash
# Build the zchem PostgreSQL extension against Pixi's PostgreSQL, from the
# zchem package that `zig build` fetches (build.zig.zon). The files end up in
# zig-out/pg; the path is printed on standard output.

set -euo pipefail

cd "$(dirname "$0")/.."
pg_config=${CONDA_PREFIX:?run through pixi}/bin/pg_config
zig build zchem-pg -Dpg-config="$pg_config" >&2
(cd zig-out/pg && pwd)
