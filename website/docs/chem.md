# Chemistry

zmine loads the chemistry reference data into a schema of its own, `chem` by convention, beside the entries: the Chemical Component Dictionary (CCD), BIRD, and the component models. It computes a canonical SMILES and descriptors for every component with [zchem](https://github.com/N283T/zchem), and with the zchem PostgreSQL extension adds substructure and similarity search.

```bash
zmine load --manifest chem.txt --profile chem-v1 --schema chem
```

`chem.txt` lists the five files ([Getting started](index.md#load-it-yourself)). The load takes about 35 s and gives a 1.1 GB schema.

| Source | File | Blocks |
| --- | --- | ---: |
| CCD | `components.cif.gz` | 49,613 |
| BIRD PRDCC | `prdcc-all.cif.gz` | 802 |
| BIRD PRD | `prd-all.cif.gz` | 1,175 |
| BIRD family | `family-all.cif.gz` | 193 |
| Component models | `chem_comp_model.cif.gz` | 23,049 |

## Tables

| Table | Holds |
| --- | --- |
| `chem_comp`, `chem_comp_atom`, `chem_comp_bond`, `pdbx_chem_comp_*`, ... | every category of the files, keyed by `block_id` (`HEM`, `PRD_000001`) |
| `zmine_compound` | one row per CCD component and per PRD: name, formula, SMILES, `comp_ids` |
| `zmine_prd_component` | each PRD's component definitions (`via` = `prdcc` or `ccd`) |
| `zmine_chem_smiles` | zchem's canonical SMILES per component, with warnings |
| `zmine_chem_descriptor` | weight, logP, TPSA, H-bond donors and acceptors, rings, QED, SA score, rule-of-five violations, ... |
| `zmine_chem_mol` | molecules and Morgan fingerprints, with the extension only |

- CCD and PRDCC components share the component tables; their IDs do not overlap.
- Obsolete components are loaded, with their status in `chem_comp.pdbx_release_status`.
- SMILES are built from the atoms and bonds, with stereo from the ideal coordinates, not copied from the files.
- Descriptors are computed as RDKit's functions of the same name compute them.

## With the entries

Entries and compounds join by ID, across schemas:

```sql
-- The CCD definitions of an entry's components
select e.id, c.name, c.formula
from pdb.chem_comp e
join chem.chem_comp c on c.id = e.id
where e.pdbid = '4hhb';

-- Compounds by name
select compound_id, source, name, canonical_smiles
from chem.zmine_compound
where name ilike '%heme%';
```

## Structure search

Needs the zchem extension in the database. Build it and install it as a superuser:

```bash
pixi run build-zchem-pg      # or: zig build zchem-pg -Dpg-config=/path/to/pg_config
psql -c "create extension zchem"
```

The next chem load then builds `zmine_chem_mol` (about 7 s, 89 MB). Without the extension, everything else works, the GUI's name search included.

```sql
-- Substructure: naphthalene
select comp_id from chem.zmine_chem_mol where mol @> 'c1ccc2ccccc2c1'::mol;

-- SMARTS
select comp_id from chem.zmine_chem_mol where mol @> '[SX4](=O)(=O)[OH]'::qmol;

-- The ten nearest neighbours of aspirin
select comp_id from chem.zmine_chem_mol
order by morgan_fp <%> morganbv_fp('CC(=O)Oc1ccccc1C(=O)O'::mol) limit 10;
```

A substructure search over the whole CCD takes about 20 ms.

## Updating

```bash
zmine load components.cif.gz --profile chem-v1 --schema chem --on-conflict sync
```

Unchanged blocks are left alone, changed and new ones written, vanished ones deleted; the SMILES and the search table follow. On the CCD with no change: 6.5 s.
