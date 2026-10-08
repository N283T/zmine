# Provisional CLI contract

Status: **operational, but not a stable public interface**.

The provisional CLI exposes single-file and bounded manifest commands for
exercising the native ingestion path. One profile is executable;
configuration-file discovery remains future work.

## Commands

```text
zmine inspect PATH [--profile NAME]
zmine load PATH [--profile NAME] [--on-conflict error|replace]
zmine inspect --manifest FILE [--jobs N] [--progress] [--profile NAME]
zmine load --manifest FILE [--jobs N] [--progress] [--profile NAME] [--on-conflict error|replace]
zmine profile show [NAME]
```

`inspect` parses and transforms one PDBx/mmCIF input, then writes one compact
JSON object to standard output. The object contains a schema version, source
path, block name, selected record counts, and the `atom_site` summary. It does
not emit raw atom rows. Inspect document schema version 4 includes the
definition-v1 numeric envelopes, Cartesian bounds/missingness, insertion-code
presence, PDB group buckets, coarse element buckets, and distinct label/auth
asym counts from [`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md),
plus a `metadata_summary` object containing reported connectivity edges,
unobserved declarations, entity/asym/polymer composition, assembly inventory,
reported secondary-structure inventory, and non-polymer component facts from
[`NON_ATOM_SUMMARY_CONTRACT.md`](NON_ATOM_SUMMARY_CONTRACT.md).

`load` verifies/applies the provisional PostgreSQL schema and imports every
data block from one single-file input with binary COPY in one transaction. It
reads
the standard `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, and `PGPASSWORD`
environment variables. Successful output is one compact JSON object containing
the committed import run ID, source path, profile, conflict policy, and number
of loaded blocks.

`profile show` emits the complete deterministic resolved record. The only
implemented profile is `core-summary-v3`; it is also the default. Unknown names
fail before input or database access.

A block is identified by its data block name, compared ASCII
case-insensitively. An input that opens the same name twice is a parse error
(exit 4) for both `inspect` and `load`, before any database work.

Loading a block whose name is already in the database fails by default.
`--on-conflict replace` performs a whole-block cascade delete and binary COPY
replacement in one transaction; a failed replacement restores the previous
block. It is valid only for `load`. Replacement is unconditional: zmine does
not compare source revisions, so the caller decides which input should win by
choosing what to load and in which order.

Separate `load` processes may target the same database schema. Their input
transactions run one at a time, so each committed input is applied whole and
the last one to commit determines a replaced block.

Both commands accept plain CIF and single-member gzip-compressed CIF.
Compression is detected from a case-insensitive `.gz` suffix or gzip magic
bytes. A successful gzip run validates the member footer and physical end of
the compressed stream so truncation, concatenated members, and trailing bytes
are not silently accepted. Multi-member gzip support is deferred.

## Output and exit behavior

Machine-readable success output goes to standard output. Diagnostics go to
standard error and include the failing stage. Output is deterministic for the
same path and input.

| Exit | Meaning |
| ---: | --- |
| 0 | success |
| 1 | internal or unexpected failure |
| 2 | command-line usage error |
| 3 | file input or decompression error |
| 4 | CIF parse, validation, or typed transformation error |
| 5 | PostgreSQL connection, schema, COPY, or transaction error |
| 130 | manifest processing cancelled by `SIGINT` |
| 143 | manifest processing cancelled by `SIGTERM` |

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
`16 * jobs` results exist at once, complete or in flight, so a slow consumer
or one large entry bounds retained results instead of letting every parsed
entry accumulate. Load uses one PostgreSQL connection and one serial
transaction per parsed input. All blocks from one input commit or roll back
together. Output does not depend on `--jobs` apart from the `jobs` field of
the summary.

Batch standard output is JSON Lines:

- successful inspect rows have `type: "inspect_result"`, `ordinal`, resolved
  `source`, and the same block payload as single-file inspect;
- every attempted database block has `type: "load_block_result"`, `ordinal`,
  resolved `source`, block name, `loaded`/`failed` status, profile, and conflict
  policy; successful block rows also carry the shared committed `run_id`;
  each parsed input also has a `load_result` with nullable `run_id`,
  `blocks_loaded`, and `blocks_failed`; and
- the final row always has `type: "batch_summary"` with input, failure, and
  successfully processed block counts, profile, load conflict policy,
  `completed`, and cancellation state.

With `--progress`, a `type: "progress"` snapshot follows each input's terminal
result or diagnostic accounting. It contains only deterministic counters in
manifest order, not timing, rates, or worker-completion order. The option is
manifest-only; the final summary is still emitted exactly once.

Diagnostics are emitted in manifest order even when parsing completes out of
order. Processing continues after individual input, data, or database errors.
Each parsed input has its own transaction, so a failed batch can leave prior
inputs committed but never a partial input; the summary makes that partial
batch result explicit. The final exit uses the highest-priority observed class:
internal (1), database (5), data (4), then input (3).

Committed batch provenance stores the supplied manifest path together with the
input's zero-based manifest ordinal. Single-file provenance stores neither.

On POSIX systems the manifest commands handle the first `SIGINT` or `SIGTERM`
cooperatively. The request is observed between inputs, in manifest order. A
load already inside an input transaction is allowed to commit or roll back and
emit its terminal rows; no later input is consumed, and workers start no
further parse once the request has been observed. Parses already in flight
finish, and parsed but unconsumed results are released. The final summary sets `cancelled: true`, names the
signal, and reports how many inputs reached a terminal state before returning
the conventional signal-derived exit code. This preserves input-level database
atomicity and deterministic final output rather than terminating inside COPY.
