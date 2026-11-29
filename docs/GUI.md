# GUI

Status: design, agreed with the owner on 2026-11-29. Nothing here is
implemented yet, and the HTTP API below is not a stable public interface
until the first phase ships.

This is goal 4 of the project. It waited until the database layer was
settled; schema version 26 is the starting point.

## Decisions

Decided with the owner on 2026-11-29:

1. **Users.** Members of one laboratory, in a browser, against a zmine
   database on a lab server. Running it on one's own machine is the same
   program bound to `127.0.0.1`. A public service in the manner of PDBj Mine
   is not a goal.
2. **Architecture.** A new subcommand, `zmine serve`, in Zig: an HTTP/JSON
   API over PostgreSQL plus the static front end, served from the same
   binary. No second language runtime is added to run it.
3. **First-version features.** All four: entry search and detail, a SQL
   console, compound structure search, and an operations page.
4. **Operations may write.** The operations page shows runs, warnings, and
   sources, and can also start `zmine sync`.
5. **Front end.** Plain HTML, CSS, and JavaScript with no build step,
   embedded in the binary with `@embedFile`. The Pixi environment stays the
   only toolchain.
6. **Authentication.** `zmine serve` does not authenticate. Access control
   is the network's (lab LAN, VPN) or a reverse proxy's.
7. **3D view.** The entry page embeds Mol* and shows the file the entry was
   loaded from.

## Consequences of decisions 4 and 6 together

A server with no authentication that can start a sync lets anyone who can
reach it rewrite the database from the mirror. A sync only reloads what the
mirror already holds, so it cannot inject data, but it costs time and I/O
and changes what everyone sees. The design therefore keeps writing opt-in:

- `zmine serve` binds `127.0.0.1` unless `--listen ADDR:PORT` says otherwise.
- The sync endpoints exist only with `--allow-sync DIR`, which also fixes
  the one mirror directory a sync may read. The browser never sends a path.
- At most one sync started by the server runs at a time; a second request
  is refused with 409. Write transactions to one schema are already
  serialized on the metadata row (`POSTGRES_LIFECYCLE.md`), but a sync is
  many transactions, so a sync started from the CLI meanwhile can still
  interleave with it. Whether sync should take a schema-wide advisory lock
  for its whole run is to be decided with phase 4.

Open for the owner: whether `--allow-sync` together with a non-loopback
`--listen` should require a further flag, or whether a warning on start is
enough.

## Connections and roles

`zmine serve` holds two kinds of connection.

- **Read connections** (`--read-url`, default the ordinary connection
  settings) serve every page and the SQL console. They should use a role
  with `SELECT` only on the zmine schemas; `POSTGRES_LIFECYCLE.md` will give
  the statements to create it. Every request runs in a `BEGIN READ ONLY`
  transaction with a `statement_timeout`. The role, not the transaction mode,
  is the guard for the SQL console, because a session can change its own
  transaction settings.
- **The sync job** runs `zmine sync` as a child process of the same
  executable, with the ordinary write connection. A child keeps a long load
  out of the server's address space, reuses the CLI's cancellation and exit
  codes unchanged, and its JSON output is already deterministic. Cancelling
  from the page sends the child `SIGINT`, which stops at an input boundary
  (`CLI_CONTRACT.md`).

The vendored client (`src/pg/`) opens one connection per `Conn`; the server
keeps a small fixed pool of read connections (`--pool N`, default 4).

## Schemas

A database can hold several zmine schemas: entry layouts and a chem layout
(`POSTGRES_LIFECYCLE.md#layouts`). `zmine serve --schema NAME` names the
entry schema the pages use and `--chem-schema NAME` the chem schema; either
may be omitted, and the pages that need it are then hidden. The server reads
`zmine_schema_metadata` at start and refuses a schema whose version it does
not support, as `load` does.

## Pages

### Entry search and detail

- Search by PDB ID (either form, through `zmine_pdbid`), by title and
  keyword text, and by filters over the summaries: experimental method,
  resolution, release date, number of chains, entities, and assemblies,
  polymer types, and presence of ligands. The result is a paged table.
- The entry page shows the summaries (`zmine_atom_site_summary`,
  `zmine_chain_summary`, `zmine_entity_summary`, `zmine_assembly_summary`,
  and the views over category tables that exist), the block's provenance
  (`zmine_block_source`, the run that loaded it, its warnings), and a list
  of the selected categories that have rows for the entry; each opens as a
  table.
- Mol* shows the source file (see "Structure files").

Which filters come first is to be settled with the owner while building
phase 1; they decide which indexes the summary tables need, which is the
reason for building this page before the others.

### SQL console

Mine's own model: a text box, one read-only statement, a result table, and
CSV download. The statement goes through the extended query protocol, which
accepts only one statement. Rows are capped (`--max-rows`, default 10,000)
and the cap is shown when it is hit; CSV download streams without the cap,
within the statement timeout.

### Compound structure search

Needs the chem schema and the zchem extension; without the extension the
page says so and offers name and ID search only. Substructure (SMILES or
SMARTS) and similarity (Tanimoto on Morgan fingerprints) over
`zmine_chem_mol`, using the queries in `CHEM_DOMAIN.md#search-with-the-zchem-extension`.
A hit lists the entries that contain the component, through the entry
schema's `pdbx_entity_nonpoly` and `chem_comp`, when those categories are
selected. A structure editor is not in the first version; the query is
typed as SMILES.

### Operations

- Runs (`zmine_import_run`, `zmine_sync_run`) with their counts, the changes
  of a sync (`zmine_sync_change`), and warnings by run and by entry.
- The schema's profile and category selection (`zmine_profile`,
  `zmine_schema_metadata`).
- With `--allow-sync`, a button that starts a sync, its progress, and a
  cancel button. Progress comes from the child's output; `zmine sync` gains
  `--progress` snapshots in the form manifest loads already use.

## Structure files

Mol* fetches `GET /api/entries/{pdbid}/file`, which streams the file named
in `zmine_block_source`, gzip as stored. The server serves only paths that
`zmine_block_source` records, so the endpoint cannot be used to read other
files. An entry loaded before schema version 23, or whose file has since
moved, has no file to show and the page says so.

Mol* is the prebuilt viewer bundle of the `molstar` npm package, vendored
under `web/vendor/molstar/` with its licence (MIT) and version, and
embedded like the rest of the front end so that the server works without
internet access. Updating it is copying a newer bundle; no Node toolchain is
needed to build zmine.

## HTTP API

JSON throughout, deterministic field order, errors as
`{"error": {"code": ..., "message": ...}}` with a matching status. A first
outline:

| Method and path | Purpose |
| --- | --- |
| `GET /` and static paths | the front end |
| `GET /api/info` | zmine version, schema names, versions, layouts, features present (zchem, sync) |
| `GET /api/entries?...` | search, paged |
| `GET /api/entries/{pdbid}` | summaries and provenance |
| `GET /api/entries/{pdbid}/categories/{name}` | one category's rows for the entry |
| `GET /api/entries/{pdbid}/file` | the source file |
| `POST /api/sql` | run one read-only statement; `Accept: text/csv` streams CSV |
| `GET /api/compounds?...` | name and ID search; `smiles=`, `smarts=`, `similar=` with zchem |
| `GET /api/compounds/{id}/entries` | entries containing a component |
| `GET /api/runs`, `GET /api/runs/{id}` | load and sync history |
| `GET /api/warnings?...` | warnings |
| `POST /api/sync`, `GET /api/sync`, `DELETE /api/sync` | start, watch, and cancel the sync job (with `--allow-sync`) |

Server-sent events for sync progress are an option once the polling
version works.

## Phases

1. `zmine serve` skeleton: HTTP server on `std.http.Server`, read pool,
   static front end, `/api/info`, entry search and detail without Mol*.
2. SQL console and the read-only role documentation.
3. Compound search.
4. Operations, read-only; then the sync job, `--allow-sync`, and
   `zmine sync --progress`.
5. Mol*.

Each phase ships with integration tests against the ephemeral PostgreSQL
(`pixi run test-integration`) that call the API over HTTP. Front-end
behaviour is checked by hand in a browser until it grows enough to need
more.

## Not in the first version

- Authentication, users, saved queries.
- Starting `load`, `import-sifts`, or a chem load from the page.
- A chemical structure editor.
- Per-residue or contact search (set aside with the summaries,
  `STRUCTURE_SUMMARY_CONTRACT.md`).
- Integration with `zig-mol-viewer`.
