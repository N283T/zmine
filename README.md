# zmine

**zmine** is a planned standalone-first structural-bioinformatics database
builder in the [ZBioKit](https://github.com/N283T/zbiokit-projects) family.

It will parse PDBx/mmCIF data, transform and summarize structural records, and
import selected data into PostgreSQL using a Zig-native, streaming pipeline.

> [!NOTE]
> zmine is in early implementation. The initial native path now runs from
> plain/gzip PDBx/mmCIF through streaming transforms and PostgreSQL COPY, but
> the CLI and database schema are not yet a stable release surface.

## Why a new project?

zmine is not a port, successor release, or compatibility rewrite of
[`pdb-mine-builder`](https://github.com/N283T/pdb-mine-builder). It is a new
project with a different scope:

- Zig-native parsing, transformation, and import are the initial focus.
- The database schema may intentionally diverge from the legacy Mine schema.
- Low-value datasets and categories may be omitted.
- Chemical-component data can eventually be unified under `chem`.
- Information derived from `atom_site` can be summarized even when raw atom
  coordinates are not stored.
- Reported connectivity, composition, observation declarations, assembly,
  secondary-structure, and non-polymer inventories can likewise be retained
  without raw atom storage.
- Future ZBioKit analyses and a GUI may be layered on top of the core database.

The existing Python project remains useful as a behavioral reference,
correctness oracle, and fixture source. A cross-language performance baseline
is not a zmine deliverable.

## Initial objective

Build one complete and measurable path:

```text
.cif / .cif.gz
    -> Zig-native streaming PDBx/mmCIF parser
    -> selected category transforms and streaming scientific summaries
    -> PostgreSQL bulk import
```

The first implementation should prioritize correctness and observability over
feature breadth. It does not need to reproduce all existing pipelines or all
368 legacy tables.

## Planned capabilities

### Near term

- PDBx/mmCIF lexical and structural parsing in Zig
- Streaming processing for large `atom_site` loops
- Runtime selection of categories and derived summaries
- Typed transformation and validation
- Fast PostgreSQL import, preferably through COPY
- Golden tests against representative real PDB entries
- Reproducible native performance and memory regression measurements

### Later

- A redesigned, smaller default schema and configurable “lite” profiles
- Unified chemical data under a `chem` domain
- Additional `atom_site`-derived summaries
- Results produced by other standalone ZBioKit tools
- Stable machine-readable query interfaces
- A GUI built on top of the stable database/query layer

## Explicit non-goals

- Reimplementing every `pdb-mine-builder` feature before the first release
- Maintaining full Mine-schema compatibility
- Supporting EMDB or IHM as first-class pipelines
- Building the GUI before the ingestion core and schema stabilize
- Tightly coupling sibling ZBioKit repositories as implementation libraries

## Documentation

- [Project plan](docs/PROJECT_PLAN.md)
- [M0 correctness contract](docs/M0_CONTRACT.md)
- [`atom_site` derived-summary contract](docs/ATOM_SITE_SUMMARY_CONTRACT.md)
- [Non-`atom_site` summary contract](docs/NON_ATOM_SUMMARY_CONTRACT.md)
- [Internal parser contract](docs/PARSER_CONTRACT.md)
- [Provisional CLI contract](docs/CLI_CONTRACT.md)
- [Provisional profile semantics](docs/PROFILE_CONTRACT.md)
- [Provisional PostgreSQL lifecycle](docs/POSTGRES_LIFECYCLE.md)
- [Optional local PDB mirror smoke workflow](docs/MIRROR_SMOKE.md)
- [Benchmark contract](docs/BENCHMARK_CONTRACT.md)
- [Architecture outline](docs/ARCHITECTURE.md)
- [Open design decisions](docs/DESIGN_DECISIONS.md)
- [Session handoff](docs/SESSION_HANDOFF.md)

## Related local projects

- `/Users/nagaet/pdb-mine-builder` — reference Python implementation
- `/Users/nagaet/ghq/github.com/N283T/zbiokit-projects` — ZBioKit planning
- `/Users/nagaet/ghq/github.com/N283T/pg.zig` — PostgreSQL client candidate
- `/Users/nagaet/ghq/github.com/N283T/zsasa` — mature ZBioKit reference

## Development quick start

The locked Pixi environment supplies Zig and the disposable local PostgreSQL
server used by tests:

```sh
pixi run check
pixi run test-memory
pixi run test-integration
zig build run -- inspect tests/fixtures/pdb/1crn.cif.gz
zig build bench-ingest -Doptimize=ReleaseFast -- --format csv --generated 100000
pixi run bench-ingest-suite -- --generated 100000
```

The integration harness creates a temporary PostgreSQL cluster directly on the
host and removes it afterward; it does not require Docker or a VM.
