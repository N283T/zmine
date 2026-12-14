# AI assistants (MCP)

`zmine mcp` lets Claude and other [Model Context Protocol](https://modelcontextprotocol.io) clients query your zmine database: search entries, read entries and categories, search compounds, and run read-only SQL. The client starts it and talks to it over stdin and stdout; no server or port is needed.

## Setting it up

With Claude Code, for one project:

```bash
claude mcp add zmine --scope project \
  -e PGHOST=/path/to/socket -e PGPORT=5432 -e PGDATABASE=zmine -e PGUSER=zmine_reader \
  -- /path/to/zmine mcp --schema pdb --chem-schema chem
```

`--scope user` makes it available everywhere. Other clients take the same command, arguments and environment, for example in `.mcp.json`:

```json
{
  "mcpServers": {
    "zmine": {
      "command": "/path/to/zmine",
      "args": ["mcp", "--schema", "pdb", "--chem-schema", "chem"],
      "env": { "PGDATABASE": "zmine", "PGUSER": "zmine_reader" }
    }
  }
}
```

| Option | Meaning |
| --- | --- |
| `--schema NAME` | the entry schema |
| `--chem-schema NAME` | the chem schema, for the compound tools |
| `--max-rows N` | most rows `run_sql` may return, 1 to 100,000 (default 1,000) |
| `--max-output-bytes N` | most bytes of any answer, 1,000 to 10,000,000 (default 100,000) |

Run it as a role that may only read, as for [the GUI](gui.md#running-it); it warns on stderr when its role may write.

## Tools

| Tool | Does |
| --- | --- |
| `zmine_info` | version, schema, loaded categories, entry count, what is available |
| `search_entries` | free text and query trees, as the GUI's search; 10 results unless asked |
| `list_attributes` | the searchable attributes; with `match`, items whose name or description matches |
| `get_entry` | an entry page's data |
| `get_entry_category` | one category's rows for an entry (100 unless asked) |
| `describe_category` | the dictionary's description of a category and its items |
| `search_compounds` | compounds by text, substructure, SMARTS or similarity |
| `get_compound` | a compound, its descriptors, and its first 100 entries |
| `get_compound_structure` | an SDF, MOL, MOL2, PDB or XYZ file |
| `sql_catalog` | the tables, or one table's columns |
| `run_sql` | one read-only statement (100 rows unless asked) |

## Small answers, read only

- Answers are held to `--max-output-bytes`: a SQL result or category keeps the rows that fit (`truncated: true`); any other answer over it is refused with its size.
- Every statement runs in a read-only transaction that is rolled back, with a 30 s timeout. There is no sync tool.
- Pictures, the sync and the mmCIF file itself are not offered.

Try asking: "Which entries of human kinases with ATP bound are better than 1.8 Å?"
