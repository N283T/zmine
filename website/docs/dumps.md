# Database dumps

A release can carry a dump of a fully loaded database, so a lab can start without loading the PDB itself. The [v0.1.0 release](release.md) has one.

| File | Holds | Size |
| --- | --- | ---: |
| `zmine-pdb-v29-20261214.tar` | schema `pdb`: 264,050 entries synced from PDBj on 2026-12-14 (`pg_dump` directory format in a tar) | 1.8 GiB |
| `zmine-chem-v29-20261214.dump` | schema `chem`: CCD, BIRD, component models (`pg_dump` custom format) | 117 MiB |
| `SHA256SUMS` | checksums of both | |

- `v29` is the schema version: the dump works with zmine versions that use schema version 29.
- Both are zstd-compressed: `pg_restore` from PostgreSQL 18 or later.
- The chem schema needs the zchem extension in the database first ([Chemistry](chem.md#structure-search)); the entry schema needs nothing else.

## Restoring

```bash
shasum -a 256 -c SHA256SUMS
tar -xf zmine-pdb-v29-20261214.tar
createdb zmine
pg_restore -d zmine -j 8 --no-owner zmine-pdb-v29-20261214
psql -d zmine -c "create extension zchem"
pg_restore -d zmine -j 8 --no-owner zmine-chem-v29-20261214.dump
```

About 7 minutes with 8 jobs; about 41 GB in the database (27 GB tables, 13 GB indexes). Then [serve it](gui.md#running-it):

```bash
PGDATABASE=zmine PGUSER=zmine_reader zmine serve --schema pdb --chem-schema chem
```

Search, entry and compound pages and SQL work at once. What needs the entry files (the mmCIF tab, the 3D view, pictures, `zmine sync`) waits for a mirror.

## Your own mirror: `zmine relocate`

The dump records each entry's file by its path on the machine that made it. Tell zmine where your mirror is, once for the entries and once for the validation reports:

```bash
zmine relocate --schema pdb --from /Users/nagaet/pdb/data --to /data/pdb
zmine relocate --schema pdb --from /Users/nagaet/pdb/validation_reports --to /data/pdb/validation_reports
zmine sync /data/pdb/structures/divided/mmCIF --schema pdb \
    --validation /data/pdb/validation_reports --fetch pdbj
```

| `relocate` | |
| --- | --- |
| `--from DIR` | the folder in the recorded paths; the release notes give both |
| `--to DIR` | the same folder on this machine; it may not exist yet |
| `--dry-run` | count only |

- A mirror fetched from PDBj keeps the dump's file times, so the first sync loads only what changed.
- From another site the times differ: add `--compare path,size,merged` to the first sync, or it reloads every entry.
- The record of past syncs keeps its old paths, as history.

Tried on a second database: the two relocates took 2 s, and the sync then found all 264,050 entries unchanged.

## Making a dump

```bash
scripts/make-dump.sh /path/to/OUT pdb chem    # JOBS=8 by default
```

It writes the three files above from a consistent snapshot; the server can keep serving. The files go on the GitHub release of the zmine version, and publishing the release archives them on Zenodo (`scripts/zenodo-release.sh`). The entry tar must stay under 2 GiB for GitHub.
