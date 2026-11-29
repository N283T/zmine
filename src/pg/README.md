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

## Tests

The inline tests expect upstream's test server: PostgreSQL on
`127.0.0.1:5432` with user `postgres`, password `postgres`, and password
authentication (see `t.zig`). `zig build check` compiles them, and
`zig build test-pg` runs them. zmine's own `pixi run test-integration`
exercises every path zmine uses.
