#!/usr/bin/env bash

set -euo pipefail

if (( $# == 0 )); then
    echo "usage: $0 COMMAND [ARG ...]" >&2
    exit 64
fi

for tool in initdb pg_ctl createdb; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$0: required PostgreSQL tool not found: $tool" >&2
        exit 127
    fi
done

tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/zmine-test-postgres.XXXXXX")"
pgdata="$tmp_root/data"
socket_dir="$tmp_root/socket"
server_log="$tmp_root/postgres.log"
server_started=0

mkdir -m 700 "$pgdata" "$socket_dir"
: >"$server_log"

cleanup() {
    local status=$?
    local stop_failed=0

    trap - EXIT HUP INT TERM
    set +e

    if (( server_started )) || pg_ctl -D "$pgdata" status >/dev/null 2>&1; then
        if ! pg_ctl -D "$pgdata" -m fast -w stop >>"$server_log" 2>&1; then
            if ! pg_ctl -D "$pgdata" -m immediate -w stop >>"$server_log" 2>&1; then
                stop_failed=1
                status=1
                echo "$0: failed to stop ephemeral PostgreSQL" >&2
            fi
        fi
    fi

    if (( status != 0 )); then
        echo "--- ephemeral PostgreSQL log: $server_log ---" >&2
        cat "$server_log" >&2
        echo "--- end PostgreSQL log ---" >&2
    fi

    # Opt in when the on-disk cluster and log are needed for debugging. The
    # server is still stopped so the harness never deliberately leaks it.
    if [[ ${ZMINE_TEST_POSTGRES_KEEP:-0} == 1 ]] || (( stop_failed )); then
        echo "$0: retained test cluster at $tmp_root" >&2
    else
        rm -rf "$tmp_root"
    fi

    exit "$status"
}

trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

export PGHOST="$socket_dir"
export PGPORT=5432
export PGUSER=postgres
export PGDATABASE=postgres

initdb \
    -D "$pgdata" \
    --auth=trust \
    --no-locale \
    --encoding=UTF8 \
    --username="$PGUSER" >>"$server_log" 2>&1

# The socket directory is unique per invocation, and TCP is disabled. A fixed
# internal port therefore remains safe for parallel local test runs.
escaped_socket_dir=${socket_dir//\'/\'\'}
cat >>"$pgdata/postgresql.conf" <<EOF
listen_addresses = ''
unix_socket_directories = '$escaped_socket_dir'
port = $PGPORT
EOF

# A directory with an extension's lib/ and share/extension/, as `zig build
# pg` of zchem leaves in zig-out/pg, makes that extension installable.
if [[ -n ${ZMINE_TEST_EXTENSION_DIR:-} ]]; then
    extension_dir=$(cd "$ZMINE_TEST_EXTENSION_DIR" && pwd)
    escaped_extension_dir=${extension_dir//\'/\'\'}
    cat >>"$pgdata/postgresql.conf" <<EOF
extension_control_path = '$escaped_extension_dir/share:\$system'
dynamic_library_path = '$escaped_extension_dir/lib:\$libdir'
EOF
fi

pg_ctl -D "$pgdata" -l "$server_log" -w start >>"$server_log" 2>&1
server_started=1

createdb zmine_test >>"$server_log" 2>&1
export PGDATABASE=zmine_test

"$@"
