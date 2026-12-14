# Loading entries

`zmine load` reads PDBx/mmCIF files, plain or gzip, and loads each data block with binary COPY. [`zmine sync`](sync.md) uses the same loader over a mirror folder; use `load` for a file or a list of files you choose.

```bash
zmine load 1crn.cif.gz --schema pdb                     # one file
zmine load --manifest entries.txt --schema pdb --jobs 8  # many files
zmine inspect 1crn.cif.gz                               # parse only; prints the summaries as JSON
```

## What is stored

| Kind | Tables | Key |
| --- | --- | --- |
| Categories | one per mmCIF category in the [selection](categories.md) | `pdbid` |
| Summaries | `zmine_atom_site_summary`, `zmine_chain_summary`, `zmine_entity_summary`, `zmine_assembly_summary`, `zmine_assembly_entity`, `zmine_atom_site_element` | `pdbid` |
| Provenance | `zmine_import_run`, `zmine_import_run_file`, `zmine_block`, `zmine_block_source`, `zmine_import_warning` | |

- `pdbid` is the four-character ID in lower case: blocks `1ABC` and `pdb_00001abc` are both `1abc`. `zmine_pdbid('pdb_00001abc')` gives the key.
- `atom_site` is read for the summaries and never stored as rows.
- A value that does not fit its column, or a data name the dictionary does not know, is a warning in `zmine_import_warning`, not a failure.
- A row that repeats an earlier row of its loop exactly is dropped with a `duplicate_rows` warning.

## Options

| Option | Meaning |
| --- | --- |
| `--schema NAME` | PostgreSQL schema; created if missing. Default: the connection's current schema |
| `--categories FILE` | the [category selection](categories.md#choosing-categories); fixed when the schema is created |
| `--profile NAME` | `core-summary-v6` (entries, default) or `chem-v1` ([chemistry](chem.md)) |
| `--manifest FILE` | one input path per line; `#` comments; at most 100,000 inputs |
| `--jobs N` | files parsed at once, 1 to 32 (default 4) |
| `--progress` | a progress line after each input (manifest only) |
| `--on-conflict POLICY` | what to do with an entry already loaded, below |
| `--validation DIR` | add each entry's [validation report](validation.md) |
| `--plus DIR` | add each entry's PDBj plus file ([SIFTS categories](sifts.md#plus-files)) |

| `--on-conflict` | An entry already in the schema |
| --- | --- |
| `error` (default) | fails that input |
| `replace` | is deleted and loaded again, in one transaction |
| `sync` | chem schemas only: unchanged blocks are kept, changed ones written, vanished ones deleted |

## Manifests

- Relative paths are read from the manifest's folder.
- Each input commits whole or not at all; a failed input does not stop the batch.
- Output is JSON Lines: one row per block and input, then a `batch_summary`.
- Ctrl-C stops after the current input; what was committed stays.
- The full archive needs several manifests (100,000 inputs each at most).

A full mirror of 250,059 entries with validation reports loaded in 947 s with `--jobs 10` (27 GB, one Apple-silicon Mac, December 2026).

## Querying

```sql
-- X-ray entries at 2 Å or better, with their space group
select r.pdbid, r.ls_d_res_high, y.space_group_name_h_m
from refine r
join symmetry y using (pdbid)
where r.ls_d_res_high <= 2.0;
```

Every table joins on `pdbid`. Exit codes and the JSON output are in [Command line](cli.md).
