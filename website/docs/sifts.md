# SIFTS

SIFTS maps PDB chains and residues to UniProt, Pfam, InterPro, CATH, SCOP, GO, EC, Ensembl, taxonomy and PubMed. zmine loads it two ways:

| Way | Gives | For |
| --- | --- | --- |
| PDBj plus files, `zmine load --plus DIR` | the mmCIF categories `pdbx_sifts_unp_segments`, `pdbx_sifts_xref_db_segments`, `pdbx_sifts_xref_db`, in each entry | residue-level mappings, as in the NextGen archive |
| PDBe flat files, `zmine import-sifts DIR` | chain-level tables such as `pdb_chain_uniprot` and `pdb_chain_pfam` | a plain mirror plus the weekly SIFTS release |

## Plus files

PDBj's `pdbjplus/data/pdb_nextgen/mmjson-plus/XXXX-plus.json.gz` hold the three SIFTS categories of each entry (1.4 GB in all). Select them, then load or sync with `--plus`:

```text
+pdbx_sifts_unp_segments
+pdbx_sifts_xref_db_segments
+pdbx_sifts_xref_db
```

```bash
zmine sync /data/pdb/mmCIF --schema pdb --categories sifts.txt --plus /data/pdbjplus/mmjson-plus
```

- An entry without a plus file loads as it is.
- The plus file is loaded in the entry's transaction, so `replace` and `sync` treat it as part of the entry.
- On 200 entries the rows were identical to those of the NextGen files.
- `pdbx_sifts_xref_db` has one row per residue and annotation: it roughly doubles the load time. The two segment tables cost little.

Entries from the wwPDB NextGen archive (`_xyz-enrich.cif.gz`) or PDBe's updated mmCIF already carry these categories; select them and load those files instead.

## Flat files

```bash
zmine import-sifts /data/sifts/flatfiles/tsv --schema sifts
```

`DIR` is a copy of `ftp.ebi.ac.uk/pub/databases/msd/sifts/flatfiles/tsv`. The import replaces all SIFTS tables of the schema in one transaction: about 40 s and 3.9 GB for 48 million rows (October 2026).

| Table | Rows (2026-10) |
| --- | ---: |
| `pdb_chain_uniprot` | 966,143 |
| `pdb_chain_pfam` | 988,965 |
| `pdb_chain_interpro` | 4,152,709 |
| `pdb_chain_go` | 16,451,807 |
| `pdb_chain_enzyme` | 514,745 |
| `pdb_chain_taxonomy` | 16,107,311 |
| `pdb_chain_cath_uniprot`, `pdb_chain_scop_uniprot`, `pdb_chain_scop2_uniprot`, `pdb_chain_scop2b_sf_uniprot` | |
| `pdb_chain_ensembl`, `pdb_chain_hmmer`, `pdb_pfam_mapping`, `pdb_pubmed`, `uniprot_pdb`, `uniprot_segments_observed` | |

- Column names are the file's headers in lower case; `PDB` is `pdbid`.
- `chain` is the **author** chain ID (`auth_asym_id`); entry tables use `label_asym_id`.
- `zmine_sifts_source` records each table's file and release line.

## Joining to entries

`zmine_chain_summary` relates the two chain IDs. Keep polymer chains only:

```sql
select u.pdbid, c.label_asym_id, u.chain, u.sp_primary, u.res_beg, u.res_end
from sifts.pdb_chain_uniprot u
join pdb.zmine_chain_summary c on c.pdbid = u.pdbid and c.auth_asym_id = u.chain
join pdb.zmine_entity_summary e on e.pdbid = c.pdbid and e.entity_id = c.entity_id
where e.type = 'polymer';
```

On 502 entries every SIFTS chain matched exactly one polymer chain this way. `res_beg` and `res_end` are `label_seq_id` values; `pdb_beg` and `pdb_end` are author numbers, which need `pdbx_poly_seq_scheme` to relate.
