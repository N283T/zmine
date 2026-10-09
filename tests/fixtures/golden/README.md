# Real-entry golden outputs

Each `real/<entry>.json` is the deterministic M0 result for the corresponding
`../pdb/<entry>.cif.gz` file. The output includes:

- the compressed source SHA-256 and data-block name;
- selected `entry`, `struct`, `entity`, and `struct_asym` records;
- explicit `absent`, `present`, `not_applicable`, and `unknown` value states;
- the contracted `atom_site` summary; and
- per-model/per-altloc counts used as independent cross-checks.

The summary also records numeric envelopes, the Cartesian bounding box and
missingness, insertion-code presence, PDB group buckets, coarse element
buckets, and distinct label/auth asym counts. All five committed entries have
complete finite coordinates; their exact derived values are pinned in the JSON
and exercised independently by Zig and PostgreSQL integration tests.

The expected summary facts are:

| Entry | Rows | Model rows | Alternate-location rows |
| --- | ---: | --- | --- |
| `1CRN` | 327 | `1: 327` | none |
| `1D3Z` | 12,310 | models `1`–`10`: 1,231 each | none |
| `1UBQ` | 660 | `1: 660` | none |
| `4HHB` | 4,779 | `1: 4,779` | none |
| `5PTI` | 1,104 | `1: 1,104` | `A: 17`, `B: 17` |

The `oracle` object records fixture-generation provenance; it is not part of a
production runtime contract. Missing selected items remain `absent`, while
source `.` remains `not_applicable` and source `?` remains `unknown`. The
PostgreSQL integration test compares the selected records with the category
tables `entry`, `struct`, `entity`, and `struct_asym`: a `present` value
equals its column, and the other three states are SQL NULL.

## Reproduction and validation

Goldens were generated with Gemmi 0.7.5 using
`tools/oracle/generate_real_golden.py`. In this checkout the known oracle can be
invoked through the reference project's Pixi environment:

```sh
/Users/nagaet/pdb-mine-builder/.pixi/envs/default/bin/python \
  tools/oracle/generate_real_golden.py --check
```

This maintenance command verifies the fixed atom facts and compares generated
JSON bytes. Normal tests consume checked-in JSON without Gemmi or the reference
repository. Verify artifact bytes separately with:

```sh
cd tests/fixtures/golden
shasum -a 256 -c SHA256SUMS
```
