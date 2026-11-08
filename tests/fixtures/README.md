# M0 fixtures

The fixture corpus is self-contained and divided into seven parts:

- `pdb/`: immutable compressed real PDB entries and source-byte checksums;
- `pdb-beta/`: `1CRN` as the wwPDB beta archive publishes it, named with the
  extended PDB ID, described in `pdb-beta/README.md`;
- `chem/`: data blocks cut from the chemistry reference files (CCD, PRDCC,
  PRD, family, component model), described in `chem/README.md`;
- `mmjson-plus/`: PDBj's NextGen plus files (SIFTS categories in mmJSON)
  of the five `pdb/` entries, copied unchanged;
- `sifts/`: the rows of 4hhb, 1bi7, 13sh, and 6fo6 (and of the UniProt
  accessions they map to, for `uniprot_pdb`) cut from each SIFTS flat file
  of 2026-03-01, gzip-compressed except `pdb_pubmed.tsv`;
- `synthetic/`: handwritten valid and invalid CIF inputs with API-independent
  semantic/diagnostic expectations; and
- `golden/`: deterministic selected-record and structure-summary outputs for
  the real entries.

Normal zmine tests must not read `/Users/nagaet/pdb`, import Gemmi, or execute the
Python reference project. Those resources are fixture-maintenance oracles only.
Run checksum commands from the directory containing each `SHA256SUMS` file.

The synthetic metadata fixtures reserve small, source-independent examples for
the next non-`atom_site` ingestion slices:

- `synthetic/valid/metadata_composition_assembly.cif` covers entity and asym
  composition, declared polymer sequence rows, non-polymer and water instances,
  and declared assembly/generator/operator records. Its expected coarse facts
  are four entities, five asyms, three polymer-sequence rows, five non-polymer
  instances (two `LIG`, three `HOH`), two assemblies, three generators, and
  four operators.
- `synthetic/valid/metadata_annotations.cif` covers reported connections,
  unobserved/zero-occupancy residues and atoms, and deposited secondary-
  structure annotations. Its expected row counts are four connections, two
  unobserved-residue rows, three unobserved-atom rows, two conformation rows,
  two sheets, and three sheet ranges.
