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

Implementation continues on `main`; the initial ingestion branch was
fast-forwarded and pushed to the private `origin` repository.

- M0 correctness, parser, and benchmark contracts are documented.
- Five real PDBx/mmCIF fixtures (`1CRN`, `1UBQ`, `4HHB`, `5PTI`, and `1D3Z`)
  are committed with provenance, checksums, and independently generated golden
  records.
- Synthetic valid and malformed CIF fixtures cover the first lexical,
  structural, null-state, and atom-summary contracts.
- The project uses Zig 0.16.0 and a committed Pixi lock file.
- A byte-streaming tokenizer, structural pull parser, gzip reader, loop-column
  projection, and one-pass `atom_site` accumulator exist with unit tests.
- The parser preserves present, not-applicable (`.`), and unknown (`?`) states.
- A provisional structural-data schema, lifecycle metadata tables, and
  `pg.zig` binary COPY sink load every parsed input atomically for both
  single and manifest operation.
- The Pixi-managed integration test verifies COPY results, CIF null states,
  rollback on a duplicate block, and connection reuse after rollback.
- The same integration path loads all five real compressed fixtures and checks
  the summaries and the `entry`, `struct`, `entity`, and `struct_asym`
  category tables against the corrected independent golden records.
- A provisional `zmine inspect PATH` / `zmine load PATH` CLI accepts plain or
  gzip input with deterministic JSON success output and staged exit codes.
- A generated 1,000-to-1,000,000-row `atom_site` test enforces a common 64 KiB
  live-allocation cap, and a ReleaseFast raw ingestion benchmark is available.
- Manifest batch inspect/load runs an ordered, bounded parse pipeline: up to
  `jobs` workers parse ahead of one in-order consumer by at most `16 * jobs`
  results and 256 MiB of retained category rows, with ordered
  JSONL/diagnostics and serialized PostgreSQL writes.
- A category catalog generated from the mmCIF dictionary (604 categories,
  6,766 items, with key items and column types) is in `src/catalog/`; see
  `docs/CATALOG.md`.
- With a category selection, ingestion collects the rows of the selected
  categories of each block, typed from the catalog and held as PostgreSQL
  binary COPY tuples (`src/category/`). `.` and `?` are NULL; a value that
  does not fit its column type is provisionally NULL and counted.
  `atom_site` cannot be selected.
- `load --categories FILE` reads a selection file of `+NAME` / `-NAME`
  directives and loads each selected category into a table named after it,
  created from the catalog, with `pdbid`, typed nullable item columns, and
  the primary key `(pdbid, category key)`. `pdbid` is the data block name in
  lower case; items such as `entry.id` keep the file's spelling. Seventeen categories whose key
  has a free-text item, which PostgreSQL cannot index at archive sizes, have
  an index on `pdbid` instead. No row of the archive breaks a category key.
  There is no foreign key to `zmine_block`, because the
  per-row check doubled the load time; a replacement deletes the old rows
  explicitly. The selection is part of the resolved profile and is fixed per
  schema (`zmine_schema_metadata.categories`); a different selection is
  refused.
- The four hand-wired record tables (`zmine_entry`, `zmine_struct`,
  `zmine_entity`, `zmine_struct_asym`) and their `_state`/`_value` columns
  are gone; the category tables replace them. Ingestion keeps only each
  entity's `id` and `type` and each `struct_asym` row's `entity_id`, for the
  composition summary. That was schema version 12.
- Without the option the default set is loaded: the 224 categories that
  occur in the archive minus eight per-atom, per-residue, and component-copy
  listings (`docs/CATALOG.md`), chosen with the owner on 2026-10-09 and
  generated into `src/category/default_set.zig`.
- The tuples are sent through pg.zig with `CopyIn.writeTuples`, opened with
  no column types, because the column types of a catalog table are only known
  at run time. The method was added to the pg.zig fork for this.
- `zmine survey --manifest FILE` totals categories, items, row bytes, and
  rejected values over a corpus without a database. Its counts equal
  Gemmi's on the fixtures and on a 100-entry mirror sample.
- A reproducible benchmark driver captures repeated fresh-process samples,
  peak RSS, statistics, checksums, and run metadata without making a speedup
  claim.
- An optional fixed 20-entry workflow validates the read-only local PDB mirror;
  all anchors passed with 539,531 total atom rows on 2026-08-19.
- The stratified 100-entry mirror batch passed again on 2026-08-26 with
  1,000,029 atom rows and identical semantic fingerprints for jobs 1, 4, and 8
  after the identity/composition summary expansion.
- `core-summary-v5` resolves to a deterministic executable profile; unknown
  profiles fail before input or database access.
- PostgreSQL schema version 15 fails closed on earlier versions, unversioned,
  incomplete, unknown, cross-schema, and temporary-schema layouts. CLI loads
  atomically persist canonical profile provenance, warnings, historical
  run/block mappings, and the run producing each current block.
- Manifest inspect/load optionally emit deterministic progress snapshots.
- `SIGINT`/`SIGTERM` stop cooperatively at input boundaries, preserve any
  in-flight input transaction as an atomic unit, emit a cancellation summary,
  and return 130/143 respectively.
- `core-summary-v5` derives numeric envelopes, Cartesian bounds/missingness,
  insertion-code and PDB-group facts, coarse element buckets, and distinct
  asym counts under `docs/ATOM_SITE_SUMMARY_CONTRACT.md`; inspect JSON is
  version 6 and carries the summaries only.
- The profile also derives reported `struct_conn` label-asym edges,
  unobserved/zero-occupancy declarations, entity/asym/polymer composition,
  assembly and secondary-structure inventories, sheet-order sense buckets,
  and non-polymer component facts under `docs/NON_ATOM_SUMMARY_CONTRACT.md`.
- PostgreSQL schema version 6 stores these in typed domain summaries plus a
  deterministic `zmine_struct_conn_edge` child table. Category absence remains
  distinct from a reported zero-row category.
- Schema version 6 is a naming and shape revision with no new derived field:
  summary tables and columns follow the Zig/inspect-JSON group and field
  names, the atom-site summary lives in `zmine_atom_site_summary`, the
  non-polymer inventory in `zmine_nonpoly_summary`, and partition/coupling
  check constraints cover every summary table. The non-atom contract now
  describes the implemented fields.
- Schema version 7 defines block identity as the data block name compared
  ASCII case-insensitively. The parser rejects a repeated block name within
  one input, `replace` is unconditional last-commit-wins, and write
  transactions to one schema are serialized on the metadata row.
- Schema version 15, decided with the owner on 2026-10-09, stores that
  identity as `pdbid`, the block name in lower case. It is the primary key
  of `zmine_block` and the key column of every summary table, of
  `zmine_import_warning`, and of every category table.
  `zmine_block.block_name` and `zmine_import_run_block.block_name` keep the
  name as written, and CLI JSON output is unchanged.
- The shell test scripts end every assertion in `|| fail`
  (`scripts/assert.sh`), because bash 3.2 does not abort on a failing
  `[[ ]]`.
- The complete local legacy mirror (250,059 entries, 2.93 billion atom rows)
  loaded without a single failure on 2026-10-08. It took 31 minutes with
  eight jobs under the old fixed parse windows and 12 minutes with the
  ordered pipeline, and produces a 1.6 GB database under schema version 8.
- Schema version 8 stores each resolved profile once in `zmine_profile`,
  identified by the SHA-256 of its canonical JSON; runs reference it. That
  cut `zmine_import_run` from 518 MB to 84 MB on the full mirror. Run history
  is kept indefinitely; `POSTGRES_LIFECYCLE.md` gives the tested statement
  for pruning runs that no live block points to.

The initial internal vertical slice now works through PostgreSQL and has
operational single-file and bounded manifest CLI paths. Profile semantics are
now executable for the initial profile. The pre-stability schema review is
complete: naming, block identity, the replacement/concurrency policy, and the
schema-change policy are decided. Schema changes are applied by rebuilding
the database from its inputs; no migration system is planned until rebuilding
is too slow or the database holds data that cannot be reproduced.

## Recommended next work

1. Finish general category loading (goal 2). Decided with the owner on
   2026-10-09: compatibility with Mine SQL is not needed, column names are
   lower case and quote-free, the entry key column is `pdbid`, `.` and `?`
   both become SQL NULL, the catalog comes from the mmCIF dictionary, and
   the selection is a list of categories in a configuration file (a default
   set plus additions and exclusions). Collection and typing exist. In
   order:
   - The survey of the full mirror ran on 2026-10-09
     (`MIRROR_SMOKE.md`): 232 categories, 1.47 billion rows, 147 GiB as
     tuples, no value rejected for its type, no undefined data name.
     `atom_site_anisotrop` is half of the bytes and `pdbx_poly_seq_scheme` a
     further fifth. Decided with the owner from it: the default set above,
     and that a value that does not fit its column type stays NULL and is
     recorded as an import warning, which is implemented, together with a
     warning for each undefined data name. Because one entry holds up to
     107 MiB of category rows, the pipeline also bounds retained results by
     bytes.
   - Tables, COPY, the selection file, and profile provenance exist.
   - A full-mirror load with the default set and primary keys took 22.7
     minutes and produced a 26.6 GB database with 149 million category rows,
     no failure, and no warning (`MIRROR_SMOKE.md`), against 12 minutes
     without category tables. That is acceptable under the rebuild policy,
     so nothing is being optimized. If it has to be faster, one COPY per
     category table per input and the primary key indexes are what is left;
     batching rows of several inputs per table would change the per-input
     transaction and must be discussed first. Every category but
     `atom_site_anisotrop` is estimated at about 55 minutes and 148 GB
     from a sample and has not been run.
2. Done: the four hand-wired record tables (`zmine_entry`, `zmine_struct`,
   `zmine_entity`, `zmine_struct_asym`) are removed, as decided with the
   owner on 2026-10-09; the category tables replace them. The category-count
   summaries stay for now, because they exist whether or not their category
   is selected, and are to be reviewed one by one once the default set is in
   use. The `atom_site` summary stays.
3. Single-file ingest is profiled (`INGEST_PROFILE.md`, 2026-10-28): on
   twenty large entries one worker runs at about 92 MB/s of CIF for
   `inspect` and 81 MB/s for a default-set `load`, and spends about 58% of
   its time tokenizing and parsing, 21% in gzip, 18% summarizing, and 3%
   typing category values. COPY overlaps the parse. Nothing has been
   optimized; the summary share is to be measured again once the summaries
   are reviewed.

Deliberately not next, with the reason:

- Further derived summaries or summary-table polish. They do not serve
  goal 2, which is the part of the owner's intent that is missing.
- Incremental mirror synchronization. A full rebuild with the default
  category set takes 23 minutes; revisit when that is too slow for how often
  the database is refreshed.
- Further warning producers. Type and undefined-name warnings exist; nothing
  consumes warnings yet beyond the count in the load output.
