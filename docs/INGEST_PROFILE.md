# Single-file ingest profile

Status: **observation; nothing was optimized**.

This records where one ingest worker spends its time, so that a later
optimization starts from a measurement. It is engineering evidence, not a
result under `BENCHMARK_CONTRACT.md`. It measured the `core-summary-v5`
summaries; `core-summary-v6` (`STRUCTURE_SUMMARY_CONTRACT.md`) replaced them
and has not been profiled, so the summarize share below is out of date. The
other stages are settled enough for the numbers to stay useful.

## Setup

- Revision `8fa2522`, Zig 0.16.0, `zig build -Doptimize=ReleaseFast`.
- Apple M2 Max, 96 GiB, macOS 26.6.2. Inputs were read from the local
  mirror and were in the page cache after the first run.
- Twenty large entries, 103.7 MB compressed and 479,332,695 bytes of CIF:
  `1aon 2gtt 4u24 4v6x 4v7z 5jvg 5lzs 6p5j 6sgc 6v10 7a01 7bsi 7d49 7k00
  8fc1 8ifb 8pv4 8rbs 9n5l 9o17`. They are `4v6x`, `7k00`, and `1aon` plus
  every 60th entry, in path order, of the mirror files over 4 MiB and
  under 8 MB compressed.
- `--jobs 1`, so one worker thread parses while the main thread consumes.
  `load` used the default category set and a fresh database per run
  (`scripts/with-test-postgres.sh`).
- CPU samples were taken with macOS `sample` at 1 ms over one whole run and
  attributed with `tools/profile/attribute_stages.py`.

## Wall time

| Command | Runs (s) | CIF throughput |
| --- | --- | --- |
| `inspect --manifest` | 5.18, 5.19, 5.20 | 92 MB/s |
| `load --manifest`, default set | 5.85, 5.92, 5.96 | 81 MB/s |

The 2026-10-08 note of about 120 MB/s was measured before category
collection and the current summaries existed, on three entries only; the
same three entries now take 0.57 s with `inspect`, about 93 MB/s.

## Where the worker spends its time

Share of the samples of the worker thread, which was never idle while it
ran:

| Stage | `inspect` | `load` |
| --- | ---: | ---: |
| tokenize/parse | 59.2% | 57.4% |
| gzip decompression | 21.4% | 20.5% |
| summarize | 17.6% | 17.7% |
| category projection | 0.3% | 2.9% |
| other | 1.4% | 1.5% |
| samples | 4,544 | 5,079 |

- **tokenize/parse** is one stage here. ReleaseFast inlines
  `Tokenizer.next` into `Parser.takeToken`, so the two cannot be told apart
  in the samples. Of the 2,917 `load` samples, 1,007 are in
  `Tokenizer.takeByte` itself, and 376 in appending token bytes to an
  `ArrayList`.
- **summarize** is the `atom_site` accumulator, mostly float parsing
  (`parseFloat`, `parsePdbxFloat`), plus the non-atom metadata scratch rows
  and their hash maps.
- **category projection** is typing the values of the selected categories
  into COPY tuples. With the default set, which excludes the per-atom and
  per-residue listings, it is small on these atom-heavy entries.

In `load` the main thread spent 1,118 samples, about a fifth of the run, in
the PostgreSQL client, mostly in `read` and `write` waiting for the server,
and the rest waiting for the worker. COPY therefore overlaps the next
input's parse and does not limit a single-job load. The 0.7 s that `load`
adds over `inspect` was not broken down; it includes schema creation and
the COPY and commit of the last input, which nothing overlaps.

## Reproducing

```sh
zig build -Doptimize=ReleaseFast
./zig-out/bin/zmine inspect --manifest set.txt --jobs 1 >/dev/null & pid=$!
sample $pid 60 1 -mayDie -file inspect.sample
python3 tools/profile/attribute_stages.py inspect.sample
```

`attribute_stages.py` maps the call-site lines of the inlined ingest loop to
stages; those lines are those of `src/ingest.zig` at `8fa2522` and must be
updated when that loop changes.
