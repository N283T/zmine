# PDBx/mmCIF fixture corpus

These immutable `.cif.gz` files are test inputs for zmine's streaming parser,
transforms, and atom summaries. Normal tests must use these repository-local
copies and must not depend on another checkout or a network connection.

## Provenance

The files were copied from the local PDB mirror rooted at:

```text
/Users/nagaet/pdb/data/structures/divided/mmCIF
```

Mirror-relative source paths:

| Entry | Source path | Test role |
| --- | --- | --- |
| `1CRN` | `cr/1crn.cif.gz` | small polymer-only baseline |
| `1UBQ` | `ub/1ubq.cif.gz` | polymer plus water |
| `4HHB` | `hh/4hhb.cif.gz` | multiple entities/asym units and a larger loop |
| `5PTI` | `pt/5pti.cif.gz` | alternate conformations `A` and `B` |
| `1D3Z` | `d3/1d3z.cif.gz` | ten-model NMR ensemble |

`1CRN`, `1UBQ`, `4HHB`, and `5PTI` were also verified to be byte-for-byte
identical to the corresponding tracked fixtures in
`/Users/nagaet/pdb-mine-builder` at corpus creation time.

## Integrity

Verify the committed compressed bytes from this directory with:

```sh
sha256sum -c SHA256SUMS
```

The checksums identify these exact snapshots. A future mirror update must not
silently rewrite the fixtures; fixture refreshes require an explicit checksum
and golden-output review.

## Oracle

Initial structural facts were cross-checked with Gemmi. Gemmi and
`pdb-mine-builder` are fixture-generation oracles only and are not zmine runtime
or normal-test dependencies.
