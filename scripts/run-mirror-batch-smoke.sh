#!/bin/sh
# Compare deterministic manifest inspection at jobs=1,4,8.

set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mirror=${1:-${PDB_MIRROR_ROOT:-/Users/nagaet/pdb}}
sample_count=${2:-100}
zmine_bin=${ZMINE_BIN:-$script_dir/../zig-out/bin/zmine}
python=${PYTHON:-python3}
timeout_seconds=${ZMINE_MIRROR_BATCH_TIMEOUT_SECONDS:-300}

case "$timeout_seconds" in
    *[!0-9]*|'')
        printf 'error: timeout must be a positive integer: %s\n' "$timeout_seconds" >&2
        exit 2
        ;;
esac
if [ "$timeout_seconds" -eq 0 ]; then
    printf 'error: timeout must be positive\n' >&2
    exit 2
fi
if [ ! -x "$zmine_bin" ]; then
    printf 'error: zmine executable is missing: %s\n' "$zmine_bin" >&2
    exit 2
fi
if ! command -v "$python" >/dev/null 2>&1; then
    printf 'error: Python executable is required for semantic validation: %s\n' "$python" >&2
    exit 2
fi

work_dir=$(mktemp -d "${TMPDIR:-/tmp}/zmine-mirror-batch.XXXXXX")
active_pid=
watchdog_pid=
cleanup() {
    if [ -n "$active_pid" ] && kill -0 "$active_pid" 2>/dev/null; then
        kill -TERM "$active_pid" 2>/dev/null || true
        sleep 1
        kill -KILL "$active_pid" 2>/dev/null || true
        wait "$active_pid" 2>/dev/null || true
    fi
    if [ -n "$watchdog_pid" ] && kill -0 "$watchdog_pid" 2>/dev/null; then
        kill "$watchdog_pid" 2>/dev/null || true
        wait "$watchdog_pid" 2>/dev/null || true
    fi
    if [ -n "$work_dir" ] && [ -d "$work_dir" ]; then
        rm -f "$work_dir"/*
        rmdir "$work_dir" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

manifest="$work_dir/manifest.txt"
if ! "$script_dir/select-mirror-batch-smoke.sh" "$mirror" "$sample_count" \
    >"$manifest" 2>"$work_dir/selection.txt"; then
    cat "$work_dir/selection.txt" >&2
    exit 1
fi
selected_count=$(wc -l <"$manifest" | tr -d '[:space:]')
if [ "$selected_count" -ne "$sample_count" ]; then
    printf 'error: selector emitted %s paths; expected %s\n' \
        "$selected_count" "$sample_count" >&2
    exit 1
fi

classify_exit() {
    case "$1" in
        0) printf success ;;
        1) printf internal ;;
        2) printf usage ;;
        3) printf input ;;
        4) printf data ;;
        5) printf database ;;
        124) printf timeout ;;
        *) printf unexpected ;;
    esac
}

run_one() {
    jobs=$1
    output="$work_dir/jobs-$jobs.ndjson"
    errors="$work_dir/jobs-$jobs.stderr"
    timeout_marker="$work_dir/jobs-$jobs.timeout"

    "$zmine_bin" inspect --manifest "$manifest" --jobs "$jobs" \
        >"$output" 2>"$errors" &
    active_pid=$!
    (
        trap - 0 HUP INT TERM
        sleep "$timeout_seconds"
        if kill -0 "$active_pid" 2>/dev/null; then
            : >"$timeout_marker"
            kill -TERM "$active_pid" 2>/dev/null || true
            sleep 2
            kill -KILL "$active_pid" 2>/dev/null || true
        fi
    ) &
    watchdog_pid=$!

    if wait "$active_pid"; then
        status=0
    else
        status=$?
    fi
    kill "$watchdog_pid" 2>/dev/null || true
    wait "$watchdog_pid" 2>/dev/null || true
    watchdog_pid=
    if kill -0 "$active_pid" 2>/dev/null; then
        printf 'error: jobs=%s left process %s running\n' "$jobs" "$active_pid" >&2
        kill -KILL "$active_pid" 2>/dev/null || true
        wait "$active_pid" 2>/dev/null || true
        status=1
    fi
    active_pid=

    if [ -f "$timeout_marker" ]; then
        status=124
    fi
    if [ "$status" -ne 0 ]; then
        printf 'error: jobs=%s exit=%s classification=%s\n' \
            "$jobs" "$status" "$(classify_exit "$status")" >&2
        if [ "$status" -eq 124 ]; then
            completed=$(grep -c '"type":"inspect_result"' "$output" 2>/dev/null || true)
            next_line=$((completed + 1))
            next_source=$(sed -n "${next_line}p" "$manifest")
            if [ -n "$next_source" ]; then
                printf 'error: jobs=%s first_unreported_ordinal=%s id=%s\n' \
                    "$jobs" "$completed" "$next_source" >&2
            fi
        fi
        if [ -s "$errors" ]; then
            cat "$errors" >&2
        fi
        return 1
    fi
    if [ -s "$errors" ]; then
        printf 'error: jobs=%s emitted diagnostics despite exit 0\n' "$jobs" >&2
        cat "$errors" >&2
        return 1
    fi
    return 0
}

for jobs in 1 4 8; do
    if ! run_one "$jobs"; then
        exit 1
    fi
done

if ! "$python" - "$manifest" \
    "$work_dir/jobs-1.ndjson" "$work_dir/jobs-4.ndjson" "$work_dir/jobs-8.ndjson" <<'PY'
import hashlib
import json
import sys

manifest_path, *output_paths = sys.argv[1:]
with open(manifest_path, encoding="utf-8") as stream:
    sources = [line.rstrip("\n") for line in stream if line.strip()]

baseline = None
for jobs, output_path in zip((1, 4, 8), output_paths):
    try:
        with open(output_path, encoding="utf-8") as stream:
            records = [json.loads(line) for line in stream if line.strip()]
    except Exception as error:
        raise SystemExit(f"classification=invalid_json jobs={jobs}: {error}")

    if len(records) != len(sources) + 1:
        raise SystemExit(
            f"classification=record_count jobs={jobs} "
            f"expected={len(sources) + 1} observed={len(records)}"
        )

    atom_rows = 0
    block_count = 0
    for ordinal, (source, record) in enumerate(zip(sources, records[:-1])):
        if record.get("type") != "inspect_result":
            raise SystemExit(
                f"classification=result_type jobs={jobs} id={source} ordinal={ordinal}"
            )
        if record.get("ordinal") != ordinal or record.get("source") != source:
            raise SystemExit(
                f"classification=result_order jobs={jobs} id={source} ordinal={ordinal}"
            )
        blocks = record.get("blocks")
        if not isinstance(blocks, list) or not blocks:
            raise SystemExit(
                f"classification=blocks jobs={jobs} id={source} ordinal={ordinal}"
            )
        block_count += len(blocks)
        for block in blocks:
            summary = block.get("atom_site_summary")
            row_count = summary.get("row_count") if isinstance(summary, dict) else None
            if not isinstance(row_count, int) or isinstance(row_count, bool) or row_count < 0:
                raise SystemExit(
                    f"classification=atom_summary jobs={jobs} id={source} ordinal={ordinal}"
                )
            atom_rows += row_count

    summary = records[-1]
    expected_summary = {
        "schema_version": 1,
        "type": "batch_summary",
        "command": "inspect",
        "manifest": manifest_path,
        "profile": "core-summary-v5",
        "on_conflict": None,
        "jobs": jobs,
        "total": len(sources),
        "completed": len(sources),
        "manifest_failed": False,
        "cancelled": False,
        "cancel_signal": None,
        "succeeded": len(sources),
        "input_failed": 0,
        "data_failed": 0,
        "database_failed": 0,
        "internal_failed": 0,
        "blocks_processed": block_count,
    }
    if summary != expected_summary:
        raise SystemExit(
            f"classification=batch_summary jobs={jobs} "
            f"expected={expected_summary!r} observed={summary!r}"
        )

    # jobs is the dimension under test and manifest is a random temporary path;
    # neither belongs in the cross-run semantic fingerprint.
    semantic = records[:-1] + [{
        key: value for key, value in summary.items()
        if key not in ("jobs", "manifest")
    }]
    encoded = json.dumps(
        semantic, ensure_ascii=False, sort_keys=True, separators=(",", ":")
    ).encode()
    digest = hashlib.sha256(encoded).hexdigest()
    if baseline is None:
        baseline = encoded
    elif encoded != baseline:
        for ordinal, (expected, observed) in enumerate(
            zip(json.loads(baseline), semantic)
        ):
            if expected != observed:
                source = sources[ordinal] if ordinal < len(sources) else "batch_summary"
                raise SystemExit(
                    f"classification=semantic_mismatch jobs={jobs} "
                    f"id={source} ordinal={ordinal}"
                )
        raise SystemExit(f"classification=semantic_mismatch jobs={jobs}")

    print(f"{jobs}\t{len(sources)}\t{block_count}\t{atom_rows}\t{digest}")
PY
then
    exit 1
fi

printf 'selection: '
cat "$work_dir/selection.txt"
