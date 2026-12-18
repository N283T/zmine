# GUI

> [!NOTE]
> The user guide is on the website: [The browser GUI](https://n283t.github.io/zmine/docs/gui/). This file is
> the design record behind it: decisions, details, and measurements.

Status: designed with the owner on 2026-11-29, and all five phases are
implemented: the server, entry search, entry pages, the SQL console,
compound search, the operations page with its sync job, and the 3D view
of an entry, now zdepict's viewer in place of Mol*. The HTTP API is not a stable public
interface.

## Running it

```sh
# Once: a role that may only read, for the server.
psql -c "create role zmine_reader login"
psql -c "grant usage on schema pdb, chem to zmine_reader"
psql -c "grant select on all tables in schema pdb, chem to zmine_reader"

# Entries in pdb, the chemistry reference data in chem, the mirror sync
# allowed as a role that may write; open http://127.0.0.1:8080/.
PGUSER=zmine_reader zmine serve --schema pdb --chem-schema chem \
    --allow-sync /path/to/mirror --sync-user zmine_writer --sync-fetch pdbj \
    --picture-cache /path/to/pictures
```

`--listen 0.0.0.0:8080` serves the lab network. Without `--chem-schema` the
compound pages are hidden, and without `--allow-sync` the operations page
only reads; with `--sync-fetch pdbj` its sync first brings the mirror up
to date from PDBj with rsync (`SYNC.md#fetching`). Without `--picture-cache` the entry pictures are drawn again
whenever a browser does not have them.

This is goal 4 of the project. It waited until the database layer was
settled; schema version 26 is the starting point.

## Decisions

Decided with the owner on 2026-11-29:

1. **Users.** Members of one laboratory, in a browser, against a zmine
   database on a lab server. Running it on one's own machine is the same
   program bound to `127.0.0.1`. A public service in the manner of PDBj Mine
   is not a goal. zmine is for any lab to run for its own members, most of
   whom are structural biologists rather than informatics people and know
   RCSB PDB (clarified by the owner on 2026-12-01).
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
7. **3D view.** The entry page embeds a viewer and shows the file the entry
   was loaded from. Since 2026-12-14 it is zdepict's viewer, not Mol*
   (see "Structure files"): zmine runs on the lab's own machines, analysis
   is done by opening the file in ChimeraX or PyMOL (Path), and a
   5 MB foreign viewer did not fit ZBioKit's standalone tools.

Decided with the owner on 2026-12-01, after trying the first version:

8. **Pages present the science, not the tables.** The first version showed
   the database's tables as they are, which left its users with no idea
   what to look at. Pages follow the layout of RCSB PDB's, which most users
   know, as far as the loaded data allows; the tables stay one tab away for
   those who want them.
9. **English**, as RCSB's pages are.
10. **External links** to RCSB PDB, PDBj, PDBe, UniProt, NCBI Taxonomy,
    PubMed, DOI, EMDB, BMRB, and the wwPDB validation report are shown. They
    are links only: the server makes no request outside.
11. **No structure thumbnails** for now; zmine has no images to show.
12. **The ZBioKit look** (decided with the owner on 2026-12-01): the zmine
    logo, colours, and fonts of `zbiokit-projects/brand`, dark by default
    with a light theme by the system or the header's switch, and square
    edges with cut corners in place of rounded ones. The fonts (OFL) and
    logos are copied unchanged into `web/fonts/` and `web/brand/` and served
    from the binary under `/assets/v1/`.

## Consequences of decisions 4 and 6 together

A server with no authentication that can start a sync lets anyone who can
reach it rewrite the database from the mirror. A sync only reloads what the
mirror already holds, so it cannot inject data, but it costs time and I/O
and changes what everyone sees. The design therefore keeps writing opt-in:

- `zmine serve` binds `127.0.0.1` unless `--listen ADDR:PORT` says otherwise.
- The sync endpoints exist only with `--allow-sync DIR`, which also fixes
  the one mirror directory a sync may read. The browser never sends a path.
- At most one sync started by the server runs at a time; a second request
  is refused with 409. Since phase 4, `zmine sync` itself takes a
  session-level advisory lock on the schema for its whole run (not for a
  dry run), so a sync from the command line and one from the page cannot
  interleave: the second changes nothing and exits with code 2. The
  operations page reads the lock from `pg_locks` and shows a sync started
  elsewhere as running.

`--allow-sync` with a non-loopback `--listen` prints a warning at start
and is otherwise allowed; a further flag was considered and left out,
because the server is meant for a lab network.

## Connections and roles

`zmine serve` holds two kinds of connection.

- **Read connections** use the ordinary `PG*` connection variables. They
  should be a role with `SELECT` only on the schema, for example

  ```sql
  create role zmine_reader login;
  grant usage on schema pdb to zmine_reader;
  grant select on all tables in schema pdb to zmine_reader;
  ```

  and `PGUSER=zmine_reader zmine serve --schema pdb`. Each connection sets
  `default_transaction_read_only` and a 30-second `statement_timeout`. The
  role, not the transaction mode, is the guard for the SQL console, because
  a session can change its own transaction settings.
- **The sync job** runs `zmine sync` as a child process of the same
  executable, with the server's environment and, with `--sync-user ROLE`,
  `PGUSER` set to a role that may write (its password, if any, comes from
  `PGPASSWORD` or the password file as usual). A child keeps a long load
  out of the server's address space, reuses the CLI's cancellation and exit
  codes unchanged, and its JSON output is already deterministic. Cancelling
  from the page sends `SIGINT` to the child's process group, which stops
  the rsync of a fetch and ends the sync at an input boundary
  (`CLI_CONTRACT.md`).

The vendored client (`src/pg/`) opens one connection per `Conn`. The server
runs `--jobs N` workers (default 4), each with its own connection; a worker
accepts an HTTP connection, answers one request, and closes it, so that an
idle browser connection never holds a worker. A worker whose connection
fails opens a new one for its next request.

## Schemas

A database can hold several zmine schemas: entry layouts and a chem layout
(`POSTGRES_LIFECYCLE.md#layouts`). `zmine serve --schema NAME` names the
entry schema the pages use, and `--chem-schema NAME` the chem schema; the
compound pages are hidden without it. The server reads
`zmine_schema_metadata` at start and refuses a schema that is not a zmine
entry schema of the current version, and a chem schema that is not a chem
layout of the current version with `zmine_compound`. Chem tables are
always named with their schema, because an entry schema has tables of the
same names (`chem_comp`); the connection's search path is the entry
schema.

## Pages

Every side panel of a page, a list or a set of refinements beside the main
part, can be widened or narrowed by dragging its edge (arrow keys on the
focused edge, a double click for the usual width) and folded away with the
button on that edge (decided with the owner on 2026-12-02). Each panel keeps
its width and whether it is folded on that browser (`localStorage`,
`zmine.panel.{name}`). The panels are the refinements of the search, the
schema tree of the SQL console, and the category lists of the mmCIF File tab
and the file window. On a narrow screen the panels stack above the page
instead.

### Entry search and detail

- Search modelled on the RCSB PDB advanced search (decided with the owner
  on 2026-11-29): conditions on attributes, combined with all or any, each
  negatable; see "Entry search" below. The result is a paged, sortable
  table of PDB ID, title, method, resolution, and initial release date.
- The entry page is laid out after RCSB PDB's structure page (see "Entry
  page" below).
- zdepict's viewer shows the source file (see "Structure files").

A PDB ID typed in the header opens its entry page directly. Each category
page lists the key columns first and hides columns with no value in any
row unless asked.

### Entry page

A header and six tabs, after RCSB PDB's structure page:

- **Header:** the entry's picture (see "Entry pictures") on the left,
  enlarged over the page on a click; to its right the PDB ID, title, PDB DOI, classification, organisms,
  expression systems, whether any polymer has a mutation, deposition and
  release dates, deposition authors (the first twelve, the rest on a
  click), and funding, one organization to a line; on the ID's line, at the
  right, buttons to download the mmCIF file, copy its path, and an **Open in**
  menu: the file in zmine's mmCIF viewer or in zdepict's 3D viewer, each in
  a window of its own, or the entry at RCSB PDB, PDBj, or PDBe. (Copying a
  command for an external viewer was dropped on 2026-12-14: a browser
  cannot start a program, and the path is all such a command needs.) Values the PDB writes
  as all-capital terms ("SUBTOMOGRAM AVERAGING") are shown in title case
  here and in the Experiment tab; names such as microscopes are not.
  Below both, side by side, the experimental
  data snapshot (method; resolution and R-values for crystallography;
  resolution, aggregation state, and reconstruction method for EM;
  conformers for NMR) and the wwPDB validation slider: per metric, the
  entry's percentile rank among all entries and among entries of similar
  resolution, from `pdbx_vrpt_percentile_*`, with a link to the full report
  PDF at wwPDB. On a narrow screen everything stacks: picture, facts,
  snapshot, validation.
- **Structure Summary:** the 3D view, the primary citation (others
  folded), macromolecules grouped by polymer type (molecule, chains,
  length, organism, gene, UniProt, mutation, EC; a Sequence button opens
  the sequence in a row of its own across the table, so the columns keep
  their widths) under
  RCSB's "macromolecule content" figures, oligosaccharides, ligands (water
  left out; the ID, then its drawing when a chem schema is configured), modified residues,
  BIRD molecules, biological assemblies with their stoichiometry, and
  related entries.
- **Experiment:** per method, refinement, crystal and crystallization, data
  collection and processing, EM sample, reconstruction, imaging, and
  vitrification, NMR ensemble, experiments, and spectrometers, software,
  starting models, and the validation report's figures.
- **Sequence:** each polymer entity's sequence in blocks of ten, as many
  blocks to a line as the width holds (at most ten), coloured
  by residue class (property for proteins, base for nucleic acids; the
  choice is kept per browser), with copy, copy as FASTA, and a FASTA file,
  one entity or all.
- **Versions:** the revision history with each revision's changes.
- **mmCIF File:** the file the entry was loaded from, read when the tab is
  opened (a file over 5 MB compressed waits for a click), split into its
  categories at the `#` lines between them: a filterable list of the
  categories with their row counts, and the chosen one's text, 2,000 lines
  at a time, with a link to its table where the category is loaded. The
  file path can be copied.
- **The file in a window of its own** (`#/file/{pdbid}?c=category&v=text`,
  decided with the owner on 2026-12-02), to read beside the entry page:
  "Open in a window" on the mmCIF File tab and "In the file" on a category
  page open it, reusing one window. A list of the categories to jump to sits
  on the left (the one in view is marked and named in the URL), and the file
  shows, from its first category to its last, in one of two views:
  - **Table** (the default): the file set out as a table, nothing folded.
    Each category starts with a heading row (its name, rows, items); a loop
    follows with a row of item names and one row per row in aligned
    columns, each as wide as its name and the values of the loop's first
    500 rows (up to 40 characters, a longer value ending in an ellipsis);
    any other category follows with one row per item, its name beside its
    value. A text field is one value with its lines joined. While a loop's
    rows scroll by, its row of item names stays at the top.
    Each item and its values share one of eight colours, after Rainbow
    mmCIF. Pointing at an item's name or a value marks its column; an item's
    name opens a card at once with the dictionary's description, units, and
    allowed values, for loaded and unloaded categories alike, and a value
    shows only its item's name, so as not to cover the rows around it.
  - **Text**: every line as written, plain, with line numbers.
  A find box
  takes Enter for the next line with the text and Shift+Enter for the one
  before; the table shows the row that holds it.
  The table reads the file with one tokenizer in the page
  (`web/cifview.js`) that knows quoted values and text fields; on opening, one pass over the file
  notes, per line, the items and values before it, so that any row in view
  can be read without reading its category from the start. Only the rows in
  view are drawn; a list of more than 750,000 rows maps the scroll position
  onto its rows in proportion, because browsers cap an element's height. A category page
  opened in the main window moves an open file window of the same entry to
  that category (`BroadcastChannel`), and the window's PDB ID and "in the
  database" buttons show the entry and the category in the window that
  opened it.
- **All Data:** zmine's summaries and every category with rows, each a
  table, as the first version showed them.

The figures RCSB derives are derived the same way here: total structure
weight is the sum of entity formula weight times count, water left out;
the modeled residue count sums the polymer chains of
`zmine_chain_summary`; the deposited residue count is sequence length times
chains per polymer entity; stoichiometry letters go to polymer entities by
copy number, then entity ID (`A2B2`).

`GET /api/entries/{pdbid}` returns the page's data in four groups,
`entry`, `experiment`, `molecules`, and `validation`, besides the overview,
summaries, and provenance. Each field reads named columns of one or a few
categories (`src/serve/entry.zig`). A field whose categories are not all
selected is `null`, so that the page can say "not loaded" rather than
"none"; a selected category without rows gives `[]`. Sections whose data
is missing are left out of the page.

### Entry search

The search page follows RCSB PDB's (decided with the owner on 2026-12-01):

- **One box for free text.** Every word, or "quoted phrase", must be found
  in at least one of the title, the keywords, a polymer entity's name, an
  organism, or a deposition author; a word shaped like a PDB ID, a
  component ID, a UniProt accession, or a BIRD ID also matches that exactly.
  At most six words are used. The header's box runs the same search.
- **Refinements** beside the results, counted over the hits: experimental
  method, resolution range, organism, polymer type, classification, and
  release year. Refinements of one kind are alternatives; of different
  kinds, all apply. Values that differ only in case count together, under
  their most common spelling. Values the archive writes in capitals are
  shown in the usual spelling: "Solution NMR", "Escherichia coli".
- **Results as cards:** ID, classification, title, the first authors,
  release date, method and resolution, organisms, macromolecules, and
  ligands (water left out), sorted by relevance (the default for a
  free-text search), newest release, oldest release, best resolution, or
  PDB ID. Relevance ranks an entry the words name first, then by where the
  words occur: the start of a word of the title counts most, then of a
  molecule name, the classification, the keywords, an organism, or a
  ligand ID, and a word inside a word counts less; ties go to the newest.
- **Download** the results as CSV or TSV: every hit up to 50,000, with the
  table's columns, or from the cards the default and searched-on ones.
- **Refinements can be hidden**, the whole column (from the button beside
  the result count or the panel's edge; see "Pages") or each group, and stay
  so on that browser (`localStorage`).
- **The attributes searched on are shown** with the results (decided with
  the owner on 2026-12-01): the conditions' attributes become
  highlighted columns of the table and rows of each card, three at most with a pointer to the table for the
  rest. The server returns at most 12 columns beyond the standard ones per
  request; the table names any it could not show.
- **Results as a table**, as an alternative to cards: PDB ID and the
  columns of the Columns menu, which lists the default, added, and
  searched-on columns each with a switch, so that a column switched off can
  be switched on again, and adds any attribute with the attribute picker. A
  column with one value per entry sorts by its heading. The table scrolls
  inside a frame of the window's height with the heading row and PDB IDs
  fixed; its horizontal scroll bar is a separate bar stuck to the bottom of
  the window while the table is in view, drawn so that macOS does not hide
  it.
- **The SQL of a search** is shown: "View SQL" on any results opens it in
  the SQL console, and the conditions switch between the builder and the
  SQL of the whole search, which can be changed and run in place (changes do not go back
  to the builder). `POST /api/entries/sql` takes a search body and returns
  `{"sql": ...}`: one row per entry with the requested columns, one
  condition per line, and the values written in as quoted literals.
- **Conditions on any item are part of the search page** (decided with the
  owner on 2026-12-02, replacing the separate Advanced Search page of
  2026-12-01): under the search box, "+ Conditions on any item" opens RCSB's
  query builder, conditions on any item of the loaded categories, combined
  with all or any, each negatable. The words, the conditions, and the
  refinements apply together, and either Search button sends the words and
  the conditions as they stand. The conditions fold away again and the
  toggle then says how many apply. `#/advanced` is the same page with the
  conditions open, so earlier links and saved searches still work. An attribute is picked from a
  searchable list: the labeled attributes by group (Entry, Publication,
  Experiment, Molecules, Ligands, Validation, Counts) first, then every item
  of the loaded categories, matched by label, name, and the words of its
  dictionary description, so that "crystal ph" finds
  `exptl_crystal_grow.ph`. Each condition shows the item's description and
  units, and offers the dictionary's enumerated values.
- The whole search is in the URL (`#/search?q=...&a=...&f=...&sort=...&view=...&cols=...`),
  so it can be bookmarked and shared; links such as
  "entries with this ligand" open a search with a refinement.

The page builds an ordinary query tree for the API below; the free text and
refinements are not a separate API.

`POST /api/entries/search` takes a query in the shape of the RCSB Search
API, a tree of `group` nodes over `terminal` nodes:

```json
{
  "query": {"type": "group", "logical_operator": "and", "nodes": [
    {"type": "terminal", "attribute": "exptl.method", "operator": "exact_match", "value": "X-RAY DIFFRACTION"},
    {"type": "terminal", "attribute": "zmine.resolution", "operator": "less_or_equal", "value": "2.0"},
    {"type": "terminal", "attribute": "pdbx_entity_nonpoly.comp_id", "operator": "exact_match", "value": "HEM", "negation": true}
  ]},
  "sort": {"attribute": "zmine.initial_release_date", "direction": "desc"},
  "offset": 0,
  "limit": 25,
  "facets": true,
  "columns": ["cell.volume"]
}
```

and answers `{"total": N, "entries": [...]}`, with
`"facets": {attribute: [{"value": V, "count": N}, ...]}` when asked: the most
frequent values of `exptl.method`, `zmine.organism`, `entity_poly.type`, and
`struct_keywords.pdbx_keywords`, release years of
`zmine.initial_release_date`, and for `zmine.resolution` the index of the
range in 1.5, 2, 2.5, 3, 4 Å (0 below 1.5, 5 from 4 up), each entry counted
once per value. `columns`, at most 12 attribute names, adds those
attributes to every result row. Without `query` every entry
matches. A terminal matches an entry when any of the entry's values of the
attribute satisfies it, as RCSB does for multi-valued attributes. Values are
strings and bound as parameters; the one exception is the words of a
relevance sort, below.
A query has at most 64 nodes and 8 levels; `limit` is at most 100.
`"sort": {"attribute": "relevance", "terms": ["kinase", "Homo"]}`, with 1
to 10 words, ranks as the free-text search does; the words go into the SQL
as escaped literals, matched as text, never as patterns.

Every item of every loaded category is an attribute, named
`category.column` (the column name of the item, `CATALOG.md`): numbers and
dates by their column type, everything else text. Such an item has one
value per entry, and so can be sorted by, when its category's key is the
entry alone (`cell`, `struct`); otherwise it has a value per row. On top of
those, `src/serve/search.zig` lists attributes with a label and a group for
people: some are plain items (`refine.ls_r_factor_r_free`, labeled "R-free"
and taken as the least value so that it sorts), some combine or filter
items (`zmine.organism`, the primary citation's `zmine.citation_*`), and
some are zmine's own values. `GET /api/attributes` lists the labeled
attributes with their operators, every item of the loaded categories as
`[column, kind, single]`, and the operators of each kind. `GET
/api/dictionary` returns, under `categories`, the dictionary's description,
groups, and links of each loaded category, and the description, units, and
enumerated values of its items. Links are `parents` (the categories it
points to) and `children` (those that point to it), each with the category
and the pairs of columns by stored name. `others` gives the description and
groups of the linked categories that were not loaded, and `groups` every
category group. `GET /api/dictionary/{category}` gives the description,
groups, and items of any one category of the catalog, loaded or not, for the
file window's headings and tooltips; an unknown name is 404. Both come from
the same dictionaries as the catalog
(`tools/catalog/generate_dictionary.py`, `src/catalog/dictionary.json`); the
database has the same facts as tables (`DICTIONARY_TABLES.md`).

Some of the labeled attributes:

| Attribute | Kind | Value |
| --- | --- | --- |
| `pdbid` | keyword | either form of the PDB ID |
| `struct.title` | text | |
| `struct_keywords.pdbx_keywords`, `struct_keywords.text` | text | |
| `audit_author.name` | text | deposition authors, in their order |
| `zmine.organism` | text | source organisms of `entity_src_gen`, `entity_src_nat`, and `pdbx_entity_src_syn` together |
| `entity_src_gen.pdbx_host_org_scientific_name` | text | expression systems |
| `entity.pdbx_description` | text | names of polymer entities |
| `struct_ref.pdbx_db_accession` | keyword | sequence database accessions, such as UniProt's |
| `exptl.method` | keyword | one per method |
| `zmine.resolution` | number | the least of `refine.ls_d_res_high` and `em_3d_reconstruction.resolution` |
| `zmine.initial_release_date` | date | the earliest `pdbx_audit_revision_history.revision_date` |
| `entity_poly.type` | keyword | one per polymer entity |
| `pdbx_entity_nonpoly.comp_id` | keyword | one per non-polymer entity |
| `chem_comp.id` | keyword | every chemical component of the entry, polymer residues included |
| `pdbx_molecule.prd_id` | keyword | every BIRD molecule of the entry |
| `zmine.entity_count`, `zmine.polymer_entity_count`, `zmine.chain_count`, `zmine.assembly_count`, `zmine.model_count`, `zmine.atom_site_count` | number | from the summary tables |

Text operators are `contains_phrase` (case-insensitive, `%` and `_` taken
literally) and `exact_match` (case-insensitive); keywords take
`exact_match`; numbers and dates take `equals`, `less`, `less_or_equal`,
`greater`, and `greater_or_equal`; every attribute takes `exists`. An
attribute whose categories the schema did not load is listed as unavailable
and refused in a query; so is an item of an unloaded category. Giving an
item a label is adding a row to the table in `src/serve/search.zig`.

Each condition is an `exists` subquery on the attribute's table, keyed by
`pdbid`, so no new index or schema change was needed. The speed on a
full-mirror database is in "Observations" below.

### Lists, comparison, charts, and the database

What a local database makes easy (decided with the owner on 2026-12-01 as
ways to go beyond a copy of RCSB):

- **ID lists** (`#/ids`): paste up to 10,000 PDB IDs, UniProt accessions,
  ligand, component, BIRD, or taxonomy IDs, or gene names; the result is an
  advanced search with the `in` operator, as a table. For PDB IDs, the ones
  not in the database are listed. `in` takes a JSON array of strings and
  compares as `exact_match` does.
- **Comparison** (`#/compare?ids=...`): entries selected with the boxes
  beside results (kept for the browser tab, at most 50; a bar at the bottom
  offers Compare) side by side, one row per attribute, rows whose values
  differ marked; rows are added with the attribute picker.
- **Charts:** a third results view draws how any attribute is distributed
  over the hits: a histogram for numbers (by default over the 1st to 99th
  percentile, values beyond in the end bars), years for dates, the most
  frequent values for text. A bar refines the results to it. `POST
  /api/entries/aggregate` takes a search body and `"aggregate":
  {"attribute": NAME, "bins": N, "top": N, "min": X, "max": X}`.
- **Statistics** (asked for by the owner on 2026-12-01 once the whole
  archive was loaded): a fourth results view groups the hits by one
  attribute and optionally a second, and shows the entries in each group,
  or the mean, median, least, or greatest of a numeric attribute with one
  value per entry over them, as a chart (stacked bars for counts, lines for
  a measure by two attributes) and a table whose cells shade with their
  value. It opens on release year by experimental method. Numbers are
  grouped into bins over their 1st to 99th percentile, dates by year, and
  text by value, case folded, the most frequent kept (30 for rows, 8 for
  columns) and the rest as "Other". A cell lists its entries; the table
  downloads as CSV; "Open as SQL" puts the same pivot, as rows of SQL, in
  the console. `POST /api/entries/aggregate` takes `"pivot": {"rows":
  {"attribute": NAME, "bins": N, "top": N}, "columns": {...}, "measure":
  {"op": "count"|"mean"|"median"|"min"|"max", "attribute": NAME}}` and
  answers the groups of each dimension and `cells` as `[row key, column
  key, entries, value]`; `POST /api/entries/sql` with the same body answers
  the SQL. On the full archive a pivot of every entry takes 0.9-2 s.
- **The database at a glance** on the search page before a search: entries,
  release years, categories, searchable items, size, and the last load, with
  links to what only a local database offers.

### Library

Saved searches, table templates, and the search history are the
viewer's own, kept in the browser (`localStorage`, decided with the owner on
2026-12-01) so that the server stays read-only and needs no accounts:

- **Saved searches:** the Saved menu beside results names and saves the
  search (its URL, which holds the whole search) and opens recent ones.
- **Table templates:** the Columns menu saves the table's columns under a
  name and applies a saved set.
- **History:** every search run, the last 200, newest first.
- **Library page** (`#/library`): all three, with rename, delete, "As SQL"
  for a saved search, and export to and import from a JSON file, the way to
  keep them or pass them to a colleague. Importing adds to what is there.

### Settings

`#/settings` keeps the viewer's display defaults (results as cards or a
table, the sort, entries per page, the text size) in the browser; the
Library export carries them along. Because PyMOL's and ChimeraX's HTTP
clients do not ask for gzip,
`/api/entries/{pdbid}/file` sends a gzip file decompressed to a client
whose `Accept-Encoding` lacks gzip.

Pages lead with what to do and keep explanations behind a "?" that shows
them on hover, focus, or a tap (`help` in `web/icons.js`); actions with a
common symbol (download, copy, SQL, save, the result views, settings, the
theme) are icon buttons whose words are their tooltip and accessible name,
asked for by the owner on 2026-12-01 because the pages read as too wordy.
The icons are zmine's own line drawings with square ends; the "?" is round.

Text sizes are in rem: body text is 16 px and nothing is under 11 px,
after the owner found the first sizes (15 px body, labels of 11-13 px in
grey) hard to read on 2026-12-01. The text size setting scales the root
size from 90% to 140%, which scales every text and leaves the rest of the
layout as it is; the browser's own zoom scales everything.

### Categories

`#/categories` lists the categories the database loaded with the
dictionary's description, item count, number of links, and PostgreSQL's
estimates of rows and size (from `/api/schema`), sortable by name, rows, or
size, and narrowed to one of the dictionary's category groups
(`?group=refine_group`). Its search finds categories and items by name or by
words of their descriptions ("resolution" lists every resolution item). A
category's page shows its groups, then its related categories: the parents
it points to on the left, itself with its key in the middle, and the
children that point to it on the right, each with the columns that link
them. Loaded categories come first and link to their pages; the others are
marked as not loaded. A list longer than twelve folds. The code button of a
loaded relative opens a join of the two in the SQL console, on the link and
on `pdbid`. The page then lists its items with kind, units, description,
enumerated values, and key items, and for each item finds the entries that
have it (an advanced search) or shows it as a column of the results table;
the category opens in the SQL console.
`/api/attributes` lists each loaded category as `[name, items, key
columns]`.

### SQL console

Mine's own model, one read-only statement at a time, grown into a small
workbench (asked for by the owner as "a mini pgAdmin" on 2026-12-01; the
owner chose a vendored CodeMirror over a hand-written editor):

- **Schema tree:** every schema, table, and view the console can read, with
  estimated rows, columns, types, and primary keys, filtered by name; the
  dictionary's description on hover. A column inserts its name, a table's
  "100 rows" opens `select * ... limit 100` in a new tab and runs it. `GET
  /api/sql/catalog` answers `{"current": SCHEMA, "schemas": [{"name",
  "tables": [{"name", "kind", "rows", "description", "columns": [[name,
  type, key position or null]]}]}]}`, the current schema first.
- **Editor:** CodeMirror 6 with PostgreSQL highlighting and completion of
  keywords, tables, and columns (also after a table alias), vendored as one
  bundle (`web/vendor/codemirror/`, built from `tools/codemirror/`, MIT) and
  loaded only on this page. ⌘/Ctrl+Enter runs, ⌘/Ctrl+Shift+Enter
  explains, ⌘/Ctrl+S saves. Query tabs, renamed by a double click, are kept
  in the browser.
- **Results:** a grid sorted by a heading and filtered by text (PDB IDs link
  to their entries); per-column statistics (values, NULLs, distinct, least,
  greatest, mean, median, most frequent); and a chart (bars, line,
  histogram, scatter) of chosen columns, all over the rows returned.
- **Plan:** Explain runs the statement as `EXPLAIN (ANALYZE, BUFFERS,
  FORMAT JSON)` through the same console and draws the plan as a tree with
  actual against estimated rows and the time of each step, shading the
  slow ones. ANALYZE executes the statement, inside the same read-only,
  rolled-back transaction and timeout.
- **Saved queries and history** (the last 100 statements run) are in the
  Library with the saved searches, and travel in its JSON export.

`POST /api/sql` takes `{"sql": "...", "format": "json"}` or `"csv"`.

- The statement goes through the extended query protocol, which accepts
  only one statement; `$1` parameters are refused.
- It runs in a `begin transaction read only` that is always rolled back, so
  that nothing it does, not even a `set`, outlives the request. The
  read-only role remains the guard against functions with effects outside
  the transaction.
- Every column is received in PostgreSQL's text format, so any type can be
  shown. In JSON, integers, floats, and numerics with at most 15
  significant digits are numbers, booleans are booleans, and everything
  else, including larger numbers and `NaN`, is a string. Each column has
  its `format_type` name.
- A JSON result has at most `--max-rows` rows (default 10,000, at most
  1,000,000), with `truncated` set when there were more; the server asks
  PostgreSQL for one row more than it shows, so a large result is not read
  to its end. A CSV download streams every row, within the statement
  timeout; NULL and the empty string are both an empty field. An error
  after the CSV header was sent can only end the stream early.
- A failed statement answers 400 with PostgreSQL's `message`, `sqlstate`,
  `position` (in characters, from 1), and `hint`; the page points at the
  position in the text.

The page offers a few example statements and keeps the last statement in
the browser. A category page links to the console with a statement that
selects that category's rows for the entry.

### Compound structure search

Needs `--chem-schema`. `POST /api/compounds/search` takes
`{"mode": ..., "query": ..., "threshold": ..., "offset": 0, "limit": 24,
"filters": [...], "sort": {...}}` (at most 100) and answers
`{"total": N, "compounds": [...]}`, each with `compound_id`, `source`
(`ccd` or `prd`), `name`, `formula`, `canonical_smiles`, `similarity`,
`properties`, and `entries`:

- `text` matches `zmine_compound` IDs and names case-insensitively
  anywhere in them, an exact ID first. It needs no extension.
- `substructure` (a SMILES), `smarts`, and `similarity` (Tanimoto on Morgan
  fingerprints, at least `threshold`, default 0.5, best first) search
  `zmine_chem_mol` with the queries of
  `CHEM_DOMAIN.md#search-with-the-zchem-extension`. They need the zchem
  extension; the server finds its schema at start and names its types and
  operators with it (`operator("public".@>)`), and `/api/info` says
  whether structure search is available. A hit is a component definition:
  a PRDCC block is reported under its PRD ID. A query the extension cannot
  read answers 400 with its message.
- `filters`, up to 24 of `{"name": ..., "min": ..., "max": ...}`, keep
  the compounds whose descriptor in `zmine_chem_descriptor`
  (`CHEM_DOMAIN.md#descriptors`) lies within the bounds, either of which
  may be left out; a compound without descriptors fails them. `sort`,
  `{"name": ..., "order": "asc"|"desc"}`, orders by a descriptor, missing
  values last, instead of the mode's order. Both work in every mode, and a
  `text` search with filters may have an empty query, which searches every
  compound. `properties` are the compound's descriptors, or null: those of
  its own component, or for a PRD of its first definition, the PRDCC one
  before a CCD one. A filter over every compound of the CCD takes about
  0.3 s.
- `entries` counts the entries whose `chem_comp` names a CCD component, or
  whose `pdbx_molecule` names a PRD; it is null when the entry schema does
  not load that category. Each is one grouped scan of the entry table per
  page.

`GET /api/compounds/{id}` (the ID in any case) gives the `zmine_compound`
row, the `chem_comp` row, the SMILES of every definition with its warnings,
the zchem descriptors of every definition as `properties`, the
`pdbx_chem_comp_descriptor` rows when that category is loaded, and the
entries containing the compound: their number and the first 1,000.

Structure files are written by zchem inside the server too, from the
`chem_comp_atom` and `chem_comp_bond` rows of the compound's first
definition (the PRDCC one for a PRD), built as the chem load builds the
molecule: `GET /api/compounds/{id}/structure?format=sdf|mol|mol2|pdb|xyz
&coordinates=ideal|model|2d&hydrogens=true|false` (by default SDF, ideal,
and the hydrogens the definition lists kept in 3D and left out in 2D). A
2D set is a layout zchem draws, with the stereo read from the 3D
coordinates. The file comes as an attachment named
`{ID}_{coordinates}.{format}`; an SDF record carries `ID`, `NAME`, and
`COORDINATES` fields. A definition without a complete set of the asked
coordinates, or without atoms, answers 404 with the reason, and a schema
that does not load both categories answers 404 for every compound
(`/api/info` says `structure_files`). Nothing is stored. Read back with
zchem, the files of `NAG`, `ATP`, and `PRD_000001` in every set of
coordinates give the stored SMILES, stereo included. The compound page
offers them as a format, coordinates, and hydrogens choice beside its
other buttons.

Structure drawings are made by zchem inside the server, so they need no
extension: `GET /api/compounds/{id}/image.svg` draws a compound's SMILES,
and `GET /api/depict.svg?smiles=...` any SMILES (the page shows the query
as it is typed). `highlight=PATTERN&kind=smiles|smarts` marks the atoms a
pattern matches; a pattern that cannot be read draws without marks.
Values in the query string are percent-decoded, and `+` stays a plus sign.
The page shows the hits as cards with their drawings, the matched atoms
marked for a substructure search, and the weight, logP, and TPSA with the
descriptor sorted by. Beside them, in a side panel, are a minimum and a
maximum for each descriptor (the common ones first, the rest under
"More", each explained on hover) and three presets that replace them:
the rule of five (at most one violation), fragment-like (the rule of
three), and lead-like. Changing a bound searches again after a pause; the
sort is chosen above the cards.

A compound page (`#/compound/{id}`, reworked with the owner on
2026-12-14) leads with two large pictures on the left, the 2D drawing and
the compound in 3D drawn by zdepict from its ideal coordinates (`GET
/api/compounds/{id}/picture`, from the SDF the download writes, model
coordinates where the ideal ones are incomplete; either is enlarged on a
click). To their right are the ID with a Files button and an Open in menu,
the name, the facts (formula,
weight, type, release status in words), the SMILES and InChIKey, each
copied on a click, and a button that finds the entries containing it.
The Open in menu has the definition in the mmCIF viewer (the file window
of entries at `#/compound-file/{id}`, reading the mmCIF the Files tab
writes, with each category linked to the Definition tab), the ideal
coordinates as SDF in zdepict's viewer, and, for a CCD component, the
component at RCSB PDB and PDBe. The Files tab has the same two viewers
beside Copy and Download.
Four tabs follow:

- **Summary:** the zchem descriptors as four cards (size, polarity,
  shape, drug-likeness; one column per definition when there are
  several); **similar compounds**, a similarity search with the compound's
  own SMILES (Tanimoto at least 0.5 on Morgan fingerprints, itself left
  out, the best twelve as cards, with a link that opens the full search
  with that query); the identifiers (zchem's canonical SMILES and the
  dictionary's descriptors); and the first entries.
- **Files:** a file chosen by format (SDF, MOL, MOL2, PDB, XYZ, or the
  mmCIF definition), coordinates, and hydrogens as buttons, each format
  explained in a line, the file shown in full before it is downloaded or
  copied.
- **Definition:** every loaded category of the definition's blocks (a
  PRD's own and its PRDCC's), from `GET /api/compounds/{id}/definition`:
  a one-row category as names and values, the rest as tables, rows with a
  `pdbx_ordinal` in its order. The same JSON gives each column's item as
  the dictionary spells it, and the page writes it back as mmCIF for the
  Files tab: items no row has are left out, a missing value is `?`, and
  numbers are as PostgreSQL stores them, so the text is the definition
  rebuilt, not the file's bytes. zdepict reads it as a component.
- **Entries:** the entries that contain it, up to the first 1,000, and a
  search for all of them.

Its entry search is
for `chem_comp.id` or `pdbx_molecule.prd_id`, two attributes added to the
entry search for it, and category pages link component and PRD IDs to
their compound pages. A structure editor is not in this version; the query
is typed as SMILES or SMARTS.

### Operations

- The sync panel (see below), the latest syncs, and the load runs, newest
  first, each opening a page of its own: a run's files, blocks (marked when
  a later run replaced them), and warnings; a sync's counts and changes,
  failures first.
- The import warnings of the current blocks, by code, and the latest 200.
- The schema: its metadata, size, tables and views with estimated rows and
  sizes, and the resolved profiles its runs used.

With `--allow-sync DIR` the panel has a button that starts `zmine sync
DIR` (`zmine sync DIR --fetch SOURCE`, labelled "Fetch and sync", with
`--sync-fetch SOURCE`), and one that stops it with `SIGINT`, which ends it at an input
boundary (`CLI_CONTRACT.md`). The sync loads the schema's own category
selection, which the server writes to a selection file at start; it uses
no `--plus` or `--validation` folder, so a beta-archive mirror's reports
next to the entries are found and others are not. Its output goes to a log
file the panel shows. Progress is read from the database rather than the
child: the sync's `zmine_sync_run` row and the `zmine_sync_change` rows it
has committed, against the files it found to load. The panel polls every
two seconds while a sync runs. While rsync fetches, the run has no row
yet and the log shows the fetch; a sync's page says what it compared and,
after a fetch, how many files and bytes were fetched and deleted.

## Structure files

The 3D view fetches `GET /api/entries/{pdbid}/file`, which streams the file
named in `zmine_block_source`. A gzip file is sent as stored with
`Content-Encoding: gzip`, so the browser decompresses it and no CPU is
spent on it in the server; the same link downloads the file. The server
serves only paths that `zmine_block_source` records, so the endpoint cannot
be used to read other files. An entry whose recorded file has since moved
or gone answers 404 `file_gone`.

The viewer is [zdepict](https://github.com/N283T/zdepict)'s, one HTML page
with zdepict built to WebAssembly inside it. It is not kept in this
repository: `build.zig` runs the zdepict that `build.zig.zon` pins, on the
build machine, as `zdepict --format html -o viewer.html`, and embeds what it
writes. The server sends it under `/vendor/zdepict-{commit}/viewer.html`,
the first seven characters of the pinned commit, with a long cache
lifetime; `/api/info` names that path as `viewer`. Updating the viewer is
pinning a newer zdepict, which also draws the pictures (see "Entry
pictures"); no Node toolchain or copied bundle is involved. The page
carries zdepict's licence (MIT) and its third-party notices in a comment
at its top.

"Show in 3D" on the Structure Summary loads the page (1.7 MB) into a frame
as `viewer.html#url=%2Fapi%2Fentries%2F{pdbid}%2Ffile`: a link's `url`
fetches a file from the page's own host and refuses any other, so the
viewer reads the entry from this server and makes no other request unless
someone fetches an ID in it by hand. "Open in a window" opens the same
address in a tab. The viewer turns, colours, selects and saves pictures and
movies; it does not measure, which is left to ChimeraX or PyMOL through the
entry's Path and Open in buttons.

## Entry pictures

Search results and the entry page show a picture of each entry, drawn in
the server by [zdepict](https://github.com/N283T/zdepict), a Zig library
of the same family, from the file the entry was loaded from:
`GET /api/entries/{pdbid}/picture?size=thumb` (320 x 240, the default) or
`size=large` (960 x 720), a PNG with a transparent background, so that it
sits on the light and the dark theme alike.

- **What is drawn.** The first biological assembly, where the file has
  one, else the deposited coordinates, in zdepict's automatic style and
  look (a cartoon for polymers). zdepict draws the same bytes from the same
  file, so a picture needs no other name than the file and how it is drawn.
- **When.** A picture is drawn when it is first asked for, not at load:
  most entries are never looked at, and pictures of all of them would take
  about 7 GB. A thumbnail takes 0.05 to 0.3 s on an M2 Max (ReleaseFast);
  the largest entries, such as the 2.4-million-atom 3J3Q, about 3 s.
  At most half the workers draw at once, since each holds a whole file in
  memory, and a file larger than 512 MiB as stored is not drawn (422
  `too_large`). A file zdepict cannot read answers 422 `cannot_draw`; the
  page then shows an empty frame.
- **Keeping them.** With `--picture-cache DIR` the server keeps each
  picture in `DIR/{pdbid}/{size}-{key}.png`, where the key is a hash of the
  source path, its size and modification time, the size, and the renderer
  (`picture.renderer`, the pinned zdepict commit and a version of the
  options). A sync that replaces the file, or a new zdepict, gives a new
  key; the older picture of that size is deleted when the new one is
  written. The folder can be emptied at any time.
- **In the browser.** The key is also the ETag, sent with
  `Cache-Control: no-cache`, so a browser keeps the picture and asks
  before each use, and the server answers `304` without drawing or reading
  the cache.

## HTTP API

JSON throughout, deterministic field order, errors as
`{"error": {"code": ..., "message": ..., "subject": ...}}` with a matching
status: 400 for a refused query, 404 for an unknown entry, category, or
path, 405 for a wrong method, 500 when PostgreSQL refuses a statement, and
503 for a statement timeout or an unreachable database. Rows marked with a
later phase are not implemented.

| Method and path | Purpose |
| --- | --- |
| `GET /` and static paths | the front end |
| `GET /api/info` | zmine version, schema, schema version, layout, loaded categories, entry count |
| `GET /api/dictionary/{category}` | the description, groups, and items of one catalog category, loaded or not |
| `GET /api/attributes` | the search attributes, their kinds and operators, and whether they are available |
| `POST /api/entries/search` | search, paged (see "Entry search") |
| `POST /api/entries/export` | every hit of a search, at most 50,000, as CSV or TSV (`"format"`), with the PDB ID and the `columns` asked for (at most 40) in that order; arrays joined by `; ` |
| `GET /api/entries/{pdbid}` | the entry page's data (see "Entry page"), overview, summaries, provenance, warning count, and the categories with rows |
| `GET /api/entries/{pdbid}/categories/{name}?limit=N` | one category's rows for the entry, key columns first, at most `N` (default 1,000, at most 100,000) |
| `GET /api/entries/{pdbid}/file` | the source file, gzip as stored with `Content-Encoding` |
| `GET /api/entries/{pdbid}/picture?size=` | a PNG of the entry, `thumb` or `large` (see "Entry pictures") |
| `POST /api/sql` | run one read-only statement (see "SQL console") |
| `GET /api/sql/catalog` | the schemas, tables, views, columns, and keys the console can read |
| `POST /api/compounds/search` | compound search (see "Compound structure search") |
| `GET /api/compounds/{id}` | one compound, its definitions, their properties and descriptors, and entries |
| `GET /api/compounds/{id}/image.svg` | a drawing, optionally with `highlight` and `kind` |
| `GET /api/compounds/{id}/picture` | the compound in 3D as a PNG, drawn by zdepict |
| `GET /api/compounds/{id}/definition` | every loaded category of the compound's definition blocks, with the dictionary's item names |
| `GET /api/compounds/{id}/structure` | a structure file: `format`, `coordinates`, `hydrogens` |
| `GET /api/depict.svg?smiles=...` | a drawing of any SMILES |
| `GET /api/runs?offset=&limit=`, `GET /api/runs/{id}` | load runs, newest first, and one run |
| `GET /api/syncs?offset=&limit=`, `GET /api/syncs/{id}` | syncs, newest first, and one sync's changes |
| `GET /api/warnings` | warnings of the current blocks, by code, and the latest |
| `GET /api/schema` | metadata, tables, sizes, and profiles |
| `GET /api/sync` | the sync lock, the latest sync, and the job |
| `POST /api/sync`, `DELETE /api/sync` | start and stop the sync job (403 without `--allow-sync`, 409 when busy or idle) |

Server-sent events for sync progress are an option once the polling
version works.

## Observations

On 2026-11-29, 20,000 entries of the local mirror (every eighth hash
directory) loaded with the default set in 61 seconds on a ReleaseFast
build. Searches through `zmine serve`, timed with `curl` once the caches
were warm: every entry 14 ms, a title phrase 27 ms, X-ray and resolution
at most 2 Å 58 ms, at least ten chains 57 ms, every entry sorted by release
date 38 ms, and an entry page 83 ms. The first run of a query after loading
took up to 0.7 s. The cost grows with the number of entries, since every
condition is checked per entry; about 0.7 s is expected for the full
archive, which is acceptable for now. If it is not, the derived counts can
become columns of an entry-level table.

On 2026-12-01, the same 20,005 entries: every entry with facets 0.25 s
(0.9 s cold), and the free text "kinase Homo sapiens" with facets 0.64 s.
The full-archive measurement follows.

On 2026-12-01, the whole local mirror: 250,059 entries with their
validation reports, loaded in three manifests of at most 90,000 (the
manifest limit is 100,000) with `--jobs 10` in 947 seconds, 27 GB in an
untuned PostgreSQL 18 (128 MB shared buffers). One entry failed (3zw1, whose
validation report repeats a `pdbx_vrpt_asym` row); loads now drop such
exact repeats with a `duplicate_rows` warning, and 3zw1 loads. Times through `zmine
serve` at first and, where it differs, on a repeat:

| Request | First | Repeat |
| --- | ---: | ---: |
| every entry, a page | 0.46 s | |
| every entry with facets (counted at startup) | 0.46 s | |
| free text "kinase" with facets | 2.6 s | 0.64 s |
| free text "kinase Homo sapiens" with facets | 4.7 s | 1.7 s |
| free text, a page by relevance instead of newest: "kinase", "protein" (146,749 hits), "kinase Homo sapiens" | 1.2 s, 2.4 s, 3.1 s (newest: 0.7 s, 1.2 s, 1.7 s) | |
| X-ray and resolution ≤ 2 Å with facets | 2.7 s | 0.56 s |
| ligand HEM with facets | 1.3 s | 0.11 s |
| crystallization pH ≤ 4.5 (any item) | 0.06 s | |
| sorted by R-free | 0.33 s | |
| a list of 1,000 PDB IDs | 0.03 s | |
| chart of resolution, of space groups, over every entry | 0.6 s, 0.4 s | |
| export of 50,000 rows, 5 columns | 4 s | |
| an entry page (4HHB, the 4V6X ribosome) | 0.1 s | |

What made it so: a condition reads its attribute's values for every entry
at once and keeps the entries that match (`b.pdbid in (select ...)`), one
scan and a join, instead of looking each entry up; on the full archive a
condition on molecule names took 2.9 s the first way and 0.12 s this way,
and a list of 1,000 IDs timed out at 30 s. Values that need a row per entry
(the counts of the summaries, which are 0 for an entry without rows) keep
the lookup per entry. Facets are their own query, kept per condition until
a load or a sync changes the data, and the browser asks for them only when
the condition changes, so pages, sorts, and views of a search reuse them;
those of every entry are counted when the server starts.

## Phases

1. Done: `zmine serve` on `std.http.Server`, the workers, the embedded
   front end, `/api/info`, entry search, and entry and category pages
   without Mol*. `scripts/test-serve.sh` (part of `pixi run
   test-integration`) loads the fixtures, serves them as a read-only role,
   and checks every endpoint against the database.
2. Done: the SQL console, `--max-rows`, and text-format results and an
   Execute row limit in the vendored client (`QueryOpts.text_results`,
   `QueryOpts.max_rows`).
3. Done: compound search, `--chem-schema`, and drawings with zchem.
   `scripts/test-serve.sh` covers the parts without the extension and
   `scripts/test-chem-search.sh` (`pixi run test-chem-search`) the
   structure searches through the API.
4. Done: the operations page, the sync job (`--allow-sync`,
   `--sync-user`), and the sync lock. Progress comes from the database, so
   `zmine sync` needed no `--progress`.
5. Done: `/api/entries/{pdbid}/file` and the vendored Mol* on the entry
   page; Mol* was replaced by zdepict's viewer on 2026-12-14.

After the owner tried the first version (2026-12-01), the pages are being
reworked after RCSB PDB's: the entry page and the search are done.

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

