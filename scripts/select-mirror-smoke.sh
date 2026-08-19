#!/bin/sh
# Emit a deterministic manifest for the fixed, repository-owned smoke IDs.

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(dirname -- "$script_dir")
entries_file="$repo_root/tests/mirror-smoke/entries.txt"
mirror=${1:-${PDB_MIRROR_ROOT:-/Users/nagaet/pdb}}

if [ -d "$mirror/data/structures/divided/mmCIF" ]; then
    mmcif_root="$mirror/data/structures/divided/mmCIF"
else
    mmcif_root=$mirror
fi

if [ ! -d "$mmcif_root" ]; then
    printf 'error: mmCIF mirror root is not a directory: %s\n' "$mmcif_root" >&2
    exit 2
fi

sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        printf 'error: shasum or sha256sum is required\n' >&2
        return 2
    fi
}

tmp_dir=$(mktemp -d "${TMPDIR:-/tmp}/zmine-mirror-select.XXXXXX") || exit 1
[ -n "$tmp_dir" ] && [ -d "$tmp_dir" ] || exit 1
cleanup() {
    rm -f "$tmp_dir/entries" "$tmp_dir/entries.sorted"
    rmdir "$tmp_dir" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    NF != 1 { exit 2 }
    { print tolower($1) }
' "$entries_file" >"$tmp_dir/entries" || {
    printf 'error: malformed entry list: %s\n' "$entries_file" >&2
    exit 2
}
LC_ALL=C sort -u "$tmp_dir/entries" >"$tmp_dir/entries.sorted"
if ! cmp -s "$tmp_dir/entries" "$tmp_dir/entries.sorted"; then
    printf 'error: entry list must be sorted and unique: %s\n' "$entries_file" >&2
    exit 2
fi

printf 'entry_id\tsha256\tcompressed_bytes\trelative_path\n'
while IFS= read -r entry_id; do
    case "$entry_id" in
        [0-9][a-z0-9][a-z0-9][a-z0-9]) ;;
        *)
            printf 'error: invalid four-character PDB ID: %s\n' "$entry_id" >&2
            exit 2
            ;;
    esac

    shard=$(printf '%s' "$entry_id" | cut -c 2-3)
    relative_path="$shard/$entry_id.cif.gz"
    path="$mmcif_root/$relative_path"
    if [ ! -f "$path" ]; then
        printf 'error: selected mirror entry is missing: %s\n' "$path" >&2
        exit 3
    fi

    digest=$(sha256_file "$path")
    bytes=$(wc -c <"$path" | tr -d '[:space:]')
    printf '%s\t%s\t%s\t%s\n' "$entry_id" "$digest" "$bytes" "$relative_path"
done <"$tmp_dir/entries.sorted"
