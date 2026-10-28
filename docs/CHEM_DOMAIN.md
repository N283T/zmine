# Chemistry reference data: survey and open questions

Status: **draft for discussion; nothing here is decided**.

zmine loads PDB entries only. The chemistry reference data that Mine keeps
in its `cc`, `ccmodel`, `prd`, and `prd_family` schemas (the Chemical
Component Dictionary, the component models, and BIRD) is not loaded. The
owner wants it eventually unified under a `chem` domain
(`SESSION_HANDOFF.md`), and D7 in `DESIGN_DECISIONS.md` asks for an identity
and provenance model first. This document collects what that model has to
decide, from the local mirror, the original Mine schemas, and
`pdb-mine-builder`. It proposes no answer.

## What the data is

Surveyed on 2026-10-28 with `zmine survey` at `1b929e7`; every file parsed,
every data name is in the catalog, and the counts are rows.

| Source | File | Blocks | Block name | Size as tuples |
| --- | --- | ---: | --- | ---: |
| CCD | `data/monomers/components.cif.gz` | 49,613 | component id (`00A`) | 608 MiB |
| amino-acid variants | `data/monomers/aa-variants-v1.cif.gz` | 218 | component id (`ALA`) | 1 MiB |
| component models | `data/component-models/complete/chem_comp_model.cif.gz` | 23,049 | model id (`M_94M_00001`) | 102 MiB |
| BIRD PRD | `data/bird/prd/prd-all.cif.gz` | 1,175 | PRD id (`PRD_000001`) | 2 MiB |
| BIRD PRDCC | `data/bird/prd/prdcc-all.cif.gz` | 802 | `PRDCC_000001` | 35 MiB |
| BIRD family | `data/bird/family/family-all.cif.gz` | 193 | family id (`FAM_000001`) | 1 MiB |

The whole set is under 1 GiB as tuples, about 0.7% of the entry archive.

The categories, with rows:

- CCD: `chem_comp` (49,613; 48,855 `REL` and 758 `OBS`), `chem_comp_atom`
  (2,365,758), `chem_comp_bond` (2,460,870), `pdbx_chem_comp_descriptor`
  (331,563), `pdbx_chem_comp_audit` (130,230), `pdbx_chem_comp_identifier`
  (82,705), `pdbx_chem_comp_synonyms` (11,184), `pdbx_chem_comp_atom_related`
  (7,602), `pdbx_chem_comp_pcm` (6,926), `pdbx_chem_comp_feature` (3,351),
  and `pdbx_chem_comp_related` (323).
- Component models: `pdbx_chem_comp_model` (23,049) and its `_atom`
  (524,327), `_bond` (532,404), `_feature` (110,308), `_descriptor`
  (92,196), `_audit`, and `_reference` (23,049 each) categories.
- PRD: `pdbx_reference_molecule` (1,175) and the `pdbx_reference_entity_*`
  categories (`_list`, `_poly`, `_poly_seq`, `_poly_link`, `_sequence`,
  `_src_nat`, `_nonpoly`, `_link`, `_subcomponents`), plus `pdbx_prd_audit`.
- PRDCC: the CCD categories `chem_comp`, `chem_comp_atom`, `chem_comp_bond`,
  `pdbx_chem_comp_descriptor`, and `pdbx_chem_comp_identifier`. Its
  `chem_comp.id` is the PRD id: block `PRDCC_000001` holds
  `chem_comp.id = PRD_000001`.
- Family: `pdbx_reference_molecule_family`, `_list`, `_synonyms`,
  `_annotation`, `_features`, `_related_structures`, `pdbx_family_prd_audit`,
  `citation`, and `citation_author`.

Data issues found:

- Two CCD components carry audit dates that the `date` type rejects:
  `3PX` has `2011-4-27` and `TH5` has `11-03-24` three times. Stored as NULL,
  they break the `pdbx_chem_comp_audit` key `(comp_id, date, action_type)`
  in 4 null and 2 duplicate rows. Nothing else breaks a key or a type.
- `family-all.cif.gz` in the mirror is dated 2018-04-12, while
  `prd-all.cif.gz` is 2026-02-28; it may not be refreshed upstream any more.
- `refdata/chem_comp/` and `refdata/bird/` hold per-component and
  per-molecule files (49,613 CCD files, each with an `_ideal.sdf`), but they
  are older than the `*-all` files (for example `00A.cif` is from 2016). The
  `*-all` files are the current source.

## How Mine and pdb-mine-builder hold it

The original Mine schema definitions
(`https://data.pdbj.org/pdbjplus/mine2/schemas/`) use one PostgreSQL schema
per source, with the category tables named as in mmCIF and a source key
instead of `pdbid`:

| Mine schema | Key column | Tables |
| --- | --- | --- |
| `cc` | `comp_id` | `brief_summary`, the CCD categories, `pdbx_chem_comp_atom_coordination{,_sphere}`, `link_entry_pdbjplus` |
| `ccmodel` | `model_id` | `brief_summary`, the model categories |
| `prd` | `prd_id` | `brief_summary`, the PRD categories, and the PRDCC `chem_comp*` categories |
| `prd_family` | `family_prd_id` | `brief_summary`, the family categories |

Each `brief_summary` is a Mine invention: dates, name, formula, and
`keywords` for search; `cc.brief_summary` also has `smiles`, `inchi`, and six
`bigint` columns `byte0` to `byte5`. `cc.link_entry_pdbjplus` maps a
component to accessions in other databases.

`pdb-mine-builder` keeps the same four schemas and adds `chem`:

- Every pipeline turns one data block into one record set keyed by a single
  column (`comp_id`, `model_id`, `prd_id`, `family_prd_id`) and names its
  tables after the categories. The primary keys are that column plus the
  dictionary key, as in zmine; where the dictionary key already is the
  record id (`chem_comp.id`), the key is `(comp_id, id)` with a unique
  `comp_id`.
- `prd` pairs each `PRD_x` block with the `PRDCC_x` block and stores the
  PRDCC `chem_comp*` rows inside `prd`, keyed `(prd_id, comp_id, ...)`, not
  in `cc`.
- `brief_summary` is filled with name, formula, dates, the SMILES and InChI
  strings copied from `pdbx_chem_comp_descriptor`, and a `canonical_smiles`
  that RDKit computes from the atoms and bonds (through `ccd2rdmol`) for
  `cc` and `prd`. `ccmodel` and `prd_family` get no RDKit values.
- When the RDKit PostgreSQL cartridge is present, a generated `mol` column
  with a GiST index, eight descriptor columns filled by a trigger, and
  similarity and substructure search functions over Morgan fingerprints are
  added to `cc` and `chem`. No fingerprint is stored.
- `chem.compounds` is the only unification: one row per CCD component and
  per PRD with a SMILES, keyed `(source, id)` with `source` `cc` or `prd`,
  and `cc_comp_ids`, rebuilt in full after each `cc` or `prd` update. It
  exists so that a single-molecule PRD, which has no PRDCC block, can be
  found through its CCD component. Atoms, bonds, and descriptors stay in
  the source schemas.
- No foreign key is declared between or within these schemas. The links are
  text columns: `pdbx_chem_comp_model.comp_id` to a component,
  `pdbx_reference_molecule.chem_comp_id` to a component, and the `prd_id` of
  the family categories to a PRD.
- Updates upsert by key and delete records that left the source file, or
  truncate and reload. An upsert does not remove a child row that left a
  record that still exists.

## Questions for the owner

Each question lists the options seen so far; none is preferred here.

1. **Scope.** Which sources are loaded: CCD, the amino-acid variants,
   component models, PRD, PRDCC, families? The family file has not changed
   since 2018. Is the per-component `refdata/` layout ever the source, or
   only the `*-all` files?
2. **Where the tables live.** The CCD categories have the same names as
   entry categories (`chem_comp`, `chem_comp_atom`, ...), and an entry
   schema already has a `chem_comp` table keyed by `pdbid`. Options: one
   PostgreSQL schema per source as in Mine (`cc`, `ccmodel`, `prd`,
   `prd_family`); one `chem` schema with the source as part of the key; or
   one `chem` schema with a table prefix per source. zmine already writes
   one layout per PostgreSQL schema, so the first fits the current code
   with the least change.
3. **What "unified under `chem`" means.** It could be a shared compound
   list across CCD and PRD, as `chem.compounds` is; one set of
   `chem_comp*` tables holding both CCD and PRDCC rows; or links from entry
   tables to the reference data (entry `chem_comp.id` to a CCD component,
   `pdbx_molecule.prd_id` to a PRD). These are not exclusive.
4. **The record key column.** Entry tables use `pdbid`, the lower-cased
   block name. The reference sources could use `comp_id`, `model_id`,
   `prd_id`, and `family_prd_id` as Mine does, or one common name. CCD ids
   are upper case in the files and in entry `chem_comp.id`; is the key kept
   as written? For PRDCC the block name (`PRDCC_000001`) differs from the
   PRD it belongs to (`PRD_000001`).
5. **One selection or all categories.** The whole set is under 1 GiB, so
   loading every category is cheap. Is the category selection of goal 2
   needed here at all?
6. **Derived values.** The files already carry SMILES and InChI from
   several programs in `pdbx_chem_comp_descriptor`. A canonical SMILES, as
   `pdb-mine-builder` computes, needs a cheminformatics toolkit, which D7
   defers and which the Zig path does not have. Options: no computed
   values for now; the RDKit cartridge on the database side; a later
   standalone ZBioKit tool whose output zmine imports. Is a Mine-style
   `brief_summary` wanted, or a `zmine_*` summary table, or neither?
7. **Lifecycle and provenance.** Is the reference data its own zmine
   layout with its own schema version and rebuild, or part of the entry
   layout? Which provenance is kept per load: file path, checksum, the
   dictionary or file date? Entries and the reference data are refreshed on
   different schedules; does anything need to stay consistent between
   them?
8. **Obsolete components.** 758 CCD components are `OBS`. Are they loaded
   like the others, filtered, or flagged?
9. **Invalid audit dates.** Under the current rule `3PX` and `TH5` lose
   their audit dates to NULL, which breaks the audit key. Options: index the
   table on the record key instead of a primary key, as for the seventeen
   entry categories with free-text keys; or keep the text as written for
   this item. Normalizing `11-03-24` would guess a century.
10. **Entry copies.** `chem_comp_atom` and `chem_comp_bond` are outside the
    entry default set because each entry repeats the CCD definitions. Once
    the CCD is loaded, does that stay so, and is a component that an entry
    defines differently from the CCD of interest?
