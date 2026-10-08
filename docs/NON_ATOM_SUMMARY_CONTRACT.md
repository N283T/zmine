# Non-`atom_site` summary contract

Status: **implemented by `core-summary-v4`; public names remain
provisional**. The secondary-structure inventory is at definition version 2,
which added the sheet-order sense buckets; every other summary here is at
definition version 1. This document defines the metadata-summary slice derived
from reported PDBx/mmCIF categories other than `atom_site`. It does not freeze
the CLI JSON shape, the public Zig API, or the PostgreSQL schema.

## 1. Purpose and scope

The summaries in this document preserve useful facts that an entry reports
without interpreting those facts as a complete structural analysis. The first
slice covers:

1. reported `struct_conn` connectivity;
2. reported unobserved and zero-occupancy residues and atoms;
3. entity, polymer, and asymmetric-unit composition;
4. biological-assembly inventory;
5. reported secondary-structure annotation; and
6. non-polymer component inventory.

These facts are independent of raw `atom_site` retention. Most are fixed
counter sets and can be accumulated with constant memory. The entity-to-asym
join and distinct non-polymer component count retain state proportional to the
number of entities, asymmetric-unit records, or component identifiers, not the
number of atom rows.

## 2. Common state and counting semantics

### 2.1 Reported-category state

Every category-level count has an explicit state:

| State | Meaning | Count |
| --- | --- | --- |
| `reported` | The category was explicitly declared in the data block. | Non-null and greater than or equal to zero. |
| `not_reported` | The category was not present in the data block. | Null. |

An explicitly declared zero-row loop is `reported` with count zero. Category
absence is never converted to a count of zero. In particular, `not_reported`
does not mean that the corresponding connections, missing atoms, assemblies,
or secondary-structure features do not exist.

`row_count` is the number of syntactically complete category rows. It is not a
deduplicated scientific-object count. Duplicate category keys and full
dictionary referential validation are separate validation concerns.

### 2.2 Missing and unknown item values

The CIF parser continues to preserve present text, not-applicable (`.`), and
unknown (`?`) as distinct source states. A derived categorical bucket
deliberately treats an absent item, `.`, `?`, and a semantically empty present
value as missing unless a section below says otherwise. Such a row still
contributes to its category's `row_count`.

Recognized enumerated values contribute to exactly one named bucket. A missing
value, and a present, syntactically valid value not recognized by the
implemented dictionary version, both contribute to the partition's residual
bucket rather than being silently discarded. The residual bucket is named
`other_or_unreported_type_row_count` where the dictionary itself has an open
or `other` value (`struct_conn`, `entity_poly`) and `unknown_*_row_count`
elsewhere. This permits newer dictionary values to be ingested without
assigning them an incorrect older meaning. V1 emits no warning for such a row,
so a missing value and an unrecognized value are not distinguishable in the
summary.

Present text selected as an integer or float must satisfy the project's typed
numeric contract. Malformed or non-finite numeric text produces a typed
diagnostic; it is not converted to a missing value.

### 2.3 Count invariants

When a category is `reported`, each complete bucket partition sums to that
category's `row_count`. The category row count is null when the category is
`not_reported`; fixed bucket counters remain zero and must be interpreted only
when their category state is `reported`. A summary implementation must finish
all fallible work for a row before changing any counts.

### 2.4 Names

Fields are written below as `group.field`, using the group and field names
exported by `src/summary/metadata.zig` and the inspect JSON document
(`metadata_summary.<group>.<field>`). Every category-level group has a `state`
and a `row_count` with the semantics of Section 2.1. PostgreSQL stores the same
fields under the flattening rule in
[`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#summary-table-and-column-names).

The logical state/count records in this document are normative. Their nesting
in JSON and flattening into SQL columns remain provisional.

## 3. Reported `struct_conn` connectivity

### 3.1 Source items

The first summary selects:

- `_struct_conn.id`;
- `_struct_conn.conn_type_id`;
- `_struct_conn.ptnr1_label_asym_id`;
- `_struct_conn.ptnr2_label_asym_id`; and
- `_struct_conn.pdbx_ptnr3_label_asym_id`.

The PDBx dictionary describes `struct_conn` as a reported list of connections
between portions of the structure. `_struct_conn.conn_type_id` points to
`struct_conn_type`; the currently recognized dictionary values are `covale`,
`disulf`, `metalc`, and `hydrog`.

The two primary label-asym identifiers support a conservative reported-edge
inventory. Symmetry operations, reported distance, bond order, atom-level
identity, and role are not retained by this first slice. A present third
partner is counted separately and is not silently expanded into binary edges.

### 3.2 Summary fields

- `struct_conn.state`;
- `struct_conn.row_count`;
- `struct_conn.covalent_row_count` for `covale`;
- `struct_conn.disulfide_row_count` for `disulf`;
- `struct_conn.metal_coordination_row_count` for `metalc`;
- `struct_conn.hydrogen_bond_row_count` for `hydrog`;
- `struct_conn.other_or_unreported_type_row_count` for missing or
  unrecognized types;
- `struct_conn.complete_pair_row_count` for rows whose partner-1 and partner-2
  `label_asym_id` values are both present;
- `struct_conn.missing_endpoint_row_count` for the remaining rows;
- `struct_conn.partner3_row_count` for rows with a present partner-3
  `label_asym_id`; and
- `struct_conn.edges`: deterministic reported edges keyed by connection-type
  bucket (`conn_type`) and the lexicographically canonical pair of present
  partner-1/partner-2 `label_asym_id` values (`label_asym_id_a` <=
  `label_asym_id_b`), with the number of source rows for each key
  (`row_count`).

`conn_type_id` is matched ASCII case-insensitively. The five type buckets form
a complete partition of reported `struct_conn` rows, as do the complete-pair
and missing-endpoint counts. The partner-3 count is an independent subset. The
edge row counts sum to `complete_pair_row_count`.

### 3.3 Interpretation limits

These are **reported connection records**, not an inferred or complete bond
graph. Category absence does not mean that the structure has no covalent
bonds, disulfides, metal coordination, or hydrogen bonds. Reversed primary partner pairs are combined only at the reported label-asym
pair level. Symmetry-equivalent records are not deduplicated. The edge list is
therefore useful for asking which reported asymmetric-unit identifiers are
connected, but it is not a complete molecular graph. Equal label-asym
identifiers can still refer to different symmetry copies, and label identifiers
alone do not capture the required symmetry operation.

## 4. Unobserved and zero-occupancy declarations

### 4.1 Source items

The residue declaration selects:

- `_pdbx_unobs_or_zero_occ_residues.id`;
- `_pdbx_unobs_or_zero_occ_residues.occupancy_flag`; and
- `_pdbx_unobs_or_zero_occ_residues.polymer_flag`.

The atom declaration selects:

- `_pdbx_unobs_or_zero_occ_atoms.id`;
- `_pdbx_unobs_or_zero_occ_atoms.occupancy_flag`; and
- `_pdbx_unobs_or_zero_occ_atoms.polymer_flag`.

In both categories, the dictionary defines `occupancy_flag = 1` as
unobserved and `occupancy_flag = 0` as zero occupancy. `polymer_flag` is `Y`
or `N`. Model number, residue/atom identifiers, insertion code, and atom
alternate-location identifiers are part of fuller reported identities but are
deferred from the first counter-only slice.

### 4.2 Residue summary fields

- `unobserved_residues.state`;
- `unobserved_residues.row_count`;
- `unobserved_residues.unobserved_row_count` for `occupancy_flag = 1`;
- `unobserved_residues.zero_occupancy_row_count` for `occupancy_flag = 0`;
- `unobserved_residues.unknown_occupancy_flag_row_count`;
- `unobserved_residues.polymer_row_count` for `polymer_flag = Y`;
- `unobserved_residues.nonpolymer_row_count` for `polymer_flag = N`; and
- `unobserved_residues.unknown_polymer_flag_row_count`.

`occupancy_flag` is matched exactly and `polymer_flag` ASCII
case-insensitively. The three occupancy-flag fields and the three polymer-flag
fields are two independent complete partitions of the same residue declaration
rows. They are not multiplied into a larger cross-product in v1.

### 4.3 Atom summary fields

`unobserved_atoms` has the same eight fields with the same meanings, counted
over `pdbx_unobs_or_zero_occ_atoms` rows. The same two partition invariants
apply.

### 4.4 Model and identity semantics

These fields count reported rows exactly as supplied. The dictionary makes the
PDB model number part of each declaration's identity, and the atom category
can also identify an alternate location. V1 does not collapse the same
residue or atom across models or alternate locations. The residue and atom
categories are not assumed to be disjoint, so their counts must not be added
and called a total number of missing sites.

No automatic reconciliation is performed against zero-valued
`_atom_site.occupancy` rows. Category absence does not establish complete
observation.

## 5. Entity, polymer, and asymmetric-unit composition

### 5.1 Source items

The entity and asymmetric-unit summary uses:

- `_entity.id`;
- `_entity.type`;
- `_struct_asym.id`; and
- `_struct_asym.entity_id`.

These four items are already selected by the current core profile. The polymer
summary additionally selects:

- `_entity_poly.entity_id`; and
- `_entity_poly.type`.

The declared polymer-sequence inventory additionally selects
`_entity_poly_seq.entity_id`, `.num`, and `.mon_id`.

The PDBx dictionary distinguishes ideal chemical entities from experimentally
observed atom sites. An entity is defined once, while `struct_asym` records
identify the structural elements in the asymmetric unit and point to their
entities.

### 5.2 Entity-definition fields

- `entity.state`;
- `entity.row_count`;
- `entity.polymer_row_count`;
- `entity.nonpolymer_row_count`;
- `entity.macrolide_row_count`;
- `entity.water_row_count`;
- `entity.branched_row_count`; and
- `entity.unknown_type_row_count`.

The buckets use the `_entity.type` dictionary values `polymer`,
`non-polymer`, `macrolide`, `water`, and `branched`. `_entity.type` is a
case-insensitive code in the dictionary. The six buckets partition reported
entity rows.

These counts describe unique reported entity definitions, not copies in the
asymmetric unit, observed molecules, or biological-assembly stoichiometry.

### 5.3 Asymmetric-unit fields

- `struct_asym.state`;
- `struct_asym.row_count`;
- `struct_asym.polymer_row_count`;
- `struct_asym.nonpolymer_row_count`;
- `struct_asym.macrolide_row_count`;
- `struct_asym.water_row_count`;
- `struct_asym.branched_row_count`;
- `struct_asym.unknown_type_row_count`; and
- `struct_asym.unresolved_entity_reference_row_count`.

Each `struct_asym` row is joined to `_entity.id` and classified using the
referenced entity's type. A row contributes to `unknown_type_row_count` when
its entity identifier is missing, when no reported entity has that identifier,
when the referenced entity's type is missing or unrecognized, or when the
identifier is declared by several entity rows with different type buckets. The
five type buckets and `unknown_type_row_count` partition reported
`struct_asym` rows.

`unresolved_entity_reference_row_count` is a subset of
`unknown_type_row_count`: it counts only the rows whose entity identifier is
missing or matches no reported entity. It is therefore not part of the
partition.

The name `struct_asym.row_count` is intentional. These rows must not be
renamed to chains or molecules: `struct_asym` also represents non-polymer,
water, branched, and other structural elements, and one water asym row need
not represent one water molecule.

### 5.4 Polymer-definition fields

- `entity_poly.state`;
- `entity_poly.row_count`;
- `entity_poly.polypeptide_d_row_count` for `polypeptide(D)`;
- `entity_poly.polypeptide_l_row_count` for `polypeptide(L)`;
- `entity_poly.polydeoxyribonucleotide_row_count` for
  `polydeoxyribonucleotide`;
- `entity_poly.polyribonucleotide_row_count` for `polyribonucleotide`;
- `entity_poly.dna_rna_hybrid_row_count` for
  `polydeoxyribonucleotide/polyribonucleotide hybrid`;
- `entity_poly.cyclic_pseudo_peptide_row_count` for `cyclic-pseudo-peptide`;
- `entity_poly.peptide_nucleic_acid_row_count` for `peptide nucleic acid`; and
- `entity_poly.other_or_unreported_type_row_count` for the dictionary value
  `other`, missing values, and unrecognized future values.

`_entity_poly.type` is matched ASCII case-insensitively. The eight type
buckets partition reported `entity_poly` rows. V1 exposes
`entity_poly_seq.state` and `entity_poly_seq.row_count`, but does not call
that row count a residue count or sequence length: the category key includes
`mon_id`, and the dictionary explicitly permits microheterogeneity with
multiple monomers at one sequence number.

## 6. Biological-assembly inventory

### 6.1 Source items

The minimal inventory selects:

- `_pdbx_struct_assembly.id`;
- `_pdbx_struct_assembly_gen.assembly_id`; and
- `_pdbx_struct_oper_list.id`.

The categories respectively report assembly definitions, the asymmetric-unit
components and operation expressions used to generate them, and Cartesian
operations. Later typed records may also retain assembly details,
`oligomeric_count`, `asym_id_list`, `oper_expression`, and operation matrices.

### 6.2 Summary fields

- `assembly.assembly.state` and `.row_count` for `pdbx_struct_assembly`;
- `assembly.assembly_gen.state` and `.row_count` for
  `pdbx_struct_assembly_gen`; and
- `assembly.operator_list.state` and `.row_count` for
  `pdbx_struct_oper_list`.

These are independent category inventories. They do not assert that every
generation record resolves to an assembly or that every referenced operator is
present.

### 6.3 Interpretation limits

V1 does not expand `_pdbx_struct_assembly_gen.oper_expression`. Expressions can
contain lists, ranges, and Cartesian products, and multiple generation rows
can overlap. Consequently the summary does not report generated asym count,
chain count, entity count, atom count, molecular mass, or stoichiometry.

`_pdbx_struct_assembly.oligomeric_count`, if retained later, is specifically
the number of polymer molecules and must not be used as a total component
count. Assembly category absence does not imply a monomeric biological state.
The free-text `details` item is not classified into a biological/non-biological
boolean in v1.

## 7. Reported secondary-structure annotation

### 7.1 Source items

The minimal inventory selects:

- `_struct_conf.id`;
- `_struct_sheet.id`;
- `_struct_sheet_range.sheet_id` and `_struct_sheet_range.id`; and
- `_struct_sheet_order.sheet_id`, `_struct_sheet_order.range_id_1`,
  `_struct_sheet_order.range_id_2`, and `_struct_sheet_order.sense`.

`struct_conf` reports backbone-conformation segments whose criteria are
described by `struct_conf_type`; it is not inherently a helix-only category.
`struct_sheet_range` reports residue ranges participating in beta-sheet
hydrogen bonding. `struct_sheet_order` reports pairwise adjacent range links.

### 7.2 Summary fields

- `secondary_structure.struct_conf.state` and `.row_count`;
- `secondary_structure.struct_sheet.state` and `.row_count`;
- `secondary_structure.struct_sheet_range.state` and `.row_count`;
- `secondary_structure.struct_sheet_order.state` and `.row_count`;
- `secondary_structure.struct_sheet_order.parallel_row_count` for `parallel`;
- `secondary_structure.struct_sheet_order.antiparallel_row_count` for
  `anti-parallel`; and
- `secondary_structure.struct_sheet_order.unknown_sense_row_count`.

These are four independent category inventories. `_struct_sheet_order.sense`
is matched ASCII case-insensitively against the two dictionary values, and
the three sense buckets partition reported `struct_sheet_order` rows. A
missing sense and any other spelling, including an unhyphenated
`antiparallel`, count as unknown. A sense bucket counts pairwise range links,
not strands or sheets.

### 7.3 Interpretation limits

The conformation segment count must not be called a helix count because
`conf_type_id` is a data-defined pointer rather than a fixed helix enum. A
sheet-range row count must not be called a strand count:
`_struct_sheet.number_strands` has explicit bulge and discontinuous-strand
semantics and is not necessarily equal to the number of ranges.

V1 does not subtract numeric range endpoints to estimate residue counts. That
would require handling insertions, missing endpoints, different asyms,
overlapping ranges, and annotation-specific criteria. The summaries describe
reported annotation, not secondary structure calculated from coordinates.

## 8. Non-polymer component inventory

### 8.1 Source items

The component mapping selects:

- `_pdbx_entity_nonpoly.entity_id`; and
- `_pdbx_entity_nonpoly.comp_id`.

The residue-level nomenclature inventory selects:

- `_pdbx_nonpoly_scheme.asym_id`;
- `_pdbx_nonpoly_scheme.entity_id`;
- `_pdbx_nonpoly_scheme.mon_id`; and
- `_pdbx_nonpoly_scheme.ndb_seq_num`.

`pdbx_entity_nonpoly` maps an entity to a non-polymer chemical component.
`pdbx_nonpoly_scheme` provides residue-level nomenclature mappings. The
entity-type and `struct_asym` fields in Section 5 provide the complementary
ideal-entity and asymmetric-unit views.

### 8.2 Summary fields

- `nonpoly.entity_mapping.state` and `.row_count` for `pdbx_entity_nonpoly`;
- `nonpoly.scheme.state` and `.row_count` for `pdbx_nonpoly_scheme`;
- `nonpoly.mapping_distinct_present_comp_id_count`: distinct present,
  non-empty `_pdbx_entity_nonpoly.comp_id` values;
- `nonpoly.scheme_distinct_present_comp_id_count`: distinct present, non-empty
  `_pdbx_nonpoly_scheme.mon_id` values; and
- `nonpoly.distinct_present_comp_id_count`: the size of the union of those two
  identifier sets.

Identifiers are compared as exact byte strings. The three distinct counts are
plain non-negative integers without a separate state: each is zero when its
source category is not reported or when every identifier is missing, so a zero
must be read together with the category states. Each per-category count is at
most that category's `row_count`, and the union count lies between the larger
per-category count and their sum. Rows with a missing component identifier
still contribute to their category's `row_count` but are not counted
separately in v1.

The scheme row count is a count of reported nomenclature rows, not an observed
non-polymer molecule count.

### 8.3 Interpretation limits

The term **non-polymer** is used deliberately. Non-polymer entities can include
ions, buffers, ordered solvents, additives, and other components that should
not all be called ligands. V1 therefore exposes no `ligand_count`,
`drug_count`, ion count, solvent count, or binding-site count.

All `chem_comp` rows cannot be treated as a non-polymer inventory because the
category also contains polymer monomers. Water entity or `struct_asym` counts
are not water-molecule counts. Observed non-polymer and water molecule counts
require an additional scheme/identity and observation contract.

## 9. Streaming and retention bounds

The following summaries use fixed counters and require constant retained
memory:

- `struct_conn` type buckets;
- unobserved/zero-occupancy status and polymer-flag buckets;
- entity and polymer-type buckets;
- assembly inventory row counts;
- secondary-structure inventory and sheet-order buckets; and
- non-polymer mapping and scheme row counts.

Entity-to-`struct_asym` classification retains an entity-ID-to-type map, or
equivalent pending records, because CIF category order is not fixed. Its memory
is proportional to reported entity/asym cardinality. The distinct non-polymer
component count retains one copy of each distinct component identifier. These
bounds must be documented and allocation failures must not leave partial
semantic state.

V1 does not rely on records being sorted. It does not materialize atom rows,
expand assembly operation products, construct a connection graph, or retain
secondary-structure interval unions.

## 10. Explicit non-goals for v1

The following are deliberately excluded until separate scientific and memory
contracts are accepted:

- a complete or inferred covalent/contact graph;
- deduplicated connections or intra/inter-chain connectivity classification;
- unique missing-residue or missing-atom counts across models;
- sequence completeness or observation coverage fractions;
- residue counts derived from `entity_poly_seq` rows;
- summing entity formula weights or reported molecule placeholders;
- biological-assembly expression expansion and generated composition;
- biological-assembly atom counts, mass, stoichiometry, contacts, or surfaces;
- helix counts inferred from all `struct_conf` rows;
- classifying a whole sheet as parallel, anti-parallel, or mixed;
- secondary-structure residue counts, interval unions, or coverage fractions;
- ligand, drug, ion, buffer, or solvent classification;
- a separate count of non-polymer rows with a missing component identifier;
- observed ligand/non-polymer/water molecule counts; and
- binding-site or covalently bound ligand inference.

Each deferred feature must define identity keys, model and symmetry semantics,
missing-data behavior, deduplication, and memory bounds before implementation.
