# Validation reports

> [!NOTE]
> The user guide is on the website: [Validation reports](https://n283t.github.io/zmine/docs/validation/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **implemented** (schema version 25). Built on 2026-11-09 while the
owner was away; the choices marked *decided* are open to review.

wwPDB publishes a validation report for every entry, and an mmCIF form of
it, `ID_validation.cif.gz`, whose categories are named `pdbx_vrpt_*` and
are defined by the dictionary `mmcif_pdbx_vrpt.dic`. zmine loads those
categories like any other: one table per category, keyed by `pdbid`, in the
same schema as the entry.

```sql
-- Entries at 2 Å or better with few Ramachandran outliers.
select g.pdbid, g.clashscore, g.percent_ramachandran_outliers
from pdbx_vrpt_summary_geometry g
join refine r using (pdbid)
where r.ls_d_res_high <= 2.0 and g.percent_ramachandran_outliers < 0.5;
```

## Where the categories come from

The catalog (`CATALOG.md`) is generated from `mmcif_pdbx.dic` and, as an
extension, `mmcif_pdbx_vrpt.dic` version 0.071, which adds 65 `pdbx_vrpt_*`
categories and 553 items. The extension's own copies of PDBx categories
(`entry`, `entity`, `struct_asym`) are ignored; the main dictionary defines
those.

## How a report reaches its entry

A report is not loaded on its own. When an entry file is loaded (`load` or
`sync`) and the selection has a `pdbx_vrpt_*` category, zmine looks for the
entry's report and adds its selected `pdbx_vrpt_*` categories to the entry's
block, the way `--plus` adds a plus file's:

1. next to a beta-archive entry file, which sits in a `structures`
   directory: `../validation_reports/pdb_00001abc_validation.cif.gz`;
   nothing has to be given for this;
2. under `--validation DIR`, laid out as the current archive's reports,
   `DIR/ab/1abc/1abc_validation.cif.gz`;
3. under `--validation DIR`, laid out as the beta archive,
   `DIR/ab/pdb_00001abc/validation_reports/pdb_00001abc_validation.cif.gz`.

The report's data block must have the entry's key: the current archive
names it `data_1ABC`, the beta archive too (only its file name and some
items carry the extended ID), and both give the key `1abc`. A few reports
the wwPDB published in 2026 (36za, 3zp9, 8dfx and others, identical at
PDBj, RCSB and PDBe) name their block with the template placeholder
`data_BlockName`. They carry no entry ID and none of the report's checks,
only its creation date, software, and percentile tables, so such a report
is taken as no report: the entry loads without `pdbx_vrpt_*` rows. The file
is still recorded as one the entry was merged from, so when the archive
replaces it, `zmine sync` reloads the entry. Any other block name that is
not the entry's key fails the entry. The report's
own `entry`, `entity`, and `struct_asym` are not taken, so they never
clash with the entry's. An entry without a report simply has no rows in the
`pdbx_vrpt_*` tables. A report that is there but cannot be read fails the
entry with the stage `validation`, as a broken plus file fails it with
`plus`.

*Decided:* the categories go into the entry's schema and block rather than
a schema of their own, as PDB Mine's `vrpt` schema is. One key and one
schema make a query that combines a report with the entry a plain join, a
report travels with its entry in the beta archive's directory, and the
`pdbx_vrpt_*` names cannot clash with PDBx categories. The cost is that a
new report reloads its entry, which takes milliseconds.

## Which categories are loaded

The default set (`CATALOG.md#default-set`) has the 25 report categories
whose rows are per entry, per model, or per entity: `pdbx_vrpt_summary`,
the `pdbx_vrpt_summary_*` categories (geometry, diffraction, EM, NMR, per
entity), the percentile categories, `pdbx_vrpt_database`, `_exptl`,
`_software`, `_entity`, `_asym`, `_model_list`, `_em_details`, and the NMR
restraint and violation summaries; the list is `validation_default` in
`src/category/selection.zig`. The per-residue
(`pdbx_vrpt_model_instance*`), per-outlier (`pdbx_vrpt_instance_*`),
per-chemical-shift, per-restraint, and graph-point categories are loaded on
request with `+NAME`, as the archive's per-residue listings are (*decided*,
following the rule of the default set).

## Sync

`zmine sync` finds the reports the same way, records each merged file in
`zmine_import_run_file`, and loads an entry again when its report appears,
changes, or disappears, even if the entry file did not change
([`SYNC.md`](SYNC.md#how-an-entry-is-compared)). Keeping the beta archive's
`validation_reports` directories in the mirror is enough:

```sh
rsync -rlpt -v --delete --port=32382 --prune-empty-dirs \
  --include '*/' --include '*/*/structures/*.cif.gz' \
  --include '*/*/validation_reports/*_validation.cif.gz' --exclude '*' \
  rsync-beta.wwpdb.org::pdb_data/entries/ /data/pdb-beta/entries/
```

## Limits

- An item a report writes that `mmcif_pdbx_vrpt.dic` 0.071 does not define
  is reported as an undefined data name (`zmine_import_warning`) and not
  stored, like any undefined item. The two reports in the fixtures have
  none; the beta archive's `pdbx_vrpt_summary.extended_entry_id` is defined.
- No summary of zmine's own is derived from the reports yet; the
  `pdbx_vrpt_summary_*` categories already are per entry, model, and
  entity.
