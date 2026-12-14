# The browser GUI

`zmine serve` runs a web front end over the database, for the members of a lab: search the PDB the way RCSB PDB does, read entries and compounds, write SQL, and run syncs. It is one program with the pages built in; the server makes no request outside.

![Search results for "kinase Homo sapiens", with refinements on the left.](img/gui-search.webp)

## Running it

```bash
# Once: a role that may only read
psql -c "create role zmine_reader login"
psql -c "grant usage on schema pdb, chem to zmine_reader"
psql -c "grant select on all tables in schema pdb, chem to zmine_reader"

PGUSER=zmine_reader zmine serve --schema pdb --chem-schema chem \
    --picture-cache /var/cache/zmine-pictures
# open http://127.0.0.1:8080/
```

| Option | Meaning |
| --- | --- |
| `--listen ADDR:PORT` | default `127.0.0.1:8080`; `0.0.0.0:8080` serves the lab network |
| `--schema NAME` | the entry schema |
| `--chem-schema NAME` | the chem schema; without it the compound pages are hidden |
| `--jobs N` | requests answered at once, 1 to 32 (default 4) |
| `--max-rows N` | most rows of a SQL result shown (default 10,000) |
| `--picture-cache DIR` | keep the entry pictures it draws |
| `--allow-sync DIR` | let the Operations page sync this mirror folder |
| `--sync-user ROLE` | the role a sync runs as (one that may write) |
| `--sync-fetch SOURCE` | fetch before syncing, as `sync --fetch` ([Keeping up to date](sync.md#fetching)) |

**No login.** zmine does not authenticate; access control is your network's (lab LAN, VPN) or a reverse proxy's. Every connection is read only with a 30 s statement timeout, and the read-only role is what keeps the SQL console from writing.

## Pages

| Page | What it does |
| --- | --- |
| Search | free text, refinements, conditions on any item; results as cards, table, chart or statistics |
| Entry | after RCSB's structure page: summary, 3D view, sequence, experiment, versions, the mmCIF file, all data |
| ID lists | paste up to 10,000 PDB IDs, UniProt accessions, ligand or taxonomy IDs, gene names |
| Compounds | CCD and BIRD by name, substructure, SMARTS or similarity, with property filters |
| Categories | every loaded category: description, items, links to other categories |
| Library | saved searches, column sets, history; kept in your browser, exported as JSON |
| SQL | a read-only SQL workbench |
| Operations | loads, syncs, warnings, the schema; starts a sync with `--allow-sync` |

## Search

- **Free text:** every word or "quoted phrase" must be in the title, keywords, a molecule name, an organism, or an author. An ID (PDB, ligand, UniProt, BIRD) matches exactly.
- **Refinements:** method, resolution, organism, polymer type, classification, release year.
- **Conditions on any item:** RCSB's query builder over every item of the loaded categories, with all/any and not. "crystal ph" finds `exptl_crystal_grow.ph`.
- **Views:** cards, a table with your columns, a chart of one attribute, or a statistics pivot of two.
- **Out:** CSV or TSV of up to 50,000 hits; "View SQL" opens the same search in the SQL console.
- The whole search is in the URL: bookmark it or send it.

![Statistics view: entries by release year and experimental method.](img/gui-stats.webp)

## Entries

![The entry page of 4HHB: picture, facts, experimental snapshot and validation percentiles.](img/gui-entry.webp)

- Header: picture, title, DOI, organisms, dates, authors, the experimental snapshot and the wwPDB validation sliders.
- Tabs: Structure Summary (3D view, citation, macromolecules, ligands, assemblies), Experiment, Sequence (copy or FASTA), Versions, mmCIF File, All Data.
- **Open in:** the file in zmine's mmCIF viewer or [zdepict](https://github.com/N283T/zdepict)'s 3D viewer, or the entry at RCSB PDB, PDBj or PDBe. **Path** copies the file's path for ChimeraX or PyMOL.
- The mmCIF viewer sets the file out as aligned tables, colours each item, and explains any item from the dictionary on a click.
- Pictures are drawn by zdepict on first request (0.05 to 0.3 s each) and cached with `--picture-cache`.

## Compounds

![The compound page of HEM: 2D and 3D pictures, facts and descriptors.](img/gui-compound.webp)

- Search by name or ID (no extension needed), or by substructure, SMARTS and similarity (needs the [zchem extension](chem.md#structure-search)).
- Filters on any descriptor, and presets: rule of five, fragment-like, lead-like.
- A compound page has its 2D and 3D pictures, descriptors, similar compounds, structure files (SDF, MOL, MOL2, PDB, XYZ, mmCIF), the definition, and the entries containing it.

## SQL

- Schema tree with row estimates and column types; completion of tables and columns.
- Results as a sortable grid, column statistics, or a chart; CSV download.
- **Plan** draws `EXPLAIN ANALYZE` as a tree, slow steps shaded.
- Statements run one at a time, read only, in a transaction that is always rolled back.

## Operations

- The latest loads and syncs, each with its files, changes and warnings.
- Import warnings by code; the schema's tables and sizes.
- With `--allow-sync DIR`: **Sync** (or **Fetch and sync** with `--sync-fetch`) and **Stop**. Only that folder can be synced; the browser never sends a path. One sync runs at a time, also against the command line.

## Speed

On the full archive (250,059 entries, December 2026), through `zmine serve`:

| Request | Time |
| --- | ---: |
| every entry, with refinements | 0.46 s |
| free text "kinase", with refinements | 0.64 s (2.6 s first time) |
| X-ray and resolution ≤ 2 Å, with refinements | 0.56 s (2.7 s first time) |
| a list of 1,000 PDB IDs | 0.03 s |
| an entry page | 0.1 s |
| statistics pivot of every entry | 0.9 to 2 s |

The JSON API behind the pages is in [HTTP API](http-api.md).
