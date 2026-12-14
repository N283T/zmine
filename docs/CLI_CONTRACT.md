# Provisional CLI contract

> [!NOTE]
> The user guide is on the website: [Command line](https://n283t.github.io/zmine/docs/cli/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **operational, but not a stable public interface**.

The provisional CLI exposes single-file and bounded manifest commands for
exercising the native ingestion path. Two profiles are executable. The mmCIF
categories loaded as tables are chosen in a selection file that is always
named explicitly; nothing is discovered from the environment or the working
directory.

## Commands

```text
zmine inspect PATH [--profile NAME]
zmine load PATH [--profile NAME] [--categories FILE] [--schema NAME] [--plus DIR] [--on-conflict error|replace|sync]
zmine inspect --manifest FILE [--jobs N] [--progress] [--profile NAME]
zmine load --manifest FILE [--jobs N] [--progress] [--profile NAME] [--categories FILE] [--schema NAME] [--plus DIR] [--on-conflict error|replace|sync]
zmine import-sifts DIR [--schema NAME]
zmine profile show [NAME] [--categories FILE]
zmine survey --manifest FILE [--jobs N]
zmine sync DIR [--dry-run] [--json] [--jobs N] [--profile NAME] [--categories FILE] [--schema NAME] [--plus DIR] [--validation DIR] [--keep-removed] [--allow-many-removals] [--compare LIST | --reload-all] [--fetch SOURCE [--fetch-validation SOURCE] [--rsync PATH] [--rsync-arg ARG]...]
zmine relocate --from DIR --to DIR [--schema NAME] [--dry-run]
zmine serve [--listen ADDRESS:PORT] [--jobs N] [--schema NAME] [--max-rows N] [--chem-schema NAME] [--allow-sync DIR [--sync-user ROLE] [--sync-fetch SOURCE]] [--picture-cache DIR]
zmine mcp [--schema NAME] [--chem-schema NAME] [--max-rows N] [--max-output-bytes N]
```

`inspect` parses and transforms one PDBx/mmCIF input, then writes one compact
JSON object to standard output. The object contains a schema version, source
path, and, for each block, its name and its structure summaries. It does
not emit raw atom rows or category rows. Inspect document schema version 8
has, per block, `name` as written, `key` (the `pdbid` it is loaded under),
`extended_pdbid` (null when the name is not a PDB ID), `atom_site_summary` (null without `atom_site`), `chains`,
`entities`, `assemblies` (each with its `entities`), and `elements`, with
the fields of
[`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md).

`load` verifies/applies the provisional PostgreSQL schema and imports every
data block from one single-file input with binary COPY in one transaction. It
reads
the standard `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, and `PGPASSWORD`
environment variables. `--schema NAME` loads into the PostgreSQL schema
`NAME`, which is created if it does not exist; the name is quoted, so it may
be any identifier. Without it the target is the connection's current schema,
the first existing schema of the role's `search_path`. Entries and the
chemistry reference data go into different schemas of one database, for
example `--schema pdb` and `--profile chem-v1 --schema chem`.
Successful output is one compact JSON object containing
the committed import run ID, source path, profile, conflict policy, number of
loaded blocks, and `warnings`, the number of warnings stored for the run. A
value that does not fit its column type, or a data name outside the mmCIF
dictionary, is a warning and does not fail the load; see
[`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#import-provenance-and-warnings).

`profile show` emits the complete deterministic resolved record. The
implemented profiles are `core-summary-v6`, the default, for PDB entries and
`chem-v1` for the chemistry reference data; see
[`PROFILE_CONTRACT.md`](PROFILE_CONTRACT.md#3-current-implementation-profiles).
Unknown names fail before input or database access. With `--categories FILE` the record
lists the selected categories, exactly as a load with that file stores it.

## Category selection

`--categories FILE` names the mmCIF categories that `load` stores as tables,
one table per category; see
[`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#category-tables). Without the
option `core-summary-v6` loads the default set and `chem-v1` every category.

The file has one directive per line, applied in order to that starting set:

| Directive | Effect |
| --- | --- |
| `+NAME` | add the category |
| `-NAME` | remove the category; removing one that is not selected is allowed |
| `+*` | add every category that can be stored |
| `-*` | remove every category |

Category names are compared ASCII case-insensitively. Spaces and tabs around
a directive and after its sign are ignored, as are empty lines and lines
whose first non-space byte is `#`. So `-*` followed by `+entity` selects
exactly `entity`, and `+*` followed by `-atom_site_anisotrop` selects
everything but that category.

`atom_site` cannot be added: it is summarized, not stored as rows. `+*` does
not include it.

The default set is the 224 categories that occur in the PDB archive without
the eight listed in [`CATALOG.md`](CATALOG.md#default-set), which are
per-atom or per-residue listings and copies of chemical component
definitions, and 25 validation-report categories, 249 in all. `zmine profile show` prints it. A category of the eight is
loaded by adding it, for example `+pdbx_poly_seq_scheme`.

A file that cannot be read is an input error (exit 3). A line without a sign
or a name, a name that is not in the mmCIF dictionary, and `+atom_site` are
usage errors (exit 2) that name the file, the line, and the directive. Both
are reported before any input or database access. A file is limited to
1 MiB.

A database schema keeps the selection it was created with. A load whose
selection differs fails as a database error (exit 5,
`CategorySelectionMismatch`) and changes nothing.

A block is identified by its data block name, compared ASCII
case-insensitively. An input that opens the same name twice is a parse error
(exit 4) for both `inspect` and `load`, before any database work. The
database keys every table by `pdbid`, the name with ASCII letters
lower-cased, except that an extended PDB ID with a four-character ID inside
is keyed by that ID: the blocks `1ABC` and `pdb_00001abc` are both queried as
`pdbid = '1abc'`, or as `pdbid = zmine_pdbid('pdb_00001abc')`
([`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#block-identity)). JSON output
reports the name as written and the key.

Loading a block whose `pdbid` is already in the database fails by default.
`--on-conflict replace` performs a whole-block delete and binary COPY
replacement in one transaction; a failed replacement restores the previous
block. It is valid only for `load`. Replacement is unconditional: zmine does
not compare source revisions, so the caller decides which input should win by
choosing what to load and in which order.

`--on-conflict sync`, for chem layouts only, makes the blocks that came from
the input's source path equal the input, in one transaction: blocks whose
stored rows are unchanged are left alone, changed and new blocks are
written, and blocks of that source the input no longer has are deleted. The
load output reports `blocks_loaded` (written), `blocks_unchanged`, and
`blocks_deleted`; the last two are zero under the other policies. On the
CCD a first sync writes 49,613 blocks in 34 s and a sync with no change
takes 6.5 s. An entry schema refuses `sync` with `SyncRequiresChemLayout`,
because its summaries are not part of a block's stored rows.

Separate `load` processes may target the same database schema. Their input
transactions run one at a time, so each committed input is applied whole and
the last one to commit determines a replaced block.

Both commands accept plain CIF and single-member gzip-compressed CIF.
Compression is detected from a case-insensitive `.gz` suffix or gzip magic
bytes. A successful gzip run validates the member footer and physical end of
the compressed stream so truncation, concatenated members, and trailing bytes
are not silently accepted. Multi-member gzip support is deferred.

## SMILES and molecule search

A chem load writes the canonical SMILES of each component block with the
block; there is no separate command
([`CHEM_DOMAIN.md`](CHEM_DOMAIN.md#smiles)). After its inputs it brings
`zmine_chem_mol` up to date in one more transaction when the database has
the zchem extension. A single-path chem load adds `"molecules":M` to its
output object, and a manifest chem load writes
`{"schema_version":1,"type":"chem_molecules","molecules":M}` before its
`batch_summary`, also after failed inputs or a cancellation. `M` is the row
count of `zmine_chem_mol`, or `null` without the extension. Entry loads
have neither. A failure of that transaction exits 5; the inputs committed
before it stay loaded, and the next chem load brings the table up to date.

## Validation reports

`load --validation DIR` and `sync --validation DIR` add the selected
`pdbx_vrpt_*` categories of each entry's validation report found under
`DIR`; a report next to a beta-archive entry file is added without the
option. Where reports are looked for, which categories are taken, and how
a failure is reported (stage `validation`) are in
[`VALIDATION_REPORTS.md`](VALIDATION_REPORTS.md).

## Plus files

`load --plus DIR` adds, to each block, the selected categories of
`DIR/KEY-plus.json.gz`, a PDBj mmJSON plus file for the block key `KEY`;
see [`SIFTS.md`](SIFTS.md#plus-files). A block without such a file is loaded
as it is. A plus file that cannot be read, is malformed, names another
block, or repeats a category the entry has fails its input like an
unreadable input (exit 3; `input_failed` in a manifest) with
`plus failed (REASON)`. `--plus` with `inspect` is a usage error.

## SIFTS import

`import-sifts DIR` reads the SIFTS flat files in `DIR`, a copy of PDBe's
`sifts/flatfiles/tsv`, and in one transaction replaces the SIFTS tables of
the target schema with them; see [`SIFTS.md`](SIFTS.md). Each known file is
read as `NAME.tsv.gz` or `NAME.tsv`; other files are ignored. `--schema`
works as for `load`. Success prints
`{"source":"DIR","tables":[{"table":T,"source":"PATH","rows":N},...],"missing":[T,...]}`,
where `missing` lists the known tables without a file, which the import
leaves absent. A directory without any known file, or a file that cannot be
read or decompressed, exits 3; a wrong comment or header line, a row with
the wrong number of fields, or a value that does not fit its column exits 4
with `error: sifts: PATH:LINE: REASON[ COLUMN]`; database failures exit 5.
A failed import leaves the previous one in place.

## Relocate

`relocate --from DIR --to DIR` rewrites the recorded source paths under
`DIR` (the entry files and the files merged into them) to lie under the
other folder, after a mirror moved or a dump was restored on another
machine; see [`DUMP.md`](DUMP.md#zmine-relocate). `--schema` works as for
`load` but never creates the schema. `--dry-run` only counts. Success
prints `{"from":F,"to":T,"dry_run":B,"runs":N,"merged_files":M}`; a
relative folder or `/` exits 2, and a schema without zmine tables, a sync
in progress, or a database failure exits 5.

## Sync

`sync DIR` makes an entry schema match the entry files under the local
mirror folder `DIR`: it adds entries the database does not have, loads
again those whose file changed, and removes those loaded from under `DIR`
whose file is gone. `--fetch SOURCE` first brings `DIR` up to date with
`rsync` from a wwPDB site (`pdbj`, `rcsb`, `pdbe`), an rsync source, or a
folder; `--compare LIST` and `--reload-all` choose what counts as a
changed file. Its default output is a text report written for people;
`--json` writes one JSON document. The behavior, the safety limits, the
`zmine_sync_run` and `zmine_sync_change` record, and the JSON document are
described in [`SYNC.md`](SYNC.md). The exit code is 0 when every file
loaded, 2 when the removal limit stopped the run, 3 when `DIR` has no entry
files or cannot be read or the fetch failed (rsync missing or exiting with
a code other than 0 or 24; the database is then untouched), and otherwise that of the most severe failed file
(the order is 1, 5, 4, 3), or 130/143 when it was cancelled. A sync holds
an advisory lock on its schema while it runs; when another session holds
it, the sync changes nothing and exits with code 2 (JSON code
`sync_running`). A dry run takes no lock.

## Serve

`serve` serves the browser front end and its JSON API over one entry
schema, `--schema NAME` or the connection's current schema, until the
process is stopped. It listens on `--listen ADDRESS:PORT`, by default
`127.0.0.1:8080`; an IPv6 address is written in brackets, and port 0 takes
any free port. `--jobs N` (1 to 32, default 4) requests are answered at a
time, each by a worker with its own connection. Before listening it checks
that the schema is a zmine entry schema of the current version; once it
listens, the first line on standard output is the address, with the port
resolved. Every connection's transactions are read only and stopped after
30 seconds. `--max-rows N` (1 to 1,000,000, default 10,000) caps the rows
of a SQL console result shown as JSON. `--chem-schema NAME` adds the
compound pages over a chem schema, which must be a zmine chem layout of the
current version. `--allow-sync DIR` lets the operations page start `zmine
sync DIR` of the schema, as `--sync-user ROLE` when given, and with
`--sync-fetch SOURCE` first fetching DIR from SOURCE as `sync --fetch` does.
`--picture-cache DIR` keeps the entry pictures the server draws in `DIR`,
creating it, so that each is drawn once; without it each is drawn when it
is asked for. The pages and the API are described in [`GUI.md`](GUI.md).
The exit code is 2 for an invalid or occupied address and 5 when the
schema cannot be served.

## MCP

`mcp` answers Model Context Protocol messages, one JSON-RPC message per
line, on standard input and output until standard input ends, over one
entry schema (`--schema NAME` or the connection's current schema) and
optionally a chem schema (`--chem-schema NAME`), checked as `serve` checks
them. Its tools are read-only routes of `serve` and its SQL console.
`--max-rows N` (1 to 100,000, default 1,000) caps a `run_sql` answer and
`--max-output-bytes N` (1,000 to 10,000,000, default 100,000) any answer.
Standard output carries protocol messages only; a warning that the role may
write, and failures, go to standard error. The exit code is 0 when standard
input ends, 2 for invalid options, and 5 when the schema cannot be served.
The tools are described in [`MCP.md`](MCP.md).

## Survey

`survey` parses every input of a manifest with all categories selected except
`atom_site` and writes one compact JSON object to standard output. It opens
no database connection. It accepts only `--manifest` and `--jobs`; a path
argument or any other option is a usage error.

The object has `type: "category_survey"`, `schema_version` 3, and:

- `dictionary_version`, the mmCIF dictionary the catalog was generated from;
- `inputs`, with `total`, `completed`, `succeeded`, `input_failed`,
  `data_failed`, `internal_failed`, and `cancelled`;
- `blocks`, the data blocks of the inputs that succeeded;
- `block_bytes`, the category-row bytes held per block: `total`, `max` with
  `max_source`, and the number of blocks over 1, 16, 64, and 256 MiB;
- `categories`, in catalog order, only those that occurred. Each has
  `blocks`, `rows`, `bytes`, `max_rows` and `max_bytes` with the input that
  set them, `key`, `key_violations`, and `items`;
- `key`, the columns of the dictionary's category key, and `key_violations`,
  the rows that break it within their block, each with the number of blocks
  that have such rows: `absent_rows` (the block reports the category without
  one of the key items), `null_rows` (a key item is `.`, `?`, or a rejected
  value), and `duplicate_rows` (the complete key repeats an earlier row of
  the block, after rows that repeat an earlier row of their loop exactly
  were dropped as a load drops them), plus the `source` of the first input
  with any of them. Keys are compared as stored: integers by value, text by exact bytes.
  `key_max_bytes` is the most bytes the key items of one row hold together,
  which bounds the size of an index entry for the key, with
  `key_max_bytes_source`;
- `items`, in dictionary order, only those that occurred. Each has `column`,
  `type`, `blocks`, `rows` (rows of the groups that carry the item), `stored`
  (rows whose value was kept), `failed`, and `failures`. Rows that are
  neither stored nor failed held `.` or `?`;
- `failures`, one per reason: `count`, `blocks`, and the `example`, `source`,
  `line`, and `column` of the first rejected value. The example is cut to 64
  source bytes and shows a backslash and any byte outside printable ASCII as
  `\xNN`; and
- `unknown_items`, sorted, the data names the catalog does not define, in
  lower case, with `occurrences`, `blocks`, and a `source`.

Counts do not depend on `--jobs`. Inputs that fail are reported on standard
error as in the manifest batches below and are counted, and the survey
continues. The exit code is the highest-priority class observed. After
`SIGINT` or `SIGTERM` the object covers the inputs completed so far, with
`cancelled: true`.

## Output and exit behavior

Machine-readable success output goes to standard output. Diagnostics go to
standard error and include the failing stage. Output is deterministic for the
same path and input.

A database failure that PostgreSQL itself reported is followed by its
SQLSTATE, message, and detail, for example
`operation failed (PG): 23505 duplicate key value violates unique constraint
"entity_pkey": Key (pdbid, id)=(1abc, 1) already exists.` An input whose rows
break a category key fails this way, with exit 5, and nothing of it is
loaded. A row that repeats an earlier row of its loop exactly is not a
break: it is dropped with a `duplicate_rows` warning (see
`POSTGRES_LIFECYCLE.md`).

| Exit | Meaning |
| ---: | --- |
| 0 | success |
| 1 | internal or unexpected failure |
| 2 | command-line usage error |
| 3 | file input or decompression error |
| 4 | CIF parse, validation, or typed transformation error |
| 5 | PostgreSQL connection, schema, COPY, or transaction error |
| 130 | manifest or sync processing cancelled by `SIGINT` |
| 143 | manifest or sync processing cancelled by `SIGTERM` |

## Development examples

```sh
zig build run -- inspect tests/fixtures/pdb/1crn.cif.gz
pixi run ./scripts/with-test-postgres.sh zig build run -- load tests/fixtures/pdb/1crn.cif.gz
```

The second command starts a disposable Pixi-provided PostgreSQL cluster. Docker
is not required for normal development or integration tests.

## Manifest batches

A manifest contains one input path per line. Surrounding spaces and tabs are
trimmed; empty lines and lines whose first non-space byte is `#` are ignored.
Relative paths are resolved from the manifest's directory. Duplicates are
preserved as separate zero-based ordinals. NUL bytes, manifests larger than
16 MiB, more than 100,000 inputs, more than 64 MiB of resolved path bytes, and
manifests with no inputs are rejected.

Duplicate paths are useful for deterministic inspect/retry accounting. Because
the database identifies blocks by name, they fail under the default conflict
policy and replace in ordinal order under explicit `replace`.

`--jobs` bounds the number of files parsed at once (default 4, range 1–32).
Parsing runs on that many worker threads while one thread consumes the results
in manifest order. Workers may parse ahead of the consumer, but no more than
`16 * jobs` results exist at once, complete or in flight, and no further file
is started while the parsed, unconsumed results hold 256 MiB or more of
category rows, so a slow consumer or a run of large entries bounds retained
results instead of letting every parsed entry accumulate. Load uses one PostgreSQL connection and
writes in manifest order. The input whose turn it is is written as soon as it
is parsed; the inputs after it that are already parsed, up to 64, share its
transaction, each still recorded as its own import run. Under `sync` every
input has its own transaction. If a shared transaction fails, it rolls back
whole and its inputs are written again one transaction each, so a failure is
reported for the input that caused it, exactly as without sharing. Either
way all blocks from one input commit or roll back together. Output does not
depend on `--jobs` or on how inputs shared transactions, apart from the
`jobs` field of the summary and the `run_id` values.

Batch standard output is JSON Lines:

- successful inspect rows have `type: "inspect_result"`, `ordinal`, resolved
  `source`, and the same block payload as single-file inspect;
- every attempted database block has `type: "load_block_result"`, `ordinal`,
  resolved `source`, block name, `loaded`/`failed` status, profile, and conflict
  policy; successful block rows also carry the shared committed `run_id`;
  each parsed input also has a `load_result` with nullable `run_id`,
  `blocks_loaded`, `blocks_failed`, `warnings`, `blocks_unchanged`, and
  `blocks_deleted`; under `sync` the block rows have status `synced`; and
- the final row always has `type: "batch_summary"` with input, failure, and
  successfully processed block counts, profile, load conflict policy,
  `completed`, and cancellation state.

With `--progress`, a `type: "progress"` snapshot follows each input's terminal
result or diagnostic accounting. It contains only deterministic counters in
manifest order, not timing, rates, or worker-completion order. The option is
manifest-only; the final summary is still emitted exactly once.

Diagnostics are emitted in manifest order even when parsing completes out of
order. Processing continues after individual input, data, or database errors.
An input commits whole or not at all, so a failed batch can leave prior
inputs committed but never a partial input; the summary makes that partial
batch result explicit. The final exit uses the highest-priority observed class:
internal (1), database (5), data (4), then input (3).

Committed batch provenance stores the supplied manifest path together with the
input's zero-based manifest ordinal. Single-file provenance stores neither.

On POSIX systems the manifest commands handle the first `SIGINT` or `SIGTERM`
cooperatively. The request is observed between inputs, in manifest order; a
load observes it between the groups of inputs that share a transaction. A
load already inside a transaction is allowed to commit or roll back and
emit the terminal rows of its inputs; no later input is consumed, and workers start no
further parse once the request has been observed. Parses already in flight
finish, and parsed but unconsumed results are released. The final summary sets `cancelled: true`, names the
signal, and reports how many inputs reached a terminal state before returning
the conventional signal-derived exit code. This preserves input-level database
atomicity and deterministic final output rather than terminating inside COPY.
