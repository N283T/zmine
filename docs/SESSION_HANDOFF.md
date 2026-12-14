# Session handoff

## Origin

zmine was planned during a review of
`/Users/nagaet/pdb-mine-builder`. The existing project was healthy at the time
of review: its lint and formatting checks passed, 621 non-integration tests
passed, its CLI reported version 0.2.5, and both its wheel and documentation
site could be built.

The decision was made to create a completely separate project rather than
rename or incrementally rewrite the Python repository.

## User intent

Restated by the owner on 2026-10-09. zmine renews PDB Mine and
`pdb-mine-builder`:

1. Speed, by moving the ingestion path to Zig.
2. The user chooses which mmCIF categories are loaded, because many Mine
   categories are rarely used.
3. Mine was built from no-atom metadata; zmine reads the whole entry,
   coordinates included, and adds summaries the metadata did not have.
4. A GUI, later.

Tables follow mmCIF category names, as Mine's do. Everything else may change;
types and NULL handling in particular should be revisited, because the
original Mine targeted old PostgreSQL versions. The original schema
definitions are at `https://data.pdbj.org/pdbjplus/mine2/schemas/`
(`pdbj.def.yml` describes 264 tables keyed by `pdbid`), and
`pdb-mine-builder` started from them and changed some unnatural parts.

Also still wanted: eventually discontinue EMDB/IHM support, eventually unify
CC-related data under `chem`, and later accept analysis data from other
ZBioKit tools.

## How the implementation drifted

Until 2026-10-09 these documents said zmine was "a distinct product, not
`pdb-mine-builder` compatibility work" and should "use a smaller schema"
rather than port the Mine tables. Under that framing:

- goals 1 and 3 were built and work: the Zig parser, streaming `atom_site`
  summaries, COPY sink, and ordered batch pipeline;
- goal 2 was not: only `entry`, `struct`, `entity`, and `struct_asym` were
  loaded, one to three items each, wired by hand in `src/ingest.zig`, and the
  single profile was fixed in code; and
- category-count summaries (`struct_conn` types, entity and polymer types,
  assembly, secondary-structure, and non-polymer inventories) were added
  instead of loading those categories. Most are a `count(*)` away once the
  categories themselves are tables.

## Agreed direction

1. Keep `pdb-mine-builder` unchanged as a reference for names, types, and
   behavior.
2. Load mmCIF categories generally, driven by a generated catalog of
   categories, items, and types, into one table per category.
3. Make the loaded set of categories a user selection.
4. Keep streaming `atom_site` handling and its summaries; do not store every
   atom row by default.
5. Defer the GUI until the database layer is settled.

## Current repository state

Work lands on `main` through pull requests to the private `origin`
repository. This section describes what exists now; the history of each
contract is in that contract, and the history of the schema in
`POSTGRES_LIFECYCLE.md`.

### Toolchain and tests

- Zig 0.17.1 and PostgreSQL 18 through a committed Pixi lock file.
  `pixi run check` runs formatting, compilation, unit, and CLI tests;
  `pixi run test-integration` runs them against an ephemeral PostgreSQL.
- M0 correctness and parser contracts are documented.
- Five real PDBx/mmCIF fixtures (`1CRN`, `1UBQ`, `4HHB`, `5PTI`, and `1D3Z`)
  are committed with provenance, checksums, and independently generated
  golden records. The integration test loads all five and checks the
  summaries and the `entry`, `struct`, `entity`, and `struct_asym` category
  tables against them. It also verifies COPY results, CIF null states,
  rollback on a duplicate block, and connection reuse after rollback.
- Synthetic valid and malformed CIF fixtures cover the lexical, structural,
  null-state, and atom-summary contracts.
- A generated 1,000-to-1,000,000-row `atom_site` test enforces a common
  64 KiB live-allocation cap.
- The shell test scripts end every assertion in `|| fail`
  (`scripts/assert.sh`), because bash 3.2 does not abort on a failing
  `[[ ]]`.

### Parsing

- A byte-streaming tokenizer, structural pull parser, gzip reader,
  loop-column projection, and one-pass `atom_site` accumulator, with unit
  tests.
- The parser preserves present, not-applicable (`.`), and unknown (`?`)
  states, and rejects a repeated data block name within one input.

### Category loading

Decided with the owner on 2026-10-09: compatibility with Mine SQL is not
needed, column names are lower case and quote-free, the entry key column is
`pdbid`, `.` and `?` both become SQL NULL, the catalog comes from the mmCIF
dictionary, and the selection is a list of categories in a configuration
file, a default set plus additions and exclusions.

- A category catalog generated from the mmCIF dictionary and the
  validation-report dictionary (669 categories, 7,319 items, with key items
  and column types) is in `src/catalog/`; see `CATALOG.md`.
- With a category selection, ingestion collects the rows of the selected
  categories of each block, typed from the catalog and held as PostgreSQL
  binary COPY tuples (`src/category/`). `atom_site` cannot be selected.
- `load --categories FILE` reads a selection file of `+NAME` / `-NAME`
  directives. Without the option the default set is loaded: the 224
  categories that occur in the archive minus eight per-atom, per-residue,
  and component-copy listings (`CATALOG.md`), chosen with the owner on
  2026-10-09 and generated into `src/category/default_set.zig`, plus 25
  validation-report categories (2026-11-09). The
  selection is part of the resolved profile and is fixed per schema
  (`zmine_schema_metadata.categories`); a different selection is refused.
- Each selected category is loaded into a table named after it, created
  from the catalog, with `pdbid`, typed nullable item columns, and the
  primary key `(pdbid, category key)`. Items such as `entry.id` keep the
  file's spelling. Seventeen categories whose key has a free-text item,
  which PostgreSQL cannot index at archive sizes, have an index on `pdbid`
  instead. No row of the archive breaks a category key.
- There is no foreign key to `zmine_block`, because the per-row check
  doubled the load time; a replacement deletes the old rows explicitly.
- A value that does not fit its column type is stored as NULL and recorded
  as an import warning, as is each undefined data name.
- The tuples are sent through the vendored client (`src/pg/`) with `CopyIn.writeTuples`, opened with
  no column types, because the column types of a catalog table are only
  known at run time. The method was added to the pg.zig fork for this, before the client was
  vendored.
- `zmine survey --manifest FILE` totals categories, items, row bytes,
  rejected values, and category-key violations over a corpus without a
  database. Its counts equal Gemmi's on the fixtures and on a 100-entry
  mirror sample.
- The four hand-wired record tables (`zmine_entry`, `zmine_struct`,
  `zmine_entity`, `zmine_struct_asym`) are gone; the category tables
  replace them.

### Summaries

Reviewed with the owner on 2026-11-08; the decisions are in
`STRUCTURE_SUMMARY_CONTRACT.md` §1.

- The entry profile, `core-summary-v6`, resolves to a deterministic
  executable profile; unknown profiles fail before input or database
  access. The second profile, `chem-v1`, derives nothing (see below).
- Ingest computes only what the database cannot: per-entry `atom_site`
  counts, and per-chain (first model; one site per alternate location),
  per-entity, per-assembly (with `oper_expression` expanded), and
  per-element summaries, joining `atom_site` with `struct_asym`, `entity`,
  `entity_poly_seq`, the unobserved declarations, `atom_site_anisotrop`, and
  the assembly categories whether or not they are selected.
- The category inventories of `core-summary-v5` (`struct_conn`,
  composition, secondary structure) are views; the views over category
  tables exist only when their categories are selected.
- Inspect JSON is version 7 and carries the summaries only.
- `tools/oracle/generate_real_golden.py` computes the same summaries with
  Gemmi; the goldens of the five fixtures come from it, and it agreed with
  `zmine inspect` on a 220-entry mirror sample on 2026-11-08.

### PostgreSQL schema

The pre-stability schema review is complete: naming, block identity, the
replacement and concurrency policy, and the schema-change policy are
decided.

- Schema version 29. It fails closed on earlier versions, unversioned,
  incomplete, unknown, cross-schema, and temporary-schema layouts.
  Auxiliary objects, for now the dictionary tables and comments, are kept
  apart from the version and replaced in place by the next load or sync
  when their digest changes (decided with the owner on 2026-12-02).
- Block identity is the data block name compared ASCII
  case-insensitively, stored as `pdbid`, the block name in lower case
  (decided with the owner on 2026-10-09). Since schema version 22 an
  extended PDB ID (`pdb_00001abc`, the form of the wwPDB beta archive) is
  keyed by the four-character ID inside it, the extended ID is stored in
  `zmine_block.extended_pdbid`, and `zmine_pdbid(text)` maps either form to
  the key (decided with the owner on 2026-11-08, because users will keep
  using four-character IDs). `pdbid` is the primary key of
  `zmine_block` and the key column of every summary table, of
  `zmine_import_warning`, and of every category table.
  `zmine_block.block_name` and `zmine_import_run_block.block_name` keep the
  name as written, and CLI JSON output uses it.
- `replace` is unconditional last-commit-wins, and write transactions to
  one schema are serialized on the metadata row. Chem layouts also have
  `sync`, which leaves unchanged blocks alone and deletes vanished ones.
- Every parsed input is loaded atomically, in single-file and manifest
  operation. Loads persist canonical profile provenance, warnings,
  historical run/block mappings, and the run producing each current block.
- Each resolved profile is stored once in `zmine_profile`, identified by
  the SHA-256 of its canonical JSON; runs reference it, which cut
  `zmine_import_run` from 518 MB to 84 MB on the full mirror. Run history is kept
  indefinitely; `POSTGRES_LIFECYCLE.md` gives the tested statement for
  pruning runs that no live block points to.
- A schema is an `entry` or a `chem` layout, fixed by the profile of the
  load that creates it (`POSTGRES_LIFECYCLE.md#layouts`). A chem layout
  keys every table by `block_id`, the block name as written, and has no
  summary tables; it is for the chemistry reference data
  (`CHEM_DOMAIN.md`).
- Schema changes are applied by rebuilding the database from its inputs; no
  migration system is planned until rebuilding is too slow or the database
  holds data that cannot be reproduced.

### CLI and batch operation

- `zmine inspect PATH` / `zmine load PATH` accept plain or gzip input with
  deterministic JSON success output and staged exit codes; `profile show`
  prints a resolved profile (`CLI_CONTRACT.md`).
- Manifest inspect/load run an ordered, bounded parse pipeline: up to
  `jobs` workers parse ahead of one in-order consumer by at most `16 * jobs`
  results and 256 MiB of retained category rows, with ordered
  JSONL/diagnostics and serialized PostgreSQL writes. One entry can hold up
  to 107 MiB of category rows, which is why the bound is in bytes.
- Manifest inspect/load optionally emit deterministic progress snapshots.
- `SIGINT`/`SIGTERM` stop cooperatively at input boundaries, keep any
  in-flight input transaction atomic, emit a cancellation summary, and
  return 130/143 respectively.
- `import-sifts DIR` replaces its tables in one transaction (`SIFTS.md`).
- A chem load computes each component's SMILES with zchem and, with the
  zchem extension, keeps `zmine_chem_mol` (`CHEM_DOMAIN.md`).

### Observations

- Speed is checked roughly, by timing `zmine inspect --manifest` or `load`
  on a ReleaseFast build (decided with the owner on 2026-11-08; the earlier
  benchmark contract and its harness were removed as more than the project
  needs). On the 220-entry mirror sample, `inspect --jobs 1` took 3.6 s with
  `core-summary-v6` against 3.9-4.3 s with `core-summary-v5`.
- An optional fixed 20-entry workflow validates the read-only local PDB
  mirror; all anchors passed with 539,531 atom rows on 2026-08-19. The
  stratified 100-entry batch passed on 2026-08-26 with 1,000,029 atom rows
  and identical semantic fingerprints for jobs 1, 4, and 8
  (`MIRROR_SMOKE.md`).
- The full mirror survey (2026-10-09): 232 categories, 1.47 billion rows,
  147 GiB as tuples, no value rejected for its type, no undefined data name.
  `atom_site_anisotrop` is half of the bytes and `pdbx_poly_seq_scheme` a
  further fifth.
- Full-mirror loads of the local legacy mirror (250,059 entries,
  2.93 billion atom rows), none with a failure: 12 minutes and 1.6 GB
  without category tables, and 22.7 minutes and 26.6 GB with the default
  set and primary keys, 149 million category rows and no warning
  (`MIRROR_SMOKE.md`). Every category but `atom_site_anisotrop` is
  estimated from a sample at about 55 minutes and 148 GB and has not been
  run.
- Single-file ingest profile (2026-10-28, `INGEST_PROFILE.md`): on twenty
  large entries one worker runs at about 92 MB/s of CIF for `inspect` and
  81 MB/s for a default-set `load`, and spends about 58% of its time
  tokenizing and parsing, 21% in gzip, 18% summarizing, and 3% typing
  category values. COPY overlaps the parse.

## Recommended next work

1. The summary review is done (`STRUCTURE_SUMMARY_CONTRACT.md`,
   2026-11-08). Left open there: a per-model table (columns, and whether
   it is in the default profile). Searching by fine structural detail
   (per-residue tables, contacts, binding sites) was set aside by the owner
   as a later step.
2. Optimize ingest now that the summaries are settled. The profile says
   tokenizing and parsing dominate a worker; the summary share is to be
   measured again, because the summaries now track chains and residues and
   no longer parse coordinates. The full-mirror load time is acceptable
   under the rebuild policy. Since 2026-11-29 a manifest load writes the
   inputs that are already parsed in one transaction with one COPY per
   table and column list (`postgres.importBatch`), and falls back to one
   transaction per input when that fails. On 400 random entries this took
   a fresh load from 2.0 s to 1.45 s and a `replace` load from 3.5-4.1 s
   to 1.4 s. What is left on the database side: blocks store different
   column lists of a category, so a batch still sends a few hundred
   COPYs, and the primary key indexes.
3. The minimal chemistry reference version is done (`CHEM_DOMAIN.md`,
   decided with the owner on 2026-10-28). `zmine load --profile chem-v1
   --schema chem` loads the CCD, PRDCC, PRD, family, and component-model
   files in 35 seconds into 1.1 GB; `zmine_prd_component` maps every PRD to
   its definitions; the load computes each component's canonical SMILES
   with zchem, the owner's Zig cheminformatics library, which replaced the
   Python `ccd2rdmol` step and `zmine import-smiles` on 2026-11-29 (schema
   version 26); the view `zmine_compound` lists every CCD component and PRD
   once with its SMILES; with the zchem PostgreSQL extension installed,
   every chem load keeps `zmine_chem_mol` for substructure and similarity
   search; and `--on-conflict sync` updates a source incrementally.
   `build.zig.zon` pins zchem to a commit on GitHub, and `zig build
   zchem-pg -Dpg-config=...` builds the extension from that package.
   The CCD is one input held until its transaction commits: 829 MB at its
   peak for 608 MiB of tuples.
4. SIFTS is done (`SIFTS.md`, decided with the owner on 2026-10-29). The
   `pdbx_sifts_*` categories come from enriched entry files (NextGen or
   PDBe updated mmCIF) through the ordinary `load`, or from PDBj's NextGen
   mmJSON plus files added to the plain archive with `load --plus DIR`,
   because their isoform rows and `identity` cannot be rebuilt from SIFTS'
   files. `zmine
   import-sifts DIR --schema sifts` loads all sixteen SIFTS flat files as
   Mine-style tables in 39 seconds. Residue-level SIFTS (the per-entry XML)
   is not loaded.
5. The owner's next items (2026-11-08): (a) per-block provenance, done in
   schema version 23 (`zmine_block_source`); (b) a sync that a
   non-engineer can follow, done as `zmine sync DIR` in schema version 24
   (`SYNC.md`): it compares a local mirror kept by `rsync` (current or beta
   layout, `entries/<hash>/<extended ID>/structures/`) with the files the
   entries were loaded from, and records each run; and (c) the validation
   reports, done in schema version 25 (`VALIDATION_REPORTS.md`): their
   `pdbx_vrpt_*` categories are merged into each entry. The beta archive replaces the current one on 2027-07-21.
6. The GUI (goal 4): designed with the owner on 2026-11-29 (`GUI.md`), a
   `zmine serve` subcommand with a JSON API and an embedded no-build front
   end, for lab members in a browser. Phase 1 is done: `zmine serve`, a
   search modelled on the RCSB advanced search (`POST /api/entries/search`),
   and entry and category pages. Phase 2, the SQL console (`POST
   /api/sql`), and phase 3, compound search (`--chem-schema`, structure
   search with the zchem extension, drawings by zchem in the server), are
   done too, and phase 4, the operations page with a sync job that the
   page starts and a sync lock (`zmine sync` refuses while another runs).
   Phase 5, the entry's source file and the vendored Mol* viewer, completes
   the first version. The owner's review (2026-12-01): it showed the
   database rather than the science, which leaves non-informatics users
   lost, so the pages are being reworked after RCSB PDB's. The entry page
   is done (header, snapshot, validation slider, and Structure Summary,
   Experiment, Versions, and All Data tabs; `GUI.md`, "Entry page"), and so
   is the search (one free-text box, refinements with counts, result cards,
   the builder as conditions on the same page, all in the URL; `GUI.md`,
   "Entry search"). Since 2026-12-02 the conditions fold out under the
   search box instead of being a page of their own: any item of the loaded
   categories is an attribute, picked by label, name, or dictionary
   description, and results can be a table with chosen, sortable columns.
   Measured on the full archive (250,058 entries; `GUI.md`,
   "Observations"): conditions are set lookups and facets are cached, so
   searches answer in 0.05–3 s and repeats in under 2 s.

Deliberately not next, with the reason:

- Further warning producers. Type and undefined-name warnings exist; nothing
  consumes warnings yet beyond the count in the load output.
