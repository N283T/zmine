# Release and citation

## v0.1.0

The first release, 2026-12-14: [github.com/N283T/zmine/releases/tag/v0.1.0](https://github.com/N283T/zmine/releases/tag/v0.1.0).

| | |
| --- | --- |
| Program | build from source ([Getting started](index.md#build)) |
| Database dump | `zmine-pdb-v29-20261214.tar` (1.8 GiB), `zmine-chem-v29-20261214.dump` (117 MiB), `SHA256SUMS` ([Database dumps](dumps.md)) |
| Schema version | 29 |
| Archive | [doi:10.5281/zenodo.25193266](https://doi.org/10.5281/zenodo.25193266) on Zenodo (all versions: [doi:10.5281/zenodo.25193265](https://doi.org/10.5281/zenodo.25193265)) |

Each release, with its dump, is archived on [Zenodo](https://zenodo.org); one DOI names all versions and each version has its own.

## Citing zmine

Cite the version you used, by its Zenodo DOI. `CITATION.cff` in the repository has the details, and GitHub's "Cite this repository" button formats them.

```text
Nagae, T. (2026). zmine (Version 0.1.0) [Computer software].
https://github.com/N283T/zmine
```

The PDB data in a dump are from the wwPDB archive, under CC0. Please also cite the PDB:

- wwPDB consortium (2019). Protein Data Bank: the single global archive for 3D macromolecular structure data. *Nucleic Acids Res.* 47, D520–D528. [doi:10.1093/nar/gky949](https://doi.org/10.1093/nar/gky949)

## License

zmine is MIT-licensed. Its fonts are under the SIL Open Font License. The viewer it builds in is [zdepict](https://github.com/N283T/zdepict)'s (MIT), and its chemistry is [zchem](https://github.com/N283T/zchem)'s.
