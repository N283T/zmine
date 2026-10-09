#!/bin/sh
# Validate one deterministic mirror manifest through `zmine inspect`.

set -u

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(dirname -- "$script_dir")
entries_file="$repo_root/tests/mirror-smoke/entries.txt"
mirror=${1:-${PDB_MIRROR_ROOT:-/Users/nagaet/pdb}}
manifest=${2:-}
zmine_bin=${ZMINE_BIN:-$script_dir/../zig-out/bin/zmine}
python=${PYTHON:-python3}

if [ -d "$mirror/data/structures/divided/mmCIF" ]; then
    mmcif_root="$mirror/data/structures/divided/mmCIF"
else
    mmcif_root=$mirror
fi

if [ ! -d "$mmcif_root" ]; then
    printf 'error: mmCIF mirror root is not a directory: %s\n' "$mmcif_root" >&2
    exit 2
fi
if [ ! -x "$zmine_bin" ]; then
    printf 'error: zmine executable is missing; run zig build first: %s\n' "$zmine_bin" >&2
    exit 2
fi
if ! command -v "$python" >/dev/null 2>&1; then
    printf 'error: Python executable is required for JSON validation: %s\n' "$python" >&2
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

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/zmine-mirror-smoke.XXXXXX") || exit 1
[ -n "$work_dir" ] && [ -d "$work_dir" ] || exit 1
cleanup() {
    rm -f "$work_dir"/*.json "$work_dir"/*.err "$work_dir/manifest.tsv" \
        "$work_dir/expected-entries" "$work_dir/observed-entries"
    rmdir "$work_dir" 2>/dev/null || true
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

if [ -z "$manifest" ]; then
    manifest="$work_dir/manifest.tsv"
    if ! "$script_dir/select-mirror-smoke.sh" "$mmcif_root" >"$manifest"; then
        exit 2
    fi
elif [ ! -f "$manifest" ]; then
    printf 'error: manifest is not a file: %s\n' "$manifest" >&2
    exit 2
fi

tab=$(printf '\t')
failures=0
rows=0
previous=
: >"$work_dir/observed-entries"
printf 'entry_id\tstatus\texit_code\tblocks\tatom_rows\trelative_path\n'
while IFS="$tab" read -r entry_id expected_digest expected_bytes relative_path; do
    if [ "$entry_id" = "entry_id" ]; then
        continue
    fi
    if [ -z "$entry_id" ] || [ -z "$expected_digest" ] || [ -z "$expected_bytes" ] || [ -z "$relative_path" ]; then
        printf 'error: malformed manifest row after entry %s\n' "${previous:--}" >&2
        failures=$((failures + 1))
        continue
    fi
    case "$entry_id" in
        [0-9][a-z0-9][a-z0-9][a-z0-9]) ;;
        *)
            printf '%s\tinvalid_manifest\t-\t-\t-\t%s\n' "$entry_id" "$relative_path"
            printf 'error: invalid manifest entry ID: %s\n' "$entry_id" >&2
            failures=$((failures + 1))
            continue
            ;;
    esac
    shard=$(printf '%s' "$entry_id" | cut -c 2-3)
    expected_relative="$shard/$entry_id.cif.gz"
    case "$expected_digest" in
        *[!0-9a-f]*|'') invalid_inventory=1 ;;
        *) invalid_inventory=0 ;;
    esac
    case "$expected_bytes" in
        *[!0-9]*|'') invalid_inventory=1 ;;
    esac
    if [ "${#expected_digest}" -ne 64 ] || [ "$relative_path" != "$expected_relative" ]; then
        invalid_inventory=1
    fi
    if [ "$invalid_inventory" -ne 0 ]; then
        printf '%s\tinvalid_manifest\t-\t-\t-\t%s\n' "$entry_id" "$relative_path"
        printf 'error: invalid inventory fields for entry: %s\n' "$entry_id" >&2
        failures=$((failures + 1))
        continue
    fi
    if [ -n "$previous" ] && [ "$(printf '%s\n%s\n' "$previous" "$entry_id" | LC_ALL=C sort | head -n 1)" != "$previous" ]; then
        printf 'error: manifest entries are not sorted: %s then %s\n' "$previous" "$entry_id" >&2
        failures=$((failures + 1))
    fi
    previous=$entry_id
    rows=$((rows + 1))
    printf '%s\n' "$entry_id" >>"$work_dir/observed-entries"

    path="$mmcif_root/$relative_path"
    report_status=ok
    exit_code=0
    blocks=-
    atom_rows=-

    if [ ! -f "$path" ]; then
        report_status=missing
        exit_code=-
    else
        observed_bytes=$(wc -c <"$path" | tr -d '[:space:]')
        observed_digest=$(sha256_file "$path") || observed_digest=unavailable
        if [ "$observed_bytes" != "$expected_bytes" ]; then
            report_status=size_mismatch
            exit_code=-
        elif [ "$observed_digest" != "$expected_digest" ]; then
            report_status=checksum_mismatch
            exit_code=-
        else
            "$zmine_bin" inspect "$path" >"$work_dir/$entry_id.json" 2>"$work_dir/$entry_id.err"
            exit_code=$?
            if [ "$exit_code" -eq 0 ]; then
                metrics=$("$python" - "$work_dir/$entry_id.json" "$entry_id" \
                    2>>"$work_dir/$entry_id.err" <<'PY'
import json
import sys

path, expected_name = sys.argv[1:]
with open(path, encoding="utf-8") as stream:
    document = json.load(stream)
if document.get("schema_version") != 6:
    raise ValueError("unexpected inspect schema version")
blocks = document.get("blocks")
if not isinstance(blocks, list) or len(blocks) != 1:
    raise ValueError("expected exactly one data block")
if blocks[0].get("name", "").lower() != expected_name:
    raise ValueError("data block name does not match manifest entry")
summary = blocks[0].get("atom_site_summary")
if not isinstance(summary, dict) or not isinstance(summary.get("row_count"), int):
    raise ValueError("missing atom_site row count")
print(len(blocks), summary["row_count"])
PY
                )
                json_rc=$?
                if [ "$json_rc" -eq 0 ]; then
                    set -- $metrics
                    blocks=$1
                    atom_rows=$2
                else
                    report_status=invalid_json
                fi
            else
                case "$exit_code" in
                    1) report_status=internal_failure ;;
                    2) report_status=usage_failure ;;
                    3) report_status=input_failure ;;
                    4) report_status=data_failure ;;
                    5) report_status=database_failure ;;
                    *) report_status=unexpected_exit ;;
                esac
            fi
        fi
    fi

    if [ "$report_status" != ok ]; then
        failures=$((failures + 1))
        if [ -s "$work_dir/$entry_id.err" ]; then
            printf '%s: ' "$entry_id" >&2
            tr '\n\t' '  ' <"$work_dir/$entry_id.err" >&2
            printf '\n' >&2
        fi
    fi
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$entry_id" "$report_status" "$exit_code" "$blocks" "$atom_rows" "$relative_path"
done <"$manifest"

awk '
    /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
    { print tolower($1) }
' "$entries_file" >"$work_dir/expected-entries"
if ! cmp -s "$work_dir/expected-entries" "$work_dir/observed-entries"; then
    printf 'error: manifest entry IDs do not match the fixed smoke selection\n' >&2
    failures=$((failures + 1))
fi
if [ "$rows" -eq 0 ]; then
    printf 'error: manifest contains no entries\n' >&2
    exit 2
fi
if [ "$failures" -ne 0 ]; then
    printf 'error: mirror smoke errors: %s (manifest rows: %s)\n' "$failures" "$rows" >&2
    exit 1
fi
