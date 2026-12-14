# MCP server

> [!NOTE]
> The user guide is on the website: [AI assistants (MCP)](https://n283t.github.io/zmine/docs/mcp/). This file is
> the design record behind it: decisions, details, and measurements.

Status: designed with the owner on 2026-12-14 and implemented. The tools
and their answers are not a stable public interface.

`zmine mcp` lets Claude and other [Model Context
Protocol](https://modelcontextprotocol.io) clients query a zmine database:
search entries, read an entry and its categories, search and read
compounds, and run read-only SQL.

## Running it

The client starts `zmine mcp` itself and talks to it over stdin and stdout.
The database is reached with the usual `PG*` variables, as the role that
may only read (see "Read only" below).

With Claude Code, for the current project (written to `.mcp.json`):

```sh
claude mcp add zmine --scope project \
  -e PGHOST=/path/to/socket -e PGPORT=5432 -e PGDATABASE=zmine -e PGUSER=zmine_reader \
  -- /path/to/zmine mcp --schema pdb --chem-schema chem
```

or the same by hand in `.mcp.json`:

```json
{
  "mcpServers": {
    "zmine": {
      "command": "/path/to/zmine",
      "args": ["mcp", "--schema", "pdb", "--chem-schema", "chem"],
      "env": {
        "PGHOST": "/path/to/socket",
        "PGPORT": "5432",
        "PGDATABASE": "zmine",
        "PGUSER": "zmine_reader"
      }
    }
  }
}
```

`--scope user` makes it available in every project. Other clients take the
same command, arguments, and environment.

Options:

- `--schema NAME`: the entry schema; without it, the connection's current
  schema. It must be a zmine entry schema of the current version.
- `--chem-schema NAME`: a chem schema, for the compound tools. Without it
  they answer that there is none.
- `--max-rows N` (1 to 100,000, default 1,000): the most rows `run_sql`
  may return.
- `--max-output-bytes N` (1,000 to 10,000,000, default 100,000): the most
  bytes of any one answer (see "Output size").

The schema is checked before any message is read; a schema that cannot be
served exits with code 5, as `zmine serve` does, and bad options with 2.
Only protocol messages go to stdout; warnings and failures go to stderr. The
server ends, with code 0, when stdin ends.

## Design

Decided with the owner on 2026-12-14:

1. **A subcommand of the same binary, over stdio.** `zmine mcp` calls the
   routes of `zmine serve` in its own process, without HTTP: the same
   start-up checks, the same search, entry, and compound SQL, and the same
   SQL console. No server needs to be running and no port is opened. A thin
   client of a running `zmine serve` was considered and left out: it would
   save no code and need the server kept running.
2. **Tools only.** The protocol is JSON-RPC 2.0, one message per line;
   `initialize`, `ping`, `tools/list`, and `tools/call` are answered.
   Resources and prompts are not offered. Batches are refused. Protocol
   revisions 2025-11-25, 2025-06-18, 2025-03-26, and 2024-11-05 are
   accepted; another is answered with the newest.
3. **One connection, one call at a time.** stdio is sequential. A
   connection that fails is opened again for the next call.
4. **Left out:** the sync and the operations pages (they write or start
   work), pictures and drawings, and the mmCIF file itself (too large; its
   categories are readable with `get_entry_category`).

## Tools

Every tool answers JSON text (`get_compound_structure` the file's text). A
failure is a tool result with `isError` set and the server's error object,
such as `{"error": {"code": "not_found", ...}}`, or a message about the
arguments; unknown arguments are refused. IDs and category names must be
letters, digits, and underscores.

| Tool | Arguments | Answer |
| --- | --- | --- |
| `zmine_info` | none | version, schema and its version, loaded categories, entries, chem schema, whether structure search and files are available (`/api/info`) |
| `search_entries` | `text`, `query`, `sort`, `columns`, `offset`, `limit` (default 10, at most 100), `facets` | `{total, entries}`, and `facets` when asked (`POST /api/entries/search`) |
| `list_attributes` | `match` | the available labeled attributes with their operators; with `match`, also the items of the loaded categories whose name or description has every word (at most 200, `items_matched` counts all) |
| `get_entry` | `pdbid` | the entry page's data (`/api/entries/{pdbid}`) |
| `get_entry_category` | `pdbid`, `category`, `limit` (default 100, at most 1,000) | `{category, total, keys, columns, rows}` |
| `describe_category` | `category` | the dictionary's description of a category and its items, loaded or not |
| `search_compounds` | `mode`, `query`, `threshold`, `filters`, `sort`, `offset`, `limit` (default 10, at most 100) | `{total, compounds}` (`POST /api/compounds/search`) |
| `get_compound` | `id` | the compound page's data, with the first 100 `entries` (`entries_shown` says when cut; `entry_count` has them all) |
| `get_compound_structure` | `id`, `format` (sdf, mol, mol2, pdb, xyz), `coordinates` (ideal, model, 2d), `hydrogens` | the structure file |
| `sql_catalog` | `schema`, `table` | without `table`, every table's name, kind, and estimated rows; with it, the tables whose name or description has its words, with their columns |
| `run_sql` | `sql`, `max_rows` (default 100, at most `--max-rows`) | `{columns, rows, row_count, truncated, max_rows, elapsed_ms}` |

`search_entries` takes free text as the search page's box does
([`GUI.md`](GUI.md#entry-search)): at most six words or "quoted phrases",
each of which must be found in the title, keywords, a polymer entity's
name, an organism, or an author, or match exactly the PDB ID, component ID,
UniProt accession, or PRD ID it looks like. `query` is a query tree of the
search API, and is combined with the words by `and`. `sort` is
`relevance` (the default with words), `newest` (the default without),
`oldest`, `resolution`, `id`, or an object `{attribute, direction}`.

The other arguments are those of the HTTP API, described in
[`GUI.md`](GUI.md).

## Output size

An answer that fills a client's context leaves no room for the work it was
asked for, so answers are kept small in two ways:

- Each tool's own limits, above: 10 search results unless asked for more,
  100 rows of a category or a SQL result, 100 entries of a compound,
  table names without columns unless a table is asked for.
- Every answer is held to `--max-output-bytes`. `run_sql` and
  `get_entry_category` answers over it keep as many of their first rows as
  fit, with `truncated: true` and `rows_shown`. Any other answer over it is
  refused with a message saying how large it was and to ask for less.

## Read only

`zmine mcp` writes nothing, by the same means as the SQL console of
`zmine serve` ([`GUI.md`](GUI.md#connections-and-roles)):

- No tool writes or starts work; there is no sync tool.
- The connection sets `default_transaction_read_only` and a 30-second
  `statement_timeout`.
- `run_sql` sends its statement through the extended query protocol, which
  takes one statement; `$1` parameters are refused. It runs in a
  `begin transaction read only` that is always rolled back, so nothing it
  does, not even a `set`, outlives the call. It asks PostgreSQL for one row
  more than it returns, so a large result is not read to its end.
- The guard against what a session can change about itself, and against
  functions with effects outside the transaction, is the role. Run it as a
  role with `SELECT` only:

  ```sql
  create role zmine_reader login;
  grant usage on schema pdb, chem to zmine_reader;
  grant select on all tables in schema pdb, chem to zmine_reader;
  ```

  At start `zmine mcp` asks whether its role may insert into `zmine_block`,
  and warns on stderr when it may.

## Tests

`src/mcp.zig` tests the protocol, the arguments, the free-text query, and
the output limit against a stand-in for the database.
`scripts/test-mcp.sh`, part of `pixi run test-integration`, loads the
fixtures, runs `zmine mcp` as a reader role, and calls every tool, checking
among others that `run_sql` cannot write even after turning
`default_transaction_read_only` off.
