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

- Make the expensive file parse -> process -> import path Zig-native and fast.
- Replace reliance on external Python parsing/transformation libraries in the
  ingestion core.
- Treat zmine as a distinct product, not as `pdb-mine-builder` compatibility
  work.
- Initially focus on the difficult processing core, then add independent
  features.
- Eventually discontinue EMDB/IHM support.
- Eventually unify CC-related data under `chem`.
- Allow low-value database categories/tables to be omitted through profiles or
  configuration (“lite” use cases).
- Derive useful summaries from `atom_site`, including model count and altloc
  presence, even if raw atom rows are not stored.
- Later accept analysis data from other ZBioKit tools.
- Consider a GUI much later.

## Agreed direction

1. Keep `pdb-mine-builder` unchanged as a reference/oracle.
2. Develop zmine in a new independent repository.
3. Start with a narrow end-to-end ingestion slice.
4. Do not hand-port the approximately 30,000 lines of Python model definitions;
   use a smaller schema and generated catalogs when needed.
5. Design category projection and streaming `atom_site` handling early because
   they affect the parser architecture.
6. Defer GUI and broad ZBioKit integration until the core and schema stabilize.

## Current repository state

Implementation has started on branch `codex/initial-ingestion-core`.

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
- A provisional five-table PostgreSQL schema and `pg.zig` binary COPY sink load
  database-free results in per-block transactions.
- The Pixi-managed integration test verifies COPY results, CIF null states,
  rollback on a duplicate block, and connection reuse after rollback.

The initial internal vertical slice now works through PostgreSQL. The
repository does not yet have a production import CLI, batch orchestration,
configuration/profile surface, or stable public schema.

## Recommended next work

1. Add a production CLI command for plain/gzip file ingestion.
2. Load the five-entry real fixture corpus through PostgreSQL and compare
   golden queries, not only the current synthetic integration case.
3. Add generated-large-loop memory assertions and release-mode benchmarks.
4. Define configuration/profile semantics without freezing the schema early.
5. Add bounded batch orchestration, progress, cancellation, and backpressure.
