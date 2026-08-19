# Benchmark contract

Status: **measurement specification; no results recorded**.

This document defines how zmine performance will be measured after the relevant
correctness contract passes. It does not set a performance target, claim a
speedup, or freeze a public CLI.

The repository currently provides three narrow executable layers:

```sh
pixi run test-memory
zig build bench-ingest -Doptimize=ReleaseFast -- --format csv --generated 100000
zig build bench-ingest -Doptimize=ReleaseFast -- --format json --fixture tests/fixtures/pdb/1crn.cif.gz
pixi run bench-ingest-suite -- --fixture tests/fixtures/pdb/1crn.cif.gz
```

`test-memory` enforces the normative allocator bound from section 8 at 1,000
through 1,000,000 generated rows. `bench-ingest` emits one raw sample containing
input sizes, atom rows, elapsed nanoseconds, and rows per second. It deliberately
does not itself claim repeatability or a comparison result.
`scripts/bench-ingest.sh` adds fresh-process warmup/repetitions, explicit cache
labels, platform-normalized peak RSS, raw samples, summary statistics, corpus
verification, and run metadata. An equivalent narrow Python baseline and a
review of workload equivalence are still required before comparative results
are publishable. The current driver also does not yet perform full selected-
record golden comparison or the required fixed-five aggregate measurement, so
its results remain engineering evidence rather than publishable contract
results.

The `--generated` mode measures the complete lazy generated-source-to-result
path, including row rendering. It is a deterministic stress workload, not the
parser-only mode from section 3.1 and not the pre-generated RSS series from
section 8.

## 1. Preconditions

A result is publishable only when the same revision passes the applicable M0
golden-record, atom-summary, null-state, and malformed-input tests. The
benchmark harness must verify output against the checked-in golden artifacts;
a faster run that changes results is invalid.

Debug builds are useful for correctness and diagnostics but are excluded from
reported performance comparisons. Build every measured Zig executable with:

```sh
pixi run zig build -Doptimize=ReleaseFast
```

Building, dependency resolution, fixture generation, and environment setup are
never inside the timed interval.

## 2. Canonical corpus

The real-entry corpus is the immutable set under `tests/fixtures/pdb`:

- `1crn.cif.gz`: small baseline;
- `1ubq.cif.gz`: polymer plus water;
- `4hhb.cif.gz`: larger loop and multiple entities/asym units;
- `5pti.cif.gz`: alternate conformations; and
- `1d3z.cif.gz`: ten-model ensemble.

Every run records and verifies `tests/fixtures/pdb/SHA256SUMS`. A corpus result
must include both per-entry measurements and the fixed five-entry aggregate;
it must not silently omit a slow or failing entry. Results from an expanded
mirror sample are reported separately and include a sorted manifest of paths,
compressed-byte checksums, and entry count.

Before timing, prepare an uncompressed copy of each fixture in an OS temporary
directory. Record both the exact compressed byte count and the exact number of
bytes emitted by gzip decompression. Temporary preparation is outside the timed
region. Do not substitute a newly downloaded or recompressed file.

## 3. Benchmark modes and metrics

### 3.1 Parser-only

Parser-only mode reads the prepared plain CIF byte stream, emits events to a
consumer that validates event/value counts, and performs no biological typed
transformation, gzip decompression, JSON serialization, or database I/O.

Record:

- timed wall-clock duration from first reader consumption through final parser
  completion;
- uncompressed bytes consumed;
- uncompressed parser throughput in MiB/s, where `MiB = 1,048,576 bytes`;
- syntactically complete `atom_site` rows and atom rows/s; and
- peak resident set size (RSS).

The consumer must not retain loop rows. Its validation work and buffering must
be identical across revisions being compared.

### 3.2 File-to-result end to end

The initial end-to-end mode starts immediately before opening a checked-in
`.cif.gz` file and ends after gzip decoding, parsing, selected transforms,
`atom_site` aggregation, deterministic result serialization, flush, and close.
Its output must match the golden JSON semantically. Record:

- wall-clock duration;
- entries/s and atom rows/s;
- compressed bytes/s and uncompressed bytes/s, reported separately;
- peak RSS; and
- stage timings when instrumentation is enabled.

Compressed and uncompressed throughput must never share an unlabeled
“MB/s” field. Byte rates use MiB/s; input sizes remain integer bytes.

When PostgreSQL import exists, add a separate database end-to-end mode whose
interval ends only after the transaction commits and required output queries
match golden results. Never compare a file-to-JSON timing with a
file-to-committed-database timing as if they were the same workload.

### 3.3 Repetition and statistics

The harness will expose stable build steps or Pixi tasks named `bench-parser`,
`bench-e2e`, and `bench-memory-scaling`; those tasks do not exist yet and must
not be cited as completed work. Their canonical shape will be:

```sh
pixi run zig build bench-parser -Doptimize=ReleaseFast -- --manifest <manifest>
pixi run zig build bench-e2e -Doptimize=ReleaseFast -- --manifest <manifest>
pixi run zig build bench-memory-scaling -Doptimize=ReleaseFast
```

Use a fresh process per measured sample. Perform at least one unreported warmup,
then ten measured samples by default. If runtime forces a different count,
record the count and reason. Preserve raw samples and report at least median,
minimum, maximum, and p90; do not publish only the fastest sample. Use a
monotonic clock and nanosecond raw durations, even if displayed values use a
coarser unit.

## 4. Peak RSS

Capture process peak RSS with `/usr/bin/time -l` on macOS and
`/usr/bin/time -v` on Linux, or with an equivalently documented platform API.
Normalize the platform-specific output to bytes: macOS reports maximum RSS in
bytes, while GNU time reports it in KiB. Record the raw tool output alongside
the normalized value.

Measure the benchmark child process, not the Pixi launcher or shell pipeline.
Do not include generation of plain fixtures or generated loops. Record whether
the executable uses a general-purpose, arena, fixed-buffer, or instrumented
allocator. RSS is an operating-system observation and must not replace the
allocator-bound assertion in section 8.

## 5. Warm and cold cache runs

Cache state is part of the result, never an implicit assumption.

- **Warm:** pre-read the exact fixture set once in the same order, then perform
  the excluded warmup and measured samples.
- **Cold:** use a documented OS-supported cache-drop procedure or the first run
  after a restart with no earlier fixture access. Record the exact procedure.
- **Uncontrolled:** use this label if cold state cannot be established. Do not
  relabel an ordinary first process invocation as cold.

The benchmark scripts must not require privileged cache dropping by default.
Compare warm with warm and cold with cold. On macOS in particular, report warm
results as the reproducible default unless a trustworthy cold-cache procedure
was explicitly performed.

## 6. Run metadata

Store the following beside every raw result set:

- UTC timestamp and local timezone;
- zmine Git commit, branch, and clean/dirty state, including a diff hash when
  dirty;
- Zig version, optimization mode, target triple, and CPU feature selection;
- Pixi version and SHA-256 of `pixi.lock`;
- OS version, kernel version, architecture, CPU model, logical/physical core
  counts, and installed memory;
- power source and power/performance mode when known;
- fixture manifest and checksums;
- command line, environment variables that affect behavior, concurrency, and
  repetition count;
- PostgreSQL client/server versions, connection transport, configuration, and
  database state for database runs; and
- Python version, dependency lock/checksum, package versions, and baseline Git
  commit for Python comparisons.

If PostgreSQL is involved, create it from the locked Pixi environment in an OS
temporary directory as specified by the integration-test contract. Record the
server version from that environment and exclude cluster initialization from
the timed interval.

## 7. Fair Python baseline comparison

`pdb-mine-builder` is a behavioral and performance baseline, not a required
compatibility target. A comparison is valid only when both sides:

1. consume byte-identical fixture inputs;
2. include or exclude gzip decompression at the same boundary;
3. produce the same contracted selected records and atom summaries;
4. use the same process-lifecycle, cache-state, repetition, and timing rules;
5. use one worker/thread unless concurrency is the explicitly measured factor;
6. write to the same kind of sink, or both write to an equivalent discard sink;
7. when testing PostgreSQL, use the same server instance/configuration, schema
   obligations, transaction boundary, durability settings, indexes, and final
   validation queries; and
8. exclude installation, compilation, environment solving, downloads, and
   database initialization from both timed intervals.

Record the exact Python repository commit and locked environment. If the legacy
pipeline cannot produce the narrow zmine result directly, write and disclose a
minimal baseline harness that performs only the equivalent work. Do not compare
against the full legacy import and attribute all extra work to language speed.
Report absolute results for both implementations before ratios, and describe
known non-equivalences next to the comparison.

## 8. Generated large-loop memory assertion

Memory boundedness is a correctness property, not a throughput claim. Generate
a deterministic plain CIF containing a fixed-width `atom_site` loop with the
same headers and maximum token lengths at row counts increasing by powers of
ten, including at least 1,000, 10,000, 100,000, and 1,000,000 rows. Generation
writes to an OS temporary file before measurement; the input must not be held
in process memory or memory-mapped by the parser.

Run each size in a fresh process with a consumer that retains no rows and checks
row count plus the expected summary. Apply two checks:

1. **Normative allocator bound:** run all sizes with the same fixed allocation
   budget derived from constant parser state, loop width, maximum token size,
   reader buffer, and documented consumer retention. The million-row case must
   complete under the same budget as the thousand-row case. The budget and its
   derivation are checked into the test when the parser implementation lands;
   it may not be increased as a function of row count.
2. **RSS sanity series:** capture peak RSS for every size and retain the raw
   series. Investigate monotonic growth proportional to row count, but do not
   use a platform-sensitive RSS noise threshold as the sole pass/fail test.

Repeat with selected `atom_site` aggregation enabled and with the category
rejected by projection. Distinct model and altloc cardinalities must remain
fixed across row counts so the test isolates row retention rather than growth
of legitimate summary sets. A separate cardinality-scaling test may measure
those sets explicitly.

## 9. Reporting discipline

Results must state the mode, cache state, corpus, commit, build mode, and units
in the heading or adjacent metadata. Keep raw machine-readable samples. Failed
or semantically mismatched samples remain visible and are excluded with a
reason rather than deleted.

No performance result or “faster than” claim belongs in this contract. Targets
and regression thresholds may be proposed only after the first reproducible,
correct baseline exists.
