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

Planning documents exist, but no production code or `build.zig` has been
created. The next session should review this plan with the user before
scaffolding implementation.

## Recommended next session

1. Confirm or revise the first milestone and first target records.
2. Choose an initial fixture corpus.
3. Inspect sibling ZBioKit build/test conventions.
4. Run a focused PostgreSQL COPY client spike.
5. Draft the event parser contract.

