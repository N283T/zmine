# zmine

[![DOI](https://zenodo.org/badge/DOI/10.5281/zenodo.25193265.svg)](https://doi.org/10.5281/zenodo.25193265)

**zmine** loads the PDB archive into your own PostgreSQL and serves it to your lab in a browser. It renews [PDB Mine](https://doi.org/10.1093/database/baq021), is written in Zig, and is part of [ZBioKit](https://github.com/N283T/zbiokit-projects).

**Documentation: <https://n283t.github.io/zmine/>** · **Release: [v0.1.0](https://github.com/N283T/zmine/releases/tag/v0.1.0)**, with a dump of the whole database

- One table per mmCIF category; you choose which categories are loaded
- Chain, entity, assembly, and element summaries from the coordinates
- CCD and BIRD with substructure and similarity search; validation reports; SIFTS
- `zmine sync` keeps it current from PDBj, RCSB, or PDBe
- `zmine serve`: search and entry pages like RCSB PDB's, compounds, statistics, SQL
- `zmine mcp`: read-only tools for Claude and other MCP clients

The CLI, schema, HTTP API, and MCP tools are not yet a stable interface.

## Quick start

```sh
# Build (Pixi brings Zig 0.17.1 and PostgreSQL 18)
pixi run zig build -Doptimize=ReleaseFast

# Load: fetch the archive from PDBj and load every entry
createdb zmine
PGDATABASE=zmine zig-out/bin/zmine sync /data/pdb/mmCIF --schema pdb --fetch pdbj

# Serve: open http://127.0.0.1:8080/
PGDATABASE=zmine zig-out/bin/zmine serve --schema pdb
```

Or start from the release's dump: [Database dumps](https://n283t.github.io/zmine/docs/dumps/).

## Development

```sh
pixi run check              # format, compile, unit and CLI tests
pixi run test-integration   # against a temporary local PostgreSQL
```

The website's source is in [`website/`](website/). Design records and contracts are in [`docs/`](docs/).

## License

MIT. See [`LICENSE`](LICENSE); to cite zmine, see [`CITATION.cff`](CITATION.cff).
