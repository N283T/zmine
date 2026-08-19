# M0 fixtures

The fixture corpus is self-contained and divided into three parts:

- `pdb/`: immutable compressed real PDB entries and source-byte checksums;
- `synthetic/`: handwritten valid and invalid CIF inputs with API-independent
  semantic/diagnostic expectations; and
- `golden/`: deterministic selected-record and `atom_site` summary outputs for
  the real entries.

Normal zmine tests must not read `/Users/nagaet/pdb`, import Gemmi, or execute the
Python reference project. Those resources are fixture-maintenance oracles only.
Run checksum commands from the directory containing each `SHA256SUMS` file.
