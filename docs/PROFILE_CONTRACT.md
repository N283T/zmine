# Provisional profile semantics

Status: **one executable profile; no configuration-file format is selected**.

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

The resolved record, not only the user-facing profile name, is the provenance
that must eventually be stored with a database/import run. Two runs with the
same resolved record have the same selection semantics even if aliases differ.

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

## 3. Current implementation profile

The current code has one explicit provisional profile, `core-summary-v2`:

| Dimension | Resolved value |
| --- | --- |
| source records | `_entry.id`; `_struct.entry_id`, `.title`, `.pdbx_descriptor`; `_entity.id`, `.type`, `.pdbx_description`; `_struct_asym.id`, `.entity_id`, `.details` |
| derived inputs | `_atom_site.id`, `.pdbx_PDB_model_num`, `.label_alt_id`, `.occupancy`, `.B_iso_or_equiv`, `.Cartn_x`, `.Cartn_y`, `.Cartn_z`, `.pdbx_PDB_ins_code`, `.group_PDB`, `.type_symbol`, `.label_asym_id`, `.auth_asym_id` |
| derived records | M0 v1 row/model/altloc facts plus definition-v1 numeric envelopes, coordinate bounds/missingness, insertion-code presence, PDB group buckets, coarse element buckets, and distinct label/auth asym counts defined in [`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md) |
| raw `atom_site` rows | omitted |
| optional indexes | none beyond provisional schema keys |
| enrichment | none |

The provisional CLI accepts `--profile core-summary-v2` and prints the fully
resolved record with `zmine profile show core-summary-v2`. Unknown names fail
before input or database access. The name is not yet a stable public API. The
parser still validates rejected CIF values needed to preserve structural
correctness.

## 4. Configuration boundary

The first batch surface remains CLI/manifest-first. A later configuration file
must be passed explicitly rather than discovered through hidden global or
repository state. Its syntax (for example TOML) is deliberately deferred; the
resolved semantic record above should be designed first and usable regardless
of serialization format.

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
