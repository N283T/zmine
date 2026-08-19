#!/usr/bin/env bash
# Reproducible raw-sample driver for the provisional ingest-bench executable.
# Building, fixture verification, cache preparation, warmup, statistics, and
# metadata capture are all outside the measured child-process intervals.

set -euo pipefail

repo_root=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo_root"
original_args=("$@")

repetitions=10
cache_state=warm
output_dir=""
benchmark_exe=""
declare -a input_kinds=()
declare -a input_values=()

usage() {
    cat <<'EOF'
usage: scripts/bench-ingest.sh [OPTIONS]

options:
  --fixture PATH          Add a plain .cif or .cif.gz workload (repeatable)
  --generated ROWS        Add a generated atom_site workload (repeatable)
  --repetitions N         Measured fresh-process samples per workload (default: 10)
  --cache-state LABEL     warm or uncontrolled (default: warm)
  --output DIR            Result directory (default: bench-results/ingest-UTC)
  --exe PATH              Prebuilt ReleaseFast ingest-bench executable
  -h, --help              Show this help

With no workload options, the five canonical compressed fixtures are used.
The driver makes no performance claim; it preserves raw samples and metadata.
EOF
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 2
}

while (($#)); do
    case "$1" in
        --fixture)
            (($# >= 2)) || die "--fixture requires a path"
            input_kinds+=(fixture)
            input_values+=("$2")
            shift 2
            ;;
        --generated)
            (($# >= 2)) || die "--generated requires a row count"
            [[ $2 =~ ^[1-9][0-9]*$ ]] || die "generated rows must be a positive integer"
            input_kinds+=(generated)
            input_values+=("$2")
            shift 2
            ;;
        --repetitions)
            (($# >= 2)) || die "--repetitions requires a count"
            [[ $2 =~ ^[1-9][0-9]*$ ]] || die "repetitions must be a positive integer"
            repetitions=$2
            shift 2
            ;;
        --cache-state)
            (($# >= 2)) || die "--cache-state requires warm or uncontrolled"
            [[ $2 == warm || $2 == uncontrolled ]] || die "cache state must be warm or uncontrolled"
            cache_state=$2
            shift 2
            ;;
        --output)
            (($# >= 2)) || die "--output requires a directory"
            output_dir=$2
            shift 2
            ;;
        --exe)
            (($# >= 2)) || die "--exe requires a path"
            benchmark_exe=$2
            shift 2
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
done

if ((${#input_kinds[@]} == 0)); then
    for entry in 1crn 1d3z 1ubq 4hhb 5pti; do
        input_kinds+=(fixture)
        input_values+=("tests/fixtures/pdb/$entry.cif.gz")
    done
fi

timestamp_utc=$(date -u '+%Y%m%dT%H%M%SZ')
if [[ -z $output_dir ]]; then
    output_dir="bench-results/ingest-$timestamp_utc"
fi
if [[ -e $output_dir ]]; then
    [[ -d $output_dir ]] || die "output exists and is not a directory: $output_dir"
    [[ -z $(find "$output_dir" -mindepth 1 -maxdepth 1 -print -quit) ]] ||
        die "output directory must be empty: $output_dir"
else
    mkdir -p "$output_dir"
fi
mkdir -p "$output_dir/time" "$output_dir/workloads"
output_abs=$(cd "$output_dir" && pwd)
output_git_prefix=""
case "$output_abs/" in
    "$repo_root/"*) output_git_prefix=${output_abs#"$repo_root/"} ;;
esac

if [[ -z $benchmark_exe ]]; then
    mkdir -p .zig-cache/bench-driver
    benchmark_exe="$repo_root/.zig-cache/bench-driver/ingest-bench"
    build_command='zig build-exe -OReleaseFast --dep zmine --dep large_cif -Mroot=benchmarks/ingest_bench.zig -Mzmine=src/root.zig -Mlarge_cif=tools/generate_large_cif.zig -femit-bin=.zig-cache/bench-driver/ingest-bench'
    printf '%s\n' "$build_command" >"$output_dir/build-command.txt"
    if ! zig build-exe -OReleaseFast \
        --dep zmine --dep large_cif \
        -Mroot=benchmarks/ingest_bench.zig \
        -Mzmine=src/root.zig \
        -Mlarge_cif=tools/generate_large_cif.zig \
        -femit-bin="$benchmark_exe" >"$output_dir/build.stdout" 2>"$output_dir/build.stderr"; then
        printf 'error: ReleaseFast benchmark build failed; see %s\n' "$output_dir/build.stderr" >&2
        exit 1
    fi
else
    case "$benchmark_exe" in
        /*) ;;
        *) benchmark_exe="$repo_root/$benchmark_exe" ;;
    esac
    build_command='external prebuilt executable supplied with --exe'
    printf '%s\n' "$build_command" >"$output_dir/build-command.txt"
fi
[[ -x $benchmark_exe ]] || die "benchmark executable is not executable: $benchmark_exe"

sha256_file() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 "$1" | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$1" | awk '{print $1}'
    else
        printf 'unavailable'
    fi
}

sha256_stdin() {
    if command -v shasum >/dev/null 2>&1; then
        shasum -a 256 | awk '{print $1}'
    elif command -v sha256sum >/dev/null 2>&1; then
        sha256sum | awk '{print $1}'
    else
        cat >/dev/null
        printf 'unavailable'
    fi
}

verify_corpus() {
    local manifest=tests/fixtures/pdb/SHA256SUMS
    if [[ ! -f $manifest ]]; then
        printf 'manifest missing: %s\n' "$manifest"
        return 1
    fi
    if command -v shasum >/dev/null 2>&1; then
        (cd tests/fixtures/pdb && shasum -a 256 -c SHA256SUMS)
    elif command -v sha256sum >/dev/null 2>&1; then
        (cd tests/fixtures/pdb && sha256sum -c SHA256SUMS)
    else
        printf 'no SHA-256 verifier available\n'
        return 1
    fi
}

if ! verify_corpus >"$output_dir/corpus-verification.txt" 2>&1; then
    printf 'error: canonical corpus checksum verification failed\n' >&2
    exit 1
fi
cp tests/fixtures/pdb/SHA256SUMS "$output_dir/corpus-SHA256SUMS"

git_commit=$(git rev-parse HEAD 2>/dev/null || printf unknown)
git_branch=$(git branch --show-current 2>/dev/null || printf unknown)
git_status=$(git status --porcelain=v1 --untracked-files=all 2>/dev/null | awk -v prefix="$output_git_prefix/" '
    { path = substr($0, 4) }
    prefix == "/" || index(path, prefix) != 1 { print }
')
if [[ -n $git_status ]]; then
    git_state=dirty
    git_diff_hash=$({
        git diff --binary HEAD 2>/dev/null || true
        while IFS= read -r path; do
            if [[ -n $output_git_prefix && $path == "$output_git_prefix/"* ]]; then
                continue
            fi
            printf '\nUNTRACKED %s\n' "$path"
            cat "$path"
        done < <(git ls-files --others --exclude-standard | LC_ALL=C sort)
    } | sha256_stdin)
else
    git_state=clean
    git_diff_hash=none
fi

os_name=$(uname -s)
case "$os_name" in
    Darwin)
        time_flag=-l
        rss_unit=bytes
        os_version=$(sw_vers -productVersion 2>/dev/null || printf unknown)
        cpu_model=$(sysctl -n machdep.cpu.brand_string 2>/dev/null || printf unknown)
        logical_cores=$(sysctl -n hw.logicalcpu 2>/dev/null || printf unknown)
        physical_cores=$(sysctl -n hw.physicalcpu 2>/dev/null || printf unknown)
        installed_memory_bytes=$(sysctl -n hw.memsize 2>/dev/null || printf unknown)
        power_state=$(pmset -g batt 2>/dev/null | tr '\n' ' ' || printf unknown)
        ;;
    Linux)
        time_flag=-v
        rss_unit=kibibytes
        os_version=$(awk -F= '$1=="PRETTY_NAME" {gsub(/^"|"$/, "", $2); print $2}' /etc/os-release 2>/dev/null || printf unknown)
        cpu_model=$(awk -F: '/model name/ {sub(/^ /, "", $2); print $2; exit}' /proc/cpuinfo 2>/dev/null || printf unknown)
        logical_cores=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf unknown)
        physical_cores=$(if command -v lscpu >/dev/null 2>&1; then lscpu -p=socket,core | awk -F, '!/^#/ {print $1 "," $2}' | LC_ALL=C sort -u | wc -l | tr -d ' '; else printf unknown; fi)
        installed_memory_bytes=$(awk '/MemTotal:/ {printf "%.0f", $2*1024}' /proc/meminfo 2>/dev/null || printf unknown)
        power_state=unknown
        ;;
    *) die "unsupported OS for RSS normalization: $os_name" ;;
esac

pixi_version=$(pixi --version 2>/dev/null || printf unavailable)
pixi_lock_sha256=$(if [[ -f pixi.lock ]]; then sha256_file pixi.lock; else printf missing; fi)
benchmark_sha256=$(sha256_file "$benchmark_exe")
target_triple=$(zig env 2>/dev/null | sed -n 's/^[[:space:]]*\.target = "\([^"]*\)".*/\1/p' | head -1)
[[ -n $target_triple ]] || target_triple=unknown

{
    printf 'timestamp_utc=%s\n' "$timestamp_utc"
    printf 'local_timezone=%s %s\n' "$(date '+%Z')" "$(date '+%z')"
    printf 'git_commit=%s\n' "$git_commit"
    printf 'git_branch=%s\n' "$git_branch"
    printf 'git_state=%s\n' "$git_state"
    printf 'git_diff_sha256=%s\n' "$git_diff_hash"
    printf 'zig_version=%s\n' "$(zig version)"
    printf 'optimization=ReleaseFast\n'
    printf 'target=%s\n' "$target_triple"
    printf 'cpu_features=compiler_default\n'
    printf 'pixi_version=%s\n' "$pixi_version"
    printf 'pixi_lock_sha256=%s\n' "$pixi_lock_sha256"
    printf 'os=%s\n' "$os_name"
    printf 'os_version=%s\n' "$os_version"
    printf 'kernel=%s\n' "$(uname -r)"
    printf 'architecture=%s\n' "$(uname -m)"
    printf 'cpu_model=%s\n' "$cpu_model"
    printf 'logical_cores=%s\n' "$logical_cores"
    printf 'physical_cores=%s\n' "$physical_cores"
    printf 'installed_memory_bytes=%s\n' "$installed_memory_bytes"
    printf 'power_state=%s\n' "$power_state"
    printf 'cache_state=%s\n' "$cache_state"
    printf 'repetitions=%s\n' "$repetitions"
    printf 'warmups_per_workload=1\n'
    printf 'concurrency=1\n'
    printf 'allocator=smp_allocator\n'
    printf 'rss_source=/usr/bin/time %s\n' "$time_flag"
    printf 'rss_raw_unit=%s\n' "$rss_unit"
    printf 'benchmark_executable=%s\n' "$benchmark_exe"
    printf 'benchmark_executable_sha256=%s\n' "$benchmark_sha256"
    printf 'build_command=%s\n' "$build_command"
    printf 'driver_command='
    printf '%q ' "$0" "${original_args[@]}"
    printf '\n'
    printf 'environment_ZIG_GLOBAL_CACHE_DIR=%s\n' "${ZIG_GLOBAL_CACHE_DIR:-unset}"
    printf 'environment_ZIG_LOCAL_CACHE_DIR=%s\n' "${ZIG_LOCAL_CACHE_DIR:-unset}"
} >"$output_dir/metadata.txt"

printf 'workload_id\tkind\tvalue\tsha256\tinput_bytes\n' >"$output_dir/inputs.tsv"
for ((index = 0; index < ${#input_kinds[@]}; index++)); do
    if [[ ${input_kinds[index]} == fixture ]]; then
        [[ -f ${input_values[index]} ]] || die "fixture is not a file: ${input_values[index]}"
        input_sha=$(sha256_file "${input_values[index]}")
        input_bytes=$(wc -c <"${input_values[index]}" | tr -d '[:space:]')
    else
        input_sha=-
        input_bytes=-
    fi
    printf '%03d\t%s\t%s\t%s\t%s\n' "$((index + 1))" "${input_kinds[index]}" \
        "${input_values[index]}" "$input_sha" "$input_bytes" >>"$output_dir/inputs.tsv"
done

# A warm cache is established explicitly by pre-reading the exact fixture
# workloads once, in input order. Generated inputs have no filesystem cache.
if [[ $cache_state == warm ]]; then
    for ((index = 0; index < ${#input_kinds[@]}; index++)); do
        if [[ ${input_kinds[index]} == fixture ]]; then
            cat "${input_values[index]}" >/dev/null
        fi
    done
fi

printf 'workload_id,sample_index,cache_state,peak_rss_bytes,atom_rows,elapsed_ns,rows_per_second\n' >"$output_dir/raw.csv"
: >"$output_dir/raw.ndjson"
printf 'workload_id\tphase\tsample_index\treason\n' >"$output_dir/failures.tsv"
printf 'workload_id,cache_state,requested_samples,successful_samples,min_elapsed_ns,median_elapsed_ns,p90_elapsed_ns,max_elapsed_ns,min_rows_per_second,median_rows_per_second,p90_rows_per_second,max_rows_per_second,min_peak_rss_bytes,median_peak_rss_bytes,p90_peak_rss_bytes,max_peak_rss_bytes\n' >"$output_dir/summary.csv"
: >"$output_dir/summary.ndjson"

extract_number() {
    local field=$1 file=$2
    sed -n "s/.*\"$field\":\([0-9][0-9]*\).*/\1/p" "$file" | head -1
}

normalize_rss() {
    local file=$1 value
    case "$os_name" in
        Darwin)
            value=$(awk '/maximum resident set size/ {print $1; exit}' "$file")
            ;;
        Linux)
            value=$(awk -F: '/Maximum resident set size \(kbytes\)/ {gsub(/^[ \t]+/, "", $2); printf "%.0f", $2 * 1024; exit}' "$file")
            ;;
    esac
    [[ $value =~ ^[0-9]+$ ]] || return 1
    printf '%s\n' "$value"
}

stats() {
    # nearest-rank p90; arithmetic median for even sample counts
    LC_ALL=C sort -n "$1" | awk '
        { values[NR] = $1 }
        END {
            n = NR
            if (n == 0) exit 1
            if (n % 2) median = values[(n + 1) / 2]
            else median = (values[n / 2] + values[n / 2 + 1]) / 2
            p90_index = int((9 * n + 9) / 10)
            printf "%.0f\t%.1f\t%.0f\t%.0f\n", values[1], median, values[p90_index], values[n]
        }
    '
}

had_failure=0
for ((index = 0; index < ${#input_kinds[@]}; index++)); do
    workload_id=$(printf '%03d' "$((index + 1))")
    kind=${input_kinds[index]}
    value=${input_values[index]}
    workload_dir="$output_dir/workloads/$workload_id"
    mkdir -p "$workload_dir"
    : >"$workload_dir/elapsed_ns.txt"
    : >"$workload_dir/rows_per_second.txt"
    : >"$workload_dir/peak_rss_bytes.txt"

    if [[ $kind == fixture ]]; then
        command_args=(--format json --fixture "$value")
    else
        command_args=(--format json --generated "$value")
    fi
    printf '%q ' "$benchmark_exe" "${command_args[@]}" >"$workload_dir/command.txt"
    printf '\n' >>"$workload_dir/command.txt"

    # Excluded fresh-process warmup.
    if ! "$benchmark_exe" "${command_args[@]}" >"$workload_dir/warmup.ndjson" 2>"$workload_dir/warmup.stderr"; then
        printf '%s\twarmup\t0\tbenchmark exited nonzero\n' "$workload_id" >>"$output_dir/failures.tsv"
        had_failure=1
        continue
    fi

    for ((sample = 1; sample <= repetitions; sample++)); do
        measurement_file="$workload_dir/sample-$(printf '%03d' "$sample").ndjson"
        time_file="$output_dir/time/$workload_id-$(printf '%03d' "$sample").txt"
        if ! /usr/bin/time "$time_flag" "$benchmark_exe" "${command_args[@]}" >"$measurement_file" 2>"$time_file"; then
            printf '%s\tmeasured\t%d\tbenchmark exited nonzero\n' "$workload_id" "$sample" >>"$output_dir/failures.tsv"
            had_failure=1
            continue
        fi

        if [[ $(wc -l <"$measurement_file" | tr -d ' ') != 1 ]] ||
            [[ $(head -c 1 "$measurement_file") != "{" ]] ||
            [[ $(tail -c 2 "$measurement_file") != "}" ]]; then
            printf '%s\tmeasured\t%d\tmeasurement is not one JSON object\n' "$workload_id" "$sample" >>"$output_dir/failures.tsv"
            had_failure=1
            continue
        fi

        elapsed_ns=$(extract_number elapsed_ns "$measurement_file")
        atom_rows=$(extract_number atom_rows "$measurement_file")
        rows_per_second=$(extract_number rows_per_second "$measurement_file")
        peak_rss_bytes=$(normalize_rss "$time_file" || true)
        if [[ ! $elapsed_ns =~ ^[0-9]+$ || ! $atom_rows =~ ^[0-9]+$ || ! $rows_per_second =~ ^[0-9]+$ || ! $peak_rss_bytes =~ ^[0-9]+$ ]]; then
            printf '%s\tmeasured\t%d\tinvalid measurement or RSS output\n' "$workload_id" "$sample" >>"$output_dir/failures.tsv"
            had_failure=1
            continue
        fi

        measurement=$(cat "$measurement_file")
        printf '{"workload_id":"%s","sample_index":%d,"cache_state":"%s","peak_rss_bytes":%s,"measurement":%s}\n' \
            "$workload_id" "$sample" "$cache_state" "$peak_rss_bytes" "$measurement" >>"$output_dir/raw.ndjson"
        printf '%s,%d,%s,%s,%s,%s,%s\n' \
            "$workload_id" "$sample" "$cache_state" "$peak_rss_bytes" "$atom_rows" "$elapsed_ns" "$rows_per_second" >>"$output_dir/raw.csv"
        printf '%s\n' "$elapsed_ns" >>"$workload_dir/elapsed_ns.txt"
        printf '%s\n' "$rows_per_second" >>"$workload_dir/rows_per_second.txt"
        printf '%s\n' "$peak_rss_bytes" >>"$workload_dir/peak_rss_bytes.txt"
    done

    successful_samples=$(wc -l <"$workload_dir/elapsed_ns.txt" | tr -d ' ')
    if ((successful_samples == 0)); then
        continue
    fi
    IFS=$'\t' read -r elapsed_min elapsed_median elapsed_p90 elapsed_max < <(stats "$workload_dir/elapsed_ns.txt")
    IFS=$'\t' read -r rate_min rate_median rate_p90 rate_max < <(stats "$workload_dir/rows_per_second.txt")
    IFS=$'\t' read -r rss_min rss_median rss_p90 rss_max < <(stats "$workload_dir/peak_rss_bytes.txt")
    printf '%s,%s,%d,%d,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$workload_id" "$cache_state" "$repetitions" "$successful_samples" \
        "$elapsed_min" "$elapsed_median" "$elapsed_p90" "$elapsed_max" \
        "$rate_min" "$rate_median" "$rate_p90" "$rate_max" \
        "$rss_min" "$rss_median" "$rss_p90" "$rss_max" >>"$output_dir/summary.csv"
    printf '{"workload_id":"%s","cache_state":"%s","requested_samples":%d,"successful_samples":%d,"elapsed_ns":{"min":%s,"median":%s,"p90":%s,"max":%s},"rows_per_second":{"min":%s,"median":%s,"p90":%s,"max":%s},"peak_rss_bytes":{"min":%s,"median":%s,"p90":%s,"max":%s}}\n' \
        "$workload_id" "$cache_state" "$repetitions" "$successful_samples" \
        "$elapsed_min" "$elapsed_median" "$elapsed_p90" "$elapsed_max" \
        "$rate_min" "$rate_median" "$rate_p90" "$rate_max" \
        "$rss_min" "$rss_median" "$rss_p90" "$rss_max" >>"$output_dir/summary.ndjson"
done

printf 'benchmark artifacts: %s\n' "$output_dir"
exit "$had_failure"
