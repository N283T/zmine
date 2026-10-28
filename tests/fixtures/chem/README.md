# Chemistry reference fixtures

Whole data blocks copied byte for byte from the local mirror's reference
files with `tools/fixtures/extract_cif_blocks.py`. `SHA256SUMS` holds the
checksums of the extracts and of `smiles.jsonl`.

| Fixture | Source file (mirror date, SHA-256) | Blocks |
| --- | --- | --- |
| `components.cif` | `data/monomers/components.cif.gz` (2026-02-28, `76a25737…ac44a`) | `ALA`, `0G6`, `3PX`, `TH5`, `EIZ` |
| `prdcc.cif` | `data/bird/prd/prdcc-all.cif.gz` (2026-02-28, `3d8b42a0…eb8e`) | `PRDCC_000001`, `PRDCC_002386` |
| `prd.cif` | `data/bird/prd/prd-all.cif.gz` (2026-02-28, `c641b2d9…3402`) | `PRD_000001`, `PRD_000020`, `PRD_002386` |
| `family.cif` | `data/bird/family/family-all.cif.gz` (2018-04-12, `fd498a42…2f3e`) | `FAM_000001` |
| `chem_comp_model.cif` | `data/component-models/complete/chem_comp_model.cif.gz` (2025-06-26, `ef7b1e7d…6528`) | `M_ALA_00001` |

Why these blocks:

- `3PX` and `TH5` have audit dates the `date` type rejects (`CHEM_DOMAIN.md`).
- `PRD_000001` is a polymer PRD defined by `PRDCC_000001`; `PRD_000020` is a
  single-molecule PRD defined by the CCD component `0G6`; `PRD_002386` has
  both a PRDCC block and the CCD component `EIZ`.
- `FAM_000001` lists `PRD_000001` among six PRDs; `M_ALA_00001` is a model of
  `ALA`.

Expected counts, from Gemmi 0.7 on these files: 12 blocks, 33 categories,
1,288 rows; `chem_comp` 7, `chem_comp_atom` 412, `chem_comp_bond` 418,
`pdbx_chem_comp_audit` 25, `pdbx_chem_comp_descriptor` 47,
`pdbx_reference_molecule` 3, `pdbx_reference_molecule_list` 6,
`pdbx_chem_comp_model_atom` 14, and `citation` 14. `scripts/test-batch-load.sh`
checks them.

`smiles.jsonl` is the output of
`pixi run -e chem chem-smiles tests/fixtures/chem/components.cif tests/fixtures/chem/prdcc.cif`
(RDKit 2025.09.6, gemmi 0.7.5, `ccd2rdmol` 0.2.2), which the
`import-smiles` test loads.

Regenerate from the mirror with, for example:

```sh
python3 tools/fixtures/extract_cif_blocks.py \
    /Users/nagaet/pdb/data/monomers/components.cif.gz \
    tests/fixtures/chem/components.cif ALA 0G6 3PX TH5 EIZ
```
