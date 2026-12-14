# Chemistry reference data

> [!NOTE]
> The user guide is on the website: [Chemistry](https://n283t.github.io/zmine/docs/chem/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **direction decided with the owner on 2026-10-28; minimal version
implemented**. On 2026-11-29 the owner moved the SMILES and the search from
`ccd2rdmol`, RDKit, and the RDKit cartridge to zchem (decisions 7 and 8).

zmine loads PDB entries only. The chemistry reference data that Mine keeps
in its `cc`, `ccmodel`, `prd`, and `prd_family` schemas (the Chemical
Component Dictionary, the component models, and BIRD) is not loaded. The
owner wants it eventually unified under a `chem` domain
(`SESSION_HANDOFF.md`), and D7 in `DESIGN_DECISIONS.md` asks for an identity
and provenance model first. This document collects what that model has to
decide, from the local mirror, the original Mine schemas, and
`pdb-mine-builder`, records what the owner decided, and plans a minimal
version.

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

## How PRD, PRDCC, and CCD overlap

Counted on the mirror files of 2026-02-28:

| `represent_as` | PRDs | PRDCC block | `pdbx_reference_molecule.chem_comp_id` |
| --- | ---: | --- | --- |
| polymer | 647 | yes | none |
| single molecule | 373 | no | a CCD component, all present in the CCD |
| branched | 153 | yes | none |
| polymer | 2 | yes | `PRD_002386` to `EIZ`, `PRD_002387` to `EJG` |

- Every PRD has at least one component definition: its PRDCC block, or the
  CCD component it names. Only the last two PRDs have both.
- Every PRDCC block belongs to a PRD, and its `chem_comp.id` is that PRD's
  id. No PRDCC `chem_comp.id` is a CCD id, so CCD and PRDCC components can
  share tables.
- The family file names 498 PRDs, all present in `prd-all.cif.gz`. Upstream
  it has had the same size since 2018; only its timestamp changes.
- `aa-variants-v1.cif.gz` reuses CCD ids: its `ALA` block is a second
  definition of the CCD `ALA`, beside variants such as `ALA_LEO2`.

## Decisions

Decided with the owner on 2026-10-28.

1. **Scope.** All of it is wanted: looking up the CCD definition of an
   entry's components, finding entries by component, and searching
   compounds across the CCD and BIRD. Mine kept the CCD and PRD apart;
   zmine unifies them where it can, down to one compound list
   (`zmine_compound`, see "SMILES").
2. **One `chem` layout.** The reference data is loaded into its own
   PostgreSQL schema, `chem` by convention, apart from the entry schema.
   Every category of the sources is loaded; the set is under 1 GiB, so no
   selection is needed.
3. **Component definitions are shared.** CCD and PRDCC have the same
   format and disjoint ids, so both fill one set of `chem_comp`,
   `chem_comp_atom`, `chem_comp_bond`, `pdbx_chem_comp_descriptor`,
   `pdbx_chem_comp_identifier`, ... tables. Component ids are kept as
   written, in upper case, which is how entries refer to them.
4. **Every PRD resolves to its definitions in one way.** A view maps each
   PRD to component ids: the PRDCC component for polymer and branched PRDs,
   the named CCD component for single molecules, and both for the two PRDs
   that have both. The PRD categories (`pdbx_reference_*`,
   `pdbx_prd_audit`) are keyed by `prd_id`.
5. **Families and component models are loaded** into the same layout, keyed
   by `family_prd_id` and `model_id`. Models refer to components by
   `comp_id`.
6. **Entries link by id, without foreign keys.** An entry's `chem_comp.id`
   names a component and its `pdbx_molecule.prd_id` names a PRD; queries
   join the entry schema to `chem` on those.
7. **SMILES come from zchem, inside the load** (2026-11-29). The SMILES in
   the files are not used, because toolkits cannot read many of them; a
   molecule is built from the component's atoms and bonds, as
   `pdb-mine-builder` does with `ccd2rdmol`. zmine depends on zchem, the
   owner's Zig cheminformatics library, and builds each component's
   molecule while it loads the block. Until 2026-11-29 this was a separate
   Python step (gemmi, `ccd2rdmol`, RDKit) whose records `zmine
   import-smiles` loaded; that step, its Pixi environment, and the command
   are gone, and nothing in zmine depends on Python or RDKit for chemistry.
   The SMILES are therefore zchem's, not `pdb-mine-builder`'s: the owner
   does not ask for the two to be equal.
8. **Search is the zchem PostgreSQL extension, and optional**
   (2026-11-29). Before zchem existed this decision chose a standalone
   SMILES tool and rejected an extension that would reimplement
   `ccd2rdmol`, because that needed a C++ port of the stereochemistry and
   valence handling; search was left to the stock RDKit cartridge. zchem
   is that implementation in Zig and has an extension of its own
   (`pg/README.md` in zchem). A database without the extension has every
   SMILES all the same, because zmine computes them itself; with the
   extension zmine also keeps `zmine_chem_mol` for substructure and
   similarity search.

9. **The record key column is `block_id`.** A `chem` table needs a column
   naming the data block its row came from, because some dictionary keys
   are unique only within a block (`pdbx_chem_comp_pcm.pcm_id` restarts at
   1 in each component, the family `citation` is keyed by `id`), and
   because PRDCC rows are replaced as a block. `block_id` holds the block
   name as written (`00A`, `PRDCC_000001`, `PRD_000001`, `FAM_000001`,
   `M_94M_00001`) and reads the same in every table.
10. **The amino-acid variants are not loaded.** They redefine CCD ids
    (`ALA`), so they cannot share the component tables, and they are not
    needed.

The owner left the remaining points to the implementation:

- **Obsolete records** (758 CCD components and 9 PRDs are `OBS`) are
  loaded as they are; their status is in `chem_comp.pdbx_release_status`
  and `pdbx_reference_molecule.release_status`.
- **Invalid audit dates.** `3PX` and `TH5` lose audit dates to NULL under
  the current rule, which breaks the audit key. `pdbx_chem_comp_audit` gets
  an index instead of a primary key, as the seventeen entry categories with
  free-text keys do, and the values are recorded as import warnings.
- **Entry copies of component definitions** stay outside the entry default
  set. Comparing an entry's copy with the CCD is a later question.

## Minimal version

Each step is one pull request and ends with the tests passing.

1. **A layout kind.** Done in schema version 16, as the profile `chem-v1`
   (`zmine load --profile chem-v1`), which fixes the layout, rather than a
   separate `--layout` option. `zmine_schema_metadata` records whether a schema is
   an `entry` or a `chem` layout, fixed at creation like the category
   selection. A `chem` layout keys rows by `block_id`, the block name as
   written, instead of the lower-cased `pdbid`, creates no summary tables,
   and writes no summaries. The constant `catalog.entry_key_column` becomes
   a per-layout name. Entry behavior and its tests do not change.
2. **Loading the sources.** Done; see "Full load" below.
   `zmine load --profile chem-v1`, which selects every category by default,
   loads `components.cif.gz`, `prdcc-all.cif.gz`, `prd-all.cif.gz`,
   `family-all.cif.gz`, and `chem_comp_model.cif.gz` into one schema. The
   CCD is one input of 49,613 blocks, so its load is one transaction that
   holds about 600 MiB of rows; that is measured before anything is done
   about it. `zmine_block` records the input each block came from, which
   tells CCD and PRDCC components apart. Tests use a few blocks of each
   source as fixtures.
3. **Views.** Done. `zmine_prd_component (prd_id, comp_id, via)` maps PRDs
   to their component definitions as in decision 4; see "Querying" below.
4. **The SMILES step.** Done in schema version 17 as an import of Python
   records, and since schema version 26 as part of the load; see "SMILES"
   below.
5. **A full load and a record.** Done; see "Full load" below.

### Full load

On 2026-10-28, at the revision that completed step 2, a ReleaseFast
`zmine load --manifest ... --profile chem-v1 --jobs 2` of the five mirror
files into an empty ephemeral PostgreSQL 18 took 35 seconds and produced a
1.1 GB database: 74,832 blocks (49,613 CCD, 802 PRDCC, 1,175 PRD, 193
families, 23,049 models), no failure, and two `invalid_date` warnings
(`3PX` once, `TH5` three times). Peak RSS was 1.36 GB, because the CCD is
one input whose rows are all held until its transaction. Packing each
block's rows into one allocation later brought it to 1.06 GB, and to 829 MB
for the CCD alone, whose rows are 608 MiB as tuples; the CCD loads in 27
seconds. The first attempt failed on the audit key of those two
components, which is why `pdbx_chem_comp_audit` has no primary key in a
chem layout (decision list above). That load used 8.5 s of user CPU in
all; ingest also computed the entry summaries of chem blocks, which the sink
dropped. Since ingest no longer summarizes chem blocks, the same load uses
7.7 s of user CPU and takes 34 seconds.

With schema version 17 the same load into `--schema chem` took 35.4
seconds, and importing the SMILES 0.25 seconds; the database is 1.1 GB.
Every `chem_comp` block and every component that `zmine_prd_component`
names has a SMILES row.

With schema version 26, where the load computes the SMILES itself, the same
load on 2026-11-29 took 35.6 seconds with a peak RSS of 995 MB: building
50,415 molecules costs about 2 s of user CPU (10.2 s against 7.7 s) and no
wall time worth measuring.

## Querying

A chem schema is created in a chem layout when its selection has both
`chem_comp` and `pdbx_reference_molecule`, with the view
`zmine_prd_component (prd_id, comp_id, via)`: `via` is `prdcc` for the
PRDCC component, whose `chem_comp.id` is the PRD id, and `ccd` for the CCD
component a PRD names. On the full load it has 802 `prdcc` and 375 `ccd`
rows, and every one of the 1,175 PRDs has at least one.

Entries and the reference data share a database in separate schemas,
chosen with `--schema`, which creates the schema if it is missing:

```sh
zmine load --manifest chem.txt --profile chem-v1 --schema chem
zmine load --manifest entries.txt --schema public
```

These queries ran on 2026-10-28 against the full chem load and 23 entries
in `public`:

```sql
-- The CCD definitions of an entry's components.
select e.id, c.name, c.formula, c.pdbx_release_status
from public.chem_comp e
join chem.chem_comp c on c.id = e.id
where e.pdbid = '4hhb';

-- The entries that contain a component; this needs no chem schema.
select pdbid from public.chem_comp where id = 'HEM';

-- The PRDs an entry names, and the components that define them.
select m.pdbid, m.prd_id, r.name, r.represent_as, pc.comp_id, pc.via
from public.pdbx_molecule m
join chem.pdbx_reference_molecule r on r.prd_id = m.prd_id
join chem.zmine_prd_component pc on pc.prd_id = m.prd_id;

-- The SMILES and InChI of a PRD's definition, from the files.
select d.comp_id, d.type, d.program, d.descriptor
from chem.pdbx_chem_comp_descriptor d
where d.comp_id in (
    select comp_id from chem.zmine_prd_component where prd_id = 'PRD_000001'
);
```

For `6lu7` the third query returns `PRD_002214`, a polymer PRD, defined by
its PRDCC component.

## SMILES

A chem load computes the canonical SMILES of every component block as it
reads it (`src/chem/molecule.zig`); there is no separate step. A block is a
component when it has a `chem_comp.id` or `chem_comp_atom` rows, which the
CCD and PRDCC blocks do and the PRD, family, and model blocks do not. The
molecule is built by zchem from `chem_comp_atom` (`atom_id`, `type_symbol`,
`charge`, and the ideal and model coordinates) and `chem_comp_bond`
(`atom_id_1`, `atom_id_2`, `value_order`), whether or not those categories
are selected as tables, exactly as `zchem ccd --lenient` builds it:

- Hydrogens are those the component lists; none are added.
- Stereo is read from the ideal coordinates, or from the model coordinates
  when the ideal set is incomplete. A component without coordinates has no
  stereo.
- What the valence and aromaticity checks reject is kept as written and
  named in `warnings`, with zchem's names (`over_valence`, `not_kekulized`,
  `aromatic_outside_ring`), which are also what the extension's
  `mol_warnings` returns.
- A component whose tables give no molecule at all keeps its row, with a
  NULL SMILES and the reason in `error`.

The rows go to `zmine_chem_smiles (block_id, comp_id, canonical_smiles,
warnings, error)`. A row is written with its block and deleted with it, in
the block's transaction, so `replace` and `sync` keep the SMILES equal to
the loaded blocks. They join to `chem_comp` on `block_id` and to
`zmine_prd_component` on `comp_id`. The table does not say which zchem
built a row; `zmine_import_run.tool_version` names the zmine build, and
`build.zig.zon` the zchem it was built with. Because `sync` leaves a block
whose rows are unchanged alone, SMILES written by an older zchem stay until
the block is loaded with `--on-conflict replace`.

On the mirror files of 2026-02-28 (2026-11-29) there are 50,415 rows, 49,613
CCD and 802 PRDCC. 50,413 have a SMILES; 219 of them carry `over_valence`
and none another warning. The two without are `UNL`, which has no atoms,
and `PRDCC_000921`, whose bond table joins one pair of atoms twice. The
49,613 CCD rows are identical to the output of `zchem ccd --lenient` on
`components.cif`, which reads the file with zchem's own CIF reader.

Compared with the `ccd2rdmol` records the earlier Python step wrote, the
SMILES now carry stereo (that step built molecules without conformers, so
`ALA` was `CC(N)C(=O)O` and is now `C[C@H](N)C(=O)O`), and atom order and
aromaticity follow zchem's canonical form rather than RDKit's.

### Descriptors

The molecule each SMILES is written from also gives the descriptors in
`zmine_chem_descriptor`, one row per block that has a SMILES, written and
deleted with the block as the SMILES are. They are what the CCD does not
carry: it has the formula, the average weight, InChI, and the SMILES of
other programs (`pdbx_chem_comp_descriptor`), but nothing computed from
the structure. zchem computes them as RDKit's functions of the same
meaning do, on the molecule as built above, with the hydrogens the
component lists and its formal charges:

| Column | RDKit |
|---|---|
| `formula` | `rdMolDescriptors.CalcMolFormula` (a charge is written as a sign, `C6H10N3O3+`) |
| `mol_weight`, `exact_mass` | `Descriptors.MolWt`, `ExactMolWt` |
| `formal_charge` | `Chem.GetFormalCharge` |
| `heavy_atoms`, `heteroatoms` | `HeavyAtomCount`, `NumHeteroatoms` |
| `rings`, `aromatic_rings` | `RingCount`, `NumAromaticRings` |
| `rotatable_bonds` | `NumRotatableBonds` |
| `h_bond_donors`, `h_bond_acceptors` | `NumHDonors`, `NumHAcceptors` |
| `lipinski_donors`, `lipinski_acceptors` | `NHOHCount`, `NOCount` |
| `tpsa` | `TPSA` (N and O only) |
| `logp`, `molar_refractivity` | `MolLogP`, `MolMR` (Crippen) |
| `fraction_csp3` | `FractionCSP3` |
| `stereocenters`, `unspecified_stereocenters` | `NumAtomStereoCenters`, `NumUnspecifiedAtomStereoCenters` |
| `qed` | `QED.qed` (mean weights) |
| `sa_score` | the SA score of RDKit's Contrib `sascorer` |

`lipinski_violations` is a generated column: how many of the rule of five's
limits a component exceeds, of a weight over 500, a logP over 5, more than
five NH and OH, and more than ten N and O. A real zchem cannot compute is
NULL.

On the mirror files of 2026-02-28 (2026-12-05) there are 50,413 rows, one
per SMILES, and no NULL among them; the CCD load takes 39 s with them
against 42 s before. The formula is written in the Hill order, as RDKit
writes it, with no spaces and with the charge; its element counts equal
those of `chem_comp.formula` for all but 23 components, where deuterium is
counted as hydrogen, an unknown atom is `*`, or the dictionary's formula
does not match its atoms (`DKH`, `5ZV`). The weight differs from
`chem_comp.formula_weight` by more than 0.05 for 29 components. zchem's own comparison with RDKit on
the CCD (its `docs/validation.md`) finds them equal but for a handful of
metal complexes and the stereocentre count.

### One compound list

`zmine_compound (compound_id, source, name, formula, canonical_smiles,
comp_ids)` lists every CCD component (`source = 'ccd'`) and every PRD
(`source = 'prd'`) once, as `chem.compounds` does in `pdb-mine-builder`,
but over every compound rather than only those with a SMILES. `comp_ids`
are the component definitions, the PRDCC one first, and a PRD's SMILES is
that of its first definition that has one, so a single-molecule PRD gets
the SMILES of its CCD component. A CCD component that defines a PRD keeps
its own row. It is a view, so it follows every `load` with no refresh; the
owner chose that on 2026-10-28 over a materialized view. On the full data
it has 49,613 `ccd` and 1,175 `prd` rows, all with a SMILES but `UNL` and
`PRD_000921`, and counting it takes about 10 ms.

```sql
select compound_id, source, name, canonical_smiles
from chem.zmine_compound
where name ilike '%heme%';
```

### Search with the zchem extension

When the database has the zchem extension (`create extension zchem`, done
by a superuser; building and installing it is in zchem's `pg/README.md`),
every chem load ends by bringing `zmine_chem_mol (block_id, comp_id,
canonical_smiles, mol, morgan_fp)` up to date in a transaction of its own:
one `mol` per SMILES and its Morgan fingerprint, each with a GiST index.
Rows whose block or SMILES is gone are deleted and missing ones added, so
the step costs what the load changed, and the first load after the
extension is installed builds the whole table. Without the extension the
table is not created. A single-path load reports the table's row count as
`"molecules"`, a manifest load in a `chem_molecules` record before its
summary; both are `null` without the extension
([`CLI_CONTRACT.md`](CLI_CONTRACT.md)).

`pixi run test-chem-search` builds the extension from the zchem package
against Pixi's PostgreSQL and tests the search on the fixtures.

On the full data (2026-11-29) the extension reads all 50,413 SMILES, each
back to the same canonical SMILES; the RDKit cartridge read 50,179 of the
`ccd2rdmol` ones. Building the table and its indexes takes about 7 seconds
and the table is 89 MB. A naphthalene substructure search finds 1,263
molecules in 17 ms, the number the RDKit cartridge found, and the nearest
neighbours of aspirin, `AIN` first, come back in 7 ms.

```sql
-- Substructure search, by molecule or by SMARTS.
select comp_id from chem.zmine_chem_mol where mol @> 'c1ccc2ccccc2c1'::mol;
select comp_id from chem.zmine_chem_mol where mol @> '[SX4](=O)(=O)[OH]'::qmol;

-- Similarity search; `%` uses the index and zchem.tanimoto_threshold.
set zchem.tanimoto_threshold = 0.7;
select comp_id, tanimoto_sml(morgan_fp, morganbv_fp('CC(=O)Oc1ccccc1C(=O)O'::mol)) as similarity
from chem.zmine_chem_mol
where morgan_fp % morganbv_fp('CC(=O)Oc1ccccc1C(=O)O'::mol)
order by similarity desc;

-- The ten nearest neighbours, through the index.
select comp_id from chem.zmine_chem_mol
order by morgan_fp <%> morganbv_fp('CC(=O)Oc1ccccc1C(=O)O'::mol) limit 10;

-- PRDs with a naphthalene in one of their definitions.
select distinct c.compound_id, c.name
from chem.zmine_compound c
join chem.zmine_chem_mol m on m.comp_id = any (c.comp_ids)
where c.source = 'prd' and m.mol @> 'c1ccc2ccccc2c1'::mol;
```

### Updating

`zmine load FILE --profile chem-v1 --schema chem --on-conflict sync` brings
the blocks from `FILE` up to date: unchanged blocks are left alone,
changed and new ones written, vanished ones deleted. On the CCD a sync with
no change takes 6.5 s, against 48 s for `replace`. The SMILES and
`zmine_chem_mol` follow in the same command; nothing has to be rerun.

## Dependencies

The chemistry needs zchem and nothing else: as a Zig package for the
SMILES (`build.zig.zon`), and as a PostgreSQL extension for the search,
which is optional. `build.zig.zon` pins the package to a commit of
`github.com/N283T/zchem`; `zig build` fetches it. The extension comes from
the same package: `zig build zchem-pg -Dpg-config=/path/to/pg_config`
builds it into `zig-out/pg` (`lib/` and `share/extension/`), always
`ReleaseSafe`, and `pixi run build-zchem-pg` does so against Pixi's
PostgreSQL. zmine uses the extension's `mol`, `qmol`, and Morgan
fingerprints only. The Python tools that remain under `tools/`
generate the catalog, the fixtures, and the golden files, and have nothing
to do with chemistry.
