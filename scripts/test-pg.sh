#!/usr/bin/env bash
# Run the vendored PostgreSQL client's own tests (src/pg) against an
# ephemeral server set up the way they expect: TCP on 127.0.0.1, trust for
# postgres, and password / SCRAM users created by src/pg/t.zig.

set -euo pipefail

for tool in initdb pg_ctl; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        echo "$0: required PostgreSQL tool not found: $tool" >&2
        exit 127
    fi
done

tmp_root="$(mktemp -d "${TMPDIR:-/tmp}/zmine-test-pg.XXXXXX")"
pgdata="$tmp_root/data"
server_log="$tmp_root/postgres.log"

cleanup() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    pg_ctl -D "$pgdata" -m fast -w stop >>"$server_log" 2>&1
    if (( status != 0 )); then
        echo "--- ephemeral PostgreSQL log: $server_log ---" >&2
        cat "$server_log" >&2
    fi
    rm -rf "$tmp_root"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

# A free port chosen by the OS; the server binds it right after.
port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"

mkdir -m 700 "$pgdata"
initdb -D "$pgdata" --auth=trust --no-locale --encoding=UTF8 --username=postgres >"$server_log" 2>&1

cat >"$pgdata/pg_hba.conf" <<HBA
local   all     postgres                                 trust
host    all     postgres                  127.0.0.1/32   trust
host    all     pgz_user_clear            127.0.0.1/32   password
host    all     pgz_user_nopass           127.0.0.1/32   trust
host    all     pgz_user_scram_sha256     127.0.0.1/32   scram-sha-256
HBA

cat >>"$pgdata/postgresql.conf" <<CONF
listen_addresses = '127.0.0.1'
port = $port
unix_socket_directories = '$tmp_root'
fsync = off
timezone = 'UTC'
CONF

pg_ctl -D "$pgdata" -l "$server_log" -w start >>"$server_log" 2>&1

PGPORT="$port" zig build test-pg --summary all "$@"
