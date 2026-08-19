# Provisional CLI contract

Status: **operational, but not a stable public interface**.

The first CLI exposes one-file commands for exercising the native ingestion
path. Batch orchestration, profiles, and configuration-file discovery remain
future work.

## Commands

```text
zmine inspect PATH
zmine load PATH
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
