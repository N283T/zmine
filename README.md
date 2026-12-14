# zmine

**zmine** renews [PDB Mine](https://doi.org/10.1093/database/baq021) and
[`pdb-mine-builder`](https://github.com/N283T/pdb-mine-builder): it loads
PDBx/mmCIF entries into PostgreSQL with a Zig-native, streaming pipeline. It
is a standalone-first member of the
[ZBioKit](https://github.com/N283T/zbiokit-projects) family.

> [!NOTE]
> zmine is in early implementation. The native path runs from plain/gzip
> PDBx/mmCIF through streaming transforms and PostgreSQL COPY. General
> category loading with user selection, the second goal below, works end to
> end: the categories named in a selection file are read and typed from a
> dictionary-derived catalog and loaded into one table each, and without such
> a file a default set of 249 categories is loaded. A full PDB mirror loads
> with that default set in about 23 minutes. The chemistry reference data
> (CCD, BIRD, component models) loads into its own schema with canonical
> SMILES from zchem (`docs/CHEM_DOMAIN.md`), and PDBe's SIFTS flat
> files load into tables of their own (`docs/SIFTS.md`). `zmine serve` is
> the GUI: entry search, entry pages with pictures and a 3D view drawn by
> [zdepict](https://github.com/N283T/zdepict), a SQL console, compound
> search, and an operations page with sync, in a browser (`docs/GUI.md`).
> `zmine mcp` lets Claude and other MCP clients query the same database,
> read only (`docs/MCP.md`). The CLI, database schema, HTTP API, and MCP
> tools are not a stable release surface.

## Goals

1. **Speed.** Parsing, transformation, and import run in Zig.
2. **The user chooses what is loaded.** Mine has a table for every mmCIF
   category, and many are rarely used. zmine loads the categories the user
   selects. Tables follow mmCIF category names and columns follow item names,
   as in Mine; types and NULL handling are revisited rather than copied.
3. **More than the metadata.** Mine was built from no-atom metadata. zmine
   reads the whole entry, coordinates included, and adds summaries the
   metadata never had, without having to store every atom row.
4. **A GUI** in the browser, served by `zmine serve`.

`pdb-mine-builder` and the original Mine schema definitions remain the
references for names, types, and behavior. A cross-language performance
baseline is not a zmine deliverable.

## Pipeline

```text
.cif / .cif.gz
    -> Zig-native streaming PDBx/mmCIF parser
    -> selected category tables and streaming scientific summaries
    -> PostgreSQL bulk import
```

Correctness and observability come before feature breadth. zmine does not
need to reproduce every `pdb-mine-builder` pipeline, and no deployment has to
load every category.

## Planned capabilities

### Near term

- PDBx/mmCIF lexical and structural parsing in Zig
- Streaming processing for large `atom_site` loops
- General, catalog-driven loading of mmCIF categories into one table each
- User selection of categories and derived summaries
- Typed transformation and validation
- Fast PostgreSQL import, preferably through COPY
- Golden tests against representative real PDB entries
- Reproducible native performance and memory regression measurements

### Later

- Default and optional category sets
- Unified chemical data under a `chem` domain
- Additional `atom_site`-derived summaries
- Results produced by other standalone ZBioKit tools
- Stable machine-readable query interfaces
- A GUI built on top of the stable database/query layer

## Explicit non-goals

- Reimplementing every `pdb-mine-builder` feature before the first release
- Copying Mine's types, NULL handling, or keys where current PostgreSQL
  allows something better; category and item names are kept
- Supporting EMDB or IHM as first-class pipelines
- Building the GUI before the ingestion core and schema stabilize
- Tightly coupling sibling ZBioKit repositories as implementation libraries

## Documentation

- [Project plan](docs/PROJECT_PLAN.md)
- [Category catalog](docs/CATALOG.md)
- [The dictionary in the database](docs/DICTIONARY_TABLES.md)
- [M0 correctness contract](docs/M0_CONTRACT.md)
- [Structure summary contract](docs/STRUCTURE_SUMMARY_CONTRACT.md)
- [Internal parser contract](docs/PARSER_CONTRACT.md)
- [Provisional CLI contract](docs/CLI_CONTRACT.md)
- [Provisional profile semantics](docs/PROFILE_CONTRACT.md)
- [Provisional PostgreSQL lifecycle](docs/POSTGRES_LIFECYCLE.md)
- [Optional local PDB mirror smoke workflow](docs/MIRROR_SMOKE.md)
- [Single-file ingest profile](docs/INGEST_PROFILE.md)
- [Chemistry reference data](docs/CHEM_DOMAIN.md)
- [SIFTS](docs/SIFTS.md)
- [Keeping a database up to date (`zmine sync`)](docs/SYNC.md)
- [Database dumps: restoring one, `zmine relocate`, making one](docs/DUMP.md)
- [The browser front end (`zmine serve`)](docs/GUI.md)
- [The MCP server (`zmine mcp`)](docs/MCP.md)
- [Validation reports](docs/VALIDATION_REPORTS.md)
- [Architecture outline](docs/ARCHITECTURE.md)
- [Open design decisions](docs/DESIGN_DECISIONS.md)
- [Session handoff](docs/SESSION_HANDOFF.md)

## Related local projects

- `/Users/nagaet/pdb-mine-builder` — reference Python implementation
- `/Users/nagaet/ghq/github.com/N283T/zbiokit-projects` — ZBioKit planning
- `/Users/nagaet/ghq/github.com/N283T/pg.zig` — upstream of the client vendored in `src/pg/`
- `/Users/nagaet/ghq/github.com/N283T/zsasa` — mature ZBioKit reference

## Development quick start

The locked Pixi environment supplies Zig and the disposable local PostgreSQL
server used by tests:

```sh
pixi run check
pixi run test-memory
pixi run test-integration
zig build run -- inspect tests/fixtures/pdb/1crn.cif.gz
zig build run -- survey --manifest corpus.txt
zig build run -- profile show --categories selection.txt
```

The integration harness creates a temporary PostgreSQL cluster directly on the
host and removes it afterward; it does not require Docker or a VM.
