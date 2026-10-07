# `atom_site` derived-summary contract

Status: **definition version 1 implemented by `core-summary-v3`; public names remain provisional**.

This contract defines useful facts derived online from `_atom_site` when raw atom
rows are not retained. It extends the original row/model/alternate-location
summary in [`M0_CONTRACT.md` §5](M0_CONTRACT.md#5-first-atom_site-summary).

## 1. Source meanings

The PDBx dictionary defines `_atom_site.occupancy` as the fraction of an atom
type present at a site, `_atom_site.B_iso_or_equiv` as the reported isotropic or
equivalent isotropic atomic displacement parameter in ångström squared, and `_atom_site.Cartn_x`,
`.Cartn_y`, and `.Cartn_z` as orthogonal Cartesian coordinates in ångströms.

zmine summarizes the reported values only. It does not infer occupancy, convert
anisotropic displacement parameters, wrap a unit cell, generate an assembly,
align coordinates, or choose a representative conformer.

The same category provides the optional PDB insertion code and `group_PDB`
compatibility tag, the atom-species `type_symbol`, and label/author asym
identifiers. `group_PDB` is not a polymer/non-polymer classification, and
label/auth identifiers are separate namespaces rather than strings expected to
match.

## 2. Common numeric semantics

- Every syntactically complete `_atom_site` row is eligible, across all models.
  Alternate-location rows remain independent observations; there is no
  deduplication or occupancy weighting.
- A present numeric token must match the PDBx float construct and produce a
  finite IEEE-754 binary64 value. Parenthesized standard uncertainty is
  accepted and discarded after extracting the central value; for example,
  `1.23(4)e2` contributes `123`.
- `NaN`, infinities, malformed values, and binary64 overflow are fatal typed
  diagnostics at the source item. A rejected row changes no summary field.
- Source `.` and `?`, and an absent source column, do not contribute a numeric
  value. When there are no contributors, the derived metric has `unknown`
  state, zero count, and null numeric results. This deliberately follows the
  existing model-count collapse; the parser still preserves source null states.
- Finite negative zero is canonicalized to positive zero.
- JSON uses finite JSON numbers. PostgreSQL uses `double precision`; counts use
  `bigint`.

## 3. Occupancy envelope v1

Fields are state, contributing-value count, minimum, maximum, and
out-of-range-row count. The last field counts values outside the closed interval
`[0, 1]`; the values still contribute to the extrema. It is named
“out of range”, not “invalid”, because the dictionary permits exceptions such
as dummy sites and this summary does not validate site-level occupancy sums.

## 4. `B_iso_or_equiv` envelope v1

Fields are state, contributing-value count, minimum, maximum, arithmetic mean,
and negative-row count. The mean is the unweighted mean of reported atom-site
rows, updated in input order with the binary64 recurrence
`mean += (value - mean) / count`. When the subtraction alone overflows for
opposite-sign finite extremes, the algebraically equivalent weighted form is
used. Negative finite values are retained in every statistic and counted; no
arbitrary high-B threshold is imposed.

## 5. Cartesian bounds v1

A row contributes one point only when all three Cartesian items are present and
finite. The result contains state, point count, and component-wise minimum and
maximum 3D points. Missing-row count is the complement of point count, so the
two counts partition all atom-site rows. A partial coordinate row contributes no axis, preventing a
bounding box assembled from different row populations. Point count therefore
never exceeds total atom-site row count.

The bounds are the union of all reported models and alternate conformers. They
are not a per-model physical extent or an assembly bounding box.

## 6. PDB insertion-code rows v1

`pdb_ins_code_row_count` counts rows with a present, non-empty
`_atom_site.pdbx_PDB_ins_code`; `has_pdb_ins_code` is exactly whether that count
is nonzero. The state is `present` when the count is nonzero, `none` when every
atom row explicitly uses `.`, and `unknown` when no code is present but at
least one row has an absent column, `?`, or an empty value (also for zero rows).
`pdb_ins_code_unreported_row_count` counts those unknown/unavailable rows; `.`
does not contribute to it.
This is deliberately an atom-row count across every model and alternate
conformer, not an inserted-residue count. Code values are not retained or
interpreted.

## 7. `group_PDB` row buckets v1

Exact `ATOM` and `HETATM` tokens contribute to their respective counters.
Absent, `.`, `?`, empty, and other present values contribute to the unknown
counter. The three nonnegative counters partition total atom rows. These are
PDB compatibility-tag facts only; `HETATM` must not be interpreted as a
non-polymer, ligand, or water classification.

## 8. Coarse `type_symbol` buckets v1

ASCII case-insensitive `H` and `D` contribute to hydrogen and deuterium row
counters. A case-insensitive recognized periodic-table symbol other than H
contributes to the heavy-atom row counter. Missing markers, an absent column,
empty values, and unrecognized atom-species codes contribute to the unknown
counter rather than causing a diagnostic. The four counters partition total
atom rows. This conservative bundle does not expose per-element composition or
interpret oxidation/isotope notation beyond `D`.

## 9. Distinct asym identifiers v1

Present, non-empty `_atom_site.label_asym_id` and `auth_asym_id` values are
counted independently as exact byte strings. Repetition across models and
alternate conformers collapses to one identifier. A namespace with no present
value has unknown state and a null count; otherwise it has present state and a
positive count.

A quoted empty present asym identifier is a typed summary error rather than a
missing value. The rejected row changes no summary field.

No label/auth “mismatch” is reported: unequal strings are normal because the
two items belong to different naming namespaces. Exact distinct residue counts
are deferred until polymer/non-polymer, author/label, model, and memory
semantics are specified.

The accumulator retains one copy per distinct asym identifier plus reusable
row-local scratch buffers. Memory therefore scales with identifier cardinality
and bytes, never with repeated atom rows, though an adversarial file can still
make every identifier distinct.

## 10. Versioned surfaces

- Resolved profile: `core-summary-v3`, profile version 3; every exported field
  above has definition version 1.
- Inspect JSON document schema: version 4.
- PostgreSQL schema: version 7, table `zmine_atom_site_summary`. Its columns
  are the resolved profile's `atom_site.<column>` derived-field names. Earlier
  schema versions fail closed and must be rebuilt until ordered migrations are
  introduced.
