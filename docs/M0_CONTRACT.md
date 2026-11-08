# M0 correctness contract

Status: **working proposal**. This document defines the behavior needed to
start tests and implementation. It does not freeze a public Zig API or the
long-term PostgreSQL schema.

## 1. Purpose

M0 establishes a small, independently checkable contract for the first zmine
vertical slice:

```text
PDBx/mmCIF bytes
    -> streaming parser events
    -> selected typed records and atom_site summary
    -> deterministic golden output
```

PostgreSQL transport and performance optimization come after these results are
reproducible without a database.

The later database integration suite will use a Pixi-provided ephemeral local
PostgreSQL cluster as its canonical developer path. M0 tests themselves remain
database-free.

## 2. Initial input contract

The first parser implementation will accept one or more `data_` blocks from a
plain `.cif` byte stream. A compression-agnostic reader boundary will allow the
same parser to consume `.cif.gz` after a gzip reader is added.

The M0/M1 syntax contract includes:

- ASCII whitespace and comments
- data-block headers
- scalar data items
- `loop_` headers and rows
- unquoted values
- single- and double-quoted values
- semicolon-delimited multiline text fields
- the CIF not-applicable marker (`.`)
- the CIF unknown marker (`?`)

The parser must preserve three value states:

1. present text,
2. not applicable (`.`), and
3. unknown (`?`).

The parser must not collapse `.` and `?` into one null value. A later transform
or SQL mapping may do so deliberately, but that loss must not occur in the CIF
layer.

Initially unsupported CIF constructs must fail explicitly with a source
location rather than being silently ignored. Support for save frames, `global_`,
and explicit `stop_` is not required by the first PDB entry corpus.

## 3. Streaming and projection contract

- Parser memory use must be bounded by token size, loop width, the retained
  data block names, and consumer retention; it must not grow with the number
  of `atom_site` rows.
- Loop rows are delivered incrementally.
- A consumer retaining text beyond an event must copy it explicitly.
- Rejected categories and unselected columns are scanned for syntax but are not
  converted into typed values or stored as rows.
- The CIF parser does not require all loop columns to belong to one category.
  Category-specific restrictions belong to catalog/transform validation.

The first implementation may expose internal callbacks or events. Naming and
ownership details remain private until the implementation has been exercised
against the corpus.

The current internal behavior is detailed in
[`PARSER_CONTRACT.md`](PARSER_CONTRACT.md).

## 4. First selected records

The first transform surface is deliberately small:

| Source category | Initial items | Purpose |
| --- | --- | --- |
| `entry` | `id` | canonical source entry identifier |
| `struct` | `entry_id`, `title`, `pdbx_descriptor` | human-readable structure identity |
| `entity` | `id`, `type`, `pdbx_description` | polymer/non-polymer/water inventory |
| `struct_asym` | `id`, `entity_id`, `details` | asymmetric-unit instances |

Absent optional items remain absent/unknown in typed output. The transform must
not synthesize legacy Mine columns solely for schema compatibility.

These four records are no longer a transform surface of their own. The same
categories are loaded as category tables ([`CATALOG.md`](CATALOG.md)), where
an absent item, `.`, and `?` are all SQL NULL, and the golden records are
compared with those tables.

## 5. First `atom_site` summary

This section remains the definition of the original row/model/altloc fields.
The summaries that replaced the later bundles are defined in
[`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md), where a
missing model count is NULL rather than an `unknown` state.

The initial summary uses only `_atom_site.id`,
`_atom_site.pdbx_PDB_model_num`, and `_atom_site.label_alt_id`.

### `row_count`

The number of syntactically complete rows in the `atom_site` loop, including
rows containing missing or unknown selected values.

### `model_count`

The cardinality of distinct, valid integer values in
`_atom_site.pdbx_PDB_model_num`.

- Repeated model numbers count once.
- The item being absent, or every value being `.`/`?`, yields **unknown**, not
  an inferred value of one.
- A present non-integer value produces a typed-transform diagnostic; it is not
  silently discarded.

### `has_altloc`

True when at least one row has a present, non-empty
`_atom_site.label_alt_id`. The `.` and `?` markers do not identify alternate
locations.

### `altloc_id_count`

The cardinality of distinct present, non-empty alternate-location identifiers.
For example, identifiers `A, A, B` produce `2`.

### `altloc_row_count`

The number of rows with a present, non-empty alternate-location identifier.

Quoted empty text for `label_alt_id` is treated as invalid input for this
summary and reported rather than counted as an alternate location.

## 6. Diagnostics contract

Every fatal parse error must provide, at minimum:

- a stable diagnostic code,
- source name,
- byte offset,
- line and column when available, and
- a short deterministic message.

The first malformed-input tests cover:

- scalar item without a value,
- loop without headers,
- incomplete final loop row,
- unterminated quoted value,
- unterminated multiline value, and
- invalid semicolon-delimited multiline content,
- an empty `data_` block name,
- a repeated `data_` block name, and
- a typed integer conversion failure for model number.

Machine-readable CLI diagnostics and final exit-code assignments are deferred
until the CLI scaffold, but tests must not depend on allocator addresses or
non-deterministic wording.

## 7. Fixture corpus

### Real entries already available locally

| Entry | Initial role | Expected atom facts from the Gemmi oracle |
| --- | --- | --- |
| `1CRN` | small baseline, polymer only | 327 rows, one model, no altloc |
| `1UBQ` | polymer plus water | 660 rows, one model, no altloc |
| `4HHB` | multiple entities/asym units, larger loop | 4,779 rows, one model, no altloc |
| `5PTI` | alternate conformations | 1,104 rows; altloc `A` and `B`, 17 rows each |
| `1D3Z` | multi-model NMR ensemble | 12,310 rows; ten models of 1,231 rows each, no altloc |

These files are copied from `/Users/nagaet/pdb`, with their mirror-relative
paths and compressed-byte checksums recorded beside the fixtures. zmine does
not depend on the mirror or the Python repository at test runtime.

### Additional fixtures

- small handwritten CIF files for lexical and malformed-input cases; and
- one generated large `atom_site` loop for asserting bounded memory without
  committing an unnecessarily large structure file.

Gemmi and `pdb-mine-builder` may generate or cross-check golden values, but the
golden files become independent zmine test artifacts. Neither is a production
dependency.

## 8. Toolchain baseline

The working baseline is Zig `0.16.0`, matching the currently installed
toolchain and the minimum version declared by `zsasa`. This remains revisable
until the first source scaffold is committed.

## 9. M0 exit criteria

M0 is complete when:

1. selected real fixtures and their provenance/checksums are committed;
2. synthetic lexical and malformed fixtures are committed;
3. golden parser/transform/summary results are committed;
4. each summary field has executable edge-case tests;
5. the generated large-loop test has a documented memory assertion method;
6. oracle generation is reproducible but not required for normal Zig tests;
7. the parser event contract is written precisely enough to scaffold M1; and
8. benchmark commands and metrics are documented without claiming performance
   results prematurely.

## 10. Explicitly deferred decisions

M0 does not decide:

- the stable public parser API,
- the final PostgreSQL schema,
- whether both CIF null states require separate SQL storage,
- the configuration-file format,
- raw `atom_site` persistence,
- broader atom summaries,
- the PostgreSQL client/COPY transport, or
- public release targets beyond the local Zig baseline.
