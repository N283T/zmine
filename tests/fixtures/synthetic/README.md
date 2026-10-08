# Synthetic M0 CIF fixtures

These files were handwritten for zmine and do not come from the PDB mirror.
They keep syntax failures small enough that the exact error location is
unambiguous.

## Valid inputs

- `valid/scalars.cif` covers whitespace, comments, unquoted and quoted values,
  a quoted `#`, both CIF null markers, and semicolon-delimited text.
- `valid/loops_and_blocks.cif` covers loop rows, multiple data blocks, all three
  value states, and a loop whose headers span categories. The latter is legal
  at the parser layer even if a later catalog rejects it.
- `valid/atom_summary.cif` exercises row counting, distinct/repeated model
  numbers, alternate locations, and scanning an unselected column.
- `valid/atom_summary_unknown_model.cif` distinguishes an unknown model count
  from an inferred count of one.
- `valid/atom_summary_missing_model.cif` covers an absent model-number column.
- `valid/atom_numeric_summary.cif` covers finite occupancy/B-factor envelopes,
  PDBx standard uncertainty, range/negative counters, and complete-point bounds.
- `valid/atom_numeric_summary_nulls.cif` covers all-null numeric metrics.
- `valid/atom_identity_summary.cif` covers insertion-code presence,
  ATOM/HETATM/unknown and H/D/heavy/unknown row partitions, and distinct
  label/auth asym identifiers.
- `valid/metadata_annotations.cif` covers typed reported-connection buckets and
  label-asym edges, observation-declaration flags, and secondary-structure
  category inventories.
- `valid/metadata_composition_assembly.cif` covers entity/asym/polymer joins,
  declared polymer-sequence rows, non-polymer components, and assembly
  definition/generator/operator inventories.
- `valid/sheet_order_sense.cif` covers the `struct_sheet_order` sense buckets:
  both dictionary values, mixed letter case, an unhyphenated spelling that is
  not recognized, and both CIF null markers.

`expected/valid.json` contains semantic assertions rather than parser event
objects so it does not freeze the eventual Zig API. Every CIF value in those
assertions uses one of these explicit forms:

```json
{"state": "present", "value": "text"}
{"state": "not_applicable"}
{"state": "unknown"}
```

The same representation is used for a present integer `model_count`, with an
integer `value`. An absent optional selected item is represented as `unknown`
in M0 typed output; source-level absence can still be diagnosed separately.

## Invalid inputs

`invalid/` contains the required parse failures, a data block name repeated
with different letter case, typed summary failures, field-specific
malformed/non-finite occupancy, B-factor, and coordinate values, and explicit
rejection cases for unsupported reserved constructs.
`expected/invalid.json` fixes their codes, messages, source names, and
locations. Byte offsets are zero-based; lines and columns are one-based. A
location points at the first byte that makes the failure knowable, which is EOF
for truncated constructs.

## Validation

Gemmi 0.7.5 accepts every file under `valid/`. Gemmi is only an independent
syntax check and is not needed by normal tests. Verify artifact bytes with:

```sh
cd tests/fixtures/synthetic
shasum -a 256 -c SHA256SUMS
```
