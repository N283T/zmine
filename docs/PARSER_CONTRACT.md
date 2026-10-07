# Internal streaming parser contract

Status: **provisional internal contract**. It exists to make M1 testable and
may change before any parser API is declared public.

## 1. Layering

The CIF package has two streaming layers:

1. a tokenizer that turns bytes into borrowed tokens with locations; and
2. a structural parser that validates data blocks, scalar items, and loops and
   emits consumer events.

Neither layer knows PostgreSQL types or biological semantics. Typed conversion,
PDBx dictionary checks, and `atom_site` aggregation are consumers.

## 2. Locations and diagnostics

Every token has a start location containing:

- zero-based byte offset;
- one-based line; and
- one-based byte column.

Inputs are byte-oriented. UTF-8 validation and Unicode display columns are not
part of M1. Newline handling recognizes LF and CRLF and reports the first byte
of the next logical line as column one.

A diagnostic contains a stable code, source name, location, and deterministic
short message. The location anchors the first byte that makes the error
knowable. For an EOF-detected error this is the EOF location, unless the golden
contract explicitly anchors the construct start.

The M0 diagnostic codes are:

- `scalar_missing_value`
- `loop_missing_header`
- `incomplete_loop_row`
- `unterminated_quoted_value`
- `unterminated_multiline_value`
- `invalid_multiline_delimiter`
- `empty_data_block_name`
- `duplicate_data_block_name`
- `unsupported_save_frame`
- `unsupported_global_block`
- `unsupported_stop`

`invalid_integer` and `invalid_altloc_id` are transform/summary diagnostics,
not tokenizer errors.

## 3. Tokenizer surface

The tokenizer distinguishes:

- a `data_` block opener and its block name;
- `loop_`;
- an item name beginning with `_`;
- a present value;
- the not-applicable value `.`;
- the unknown value `?`;
- unsupported reserved words (`save_`, `global_`, and `stop_`); and
- end of input.

The exact Zig enum and method names are implementation details. Keywords are
recognized case-insensitively. A longer unquoted value merely beginning with a
reserved prefix is not automatically a keyword.

Present values may be unquoted, single quoted, double quoted, or
semicolon-delimited multiline text. Comments begin with `#` only where an
unquoted token could begin. The tokenizer removes CIF delimiters but does not
perform PDBx type conversion.

An immediate newline after an opening multiline semicolon is part of the value.
A closing semicolon may be followed by horizontal whitespace before the line
ending. A non-delimiter content line must not begin with a semicolon.

The three CIF value states are never collapsed:

```text
present(text) | not_applicable | unknown
```

## 4. Borrowing and memory

Token text is borrowed from tokenizer-managed storage and remains valid only
until the next tokenizer operation. A consumer that retains it must copy it.

Tokenizer memory may grow with the largest current token, but not with total
input length. Parser memory may grow with loop width, retained loop-header text,
and explicit consumer state, but not with loop row count.

The parser must not read the entire file into memory as its normal interface.
Slice-backed readers are permitted in unit tests because they exercise the same
reader contract.

## 5. Structural event sequence

The conceptual event sequence is:

```text
block_start(name)
  scalar_item(name, value)*
  loop_start(headers, projection)
    loop_row(values)*
  loop_end
block_end
document_end
```

Exact callback signatures are illustrative. The first implementation may emit
row values individually followed by `row_end` if that better preserves
borrowing; the observable ordering and row boundaries must be equivalent.

Rules:

- A scalar item is an item name followed by exactly one value.
- `loop_` must be followed by one or more item-name headers.
- Loop values are grouped by header count.
- Encountering a structural token at a row boundary ends the loop and reuses
  that token as the next parser input.
- EOF at a row boundary ends the loop normally.
- EOF or a structural token within a partial row is
  `incomplete_loop_row`.
- Multiple `data_` blocks are emitted sequentially.
- Data block names are unique within one input, compared ASCII
  case-insensitively as CIF block codes are. Reopening a name is
  `duplicate_data_block_name`, anchored at the repeated `data_` token. The
  name is reported to consumers with its source letter case.
- M1 does not require one category per loop. Mixed-category headers are valid
  syntax and are passed to consumers unchanged.

Events belonging to a block cannot occur before `block_start`. The ingestion
pipeline may later impose a one-entry-per-file rule, but the CIF parser does
not.

To enforce uniqueness the parser retains one lowercased copy of each data
block name for the lifetime of the input. This is the only parser state that
grows with the number of blocks; it does not grow with rows or values.

## 6. Projection

After receiving the complete loop header, a consumer may select the columns it
needs. The parser still tokenizes all values to preserve syntax and row
boundaries, but it need not copy, allocate typed storage for, or emit rejected
columns.

Projection is column-based rather than assuming the whole loop belongs to one
category. A higher catalog layer may implement category projection by selecting
all required columns of that category.

Header names remain available until `loop_end`. Selected row values remain
borrowed and follow the normal callback lifetime. Projection cannot change
within a loop.

## 7. Unsupported constructs

M1 reports the following explicitly rather than skipping them:

- `save_...` and a bare `save_`: `unsupported_save_frame`
- `global_`: `unsupported_global_block`
- `stop_`: `unsupported_stop`

This is a deliberate scope boundary for the initial PDB entry corpus, not a
claim that these constructs are invalid CIF.

## 8. Consumer control and failures

Consumer callbacks may:

- continue;
- stop successfully after the current callback; or
- return an error.

Successful early stop is not a parse error and performs no additional reads.
A consumer error is returned without being rewritten as CIF syntax failure.
Parser and consumer errors must remain distinguishable to the pipeline.

M1 is single-threaded within one input stream. Cancellation is cooperative at
token/event boundaries. Batch-level concurrency belongs to the pipeline layer.

## 9. Test obligations

Before M1 exits, tests must establish:

- all valid synthetic fixtures match their semantic golden output;
- all invalid synthetic fixtures match code and location;
- all five real compressed fixtures parse deterministically;
- selected values retain `.` versus `?` state;
- mixed-category loop headers do not fail syntax parsing;
- projection skips unselected allocation while preserving row counts;
- early consumer stop performs no later callbacks; and
- generated `atom_site` row counts can increase without proportional parser
  memory growth.

The checked-in fixture and golden files are authoritative for M1. Gemmi is an
offline oracle, not a runtime or normal-test dependency.
