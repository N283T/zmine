#!/bin/sh
# Select a deterministic, evenly spaced sample from the legacy mmCIF mirror.

set -eu

mirror=${1:-${PDB_MIRROR_ROOT:-/Users/nagaet/pdb}}
sample_count=${2:-100}

case "$sample_count" in
    *[!0-9]*|'')
        printf 'error: sample count must be an integer in 100..200: %s\n' "$sample_count" >&2
        exit 2
        ;;
esac
if [ "$sample_count" -lt 100 ] || [ "$sample_count" -gt 200 ]; then
    printf 'error: sample count must be in 100..200: %s\n' "$sample_count" >&2
    exit 2
fi

if [ -d "$mirror/data/structures/divided/mmCIF" ]; then
    mmcif_root="$mirror/data/structures/divided/mmCIF"
else
    mmcif_root=$mirror
fi
if [ ! -d "$mmcif_root" ]; then
    printf 'error: mmCIF mirror root is not a directory: %s\n' "$mmcif_root" >&2
    exit 2
fi
mmcif_root=$(CDPATH= cd -- "$mmcif_root" && pwd)

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/zmine-mirror-batch-select.XXXXXX")
cleanup() {
    rm -f "$tmp_dir/inventory.unsorted" "$tmp_dir/inventory.validated" \
        "$tmp_dir/inventory"
    rmdir "$tmp_dir" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

# Restrict traversal to the observed <shard>/<id>.cif.gz entry depth. The awk
# validation prevents unrelated files at that depth from entering the sample.
if ! (
    cd "$mmcif_root"
    find . -mindepth 2 -maxdepth 2 -type f -name '????.cif.gz' -print
) >"$tmp_dir/inventory.unsorted"; then
    printf 'error: failed to enumerate mirror inventory: %s\n' "$mmcif_root" >&2
    exit 1
fi

if ! LC_ALL=C awk '
    {
        path = substr($0, 3)
        count = split(path, parts, "/")
        name = parts[2]
        id = substr(name, 1, 4)
        if (count == 2 && length(parts[1]) == 2 &&
            name == id ".cif.gz" &&
            id ~ /^[0-9][a-z0-9][a-z0-9][a-z0-9]$/ &&
            parts[1] == substr(id, 2, 2)) {
            print path
        }
    }
' "$tmp_dir/inventory.unsorted" >"$tmp_dir/inventory.validated"; then
    printf 'error: failed to validate mirror inventory: %s\n' "$mmcif_root" >&2
    exit 1
fi
if ! LC_ALL=C sort -u "$tmp_dir/inventory.validated" >"$tmp_dir/inventory"; then
    printf 'error: failed to sort mirror inventory: %s\n' "$mmcif_root" >&2
    exit 1
fi

inventory_count=$(wc -l <"$tmp_dir/inventory" | tr -d '[:space:]')
if [ "$inventory_count" -lt "$sample_count" ]; then
    printf 'error: mirror has only %s valid entries; need %s\n' \
        "$inventory_count" "$sample_count" >&2
    exit 1
fi

# Choose midpoint indices of equal sorted-inventory strata. This avoids a
# mirror-size-dependent random seed while covering the complete ID ordering.
awk -v root="$mmcif_root" -v total="$inventory_count" -v samples="$sample_count" '
    BEGIN {
        for (i = 0; i < samples; i += 1) {
            wanted[int(((2 * i + 1) * total) / (2 * samples)) + 1] = 1
        }
    }
    wanted[NR] { print root "/" $0 }
' "$tmp_dir/inventory"

printf 'selected %s of %s sorted mirror entries from %s\n' \
    "$sample_count" "$inventory_count" "$mmcif_root" >&2
