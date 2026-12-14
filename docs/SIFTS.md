# SIFTS

> [!NOTE]
> The user guide is on the website: [SIFTS](https://n283t.github.io/zmine/docs/sifts/). This file is
> the design record behind it: decisions, details, and measurements.

SIFTS (Structure Integration with Function, Taxonomy and Sequences) maps
PDB chains and residues to UniProt and to other resources: Pfam, InterPro,
CATH, SCOP, SCOP2, GO, EC, Ensembl, NCBI taxonomy, and PubMed. PDBe and
UniProt maintain it and release it weekly. zmine loads it in two ways, chosen
on 2026-10-29 with the owner.

## The ways in

1. **As mmCIF categories, from enriched entry files.** The wwPDB NextGen
   archive (`pdb_XXXXXXXX_xyz-enrich.cif.gz`) and PDBe's updated mmCIF
   (`XXXX_updated.cif.gz`) carry three SIFTS categories:
   `pdbx_sifts_unp_segments`, `pdbx_sifts_xref_db_segments`, and
   `pdbx_sifts_xref_db`. They are ordinary mmCIF, so `zmine load` with those
   categories selected stores them like any other; nothing SIFTS-specific is
   involved. Users who want the categories load those files instead of the
   plain archive. Both were checked on 4hhb, 1bi7, and 13sh.
2. **As mmCIF categories, from PDBj's plus files beside the plain archive.**
   PDBj's `pdbjplus/data/pdb_nextgen/mmjson-plus/XXXX-plus.json.gz` holds
   just those three categories of each entry, in mmJSON (1.4 GB for 250,059
   entries). `zmine load --plus DIR` adds them to the entries of the plain
   archive; see [Plus files](#plus-files).
3. **As chain-level tables, from SIFTS' own flat files.** `zmine import-sifts`
   loads the TSV files of PDBe's SIFTS distribution into their own tables.
   This serves users who mirror the plain mmCIF archive and SIFTS; see
   [Input](#input) onwards.

## Plus files

`zmine load ... --plus DIR` reads, for each block parsed from an input,
`DIR/KEY-plus.json.gz`, where `KEY` is the block key (the lower-case entry
identifier). The file's categories that the selection includes are collected
exactly like the entry's own: the same catalog types, NULL for `null`, and
the same warnings. They are then added to the entry's rows and loaded in the
entry's transaction, so `replace` and `sync` treat them as part of the entry.

- An entry without a plus file loads as it is.
- A plus category the entry already has is refused
  (`PlusCategoryOverlap`); plus files only add categories. PDBj's
  NextGen plus files never overlap the archive.
- The document must be one `data_` block named like the entry
  (`PlusBlockMismatch` otherwise). PDBj's other plus files,
  `pdbjplus/data/pdb/mmjson-plus`, are named `data_XXXX-plus` and hold
  PDBj's own categories, which are not in the PDBx/mmCIF dictionary; they
  are not supported.
- Any plus failure fails that input as an input failure (exit 3, or
  `input_failed` in a manifest), reported as `plus failed (REASON)`.
- The default category set does not include the SIFTS categories, so a
  selection file adds them:

  ```text
  +pdbx_sifts_unp_segments
  +pdbx_sifts_xref_db_segments
  +pdbx_sifts_xref_db
  ```

On 200 entries (every 1,250th of the NextGen inventory), the plain archive
with `--plus` and the NextGen files gave identical rows in all three tables
and in `struct_ref`. `pdbx_sifts_xref_db` has one row per residue and domain
annotation, 1.7 million rows for 1,000 entries, so selecting it costs about
as much load time again as the default set; the two segment tables cost
little. These are single observations on one machine.

## Why the categories are not built from the flat files

The three categories cannot be rebuilt from what SIFTS distributes. This was
established by comparing a prototype converter with NextGen files and by
reading PDBe-SIFTS (Bellaiche et al., bioRxiv 2026.04.30.721839;
`github.com/PDBeurope/SIFTS`), the open-source version of the pipeline:

- `pdbx_sifts_unp_segments.identity` is the identity of an alignment of the
  entity's sequence with the UniProt sequence (identical positions over the
  aligned PDB length, rounded to two places). It needs the UniProt sequence.
- The rows of UniProt isoforms, and `best_mapping` when an isoform is the
  best mapping, come from aligning every isoform sequence. About a fifth of
  NextGen entries have such rows. SIFTS' files carry only the canonical
  mapping.
- The per-residue XML and the CATH flat file give CATH domains without the
  link between domain name and range, so a chain whose domains share a
  superfamily cannot be named reliably.
- The open-source pipeline writes no Pfam, CATH, or SCOP2 columns; those come
  from PDBe's internal pipeline.

What the files do carry, the canonical residue mapping and domain ranges,
matched NextGen in most of a 100-entry sample, but a partial copy of the
categories under their names would mislead. The flat files are loaded as
what they are instead.

## Input

The directory `sifts/flatfiles/tsv` under `ftp.ebi.ac.uk/pub/databases/msd/`.
Each file is gzip-compressed TSV: a comment line dating the release
(`# 2026/03/01 - 11:37 | PDB: 09.26 | UniProt: 2026.01`), a header line, and
one row per line. `import-sifts DIR` reads every known file in `DIR` as
`NAME.tsv.gz` or `NAME.tsv` and ignores anything else. The `csv` and `text`
directories hold the same data in other formats and are not read.

On 2026-10-29 the sixteen files held 47,967,862 rows in 220 MB compressed.
All of them are known:

| Table | Rows | In Mine |
| --- | ---: | --- |
| `pdb_chain_cath_uniprot` | 69,661 | yes |
| `pdb_chain_ensembl` | 3,793,178 | |
| `pdb_chain_enzyme` | 514,745 | yes |
| `pdb_chain_go` | 16,451,807 | yes |
| `pdb_chain_hmmer` | 1,384,522 | |
| `pdb_chain_interpro` | 4,152,709 | yes |
| `pdb_chain_pfam` | 988,965 | yes |
| `pdb_chain_scop2_uniprot` | 36,915 | |
| `pdb_chain_scop2b_sf_uniprot` | 576,423 | |
| `pdb_chain_scop_uniprot` | 104,902 | yes |
| `pdb_chain_taxonomy` | 16,107,311 | yes |
| `pdb_chain_uniprot` | 966,143 | yes |
| `pdb_pfam_mapping` | 1,069,309 | |
| `pdb_pubmed` | 222,250 | yes |
| `uniprot_pdb` | 72,535 | yes |
| `uniprot_segments_observed` | 1,456,487 | |

## Tables

Each file becomes one table of the same name, as in PDBj's Mine `sifts`
schema (`data.pdbj.org/pdbjplus/mine2/rdb_docs/sifts.json`, 2021), which
covered the ten files marked above. Column names are the header names in
lower case, except that `PDB` is `pdbid`, as in Mine, and the semicolon list
of `uniprot_pdb.PDB` is `pdbids`, with Mine's `pdbids_arr` as a generated
`text[]` column that splits it.

- `CHAIN` is the author chain identifier (`auth_asym_id`), not
  `label_asym_id`.
- Counts, residue numbers on one sequence, taxonomy, PubMed, SCOP `sunid`,
  and SCOP2 domain identifiers are `bigint`; Mine kept several as text.
  `COVERAGE` is `double precision`.
- `PDB_BEG`, `PDB_END`, and the `uniprot_segments_observed` equivalents are
  author residue numbers with any insertion code appended (`1H`, `149A`), so
  they are `text`.
- An empty field, `None`, or a field of only spaces (the blank insertion
  codes of `pdb_pfam_mapping`) is NULL.
- `pdb_chain_hmmer.sp_primary` holds Pfam accessions despite its header
  name; the header name is kept.
- Every table with `pdbid` has an index on it; `uniprot_pdb` has one on
  `sp_primary`, as in Mine. There are no primary keys.

`zmine_sifts_source` records, per table, the file it came from, the file's
comment line, its row count, and the import time.

## Joining to entry tables

The flat files name chains by `auth_asym_id` (`CHAIN`), while entry tables
and the plus categories use `label_asym_id`. In 4v6x, SIFTS chain `AA` is
label chain `P`. `zmine_chain_summary` relates the two: it has one row per
label chain with the `auth_asym_id` of the chain's first representative
atom row ([STRUCTURE_SUMMARY_CONTRACT.md](STRUCTURE_SUMMARY_CONTRACT.md#4-chains-zmine_chain_summary)),
and it is loaded whatever the category selection. Ligand, branched, and
water chains carry the auth chain of the polymer they sit beside, so the
join keeps polymer chains through `zmine_entity_summary`, which is loaded
the same way. With the entry tables in `public` and SIFTS in `sifts`:

```sql
select u.pdbid, c.label_asym_id, u.chain, u.sp_primary,
       u.res_beg, u.res_end, u.sp_beg, u.sp_end
from sifts.pdb_chain_uniprot u
join public.zmine_chain_summary c
  on c.pdbid = u.pdbid and c.auth_asym_id = u.chain
join public.zmine_entity_summary e
  on e.pdbid = c.pdbid and e.entity_id = c.entity_id
where e.type = 'polymer';
```

The other chain tables join the same way. Two limits:

- A label chain without atoms has a NULL `auth_asym_id` and drops out of the
  join. None of the chains in the sample below had one.
- `RES_BEG` and `RES_END` count along the entity sequence, so they are
  `label_seq_id` values. `PDB_BEG` and `PDB_END` are author residue numbers,
  and the summary has no residue-level map; relating them to `label_seq_id`
  still needs `pdbx_poly_seq_scheme`, loaded with `+pdbx_poly_seq_scheme`.

On 502 entries (every 500th of the NextGen plus inventory, and 4v6x) on
2026-11-08, each of the 1,838 `pdb_chain_uniprot` chains of the 473 entries
SIFTS covers matched exactly one polymer label chain, the same one that
`pdbx_poly_seq_scheme.pdb_strand_id` gives, and the join returned 1,883 rows
either way. Each chain of `pdb_chain_pfam`, `pdb_chain_interpro`,
`pdb_chain_go`, `pdb_chain_enzyme`, and `pdb_chain_taxonomy` in those
entries also matched exactly one. Without the polymer filter 3,554 extra
non-polymer chains matched. SIFTS covers polymer chains only, and no two
polymer label chains of an entry shared an author chain, which is why the
join does not multiply rows.

An earlier check of 501 entries, through `pdbx_poly_seq_scheme`, compared
the joined UniProt ranges with the canonical rows of
`pdbx_sifts_unp_segments` from the plus files: 1,828 rows each way, none
different.

## Import

`zmine import-sifts DIR [--schema NAME]`, in one transaction:

1. drops every table a known file can fill, and `zmine_sifts_source`;
2. for each known file found: creates its table, copies its rows in binary
   COPY as they are read, creates its indexes, and records the file;
3. commits.

So the schema holds exactly the files of the last import; a table whose file
was absent is gone. A header that is not the expected columns in order, a
row with the wrong number of fields, or a value that does not fit its column
fails the whole import with the file and line, and the previous import
remains. The tables live in whatever schema `--schema` names; a schema of
their own (`--schema sifts`) keeps them apart from entry and chem schemas,
and queries join across schemas by name.

A full import of the 2026-10-29 files took 39 seconds at 5 MB peak memory
and produced 3.9 GB of tables and indexes (ReleaseFast, local PostgreSQL 18,
one sample).

## Not covered

- Residue-level mappings. The per-entry XML (`sifts/xml`) maps every residue
  to UniProt and to the domain resources; loading it would add a table of
  roughly a hundred million rows. Revisit if chain-level ranges prove
  insufficient.
- A view joining SIFTS to entry tables. It would tie the SIFTS schema to an
  entry schema; the query in
  [Joining to entry tables](#joining-to-entry-tables) does it on demand.
