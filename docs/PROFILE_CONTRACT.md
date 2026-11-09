# Provisional profile semantics

Status: **one executable profile, plus a user-chosen category selection**.

Profiles describe what an ingestion run retains or derives. They do not change
how a retained field or summary is scientifically defined. This separation
keeps a future small database auditable without creating a second product or
quietly changing results.

## 1. Resolved profile record

Every named profile resolves to a versioned record with these independent
dimensions:

- selected source categories/items;
- derived summaries and their definition versions;
- raw-data retention, including whether raw `atom_site` rows are kept;
- target indexes and optional materialized query structures; and
- optional enrichment record types produced by standalone ZBioKit tools.

The record has a `categories` list: the mmCIF categories loaded as tables,
in catalog order. It is the one part the user chooses, through a selection
file, and it is added to the named profile when the record is resolved. The
profile name therefore identifies the fixed part, and the digest of the
canonical JSON the whole.

The resolved record, not only the user-facing profile name, is the provenance
stored for every import run. Two runs with the same resolved record have the
same selection semantics even if aliases differ. PostgreSQL stores each
distinct record once, identified by the SHA-256 of its canonical JSON; see
[`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#import-provenance-and-warnings).

## 2. Invariants

- Profiles select features; they never redefine null/unknown handling, parser
  grammar, or a summary formula.
- Dependencies are explicit. Selecting a feature adds its declared identity,
  provenance, and foreign-key prerequisites or fails before ingestion.
- Unknown profile keys or feature names are errors, not ignored warnings.
- A profile cannot request a target table without the source/derived record
  that populates it.
- Raw coordinate omission must not disable independently selected online
  summaries.
- The fully resolved profile is deterministic and can be printed before work
  begins.

## 3. Current implementation profiles

The current code has two explicit provisional profiles. Each fixes a layout
(`POSTGRES_LIFECYCLE.md#layouts`), which the resolved record names.

`core-summary-v6`, the default, is for PDB entries:

| Dimension | Resolved value |
| --- | --- |
| source records | none of its own; source categories are loaded as category tables |
| category tables | the default set of 249 categories, or what a selection file makes of it |
| derived inputs | the 36 items of `atom_site`, `atom_site_anisotrop`, `entity`, `struct_asym`, `entity_poly_seq`, the two unobserved/zero-occupancy declarations, `pdbx_struct_assembly`, and `pdbx_struct_assembly_gen` that the structure summaries read |
| derived records | the entry, chain, entity, assembly, and element summaries of [`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md), at definition version 1 |
| raw `atom_site` rows | omitted |
| optional indexes | none beyond provisional schema keys |
| enrichment | none |
| layout | `entry` |

`chem-v1` is for the chemistry reference data (`CHEM_DOMAIN.md`):

| Dimension | Resolved value |
| --- | --- |
| category tables | every category, or what a selection file makes of it |
| derived inputs and records | none |
| raw `atom_site` rows | omitted |
| optional indexes | none beyond provisional schema keys |
| enrichment | none |
| layout | `chem` |

The provisional CLI accepts `--profile NAME` and prints the fully resolved
record with `zmine profile show NAME`, with
`--categories FILE` including that file's selection. Unknown names fail
before input or database access. The name is not yet a stable public API. The
parser still validates rejected CIF values needed to preserve structural
correctness.

A change to what a profile selects or derives gets a new profile name and
version, and each derived summary carries its own definition version.
`core-summary-v4` replaced `core-summary-v3` when it added
`_struct_sheet_order.sense` and the sense buckets, which moved the
secondary-structure inventory to definition version 2. `core-summary-v5`
replaced `core-summary-v4` when the hand-wired `entry`, `struct`, `entity`,
and `struct_asym` records were removed and the seven items read only for them
left the profile; its resolved record gained the `layout` field with the
chem profile, without a new name, because a database from before that
change is rejected by its schema version anyway. `core-summary-v6` replaced
`core-summary-v5` on 2026-11-08, when the summaries were reviewed with the
owner: the metadata inventories became views over category tables and the
entry-level `atom_site` envelopes became chain, entity, assembly, and element
summaries. Earlier names are not
kept resolvable; a database records the resolved profile each run used.

## 4. Configuration boundary

The surface is CLI/manifest-first. The one configuration file so far is the
category selection file, a list of signed directives described in
[`CLI_CONTRACT.md`](CLI_CONTRACT.md#category-selection). It is always passed
explicitly with `--categories` and never discovered through hidden global or
repository state. A broader configuration file, and its syntax, remain
deferred.

Environment variables are reserved for connection/runtime integration such as
`PG*`, not scientific feature selection. Command-line overrides must be visible
in the printed resolved profile and saved provenance.

## 5. Future acceptance criteria

Before additional profiles or this surface become stable, tests must show that:

1. resolution and dependency closure are deterministic;
2. an unknown or contradictory selection fails before parsing any input;
3. disabling raw atoms leaves selected `atom_site` summaries unchanged;
4. database provenance round-trips the exact resolved record; and
5. profile changes cannot reuse a schema/database silently when migrations or
   retained records are incompatible.
