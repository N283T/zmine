# Getting started

zmine loads the PDB archive into your own PostgreSQL and serves it to your lab in a browser. It renews [PDB Mine](https://doi.org/10.1093/database/baq021) and is written in Zig, as part of [ZBioKit](https://github.com/N283T/zbiokit-projects).

| | |
| --- | --- |
| Input | PDBx/mmCIF entry files, plain or gzip, and their validation reports |
| Tables | one per mmCIF category, columns named after items; [you choose the categories](categories.md) |
| Summaries | chains, entities, assemblies and elements, computed from the coordinates |
| Extras | [CCD and BIRD](chem.md) with structure search, [SIFTS](sifts.md) |
| Use | [browser GUI](gui.md), SQL, [MCP for AI assistants](mcp.md) |

The CLI, schema, HTTP API and MCP tools are not yet a stable interface.

| Goal | How |
| --- | --- |
| Speed | parsing, transformation and import in Zig, streaming, with binary COPY |
| Load what you use | Mine has a table for every category; zmine loads the ones you choose |
| More than the metadata | the coordinates are read for summaries, without storing every atom row |
| A GUI | `zmine serve`, for the whole lab |

## Requirements

| What | Version | For |
| --- | --- | --- |
| macOS (Apple silicon) or Linux (x86_64) | | the platforms the Pixi environment covers |
| [Zig](https://ziglang.org) | 0.17.1 | building; Pixi provides it |
| [PostgreSQL](https://www.postgresql.org) | 18 | the database; `pg_restore` 18 for a dump |
| `rsync` | | `zmine sync --fetch` |
| zchem extension | optional | substructure and similarity search ([Chemistry](chem.md#structure-search)) |

## Build

```bash
git clone https://github.com/N283T/zmine
cd zmine
pixi run zig build -Doptimize=ReleaseFast
# the program is zig-out/bin/zmine
```

Without Pixi, `zig build -Doptimize=ReleaseFast` with Zig 0.17.1. The build fetches its Zig dependencies (zchem, zdepict) on the first run.

zmine reaches PostgreSQL through the usual `PGHOST`, `PGPORT`, `PGDATABASE`, `PGUSER` and `PGPASSWORD` variables.

## Two ways to start

| | Restore a dump | Load it yourself |
| --- | --- | --- |
| Time | about 7 min to restore | about 90 GB to fetch, then roughly 20 min to load |
| Needs | the [release files](release.md) (1.9 GiB) | a mirror of the archive |
| Then | `zmine relocate` to your mirror, `zmine sync` | `zmine sync` |
| Guide | [Database dumps](dumps.md) | below |

### Load it yourself

```bash
createdb zmine
export PGDATABASE=zmine

# Fetch the archive from PDBj and load every entry with its validation report
zmine sync /data/pdb/mmCIF --schema pdb --fetch pdbj \
    --validation /data/pdb/validation_reports

# The chemistry reference data (CCD, BIRD, component models)
zmine load --manifest chem.txt --profile chem-v1 --schema chem
```

`chem.txt` lists the five files, one path per line, in this order:

| File | From `https://files.wwpdb.org/pub/pdb/data/` |
| --- | --- |
| `components.cif.gz` | `monomers/` |
| `prdcc-all.cif.gz` | `bird/prd/` |
| `prd-all.cif.gz` | `bird/prd/` |
| `family-all.cif.gz` | `bird/family/` |
| `chem_comp_model.cif.gz` | `component-models/complete/` |

### Serve it

```bash
psql -c "create role zmine_reader login"
psql -c "grant usage on schema pdb, chem to zmine_reader"
psql -c "grant select on all tables in schema pdb, chem to zmine_reader"

PGUSER=zmine_reader zmine serve --schema pdb --chem-schema chem
# open http://127.0.0.1:8080/
```

## Next

| To | Read |
| --- | --- |
| choose the categories, load files by hand | [Loading entries](load.md), [Categories](categories.md) |
| keep the database current | [Keeping up to date](sync.md) |
| run the GUI for your lab | [The browser GUI](gui.md) |
| let Claude query it | [AI assistants (MCP)](mcp.md) |
| look up a command | [Command line](cli.md) |
