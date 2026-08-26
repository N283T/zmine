# `atom_site` derived-summary contract

Status: **definition version 1 implemented by `core-summary-v1`; public names remain provisional**.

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
maximum 3D points. A partial coordinate row contributes no axis, preventing a
bounding box assembled from different row populations. Point count therefore
never exceeds total atom-site row count.

The bounds are the union of all reported models and alternate conformers. They
are not a per-model physical extent or an assembly bounding box.

## 6. Versioned surfaces

- Resolved profile: `core-summary-v1`, profile version 1; every exported field
  above has definition version 1.
- Inspect JSON document schema: version 2.
- PostgreSQL schema: version 3. Version 2 databases fail closed and must be
  rebuilt until ordered migrations are introduced.
