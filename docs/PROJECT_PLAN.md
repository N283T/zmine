# zmine project plan

## 1. Vision

zmine renews PDB Mine and `pdb-mine-builder` around a fast, explicit,
Zig-native ingestion engine. It keeps Mine's idea of a relational table per
mmCIF category, lets the user choose which categories are loaded, and adds
summaries derived from the full entry, coordinates included, that the no-atom
metadata never had. A GUI comes later.

The long-term product can become a database platform for ZBioKit results. The
ingestion path came first: make the expensive and awkward file-processing
correct, fast, and maintainable.

This section and the principles below were corrected on 2026-10-09. Earlier
text framed zmine as "a new project, not a port" with a deliberately small
schema; that was not the owner's intent, and the milestones in section 5
were written under it.

## 2. Product principles

1. **Mine's shape, renewed.** Tables follow mmCIF category names and columns
   follow item names. Types and NULL handling are chosen for current
   PostgreSQL rather than copied from Mine.
2. **Native ingestion core.** Parsing, transformation, aggregation, and import
   orchestration should be implemented in Zig rather than delegated to Python
   libraries.
3. **Streaming by default.** Large categories, especially `atom_site`, should
   not require materializing an entire entry in memory.
4. **Correctness first.** PDBx/mmCIF syntax, null semantics, loops, quoting,
   multiline values, models, alternate locations, and malformed inputs require
   explicit tests and documented behavior.
5. **The user chooses what is loaded.** Category loading is general and
   catalog-driven, and the loaded set is a user selection, not a list wired
   into the code.
6. **Derived data beyond the metadata.** Raw atom rows do not need to be
   stored for every deployment, but valuable facts derived from them should
   remain available.
7. **Standalone first.** zmine must remain useful independently of the future
   unified ZBioKit interface.
8. **Loose ZBioKit integration.** Sibling tools should exchange stable records
   or files rather than become tightly coupled implementation dependencies.

## 3. Initial scope

The first useful version should process a small corpus of `.cif` and `.cif.gz`
entries and load a deliberately small PostgreSQL schema.

### Included

- Streaming PDBx/mmCIF tokenization and parsing
- Data blocks, scalar items, loops, missing (`.`) and unknown (`?`) values
- Category filtering before unnecessary allocation or transformation
- A minimal set of core entry/entity/structure records
- Streaming aggregation of `atom_site`
- PostgreSQL schema setup and bulk import
- Per-entry transactions or another clearly documented atomicity model
- Deterministic diagnostics and machine-readable failure reporting
- Golden fixtures and benchmarks

### Deferred

- Full legacy schema coverage
- mmJSON
- Validation-report ingestion
- Chemical-component unification
- RDKit integration
- Incremental mirror synchronization
- Cross-tool ZBioKit enrichment
- Query server and GUI

### Excluded unless the direction changes

- EMDB pipeline
- IHM pipeline

## 4. Proposed first derived atom summary

The first schema should reserve a clear place for facts computed from
`atom_site`, without requiring raw coordinates to be persisted.

Candidate fields include:

- number of models
- presence and count of alternate-location identifiers
- total atom-site row count
- polymer/non-polymer/water atom counts where definitions are reliable
- distinct chain/asym identifiers
- distinct residue count under a documented residue-key definition
- minimum/maximum occupancy and count of unusual occupancies
- B-factor summary statistics
- element counts or a compact element-presence representation
- coordinate bounding box

Not all candidates must ship initially. Each field needs a precise definition,
fixtures, and behavior for missing values.

## 5. Milestones

### Implementation status (2026-08-26)

- **M0:** complete for the initial five-entry and synthetic corpus.
- **M1:** the streaming parser, projection, gzip input, diagnostics, and
  constant-allocation large-loop contract are implemented; interfaces remain
  provisional.
- **M2:** selected typed records and the first one-pass `atom_site` summary are
  implemented.
- **M3:** the provisional schema, binary COPY sink, atomic per-input
  transactions for both single and manifest loading, rollback behavior, Pixi
  PostgreSQL harness, and real-corpus golden queries are implemented.
- **M4:** single-file and bounded manifest CLI operation, serialized database
  backpressure, deterministic optional progress rows, cooperative input-boundary
  cancellation, a raw ReleaseFast benchmark, and a repeated-sample/RSS metadata
  driver exist.
- **M5:** the first profile is executable and inspectable; schema version 9,
  fail-closed compatibility checks, transactional replacement, and
  CLI-coupled provenance/warning/run-block history exist. Table and column
  names follow one documented rule, and block identity, replacement
  precedence, and writer serialization are defined. Schema changes are
  applied by rebuilding; no migration system is planned yet. Additional
  profiles remain open.

The current atom-derived slices are implemented in `core-summary-v4`: finite
numeric envelopes, complete-point Cartesian bounds/missingness, PDB insertion
and group facts, coarse element buckets, and distinct asym identifier counts.
Their scientific and missing-value semantics are defined in
[`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md).

The same profile now also derives the first non-`atom_site` bundle: reported
`struct_conn` label-asym edges, unobserved/zero-occupancy declaration counts,
entity/asym/polymer composition, assembly inventory, reported secondary
structure, and non-polymer component inventory. Definitions and explicit
non-goals are in [`NON_ATOM_SUMMARY_CONTRACT.md`](NON_ATOM_SUMMARY_CONTRACT.md).

### M0 — Contracts and benchmark corpus

The working behavior proposal is recorded in
[`M0_CONTRACT.md`](M0_CONTRACT.md). It remains an internal correctness contract,
not a frozen public API or final database schema.

- Select small, representative real structures.
- Include ordinary entries and edge cases: multiple models, altloc, insertion
  codes, multiline text, missing values, ligand/water content, and large loops.
- Capture expected parser events and selected database rows using independent
  checks and the Python implementation where appropriate.
- Define benchmark commands, hardware notes, and metrics before optimization.

**Exit criterion:** the expected behavior and measurement method are written
down before the parser implementation grows.

### M1 — Zig-native PDBx/mmCIF event parser

- Implement tokenizer and parser over a streaming reader.
- Provide events or callbacks for block, item, loop header, row, and end.
- Support plain and gzip-compressed input.
- Allow early category rejection.
- Produce useful location-aware parse errors.

**Exit criterion:** all M0 fixtures parse deterministically, selected values
match the oracle, and memory use does not scale with a large `atom_site` loop.

### M2 — Projection, transforms, and summaries

- Introduce a typed category/schema catalog.
- Transform a minimal core set of non-atom categories.
- Aggregate the first `atom_site` summary in one pass.
- Define null/unknown/type-error policy.
- Design runtime profiles without freezing a permanent “lite schema” too early.

**Exit criterion:** one entry produces deterministic typed records and atom
summaries without PostgreSQL.

### M3 — PostgreSQL import vertical slice

- Decide PostgreSQL transport after a focused spike.
- Create the minimal schema.
- Import transformed records through COPY or an equivalently efficient path.
- Run the canonical integration suite against a Pixi-provided ephemeral local
  PostgreSQL cluster; do not require Docker for normal development.
- Define transaction, retry, cancellation, and partial-failure behavior.
- Add end-to-end integration tests.

**Exit criterion:** a fixture corpus loads into a fresh PostgreSQL database and
matches golden queries.

### M4 — Batch loading and performance

- Add bounded concurrency and backpressure.
- Add progress and structured diagnostics.
- Benchmark parser throughput, transform throughput, COPY throughput, peak
  memory, and end-to-end runtime.
- Track absolute native performance and regressions without maintaining a
  cross-language Python benchmark harness.

**Exit criterion:** the native path demonstrates a meaningful operational or
performance benefit and preserves the defined correctness contract.

### M5 — General category loading and first schema release

- Generate a catalog of mmCIF categories, items, and types.
- Load any selected category into its own table.
- Define default and optional category sets.
- Document intentional differences from PDB Mine.
- Stabilize configuration for an initial public release. The schema-change
  policy is rebuild-only (see `POSTGRES_LIFECYCLE.md`).

## 6. Later product directions

### Smaller configurable databases

Treat “lite” as a profile/projection mechanism rather than necessarily a
separate product. Profiles may control:

- categories imported
- raw versus derived atom data
- expensive indexes
- optional enrichment pipelines
- retention of source provenance and diagnostics

The profile system must not silently change scientific definitions.

### Unified chemistry domain

The current separation among CC-related sources can eventually be replaced by
a coherent `chem` domain. This requires an explicit identity model for chemical
components, component models, PRD/BIRD data, descriptors, structures, and
provenance. It should be designed independently rather than inherited table by
table from the Python project.

### ZBioKit enrichment

Future importable results may include SASA, secondary structure, contacts,
pockets, hydrogen preparation, geometry, or other structural analyses. The
preferred boundary is a versioned interchange record or command output, not a
source-level dependency on sibling repositories.

### GUI

A GUI should be built only after the schema and query boundary stabilize. The
core should prepare for it by keeping ingestion, query services, and
presentation separate, and by exposing deterministic machine-readable data.

## 7. Risks

| Risk | Mitigation |
| --- | --- |
| PDBx/mmCIF edge cases make a native parser deceptively large | Event-based parser, real fixtures, dictionary-backed tests, differential checks |
| Covering every category by hand consumes the project | Generate the catalog and table definitions; never hand-port models item by item |
| PostgreSQL client lacks robust COPY support | Time-box a transport spike before committing to a client |
| Optimizing too early hides semantic errors | Freeze behavior and golden tests before benchmark-driven optimization |
| “Lite” profiles create incompatible scientific results | Keep definitions stable; profiles select records/features rather than redefine them |
| ZBioKit integrations create tight repository coupling | Use versioned interchange formats and independent CLI boundaries |
| Legacy project drives every design choice | Use it as an oracle, not as the product specification |

## 8. Definition of initial success

The initial effort succeeds when zmine can independently:

1. stream a representative `.cif.gz` file in Zig,
2. correctly extract selected core records,
3. compute a documented summary from `atom_site`,
4. bulk-load the result into PostgreSQL,
5. reproduce golden query results, and
6. show measured runtime, memory use, deployability, and operational behavior
   on reproducible native workloads.
