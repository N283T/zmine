# Mol*

The prebuilt viewer of [Mol*](https://molstar.org), copied unchanged from the
npm package `molstar@5.13.1` (`build/viewer/molstar.js`,
`build/viewer/molstar.css`, and `LICENSE`, MIT). The package tarball matched
the registry's integrity
`sha512-iExD98bJN2P4JK6+pVMwdJlPePldBH8oNT0pZhs8ucxOp086NU2b/gThKwYMC3SWkdmv++a1g4fGwKfu4Glx1w==`.

`zmine serve` embeds both files and serves them under
`/vendor/molstar-5.13.1/`, so that the entry pages work without internet
access (docs/GUI.md). To update, copy the same two files and the licence
from a newer package, and change the version in `web/assets.zig` and
`web/app.js`.
