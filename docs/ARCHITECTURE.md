# Architecture outline

This document captures boundaries rather than committing to exact Zig APIs.

## Data flow

```text
source discovery / explicit paths
              |
              v
      plain or gzip reader
              |
              v
       mmCIF tokenizer
              |
              v
     streaming parser events
              |
       +------+-------+
       |              |
       v              v
 category projection  summary accumulators
       |              |
       +------+-------+
              v
       typed transforms
              |
              v
      bounded record batches
              |
              v
     PostgreSQL import sink
```

## Proposed component boundaries

### `cif`

- byte-oriented tokenizer
- PDBx/mmCIF grammar and parser state
- source locations and diagnostics
- event-based loop processing
- no knowledge of PostgreSQL or biological semantics

### `catalog`

- known categories and items, their key items, and target column types
- generated from the PDBx/mmCIF dictionary into `src/catalog/generated.zig`;
  see [`CATALOG.md`](CATALOG.md)
- projection/profile resolution, once category loading uses the catalog

### `category`

- the selection of categories whose rows are kept
- conversion of each value to its catalog column type, with `.` and `?` as
  NULL
- rows collected per block in PostgreSQL binary COPY tuple layout, so that
  retained memory is counted in bytes and the sink sends rows unchanged
- no knowledge of a connection or of table DDL

### `transform`

- category-specific normalization
- entry-level joins that cannot be represented as direct category rows

### `summary`

- one-pass `atom_site` aggregation into chain, residue, and element state
- block-end joins with `struct_asym`, `entity`, `entity_poly_seq`, the
  unobserved declarations, and the assembly generators
- explicit scientific definitions
- independent tests for every derived field

### `import`

- target schema creation/migration boundary
- batch serialization
- PostgreSQL COPY or selected transport
- transaction and partial-failure policy

### `pipeline`

- source-to-sink orchestration
- bounded concurrency and backpressure
- progress, cancellation, retry, and diagnostics
- no hidden global state

The batch implementation is an ordered, bounded pipeline. Up to `jobs` worker
threads parse manifest entries, results are consumed in source ordinal order
by one thread, and PostgreSQL writes are serialized through one connection.
Workers may run ahead of the consumer, but at most `16 * jobs` results exist
at once, complete or in flight, and no further entry is started while the
completed, unconsumed results hold 256 MiB or more of category rows. Those
two bounds are the backpressure boundary. The byte bound is soft: a result
is counted once it is parsed, so up to `jobs` parses in flight come on top
of it. Any replacement must preserve the same boundedness and deterministic
output.

The lookahead exists because entry sizes are heavy-tailed. An earlier version
parsed fixed windows of `jobs` entries and waited for each whole window, so
every window cost as much as its largest entry and eight jobs used about two
cores' worth of CPU on the PDB archive.
The current POSIX signal bridge publishes only an atomic cancellation request;
orchestration observes it between input results. It never performs allocation,
I/O, parser teardown, or transaction control from the signal handler.

### `cli`

- stable script-friendly commands
- human and machine-readable output modes
- exit-code contract
- configuration discovery

## Streaming constraints

- The parser must not construct a generic in-memory representation of an entire
  PDB entry by default.
- Loop rows should borrow from bounded buffers when possible.
- Consumers must either process values during the callback/event or explicitly
  copy retained data.
- Category filtering should occur before typed allocation and transformation.
- `atom_site` summaries should be computed online.
- Non-atom category rows the summaries read should be reduced online;
  retained state should scale with distinct chain, residue, entity, and
  assembly keys rather than atom-row count.
- PostgreSQL backpressure must limit queued batches and memory growth.

## Schema strategy

Tables follow mmCIF category names and columns follow item names. Rows of
selected categories are collected and typed from the catalog and loaded into
one table per category, created from the catalog for the selection the schema
was made with. No category is wired by hand; zmine's own tables hold block
identity, provenance, and the derived summaries.

Catalog code is generated from the dictionary and kept apart from handwritten
code. Generation must remain deterministic and reproducible.

## Extension boundary

Future ZBioKit enrichment should enter through versioned records with:

- tool name and version
- input structure identity and checksum
- analysis parameters
- scientific definition/version
- typed results
- provenance and warnings

This enables tools to remain independently runnable and replaceable.
