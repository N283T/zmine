# Structure summary contract

Status: **draft for review with the owner; not implemented**. It will replace
[`ATOM_SITE_SUMMARY_CONTRACT.md`](ATOM_SITE_SUMMARY_CONTRACT.md) and
[`NON_ATOM_SUMMARY_CONTRACT.md`](NON_ATOM_SUMMARY_CONTRACT.md) when the
profile that implements it lands. Table and column names are provisional
until then.

## 1. Decisions from the review

Decided with the owner on 2026-11-08:

- The metadata summaries (`struct_conn`, unobserved declarations,
  composition, non-polymer, assembly, and secondary-structure inventories)
  are no longer computed at ingest. Each becomes a SQL view over the
  category tables it reads, created only when those tables are loaded
  (section 8).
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
row, in file order, that reports one. Rows of any other model contribute to
no field in this contract except the entry fields in section 3. If no row
reports a model number, every row belongs to the summary model.

File order is used rather than the smallest number because the archive
lists model 1 first and the rule needs no look-ahead.

### 2.2 Alternate locations

A *residue* is identified within a chain by `label_seq_id` when it is
present and by (`auth_seq_id`, `pdbx_PDB_ins_code`) otherwise, which covers
non-polymers and water. `label_comp_id` is not part of the identity, so a
microheterogeneous position is one residue.

An atom row is *representative* when its `label_alt_id` is absent, `.`, or
`?`, or equals the first alternate-location identifier seen in its residue.
Atom counts, residue counts, and displacement statistics use representative
rows only, so a site modeled in two conformations counts once. The
alternates are counted separately (`altloc_atom_count`,
`altloc_residue_count`). The first identifier, rather than the one with the
highest occupancy, is used because it is decided without look-ahead and is
what most programs read.

### 2.3 Null states

A count is never NULL; a value with no contributor is NULL. A category that
is absent from the entry leaves the fields derived from it NULL, which is
distinct from a reported category with zero matching rows.

## 3. Entry: `zmine_atom_site_summary`

One row per block with an `atom_site` loop, over every row of every model:

- `row_count`, `model_count`, `altloc_id_count`, `altloc_row_count`
  ([`M0_CONTRACT.md` §5](M0_CONTRACT.md#5-first-atom_site-summary));
- `anisotrop_row_count`, the rows of `atom_site_anisotrop` (NULL when the
  category is absent).

The current occupancy and `B_iso_or_equiv` envelopes, Cartesian bounds,
insertion-code rows, `group_PDB` buckets, coarse element buckets, and
distinct asym counts are dropped. The chain and element tables carry the
useful part of them.

## 4. Chains: `zmine_chain_summary`

One row per (`pdbid`, `label_asym_id`) that occurs in `struct_asym` or in
the summary model of `atom_site`:

| Column | Definition |
| --- | --- |
| `label_asym_id` | key |
| `auth_asym_id` | the value of the first representative row; NULL if the chain has no atoms or none reports it |
| `entity_id` | `struct_asym.entity_id`, else the first row's `label_entity_id` |
| `atom_count` | representative rows |
| `heavy_atom_count` | representative rows whose `type_symbol` is neither H nor D |
| `residue_count` | distinct residues with a representative row |
| `label_seq_id_min`, `label_seq_id_max` | over representative rows with a present `label_seq_id` |
| `unobserved_residue_count` | `pdbx_unobs_or_zero_occ_residues` rows of the chain and summary model with `occupancy_flag = 1` |
| `zero_occupancy_residue_count` | the same with `occupancy_flag = 0` |
| `incomplete_residue_count` | distinct residues of the chain and summary model in `pdbx_unobs_or_zero_occ_atoms` with `occupancy_flag = 1` |
| `altloc_atom_count` | representative rows with an alternate-location identifier |
| `altloc_residue_count` | residues with any such row |
| `partial_occupancy_atom_count` | representative rows with occupancy below 1 |
| `b_iso_mean` | unweighted mean of `B_iso_or_equiv` over representative rows |
| `trace_only` | true when every representative atom is `CA` or `P`; NULL for a chain without atoms |

The unobserved columns are NULL when their category is absent. Sequence
completeness is `residue_count` over the entity's `sequence_length`
(section 5), computed in a view rather than stored.

## 5. Entities: `zmine_entity_summary`

One row per `entity.id`:

- `type`, from `entity.type`;
- `sequence_length`, distinct `entity_poly_seq.num` of the entity, NULL for
  an entity without sequence rows;
- `microheterogeneous_position_count`, sequence numbers with more than one
  `mon_id`;
- `chain_count`, `struct_asym` rows of the entity; and
- `observed_chain_count`, those with at least one atom in the summary model.

## 6. Assemblies

### 6.1 Expansion

An `oper_expression` is a product of parenthesized lists, each a
comma-separated list of operator identifiers or numeric ranges `a-b`, for
example `1`, `(1-60)`, or `(1)(2-5)`. An unparenthesized expression is one
list. The number of operations is the product of the list lengths. An
expression that does not parse, or a range over non-numeric identifiers,
makes the assembly's derived fields NULL and is recorded as an import
warning.

### 6.2 `zmine_assembly_summary`

One row per `pdbx_struct_assembly.id`:

- `oligomeric_count`, as reported;
- `chain_count`, the sum over the assembly's `pdbx_struct_assembly_gen`
  rows of the number of `asym_id_list` members times the number of
  operations;
- `polymer_chain_count`, the same over polymer chains; and
- `atom_count`, the same weighted by each chain's `atom_count`.

### 6.3 `zmine_assembly_entity`

One row per (`pdbid`, `assembly_id`, `entity_id`) with `copy_count`, the
generated chains of that entity. Rows of one assembly sum to its
`chain_count`.

## 7. Elements: `zmine_atom_site_element`

One row per (`pdbid`, `type_symbol`) with `atom_count` over representative
rows of the summary model. The symbol is stored upper case; rows without
one are not counted.

## 8. Views over category tables

Each former metadata summary becomes a view of the same name, created by
the schema when every category it reads is loaded:

| View | Categories |
| --- | --- |
| `zmine_struct_conn_summary`, `zmine_struct_conn_edge` | `struct_conn` |
| `zmine_composition_summary` | `entity`, `struct_asym`, `entity_poly` |
| `zmine_nonpoly_summary` | `pdbx_entity_nonpoly`, `pdbx_nonpoly_scheme` |
| `zmine_secondary_structure_summary` | `struct_conf`, `struct_sheet`, `struct_sheet_range`, `struct_sheet_order` |
| `zmine_chain_completeness` | the summary tables of sections 4 and 5 only |

The views keep the partition semantics of
[`NON_ATOM_SUMMARY_CONTRACT.md`](NON_ATOM_SUMMARY_CONTRACT.md) where they
still apply. The unobserved and assembly inventories need no view: the
chain and assembly tables replace them.

## 9. Open points

- Whether `auth_asym_id` should be a set when one label chain carries
  several author chains; the archive is to be surveyed first.
- The per-model table: which columns, and whether it is in the default
  profile.
