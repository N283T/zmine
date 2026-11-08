# Structure summary contract

Status: **implemented by `core-summary-v6`**; every field is at definition
version 1. This contract replaced the `atom_site` and non-`atom_site`
summary contracts of `core-summary-v5`. Table and column names follow the
result types and fields of `src/summary/structure.zig`, which the inspect
JSON document (version 7) uses as well.

## 1. Decisions from the review

Decided with the owner on 2026-11-08:

- The metadata summaries (`struct_conn`, unobserved declarations,
  composition, non-polymer, assembly, and secondary-structure inventories)
  are no longer computed at ingest. Where a view still helps, it reads the
  category tables (section 8).
- A summary is computed at ingest only when it needs data that is not
  stored in the database (`atom_site` and the categories excluded from the
  default set) or a computation that SQL expresses badly (expanding
  `oper_expression`). Everything else is a view.
- Such a summary is produced whether or not its source categories are
  selected, because ingest parses every category anyway.
- Per-chain counts use the first model only (section 2.1). Per-model counts
  may be added later as a separate, narrower table.
- Every `struct_asym` element gets a chain row: polymers, non-polymers,
  branched entities, and water.
- Assembly stoichiometry is a child table, one row per assembly and entity,
  not a formula string.
- The alternate-location policy (section 2.2) was left to the implementer.
- Searching by fine structural detail (per-residue tables, contacts,
  binding sites) is a later step and not part of this contract.

## 2. Common rules

### 2.1 Model

The *summary model* is the `pdbx_PDB_model_num` of the first `atom_site`
row, in file order, that reports one. A row that reports another model
contributes to no field in this contract except the entry fields of
section 3. A row that reports no model number belongs to the summary model.

File order is used rather than the smallest number because the archive
lists model 1 first and the rule needs no look-ahead.

### 2.2 Residues and alternate locations

A *residue* is identified within a chain by `label_seq_id` when it is
present and by (`auth_seq_id`, `pdbx_PDB_ins_code`) otherwise, which covers
non-polymers and water. `label_comp_id` is not part of the identity, so a
microheterogeneous position is one residue.

An atom row is *representative* when its `label_alt_id` is absent, `.`, or
`?`, or equals the first alternate-location identifier seen in its residue.
Atom counts and displacement statistics use representative rows only, so a
site modeled in two conformations counts once. The alternates are counted
separately (`altloc_atom_count`, `altloc_residue_count`). The first
identifier, rather than the one with the highest occupancy, is used because
it is decided without look-ahead and is what most programs read.

### 2.3 Values

- A count is never NULL; a value with no contributor is NULL. A category
  absent from the entry leaves the fields derived from it NULL, which is
  distinct from a reported category with zero matching rows.
- Identifiers are compared as exact bytes; a quoted empty value is treated
  as missing, except in the checks below.
- These `atom_site` values reject the input with a typed diagnostic: a model
  number that is not an integer, an empty alternate-location identifier, an
  empty `label_asym_id` or `auth_asym_id`, and an occupancy or
  `B_iso_or_equiv` that is not a finite PDBx float (a parenthesized standard
  uncertainty is accepted and dropped). A rejected row changes no summary.
- An integer field that does not parse (`label_seq_id`, `oligomeric_count`)
  is ignored rather than rejected.

## 3. Entry: `zmine_atom_site_summary`

One row per block with an `atom_site` category, over every row of every
model:

| Column | Definition |
| --- | --- |
| `row_count` | `atom_site` rows |
| `model_count` | distinct model numbers; NULL when no row reports one |
| `altloc_id_count` | distinct alternate-location identifiers |
| `altloc_row_count` | rows with an alternate-location identifier |
| `anisotrop_row_count` | `atom_site_anisotrop` rows; NULL when the category is absent |

The occupancy and `B_iso_or_equiv` envelopes, Cartesian bounds,
insertion-code rows, `group_PDB` buckets, coarse element buckets, and
distinct asym counts of `core-summary-v5` were dropped. The chain and
element tables carry the useful part of them, and `Cartn_*` is no longer
read.

## 4. Chains: `zmine_chain_summary`

One row per (`pdbid`, `label_asym_id`) that occurs in `struct_asym` or in
the summary model of `atom_site`, keyed by both:

| Column | Definition |
| --- | --- |
| `auth_asym_id` | the value of the chain's first representative row; NULL if the chain has no atoms |
| `entity_id` | `struct_asym.entity_id`, else the first row's `label_entity_id` |
| `atom_count` | representative rows |
| `heavy_atom_count` | representative rows whose `type_symbol` is present and is neither H nor D |
| `residue_count` | distinct residues |
| `label_seq_id_min`, `label_seq_id_max` | over representative rows with an integer `label_seq_id` |
| `unobserved_residue_count` | `pdbx_unobs_or_zero_occ_residues` rows of the chain and summary model with `occupancy_flag = 1` |
| `zero_occupancy_residue_count` | the same with `occupancy_flag = 0` |
| `incomplete_residue_count` | distinct residues of the chain and summary model in `pdbx_unobs_or_zero_occ_atoms` with `occupancy_flag = 1` |
| `altloc_atom_count` | representative rows with an alternate-location identifier |
| `altloc_residue_count` | residues with any such row |
| `partial_occupancy_atom_count` | representative rows with occupancy below 1 |
| `b_iso_mean` | unweighted mean of `B_iso_or_equiv` over representative rows, updated in input order as `mean += (value - mean) / count` |
| `trace_only` | true when every representative atom's `label_atom_id` is `CA` or `P`; NULL for a chain without atoms |

The unobserved columns are NULL when their category is absent. An
unobserved declaration counts toward a chain only if the chain has a row,
and a declaration without a model number belongs to the summary model.

One `label_asym_id` has one `auth_asym_id` in practice: none of 3,589
chains in a 220-entry mirror sample on 2026-11-08 (the 20 smoke anchors and
the 200-entry stratified sample) had two in its first model, so the column
holds a single value.

## 5. Entities: `zmine_entity_summary`

One row per `entity.id`, keyed by (`pdbid`, `entity_id`):

| Column | Definition |
| --- | --- |
| `type` | `entity.type` |
| `sequence_length` | distinct `entity_poly_seq.num` of the entity; NULL for an entity without sequence rows |
| `microheterogeneous_position_count` | sequence numbers with more than one `entity_poly_seq` row; NULL with `sequence_length` |
| `chain_count` | chains whose `entity_id` is the entity |
| `observed_chain_count` | those with at least one atom in the summary model |

## 6. Assemblies

### 6.1 Expansion

An `oper_expression` is a product of parenthesized lists, each a
comma-separated list of operator identifiers or numeric ranges `a-b`, for
example `1`, `(1-60)`, or `(1)(2-5)`. An unparenthesized expression is one
list. The number of operations is the product of the list lengths.
Operator identifiers are not resolved against `pdbx_struct_oper_list`.

### 6.2 `zmine_assembly_summary`

One row per `pdbx_struct_assembly.id`, keyed by (`pdbid`, `assembly_id`):

| Column | Definition |
| --- | --- |
| `oligomeric_count` | as reported |
| `chain_count` | the sum over the assembly's `pdbx_struct_assembly_gen` rows of the number of `asym_id_list` members times the number of operations |
| `polymer_chain_count` | the same over members whose entity is a polymer |
| `atom_count` | the same weighted by each member's `atom_count` |

The three derived columns are NULL when the assembly has no generation
row, or when a generation row has no `asym_id_list` or an
`oper_expression` that does not parse.

### 6.3 `zmine_assembly_entity`

One row per (`pdbid`, `assembly_id`, `entity_id`) with `copy_count`, the
generated chains of that entity. A member whose entity is unknown is in
`chain_count` but has no row here.

## 7. Elements: `zmine_atom_site_element`

One row per (`pdbid`, `type_symbol`) with `atom_count` over representative
rows of the summary model that belong to a chain. The symbol is stored
upper case; rows without one are not counted.

## 8. Views

Two views read only the summary tables and always exist in an entry
schema:

- `zmine_composition_summary`: per entry, entity counts by `entity.type`
  (`polymer`, `non-polymer`, `branched`, `macrolide`, `water`) and the
  chains of each type.
- `zmine_chain_completeness`: per chain with a sequence, `residue_count`,
  `sequence_length`, and their ratio `completeness`.

The others read category tables and are created with a schema whose
selection loads every category they read; they are dropped with the
schema, before its category tables:

| View | Categories | Columns |
| --- | --- | --- |
| `zmine_struct_conn_summary` | `struct_conn` | rows per `conn_type_id` bucket (`covale`, `disulf`, `metalc`, `hydrog`, other), complete-pair and partner-3 rows |
| `zmine_struct_conn_edge` | `struct_conn` | rows per type bucket and byte-ordered pair of partner `label_asym_id` |
| `zmine_secondary_structure_summary` | `struct_conf`, `struct_sheet`, `struct_sheet_range`, `struct_sheet_order` | rows of each, and sheet-order rows by sense |

The default set loads every category these views read. The unobserved,
non-polymer, and assembly inventories of `core-summary-v5` have no view:
the chain and assembly tables replace the first and last, and the
non-polymer one is a query on `pdbx_entity_nonpoly`.

## 9. Verification

- `tools/oracle/generate_real_golden.py` computes every summary here with
  Gemmi from the five committed fixtures, independently of the Zig code;
  the Zig tests and the PostgreSQL tests compare against its output.
- On 2026-11-08 the same oracle agreed with `zmine inspect` on all 220
  entries of the mirror sample above.

## 10. Open points

- The per-model table: which columns, and whether it is in the default
  profile.
