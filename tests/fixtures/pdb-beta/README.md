# PDB beta archive fixture

`pdb_00001crn.cif.gz` is entry `1CRN` as the wwPDB PDB beta archive
publishes it, with the extended PDB ID in its file name, its data block name
(`data_pdb_00001crn`), and its `entry_id` items. It was downloaded on
2026-11-08 from

```text
https://files-beta.pdbj.org/pub/wwpdb/pdb/data/entries/cr/pdb_00001crn/structures/pdb_00001crn.cif.gz
```

`scripts/test-cli.sh` checks that it gets the key `1crn`, the key of the
current-archive fixture `../pdb/1crn.cif.gz`, and the same summaries.

Verify the committed bytes from this directory with `sha256sum -c SHA256SUMS`.
