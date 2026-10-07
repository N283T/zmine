# Provisional PostgreSQL lifecycle contract

Status: **schema version 6 implemented; still not a stable migration API**.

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

Version 6 remains provisional. Version 5 and earlier databases are
deliberately rejected; there is currently no in-place upgrade command. Until an
ordered migration system is designed, an incompatible development database
must be rebuilt explicitly rather than silently patched.

Version 6 stores the same facts as version 5 under one naming rule. It renames
tables and columns, moves the atom-site summary and the non-polymer inventory
into their own tables, and adds the missing consistency constraints. It adds
no new derived field, so the resolved profile is unchanged.

## Tables

| Kind | Tables |
| --- | --- |
| lifecycle | `zmine_schema_metadata`, `zmine_import_run`, `zmine_import_run_block`, `zmine_import_warning` |
| block identity | `zmine_block` |
| selected source records | `zmine_entry`, `zmine_struct`, `zmine_entity`, `zmine_struct_asym` |
| derived summaries | `zmine_atom_site_summary`, `zmine_struct_conn_summary`, `zmine_struct_conn_edge`, `zmine_unobserved_summary`, `zmine_composition_summary`, `zmine_nonpoly_summary`, `zmine_assembly_summary`, `zmine_secondary_structure_summary` |

`zmine_block` holds only the block name, its load-stream ordinal, and the run
that produced its current contents. Every other data table is cascade-owned by
its block.

### Summary table and column names

Summary names follow the groups and fields exported by
`src/summary/atom_site.zig`, `src/summary/metadata.zig`, and the inspect JSON
document, so that one name identifies a fact on every surface:

- there is one table per summary domain, named `zmine_<domain>_summary`;
- a table holding one summary group uses that group's field names directly
  (`zmine_struct_conn_summary.row_count`, `zmine_atom_site_summary.row_count`);
- a table holding several groups prefixes each field with its group name
  (`zmine_composition_summary.entity_poly_polypeptide_l_row_count` is the
  `polypeptide_l_row_count` field of the `entity_poly` group);
- a category's row count is always `row_count` and its state `state`, with the
  group prefix where one applies; and
- `zmine_atom_site_summary` columns are the resolved profile's
  `atom_site.<column>` derived-field names.

| Table | Groups | Column prefix |
| --- | --- | --- |
| `zmine_atom_site_summary` | atom-site summary | none |
| `zmine_struct_conn_summary` | `struct_conn` | none |
| `zmine_unobserved_summary` | `unobserved_residues`, `unobserved_atoms` | `residue_`, `atom_` |
| `zmine_composition_summary` | `entity`, `struct_asym`, `entity_poly`, `entity_poly_seq` | group name |
| `zmine_nonpoly_summary` | `nonpoly` (`entity_mapping`, `scheme`) | sub-group name |
| `zmine_assembly_summary` | `assembly` (`assembly`, `assembly_gen`, `operator_list`) | sub-group name |
| `zmine_secondary_structure_summary` | `secondary_structure` (`struct_conf`, `struct_sheet`, `struct_sheet_range`, `struct_sheet_order`) | sub-group name |

### Atom-site summary

`zmine_atom_site_summary` has one row for every live block that reports the
`atom_site` category, and no row otherwise. Its fields are defined in
[`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md). Counts are
`bigint`, measurements are `double precision`, and check constraints enforce
counter partitions, state/count coupling, finite envelopes, complete ordering,
and the coupling between `has_altloc`, `altloc_id_count`, and
`altloc_row_count`.

### Non-atom summaries

The non-atom bundle defined in
[`NON_ATOM_SUMMARY_CONTRACT.md`](NON_ATOM_SUMMARY_CONTRACT.md) is stored in
`zmine_struct_conn_summary`, `zmine_struct_conn_edge`,
`zmine_unobserved_summary`, `zmine_composition_summary`,
`zmine_nonpoly_summary`, `zmine_assembly_summary`, and
`zmine_secondary_structure_summary`. A summary row exists for every live
block; `not_reported` is coupled to a null category row count, while reported
label-asym connection edges are deterministic child rows. Bucket counters are
non-negative, and every complete partition sums to its category row count, or
to zero when the category is not reported. These are reported inventories, not
inferred bonds, assembly expansion, or ligand classification.

## Duplicate blocks

The conflict policy is named `on_conflict` in the CLI option, the JSON output,
the sink options, and `zmine_import_run.on_conflict`. The default policy is
`error`: the existing `block_name` primary key rejects a second import. The
import layer also provides `replace`. Replacement deletes the existing block
and cascade-owned records, then performs the same binary COPY insertion in one
PostgreSQL transaction. Any COPY or constraint failure rolls the transaction
back and restores the complete previous block.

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

`zmine_import_run_block` retains every source-block name, its
`source_block_ordinal`, and its `block_ordinal` for that run. It is historical
and is not deleted when a later run replaces the current block.
`zmine_block.current_run_id` stores the run that produced its current
contents. Consequently a replacement keeps both historical run/block mappings
while the live block points only to the new run.

Source-block ordinals restart at zero for each input. `block_ordinal` is the
zero-based attempted position in the CLI load stream and has the same meaning
in `zmine_block` and `zmine_import_run_block`; a failed manifest input reserves
its attempted positions, so later committed ordinals may have gaps.
Single-file loading starts at zero.

The storage API accepts a profile name, resolves it through the executable
profile catalog, and writes that catalog's canonical complete JSON; callers
cannot supply an abbreviated or contradictory profile document.

`zmine_import_warning` stores ordered input-level typed warnings with code,
message, and an optional one-based `line_number`/`column_number` pair. Run and
warning rows are written together with block replacement/insertion in the same
transaction, using binary COPY for warning and run-block batches. The current
parser and transforms primarily emit fatal diagnostics, so production warning
producers are not invented merely to populate this table.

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
  link without leaving a run row;
- a block that does not report `atom_site` has no atom-site summary row but
  keeps every non-atom summary row;
- inconsistent atom-site and non-atom summary rows are rejected by check
  constraints; and
- zero-warning and located/unlocated warning records round-trip through a real
  Pixi-provided PostgreSQL server.
