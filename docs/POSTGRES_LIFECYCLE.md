# Provisional PostgreSQL lifecycle contract

Status: **schema version 5 implemented; still not a stable migration API**.

## Schema ownership and versioning

`zmine_schema_metadata` contains the single supported schema version. Every
schema creation, import, replacement, and provenance write verifies that exact
version. An existing zmine-shaped database without metadata and a database with
an unknown version both fail closed. A current-version metadata row with
missing tables is treated as an incomplete/corrupt layout rather than silently
repaired; the executable never guesses a migration.
At transaction start, the sink pins unqualified SQL to the caller's current
target schema and verifies that no resolved `zmine_*` relation comes from a
different search-path or temporary namespace. A temporary, `pg_catalog`, or
`information_schema` current target is rejected before DDL.

Version 5 remains provisional. Version 4 databases are deliberately rejected;
there is currently no in-place upgrade command. Until an ordered migration
system is designed, an incompatible development database must be rebuilt
explicitly rather than silently patched.

Version 5 preserves the atom summary bundle and adds typed non-atom summary
tables for reported connectivity, observation declarations, composition,
assembly inventory, and secondary-structure inventory. Version 4 added
coordinate missingness,
insertion-code presence, PDB compatibility-group buckets, coarse element
buckets, and distinct label/auth asym counts defined in
[`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md) to
`zmine_block`. Counts are `bigint`, measurements are `double precision`, and
check constraints enforce counter partitions, state/count coupling, finite
envelopes, and complete ordering.

The version-5 non-atom bundle is stored in typed, cascade-owned domain tables:
`zmine_struct_conn_summary`, `zmine_struct_conn_edge`,
`zmine_unobserved_summary`, `zmine_composition_summary`,
`zmine_assembly_summary`, and `zmine_secondary_summary`. A summary row exists
for every live block; `not_reported` is coupled to a null category row count,
while reported label-asym connection edges are deterministic child rows.
These are reported inventories, not inferred bonds, assembly expansion, or
ligand classification.

## Duplicate blocks

The default policy is `error`: the existing `block_name` primary key rejects a
second import. The import layer also provides `replace`. Replacement deletes
the existing block and cascade-owned records, then performs the same binary
COPY insertion in one PostgreSQL transaction. Any COPY or constraint failure
rolls the transaction back and restores the complete previous block.

Replacement is whole-block replacement, not a field merge. It does not yet
define source revision precedence or concurrent-writer arbitration.

## Import provenance and warnings

`zmine_import_run` represents one successfully committed input import. It
records the input source, paired nullable manifest source and input ordinal,
conflict policy, resolved profile name and complete validated JSON, tool
identity/version, schema version, and database timestamp. Single-file loads
store both manifest fields as null; manifest loads store both. A failed
transaction leaves no run row; run existence is therefore the committed status
rather than a caller-supplied status string.

`zmine_import_run_block` retains every source-block name, its source-local
ordinal, and its database block ordinal for that run. It is historical and is
not deleted when a later run replaces the current block. `zmine_block` stores
the run that produced its current contents. Consequently a replacement keeps
both historical run/block mappings while the live block points only to the new
run.

Source-block ordinals restart at zero for each input. Database block ordinals
are zero-based attempted positions in the CLI load stream; a failed manifest
input reserves its attempted positions, so later committed ordinals may have
gaps. Single-file loading starts at zero.

The storage API accepts a profile name, resolves it through the executable
profile catalog, and writes that catalog's canonical complete JSON; callers
cannot supply an abbreviated or contradictory profile document.

`zmine_import_warning` stores ordered input-level typed warnings with code, message, and an
optional one-based line/column pair. Run and warning rows are written together
with block replacement/insertion in the same transaction, using binary COPY
for warning and run-block batches. The current parser and transforms primarily
emit fatal diagnostics, so production warning producers are not invented
merely to populate this table.

Single-file load commits all source blocks as one run. Manifest load commits
one parsed input at a time, preserving input order and bounded parsing. If any
block or warning in that input fails, its run, warnings, run-block mappings,
and all block changes roll back together. Earlier successful manifest inputs
remain committed and later inputs continue.

## Tested failure behavior

- unknown schema versions reject writes without changing metadata or data;
- unversioned, incomplete, and cross-namespace layouts fail without being
  adopted or repaired;
- duplicate `error` preserves the original block;
- successful `replace` removes obsolete child records;
- successful replacement preserves historical run/block provenance while the
  current block points to the replacement run;
- failed replacement restores the previous parent, children, and current-run
  link without leaving a run row; and
- zero-warning and located/unlocated warning records round-trip through a real
  Pixi-provided PostgreSQL server.
