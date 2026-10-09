# Local PDB mirror smoke workflow

Status: **optional developer workflow; not part of the committed fixture corpus**.

The repository's five committed real fixtures remain the reproducible golden
corpus. This workflow adds a broader read-only smoke check when the local PDB
mirror is available. It never copies mirror entries into the repository and
does not make `/Users/nagaet/pdb` a build or test dependency.

## Observed mirror layout

The mirror inspected on 2026-08-19 stores legacy four-character PDB entries at:

```text
/Users/nagaet/pdb/data/structures/divided/mmCIF/<id[1:3]>/<id>.cif.gz
```

A traversal restricted to that exact directory and file depth found 1,109
shard directories, 250,059 `.cif.gz` files, and no other files at the entry
depth. AlphaFold DB, next-generation PDB, validation-report, and reference-data
trees are deliberately outside this smoke workflow.

## Fixed selection

`tests/mirror-smoke/entries.txt` contains 20 stable anchor IDs rather than a
random or mirror-size-dependent sample. The selection spans old and recent
depositions, proteins and nucleic acids, one NMR ensemble, liganded structures,
alternate conformations, multi-entity complexes, and large electron-microscopy
entries. In particular it includes the five golden entries plus large ribosome
and viral-assembly examples that are unsuitable to commit as fixtures.

Selection is deterministic for the same mirror bytes. The selector emits an
LC_ALL=C-sorted TSV containing the lowercase entry ID, compressed-file SHA-256,
compressed byte count, and path relative to the mmCIF root:

| Anchors | Selection purpose |
| --- | --- |
| `1crn`, `1d3z`, `1ubq`, `4hhb`, `5pti` | Reuse all committed golden-entry identities |
| `100d`, `1bna`, `1ehz` | DNA, chimeric nucleic acid, and tRNA records |
| `1aon`, `1gfl`, `2mnr`, `3nir` | Older complexes and varied X-ray sizes/resolutions |
| `2hyy`, `6lu7`, `7tll` | Liganded kinase and protease structures |
| `4v6x`, `5ire`, `6vxx`, `7k00` | Large ribosome and viral cryo-EM structures |
| `8d6p` | More recent, larger X-ray deposition |

```sh
scripts/select-mirror-smoke.sh /Users/nagaet/pdb > /tmp/zmine-mirror-smoke.tsv
```

The manifest intentionally contains no timestamp or absolute path. A changed
mirror revision is visible as a size or checksum change. Missing fixed entries
are errors rather than silently changing the sample.

## Run and failure classification

Build the current CLI, create a manifest, and validate every selected entry:

```sh
zig build
scripts/select-mirror-smoke.sh /Users/nagaet/pdb > /tmp/zmine-mirror-smoke.tsv
scripts/run-mirror-smoke.sh /Users/nagaet/pdb /tmp/zmine-mirror-smoke.tsv
```

With no manifest argument, the runner creates and verifies a temporary one.
`PDB_MIRROR_ROOT`, `ZMINE_BIN`, and `PYTHON` override the defaults. The runner:

1. verifies the compressed size and SHA-256 before parsing;
2. rejects a truncated, duplicated, substituted, or unsorted fixed selection;
3. runs `zmine inspect` in sorted manifest order;
4. validates JSON schema version, single-block identity, and atom row count;
5. classifies CLI exits as internal, usage, input, data, or database failures;
6. emits a deterministic TSV result and exits nonzero if any entry fails.

## Baseline observation

All 20 anchors passed the current CLI on 2026-08-19, and again on 2026-10-08
with the same counts. Between those dates the runner still required inspect
document version 1 and so rejected every entry once the document version
advanced; it now requires the current version. The observed atom-row counts
were:

| ID | Atom rows | ID | Atom rows |
| --- | ---: | --- | ---: |
| `100d` | 489 | `1aon` | 58,870 |
| `1bna` | 566 | `1crn` | 327 |
| `1d3z` | 12,310 | `1ehz` | 1,821 |
| `1gfl` | 3,950 | `1ubq` | 660 |
| `2hyy` | 8,702 | `2mnr` | 2,915 |
| `3nir` | 1,026 | `4hhb` | 4,779 |
| `4v6x` | 237,685 | `5ire` | 11,024 |
| `5pti` | 1,104 | `6lu7` | 2,500 |
| `6vxx` | 23,694 | `7k00` | 149,338 |
| `7tll` | 5,078 | `8d6p` | 12,693 |

The fixed selection contains 539,531 atom rows in total. This is smoke evidence
only. It does not replace golden-value comparison,
malformed-input tests, database integration tests, or a statistically valid
benchmark corpus.

## Deterministic broad batch check

An additional optional workflow selects midpoint entries from 100 equally
sized strata of the complete, bytewise-sorted legacy mirror inventory. Unlike
the fixed anchors, this selection intentionally follows the current mirror and
therefore is not a permanent correctness corpus:

```sh
zig build -Doptimize=ReleaseFast
scripts/select-mirror-batch-smoke.sh /Users/nagaet/pdb 100 > /tmp/zmine-batch.txt
scripts/run-mirror-batch-smoke.sh /Users/nagaet/pdb 100
# or: pixi run test-mirror-batch-smoke
```

The runner repeats the same manifest with `--jobs 1`, `4`, and `8`, checks
manifest-order output and the complete batch summary, and requires identical
semantic JSON after removing only the requested job count and temporary
manifest path. Each child run has a watchdog, and interrupt/exit cleanup is
limited to the runner's tracked process and private temporary directory.

On 2026-08-20, repeated selection produced identical manifests. The 100-entry
sample contained 100 blocks and 1,000,029 `atom_site` rows; jobs 1, 4, and 8
produced the same semantic digest. These observations are parser/concurrency
smoke evidence, not a performance comparison or a stable golden baseline.

## Full-mirror load observation

On 2026-10-08 the complete legacy inventory was loaded into a fresh database
twice, before and after the batch layer changed from fixed parse windows to
the ordered pipeline, to learn how long a rebuild takes. These are engineering
observations, not results under
[`BENCHMARK_CONTRACT.md`](BENCHMARK_CONTRACT.md): each has one sample, no
per-file checksums, and no golden comparison.

Conditions:

- revision `6736805` for the fixed-window run and the ordered-pipeline change
  on top of it for the second, `zig build -Doptimize=ReleaseFast`, schema
  version 7, profile `core-summary-v3`;
- Apple M2 Max (8 performance and 4 efficiency cores), 96 GiB memory,
  macOS 26.6.2, internal storage;
- PostgreSQL 18.4 from Pixi with its default configuration, in the ephemeral
  cluster from `scripts/with-test-postgres.sh`, over the Unix socket;
- `zmine load --manifest ... --jobs 8` with the default `error` policy; and
- 250,059 inputs totalling 86,582,984,849 compressed bytes, split in sorted
  order into manifests of 90,000, 90,000, and 70,059 paths because a manifest
  is limited to 100,000 inputs. The three loads ran back to back into one
  database. The file cache was not controlled.

Result:

| Measure | Fixed windows | Ordered pipeline |
| --- | ---: | ---: |
| inputs loaded / failed | 250,059 / 0 | 250,059 / 0 |
| `atom_site` rows summarized | 2,931,141,531 | 2,931,141,531 |
| reported connection edges | 2,031,402 | 2,031,402 |
| wall time (three loads summed) | 1,860.8 s (31.0 min) | 719.2 s (12.0 min) |
| user CPU time | 4,076 s | 4,291 s |
| peak RSS per load | 25 to 31 MiB | 26 to 31 MiB |
| database size | 1,997,764,287 bytes | 1,997,706,943 bytes |

With the ordered pipeline that is about 348 inputs, 4.1 million atom rows,
and 115 MiB of compressed input per second. Every entry in the inventory
parsed and loaded without a diagnostic in both runs.

The fixed-window run used only 2.2 cores' worth of CPU with eight jobs. A
2,000-entry stratified sample of the same inventory explains why and shows
the effect of the change (median of three runs, seconds):

| Jobs | `inspect` windows | `inspect` pipeline | `load` windows | `load` pipeline |
| ---: | ---: | ---: | ---: | ---: |
| 1 | 30.1 | 30.2 | 33.2 | 30.5 |
| 4 | 18.8 | 8.1 | 21.7 | 8.1 |
| 8 | 14.3 | 4.4 | 17.1 | 5.1 |
| 12 | 12.5 | 3.9 | 15.3 | 5.1 |

Fixed windows waited for each whole window, so a window cost as much as its
largest entry. Modelling that with time proportional to compressed size
predicted 18.3 s, 13.7 s, and 11.7 s for `inspect` at 4, 8, and 12 jobs, within
7% of the measurements. The pipeline's `inspect` output for the sample is
byte-identical to the fixed-window output at 1, 8, and 12 jobs apart from the
`jobs` field. `load` no longer improves past eight jobs on this machine, which
has eight performance cores and one serial database writer.

In both runs `zmine_import_run` was the largest table at 518 MB, about a
quarter of the database. On the sample, 1,677 of the 1,992 bytes in an average
run row were the resolved profile document, repeated in every row. Schema
version 8 stores each resolved profile once. A third load of the same
inventory under version 8, otherwise with the ordered-pipeline conditions,
took 727.3 s, loaded the same 250,059 inputs, and produced:

| Measure | Schema version 7 | Schema version 8 |
| --- | ---: | ---: |
| database size | 1,997,706,943 bytes | 1,569,961,663 bytes |
| `zmine_import_run` | 517,931,008 bytes | 84,484,096 bytes |
| `zmine_block` (gains an index) | 32,636,928 bytes | 38,273,024 bytes |
| `zmine_profile` | none | 49,152 bytes |

The largest tables are now `zmine_struct_asym` (455 MB),
`zmine_struct_conn_edge` (296 MB), and `zmine_entity` (182 MB), which hold
source records and reported edges rather than provenance.

## Full-mirror category survey

On 2026-10-09 `zmine survey` read the complete legacy inventory with every
category selected except `atom_site`, to learn what the archive holds per
category and whether its values fit the catalog's column types. It is one
run and an engineering observation.

Conditions: revision `260522e`, `zig build -Doptimize=ReleaseFast`,
dictionary 5.410, `--jobs 8`, the machine and inventory of the full-mirror
load above, split in sorted order into manifests of 100,000, 100,000, and
50,059 paths, with the three documents merged by summing counts and taking
maxima. Other builds and tests ran on the machine at the same time, so the
times are upper bounds.

| Measure | Result |
| --- | ---: |
| inputs surveyed / failed | 250,059 / 0 |
| categories that occur, of 604 in the catalog | 232 |
| items that occur, of 6,766 | 2,604 |
| category rows | 1,470,179,212 |
| bytes of those rows as binary COPY tuples | 158,033,592,933 (147.2 GiB) |
| mean category tables per entry | 69.7 |
| values rejected for their column type | 0 |
| data names the catalog does not define | 0 |
| wall time (three surveys summed) | 740.4 s (12.3 min) |
| user CPU time | 4,850 s |
| peak RSS per survey | 764 to 1,218 MiB |

Every present value fitted its column: 11.3 billion text values were valid
UTF-8 without NUL, and 2.04 billion integers, 3.17 billion floats, 1.40
million dates, and 130,460 booleans parsed under the rules in
[`CATALOG.md`](CATALOG.md#typed-values). In particular every date has a
four-digit year and two-digit month and day, and every boolean is `YES` or
`NO`. The release binary was checked separately to report each kind of
rejection on a synthetic input.

The ten largest categories hold 90% of the bytes:

| Category | Entries with it | Rows | GiB | Largest entry, MiB |
| --- | ---: | ---: | ---: | ---: |
| `atom_site_anisotrop` | 32.8% | 497,204,917 | 72.88 | 106.1 |
| `pdbx_poly_seq_scheme` | 100.0% | 313,920,755 | 26.78 | 68.5 |
| `chem_comp_bond` | 99.6% | 105,294,475 | 5.84 | 0.2 |
| `entity_poly_seq` | 100.0% | 157,841,743 | 5.74 | 4.6 |
| `chem_comp_atom` | 99.6% | 108,666,217 | 5.10 | 0.2 |
| `pdbx_nonpoly_scheme` | 88.0% | 63,563,268 | 4.20 | 1.6 |
| `pdbx_unobs_or_zero_occ_residues` | 80.7% | 42,601,802 | 3.89 | 18.7 |
| `struct_conn` | 66.1% | 17,336,328 | 3.59 | 4.9 |
| `pdbx_unobs_or_zero_occ_atoms` | 45.1% | 31,823,628 | 3.41 | 73.3 |
| `ndb_struct_na_base_pair_step` | 7.6% | 4,381,171 | 1.64 | 2.8 |

- `atom_site_anisotrop` has one row per atom of the entries that report
  anisotropic displacement, and is half of everything. Without it the
  archive is 972,974,295 rows and 74.3 GiB in 231 categories. Without the
  next eight as well it is 131,926,079 rows and 15.7 GiB in 223 categories.
- Apart from `atom_site_anisotrop`, the 231 categories all have a table in
  `pdb-mine-builder`, compared without regard to letter case. Its other 19
  tables are the ones PDBj derives and three `pdbx_sifts_*` categories that
  these archive files do not contain.
- 35 categories occur in at least 90% of the entries, 30 in 50 to 90%, 39 in
  10 to 50%, 52 in 1 to 10%, and 76 in fewer than 1%.

Category rows held for one entry, which bound what the pipeline retains per
parsed result: 632 KB on average, more than 1 MiB for 33,854 entries, more
than 16 MiB for 212, more than 64 MiB for 40, and 106.6 MiB at most (`4pth`,
almost all of it `atom_site_anisotrop`). With eight jobs up to 128 results
are retained.

## Category load calibration

On 2026-10-09 a 2,000-entry sample, every 125th path of the sorted inventory,
was loaded with different category selections to see what category tables
cost before running a full load. One sample per configuration, so these are
engineering observations too. Conditions as for the full-mirror load above,
except: schema versions 10 and 11, `--jobs 8`, the file cache warmed by an
`inspect` of the same sample, and each configuration in its own database of
one ephemeral cluster.

| Selection | Category rows | Wall time | Database size |
| --- | ---: | ---: | ---: |
| none | 0 | 5.4 s | 21 MiB |
| all but `atom_site_anisotrop`, foreign key to `zmine_block` (version 10) | 7,795,881 | 41.1 s | 756 MiB |
| the same without the foreign key (version 11) | 7,795,881 | 22.8 s | 754 MiB |
| the same without the foreign key and without the `pdbid` indexes | 7,795,881 | 15.8 s | 672 MiB |
| version 11, also without the eight largest categories | 1,070,025 | 10.1 s | 173 MiB |

The eight largest categories are `pdbx_poly_seq_scheme`, `chem_comp_bond`,
`entity_poly_seq`, `chem_comp_atom`, `pdbx_nonpoly_scheme`,
`pdbx_unobs_or_zero_occ_residues`, `struct_conn`, and
`pdbx_unobs_or_zero_occ_atoms`.

The foreign key from every category row to `zmine_block` cost as much as
everything else together, which is why version 11 does not have it. Parsing
used the same CPU time in every configuration, about 34 s summed over the
workers, so the differences are the serialized database writer. Peak RSS was
9 MiB with no category, 41 MiB without the eight largest, and about 120 MiB
with all but `atom_site_anisotrop`.

Scaled by 125 to the inventory, version 11 would take about 48 minutes and
92 GB with all but `atom_site_anisotrop`, and about 21 minutes and 21 GB
without the eight largest.

## Full-mirror load with the default category set

On 2026-10-09 the complete inventory was loaded once with the default set of
224 categories into a fresh database. One sample, an engineering observation.

Conditions: revision `3463518`, `zig build -Doptimize=ReleaseFast`, schema
version 13, profile `core-summary-v5` with the default categories,
`zmine load --manifest ... --jobs 8` with the default `error` policy, the
machine, PostgreSQL, and inventory of the full-mirror load above, split in
sorted order into manifests of 100,000, 100,000, and 50,059 paths loaded back
to back into one database. Nothing else was running; the file cache was not
controlled.

| Measure | Result |
| --- | ---: |
| inputs loaded / failed | 250,059 / 0 |
| category tables | 224 |
| category rows | 149,262,407 |
| import warnings | 0 |
| wall time (three loads summed) | 1,276.9 s (21.3 min) |
| user CPU time | 4,303 s |
| peak RSS per load | 153 to 291 MiB |
| database size | 20,817,254,079 bytes (19.4 GiB) |
| category tables with their indexes | 19,953,598,464 bytes |
| of which `pdbid` indexes | 2,185,134,080 bytes |
| `zmine_*` tables | 844,972,032 bytes |

The row count equals the survey's count for these 224 categories exactly.
That is about 196 inputs and 117,000 category rows per second, against 348
inputs per second for the schema without category tables, so the category
tables take the load from 12 to 21 minutes. The 2,000-entry calibration
predicted 21 minutes and 21 GB.

The largest tables are `struct_conn` (17.3 million rows, 2.6 GB),
`ndb_struct_na_base_pair_step` (1.4 GB), `struct_conf` (1.4 GB),
`struct_sheet_range` (1.2 GB), and `ndb_struct_na_base_pair` (1.1 GB).

## Full-mirror key survey

On 2026-10-09 `zmine survey` read the complete inventory twice more, at
revisions `dc97e96` and `25f7b89`, to check every category against the
dictionary's category key and to measure the keys. Conditions as for the
category survey above; each run took 12.2 minutes.

| Measure | Result |
| --- | ---: |
| inputs surveyed / failed | 250,059 / 0 |
| categories checked | 232 |
| rows checked | 1,470,179,212 |
| rows in a block that lacks a key item | 0 |
| rows with `.`, `?`, or a rejected value in a key item | 0 |
| rows whose key repeats within the entry | 0 |
| largest key, `pdbx_struct_assembly_gen` (`7y7a`) | 24,833 bytes |
| largest key of any other category, `pdbx_nmr_exptl_sample` | 148 bytes |
| categories whose largest key is at most 64 bytes | 224 |

Keys were compared as stored, integers by value and text by exact bytes, as
a PostgreSQL primary key compares them.

The archive therefore satisfies every category key, but
`pdbx_struct_assembly_gen` cannot have a primary key: its key includes
`asym_id_list`, and PostgreSQL's B-tree refuses index entries above about
2.7 KB. In the 2,000-entry sample, 4 entries failed to load for that reason
when every table was given a primary key.

### Primary key calibration

The 2,000-entry sample, loaded as in the category load calibration above,
with the `pdbid` index of schema version 13 against the primary keys of
version 14. One or two samples each.

| Selection | Index on `pdbid` | Primary key |
| --- | ---: | ---: |
| default set, wall time | 9.0 s, 9.6 s | 10.4 s, 10.3 s |
| default set, database size | 177 MiB | 223 MiB |
| default set, category indexes | 18 MiB | 63 MiB |
| all but `atom_site_anisotrop`, wall time | 21.2 s | 26.7 s |
| all but `atom_site_anisotrop`, database size | 748 MiB | 1,127 MiB |

With the default set the primary keys add about a tenth to the load time and
a quarter to the database size.

### Full-mirror load with primary keys

On 2026-10-09 the complete inventory was loaded once more with the default
set, at revision `b5b7dd9` and schema version 14, otherwise under the
conditions of the full-mirror load with the default category set above.

| Measure | `pdbid` index (version 13) | Primary keys (version 14) |
| --- | ---: | ---: |
| inputs loaded / failed | 250,059 / 0 | 250,059 / 0 |
| category rows | 149,262,407 | 149,262,407 |
| primary keys / tables indexed by `pdbid` only | 0 / 224 | 217 / 7 |
| wall time (three loads summed) | 1,276.9 s (21.3 min) | 1,361.8 s (22.7 min) |
| user CPU time | 4,303 s | 4,327 s |
| peak RSS per load | 153 to 291 MiB | 146 to 301 MiB |
| database size | 20,817,254,079 bytes | 26,647,443,135 bytes |
| category indexes | 2,185,134,080 bytes | 8,014,651,392 bytes |

No input broke a primary key, as the key survey predicted. The primary keys
cost 7% more time and 28% more space, all of it index.
