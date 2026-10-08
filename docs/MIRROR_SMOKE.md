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

All 20 anchors passed the current CLI on 2026-08-19. The observed atom-row
counts were:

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

On 2026-10-08 the complete legacy inventory was loaded once into a fresh
database to learn how long a rebuild takes. This is a single engineering
observation, not a result under [`BENCHMARK_CONTRACT.md`](BENCHMARK_CONTRACT.md):
it has one sample, no per-file checksums, and no golden comparison.

Conditions:

- revision `6736805`, `zig build -Doptimize=ReleaseFast`, schema version 7,
  profile `core-summary-v3`;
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

| Measure | Value |
| --- | ---: |
| inputs loaded / failed | 250,059 / 0 |
| `atom_site` rows summarized | 2,931,141,531 |
| wall time (three loads summed) | 1,860.8 s (31.0 min) |
| user CPU time | 4,076 s |
| peak RSS per load | 25 to 31 MiB |
| database size | 1,997,764,287 bytes |

That is about 134 inputs, 1.6 million atom rows, and 44 MiB of compressed
input per second. Every entry in the inventory parsed and loaded without a
diagnostic.

Two things stand out and are not yet investigated further:

- User CPU time is only 2.2 times wall time with eight jobs. A 2,000-entry
  stratified sample measured the same day showed the same shape: `load` took
  33.2 s, 21.7 s, 17.1 s, and 15.3 s at 1, 4, 8, and 12 jobs, and `inspect`
  was about 3 s faster at each level. The batch layer parses one window of
  inputs and waits for the whole window before starting the next, so one
  large entry is expected to hold back its window; that explanation has not
  been confirmed by profiling.
- `zmine_import_run` is the largest table at 518 MB, about a quarter of the
  database. Each of its 250,059 rows carries the complete resolved profile
  document, which is the likely reason; column sizes were not measured.
  `zmine_struct_asym` (455 MB) and `zmine_struct_conn_edge` (296 MB) follow.
