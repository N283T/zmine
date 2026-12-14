# Validation reports

wwPDB's validation report of each entry, in its mmCIF form (`ID_validation.cif.gz`, categories `pdbx_vrpt_*`), loads into the entry's own tables, keyed by `pdbid` like every other category.

```sql
-- 2 Å or better, with few Ramachandran outliers
select g.pdbid, g.clashscore, g.percent_ramachandran_outliers
from pdbx_vrpt_summary_geometry g
join refine r using (pdbid)
where r.ls_d_res_high <= 2.0 and g.percent_ramachandran_outliers < 0.5;
```

## Where reports are found

When an entry is loaded or synced, zmine looks for its report:

| Where | Path |
| --- | --- |
| next to a beta-archive entry | `../validation_reports/pdb_00001abc_validation.cif.gz`; nothing to give |
| `--validation DIR`, current layout | `DIR/ab/1abc/1abc_validation.cif.gz` |
| `--validation DIR`, beta layout | `DIR/ab/pdb_00001abc/validation_reports/pdb_00001abc_validation.cif.gz` |

- An entry without a report has no `pdbx_vrpt_*` rows.
- A report that cannot be read fails its entry (stage `validation`).
- `zmine sync` reloads an entry when its report appears, changes or goes; `--fetch` fetches the reports into `--validation DIR` ([Keeping up to date](sync.md#fetching)).

## Which categories

| Loaded by default (25) | On request (`+NAME`) |
| --- | --- |
| `pdbx_vrpt_summary` and `pdbx_vrpt_summary_*` (geometry, diffraction, EM, NMR, per entity) | per residue: `pdbx_vrpt_model_instance*` |
| percentile ranks: `pdbx_vrpt_percentile_*` | per outlier: `pdbx_vrpt_instance_*` |
| `pdbx_vrpt_database`, `_exptl`, `_software`, `_entity`, `_asym`, `_model_list`, `_em_details` | chemical shifts, restraints, graph points |
| NMR restraint and violation summaries | |

The types come from `mmcif_pdbx_vrpt.dic` 0.071 (65 categories). The GUI's entry page draws the percentile sliders from these tables.
