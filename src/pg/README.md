# Vendored PostgreSQL client

This directory is zmine's PostgreSQL client. It started as a copy of
`N283T/pg.zig` at commit `e41ad975e51ef7d3c24a6b4531e01c0d1d94e705`, itself a
fork of `karlseguin/pg.zig`, and is now maintained here for zmine only. The
upstream fork is left unchanged.

`buffer.zig` comes from `karlseguin/buffer.zig` at commit
`a0de50267550666dc126051f672a8f0b55c44083`, without its pool.

Both are MIT licensed; see `LICENSE` and `LICENSE.buffer`.

## Removed from upstream

- `Pool`, `Listener` (LISTEN/NOTIFY), and the connection release hooks they
  needed. zmine opens one `Conn` per run.
- The metrics counters and the `metrics.zig` dependency.
- TLS and the OpenSSL bindings (`translate_c`, `openssl` build options).
  zmine connects over a Unix socket or TCP without encryption. A remote
  server that requires TLS is reached through an SSH tunnel; if native TLS
  becomes necessary, it should be built on `std.crypto.tls.Client` rather
  than OpenSSL.
- Connection URI parsing (`openAndAuthUri`); zmine reads the `PG*`
  environment variables itself.
- The `column_names` build option; result column names are off by default
  and enabled per query.

## Added for zmine

- `Conn.queryText` and `queryTextOpts` take parameters known only at run
  time, each bound as text, for the SQL `zmine serve` builds.
- `QueryOpts.text_results` asks for every result column in text format, so
  that a result of any type can be read as text (the SQL console).
- `QueryOpts.max_rows` sets the row limit of the Execute message; when it is
  reached the server suspends the portal and `Result.suspended` is set.
- `CopyIn.writeTuples` sends tuples already in binary COPY layout.

## Tests

The inline tests need a server set up the way `t.zig` expects: TCP on
127.0.0.1, trust for `postgres`, and password and SCRAM users that `t.zig`
creates. `pixi run test-pg` (`scripts/test-pg.sh`) starts one on a free port
and runs `zig build test-pg` against it; `t.port()` reads that port from
`PGPORT`. `zig build check` only compiles the tests.

## Send path

`CopyIn` copies each 64 KiB chunk once more into the connection's buffer to
frame it as a CopyData message. Sending the caller's bytes in place with
`writev` was tried on 2026-11-29 and made no difference to a rough timing
(12 large entries, 121 MB gzip: 3.1 s either way; parsing alone takes 1.5 s),
so the simpler path stays.
