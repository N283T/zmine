# Categories

Each mmCIF category becomes one table, typed from the PDBx/mmCIF dictionary (`mmcif_pdbx.dic`, with `mmcif_pdbx_vrpt.dic` for [validation reports](validation.md)). You choose which ones a schema loads.

## Names and types

| mmCIF | zmine |
| --- | --- |
| category `entity_poly` | table `entity_poly` |
| item `_entity_poly.type` | column `type` |
| item `_atom_site_anisotrop.U[1][1]` | column `u11` (brackets dropped) |
| item `_symmetry.space_group_name_H-M` | column `space_group_name_h_m` (other characters become `_`) |

| Dictionary type | Column |
| --- | --- |
| `int`, `positive_int` | `bigint` |
| `float` | `double precision` |
| `yyyy-mm-dd` | `date` |
| `boolean` | `boolean` |
| anything else (ranges, date-times included) | `text` |

- `.` and `?` are NULL.
- Every table starts with `pdbid`; most have `pdbid` and the dictionary's category key as the primary key.
- A few columns are reserved words (`end`, `group`, `offset`, `order`) and need quotes in SQL.

## The default set

Without a selection file, an entry schema loads 249 categories:

- the 224 categories that occur in the archive, except eight per-atom or per-residue listings;
- 25 validation-report categories with one row per entry, model or entity.

| Left out by default | Rows in the archive | Why |
| --- | ---: | --- |
| `atom_site_anisotrop` | 497 M | one row per atom |
| `pdbx_poly_seq_scheme` | 314 M | one row per polymer residue |
| `entity_poly_seq` | 158 M | `entity_poly` has the sequence as one string |
| `pdbx_nonpoly_scheme` | 64 M | one row per non-polymer residue |
| `pdbx_unobs_or_zero_occ_residues` | 43 M | one row per unobserved residue |
| `pdbx_unobs_or_zero_occ_atoms` | 32 M | one row per unobserved atom |
| `chem_comp_atom`, `chem_comp_bond` | 214 M | each entry's copy of the CCD; load the [CCD](chem.md) instead |

`zmine profile show` prints the full list.

## Choosing categories

A selection file has one directive per line, applied in order to the default set:

| Directive | Effect |
| --- | --- |
| `+NAME` | add a category |
| `-NAME` | remove a category |
| `+*` | add every category that can be stored |
| `-*` | remove every category |

```text
# The default set, plus residue numbering and the SIFTS categories
+pdbx_poly_seq_scheme
+pdbx_sifts_unp_segments
+pdbx_sifts_xref_db_segments
+pdbx_sifts_xref_db
```

```bash
zmine profile show --categories selection.txt   # check it
zmine load --manifest entries.txt --schema pdb --categories selection.txt
```

- `-*` then `+entity` loads only `entity`.
- `atom_site` cannot be added: it is summarized, not stored.
- Names are case-insensitive; an unknown name is an error before anything is loaded.
- **A schema keeps the selection it was created with.** A load with another selection fails and changes nothing; load into a new schema instead.

## Summaries

Computed from `atom_site` and the assembly categories at load, whatever the selection:

| Table | One row per |
| --- | --- |
| `zmine_atom_site_summary` | entry: atom rows, models, alternate locations |
| `zmine_chain_summary` | label chain: entity, `auth_asym_id`, residues, atoms, unobserved residues, mean B |
| `zmine_entity_summary` | entity: type, sequence length, chains |
| `zmine_assembly_summary`, `zmine_assembly_entity` | biological assembly, and its entities |
| `zmine_atom_site_element` | entry and element |

Views over them: `zmine_composition_summary`, `zmine_chain_completeness`; and, with their categories loaded, `zmine_struct_conn_summary`, `zmine_struct_conn_edge`, `zmine_secondary_structure_summary`.

## The dictionary in the database

| Table | Holds |
| --- | --- |
| `zmine_dictionary` | the dictionaries and their versions |
| `zmine_dictionary_group` | category groups |
| `zmine_dictionary_category` | every category, loaded or not, with its description |
| `zmine_dictionary_item` | every item: type, units, enumerated values |
| `zmine_dictionary_link` | parent and child links between categories |

```sql
-- Which items talk about resolution?
select category, column_name, units, description
from zmine_dictionary_item
where description ilike '%resolution%';
```
