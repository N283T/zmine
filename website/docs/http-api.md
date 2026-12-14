# HTTP API

The JSON API that `zmine serve` answers and its pages use. It is not yet a stable interface.

- JSON throughout, fields in a fixed order.
- Errors: `{"error": {"code": ..., "message": ..., "subject": ...}}` with 400 (refused query), 403, 404 (unknown entry, category, path), 405, 409, 422, 500 (PostgreSQL refused a statement) or 503 (timeout, database unreachable).

## Endpoints

| Method and path | Returns |
| --- | --- |
| `GET /api/info` | version, schema and its version, loaded categories, entry count, what is available |
| `GET /api/attributes` | search attributes, their kinds and operators |
| `GET /api/dictionary`, `GET /api/dictionary/{category}` | the dictionary's descriptions, items and links |
| `POST /api/entries/search` | a page of search results, with refinement counts when asked |
| `POST /api/entries/export` | every hit, at most 50,000, as CSV or TSV |
| `POST /api/entries/aggregate` | a chart or a statistics pivot of the hits |
| `POST /api/entries/sql` | the SQL of a search |
| `GET /api/entries/{pdbid}` | an entry page's data |
| `GET /api/entries/{pdbid}/categories/{name}?limit=N` | one category's rows for an entry |
| `GET /api/entries/{pdbid}/file` | the entry's mmCIF file, gzip as stored |
| `GET /api/entries/{pdbid}/picture?size=thumb\|large` | a PNG drawn by zdepict (320×240 or 960×720) |
| `POST /api/sql` | one read-only statement, as JSON or CSV |
| `GET /api/sql/catalog` | schemas, tables, columns and keys |
| `POST /api/compounds/search` | compound search |
| `GET /api/compounds/{id}` | one compound, its definitions, descriptors and entries |
| `GET /api/compounds/{id}/image.svg` | a 2D drawing; `highlight` marks a pattern |
| `GET /api/compounds/{id}/picture` | a 3D picture (PNG) |
| `GET /api/compounds/{id}/definition` | the definition's categories |
| `GET /api/compounds/{id}/structure?format=&coordinates=&hydrogens=` | `sdf`, `mol`, `mol2`, `pdb` or `xyz`; `ideal`, `model` or `2d` |
| `GET /api/depict.svg?smiles=...` | a drawing of any SMILES |
| `GET /api/runs`, `/api/runs/{id}` | load runs |
| `GET /api/syncs`, `/api/syncs/{id}` | syncs and their changes |
| `GET /api/warnings` | import warnings |
| `GET /api/schema` | schema metadata, tables, sizes, profiles |
| `GET /api/sync`, `POST /api/sync`, `DELETE /api/sync` | the sync job: state, start, stop (needs `--allow-sync`) |

## Entry search

The body follows the RCSB Search API: a tree of `group` nodes over `terminal` nodes.

```json
{
  "query": {"type": "group", "logical_operator": "and", "nodes": [
    {"type": "terminal", "attribute": "exptl.method", "operator": "exact_match", "value": "X-RAY DIFFRACTION"},
    {"type": "terminal", "attribute": "zmine.resolution", "operator": "less_or_equal", "value": "2.0"},
    {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "exact_match", "value": "HEM", "negation": true}
  ]},
  "sort": {"attribute": "zmine.initial_release_date", "direction": "desc"},
  "offset": 0, "limit": 25, "facets": true, "columns": ["cell.volume"]
}
```

```bash
curl -s -X POST http://127.0.0.1:8080/api/entries/search -d @query.json
```

- Answer: `{"total": N, "entries": [...]}`, and `facets` when asked.
- Any item of a loaded category is an attribute, `category.column`. Labelled ones include `zmine.resolution`, `zmine.organism`, `zmine.initial_release_date`, `chem_comp.id`, `struct_ref.pdbx_db_accession`.
- Operators: text `contains_phrase`, `exact_match`; numbers and dates `equals`, `less`, `less_or_equal`, `greater`, `greater_or_equal`; any attribute `exists`; lists `in`.
- At most 64 nodes, 8 levels, 100 results a page, 12 extra `columns`.
- `"sort": {"attribute": "relevance", "terms": ["kinase"]}` ranks as the free-text search does.

## SQL

```bash
curl -s -X POST http://127.0.0.1:8080/api/sql \
  -d '{"sql": "select method, count(*) from exptl group by 1", "format": "json"}'
```

One statement, read only, rolled back, 30 s timeout. JSON results stop at `--max-rows` (`truncated: true`); CSV streams every row.
