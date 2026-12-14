# zmine

**zmine** renews [PDB Mine](https://doi.org/10.1093/database/baq021) and
[`pdb-mine-builder`](https://github.com/N283T/pdb-mine-builder): it loads
PDBx/mmCIF entries into PostgreSQL with a Zig-native, streaming pipeline. It
is a standalone-first member of the
[ZBioKit](https://github.com/N283T/zbiokit-projects) family.

**Website and documentation: <https://n283t.github.io/zmine/>**

| | |
| --- | --- |
| [Getting started](https://n283t.github.io/zmine/docs/) | build, load, serve |
| [Loading entries](https://n283t.github.io/zmine/docs/load/), [Categories](https://n283t.github.io/zmine/docs/categories/) | `zmine load`, choosing the mmCIF categories |
| [Keeping up to date](https://n283t.github.io/zmine/docs/sync/) | `zmine sync`, fetching from a wwPDB site |
| [Database dumps](https://n283t.github.io/zmine/docs/dumps/) | restoring the release's dump, `zmine relocate` |
| [The browser GUI](https://n283t.github.io/zmine/docs/gui/) | `zmine serve` |
| [AI assistants (MCP)](https://n283t.github.io/zmine/docs/mcp/) | `zmine mcp` |
| [Chemistry](https://n283t.github.io/zmine/docs/chem/), [SIFTS](https://n283t.github.io/zmine/docs/sifts/), [Validation reports](https://n283t.github.io/zmine/docs/validation/) | the data beside the entries |
| [Command line](https://n283t.github.io/zmine/docs/cli/), [HTTP API](https://n283t.github.io/zmine/docs/http-api/) | reference |

The first release, [v0.1.0](https://github.com/N283T/zmine/releases/tag/v0.1.0), carries a dump of the whole database. The CLI, database schema, HTTP API, and MCP tools are not yet a stable interface.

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

## Design documents

The user documentation is on the [website](https://n283t.github.io/zmine/) (source in [`website/`](website/)). `docs/` keeps the design records and contracts behind it:

- [Project plan](docs/PROJECT_PLAN.md), [architecture outline](docs/ARCHITECTURE.md), [open design decisions](docs/DESIGN_DECISIONS.md), [session handoff](docs/SESSION_HANDOFF.md)
- Contracts: [M0 correctness](docs/M0_CONTRACT.md), [structure summaries](docs/STRUCTURE_SUMMARY_CONTRACT.md), [parser](docs/PARSER_CONTRACT.md), [CLI](docs/CLI_CONTRACT.md), [profiles](docs/PROFILE_CONTRACT.md), [PostgreSQL lifecycle](docs/POSTGRES_LIFECYCLE.md)
- Data: [category catalog](docs/CATALOG.md), [the dictionary in the database](docs/DICTIONARY_TABLES.md), [chemistry](docs/CHEM_DOMAIN.md), [SIFTS](docs/SIFTS.md), [validation reports](docs/VALIDATION_REPORTS.md)
- Features: [sync](docs/SYNC.md), [dumps](docs/DUMP.md), [GUI and HTTP API](docs/GUI.md), [MCP](docs/MCP.md)
- Measurements: [mirror smoke workflow](docs/MIRROR_SMOKE.md), [single-file ingest profile](docs/INGEST_PROFILE.md)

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
