# Command line

```text
zmine --help | --version
zmine inspect PATH | --manifest FILE [--jobs N] [--progress] [--profile NAME]
zmine load PATH | --manifest FILE [--jobs N] [--progress] [--profile NAME] [--categories FILE]
           [--schema NAME] [--plus DIR] [--validation DIR] [--on-conflict error|replace|sync]
zmine sync DIR [--dry-run] [--json] [--jobs N] [--categories FILE] [--schema NAME]
           [--plus DIR] [--validation DIR] [--keep-removed] [--allow-many-removals]
           [--compare LIST | --reload-all]
           [--fetch SOURCE [--fetch-validation SOURCE] [--rsync PATH] [--rsync-arg ARG]...]
zmine relocate --from DIR --to DIR [--schema NAME] [--dry-run]
zmine import-sifts DIR [--schema NAME]
zmine serve [--listen ADDR:PORT] [--jobs N] [--schema NAME] [--max-rows N] [--chem-schema NAME]
            [--allow-sync DIR [--sync-user ROLE] [--sync-fetch SOURCE]] [--picture-cache DIR]
zmine mcp [--schema NAME] [--chem-schema NAME] [--max-rows N] [--max-output-bytes N]
zmine profile show [NAME] [--categories FILE]
zmine survey --manifest FILE [--jobs N]
```

| Command | Does | Guide |
| --- | --- | --- |
| `inspect` | parse and summarize, print JSON; no database | [Loading entries](load.md) |
| `load` | load files into a schema | [Loading entries](load.md) |
| `sync` | make a schema match a mirror folder, optionally fetching it first | [Keeping up to date](sync.md) |
| `relocate` | rewrite the recorded file paths after a mirror moved or a dump was restored | [Database dumps](dumps.md#your-own-mirror-zmine-relocate) |
| `import-sifts` | load PDBe's SIFTS flat files | [SIFTS](sifts.md) |
| `serve` | the browser GUI and its API | [The browser GUI](gui.md) |
| `mcp` | the MCP server over stdio | [AI assistants](mcp.md) |
| `profile show` | print a profile and the categories a selection gives | [Categories](categories.md) |
| `survey` | count every category and item of a set of files; no database | |

## Connection

PostgreSQL is reached through `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD`. `--schema NAME` picks the schema, created by `load` and `sync` if missing; without it, the connection's current schema.

## Output

- Results go to stdout as JSON (JSON Lines for manifests); diagnostics go to stderr with the failing stage.
- Output is deterministic for the same input, whatever `--jobs` is.
- `sync` writes a text report for people; `--json` gives one JSON document.

## Exit codes

| Code | Meaning |
| ---: | --- |
| 0 | success |
| 1 | internal failure |
| 2 | usage error; a sync stopped by its removal limit or by another sync |
| 3 | input: a file that cannot be read or decompressed, a failed fetch |
| 4 | data: a CIF parse, validation or type error |
| 5 | database: connection, schema, COPY or transaction |
| 130, 143 | stopped by `SIGINT` or `SIGTERM` |

A manifest or sync that hits several failures ends with the most severe: 1, then 5, 4, 3.

## Inputs

- Plain CIF and single-member gzip; gzip is detected by the `.gz` suffix or its magic bytes, and a truncated stream is an error.
- A file may hold several data blocks; each is loaded under its own `pdbid`.
- Manifests: one path per line, `#` comments, relative to the manifest; at most 100,000 inputs and 16 MiB.
