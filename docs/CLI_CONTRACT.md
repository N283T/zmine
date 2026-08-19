# Provisional CLI contract

Status: **operational, but not a stable public interface**.

The provisional CLI exposes single-file and bounded manifest commands for
exercising the native ingestion path. Executable profiles and configuration-
file discovery remain future work.

## Commands

```text
zmine inspect PATH
zmine load PATH
zmine inspect --manifest FILE [--jobs N]
zmine load --manifest FILE [--jobs N]
```

`inspect` parses and transforms one PDBx/mmCIF input, then writes one compact
JSON object to standard output. The object contains a schema version, source
path, block name, selected record counts, and the `atom_site` summary. It does
not emit raw atom rows.

`load` applies the provisional PostgreSQL schema, imports every data block from
one input with binary COPY, and commits each block as one transaction. It reads
the standard `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER`, and `PGPASSWORD`
environment variables. Successful output is one compact JSON object containing
the source path and number of loaded blocks.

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

Duplicate paths are useful for deterministic inspect/retry accounting, but the
provisional database identifies blocks by `block_name`. Loading the same block
again therefore reports a database failure; replacement/upsert semantics are
not implied.

`--jobs` bounds the number of files parsed at once (default 4, range 1–32).
The implementation parses one window concurrently, consumes its results in
manifest order, and releases the whole window before starting the next. Load
uses one PostgreSQL connection and serial per-block transactions, so the
database sink supplies backpressure rather than accumulating every parsed
entry.

Batch standard output is JSON Lines:

- successful inspect rows have `type: "inspect_result"`, `ordinal`, resolved
  `source`, and the same block payload as single-file inspect;
- every attempted database block has `type: "load_block_result"`, `ordinal`,
  resolved `source`, block name, and `loaded`/`failed` status; each parsed input
  also has a `load_result` with `blocks_loaded` and `blocks_failed`; and
- the final row always has `type: "batch_summary"` with input, failure, and
  successfully processed block counts.

Diagnostics are emitted in manifest order even when parsing completes out of
order. Processing continues after individual input, data, or database errors.
Each database block has its own transaction, so a failed batch can leave prior
blocks committed; the summary makes that partial result explicit. The final
exit uses the highest-priority observed class: internal (1), database (5), data
(4), then input (3).
