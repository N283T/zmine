# Database dumps

> [!NOTE]
> The user guide is on the website: [Database dumps](https://n283t.github.io/zmine/docs/dumps/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **first dump made on 2026-12-14** (schema version 29). The owner
asked for a dump so that a lab can start from a loaded database without
loading the whole PDB itself. It is attached to the GitHub release of the
zmine version it was made with, and archived with that release on Zenodo.

## What a release holds

| File | What it is | Size (2026-12-14) |
| --- | --- | --- |
| `zmine-pdb-vN-DATE.tar` | the entry schema `pdb`: every entry, its categories and summaries, as a `pg_dump` directory in a tar | 1.8 GiB |
| `zmine-chem-vN-DATE.dump` | the chem schema `chem`: the CCD, BIRD, and the component models, as a `pg_dump` custom-format file | 117 MiB |
| `SHA256SUMS` | the SHA-256 of both | |

`vN` is the schema version (`zmine_schema_metadata.schema_version`), and a
dump works with the zmine versions that use that schema version; `DATE`
is when it was made. Both are compressed with zstd, so they need
`pg_restore` from PostgreSQL 18 or later. The entry schema uses nothing
outside PostgreSQL. The chem schema's structure search table
(`zmine_chem_mol`) has columns of the types of the zchem extension, so the
extension must be in the database before it is restored
(`scripts/build-zchem-pg.sh` builds it; `pg/README.md` in zchem).

The 2026-12-14 dump restores in about 7 minutes on an M-series Mac with 8
jobs and takes about 41 GB in the database (27 GB of tables, 13 GB of
indexes).

## Restoring

```sh
shasum -a 256 -c SHA256SUMS
tar -xf zmine-pdb-v29-20261214.tar
createdb zmine
pg_restore -d zmine -j 8 --no-owner zmine-pdb-v29-20261214
psql -d zmine -c "create extension zchem"
pg_restore -d zmine -j 8 --no-owner zmine-chem-v29-20261214.dump
```

Then make the read-only role and start the GUI as in
[`GUI.md`](GUI.md#running-it):

```sh
PGDATABASE=zmine zmine serve --schema pdb --chem-schema chem
```

Search, entry pages, compound pages, and the SQL console work at once.

## The entry files

The database records, for every entry, the file it was loaded from, by its
absolute path on the machine that made the dump
(`zmine_import_run.source_path`, and the validation reports and plus files
merged into it in `zmine_import_run_file`). These paths are used by

- the entry page's mmCIF tab, the mmCIF viewer, the 3D viewer, and the
  structure pictures, which read the file; and
- `zmine sync`, which compares them with the files in the mirror and
  removes the entries whose file under the mirror is gone.

Without a mirror those parts of the GUI say the file cannot be read, and
the rest works. With a mirror of your own, tell zmine where it is once,
for the entry files and for the validation reports, which the 2026-12-14
dump read from a folder of their own:

```sh
zmine relocate --schema pdb --from /Users/nagaet/pdb/data --to /data/pdb
zmine relocate --schema pdb --from /Users/nagaet/pdb/validation_reports --to /data/validation_reports
```

`--from` is the folder in the recorded paths (the release notes give both;
`select source_path from zmine_block_source limit 1` and
`select path from zmine_import_run_file limit 1` show them), `--to` the
same folder on this machine. `--dry-run` only counts what would change.
After that the mirror is the database's own:

```sh
zmine sync /data/pdb/structures/divided/mmCIF --schema pdb \
    --validation /data/validation_reports --fetch pdbj
```

Tried on 2026-12-14 with the dump restored into a second database and the
mirror reached by another path: the two relocates rewrote 514,109 load
records and 514,020 reports in 2 seconds, and the sync then found all
264,050 entries unchanged and removed none.

brings it up to date and loads only what changed. A mirror fetched from
PDBj has the modification times the dump's mirror had, so most entries are
unchanged; one fetched from another site has other times, and its first
sync loads every entry again, as `--compare` (`SYNC.md`) can avoid:
`--compare path,size,merged`.

## `zmine relocate`

```text
zmine relocate --from DIR --to DIR [--schema NAME] [--dry-run]
```

Rewrites, in one statement, the recorded paths that are `DIR` or lie under
it (`--from /a/pdb` matches `/a/pdb/x.cif.gz`, not `/a/pdb2/x.cif.gz`; a
trailing `/` is ignored). Both folders must be absolute, and neither may be
`/` (exit 2). It takes the lock a sync takes, so it waits for no sync and
refuses while one runs (exit 5). The records of past syncs
(`zmine_sync_run`, `zmine_sync_change`) keep the paths they had, as
history. A `--to` folder that does not exist yet is allowed, with a
warning, so the mirror can be fetched afterwards. It prints

```json
{"from":"/a/pdb","to":"/data/pdb","dry_run":false,"runs":514109,"merged_files":0}
```

where `runs` counts load records (`zmine_import_run`; there is one for
every time an entry was loaded, so more than the entries) and
`merged_files` the validation reports and plus files.

## Making a dump

```sh
scripts/make-dump.sh /path/to/OUT pdb chem
```

writes the three files with the names above (`JOBS` sets the parallel
dump jobs, default 8). The dump reads a consistent snapshot, so the server
may keep serving; a sync during it is not in it. The 2026-12-14 dump took
under a minute.

The three files are attached to the GitHub release of the zmine version
(`gh release upload TAG` with the files, on a draft release). Its notes
give the folders the recorded paths start with (for `zmine relocate`), the
entry count, and the date. Publishing the release archives it on Zenodo,
dump included:

- `.github/workflows/zenodo.yml` runs `scripts/zenodo-release.sh TAG` when
  a release is published (or by hand, with the tag, from the Actions tab).
  It downloads the release's files and source, checks `SHA256SUMS`,
  uploads them all to one Zenodo record with the metadata in
  `.zenodo.json`, publishes it, and adds the DOI to the release notes.
- Zenodo's own GitHub integration is off for this repository: it archives
  the source alone, never the files attached to a release
  ([zenodo/zenodo#1235](https://github.com/zenodo/zenodo/issues/1235)),
  and would make a second record.
- The first release makes the record. Its id then goes in
  `.github/zenodo-record` (the script prints it), and every later release
  becomes a new version of the same record, so one DOI names all versions
  and each version has its own.
- The repository secret `ZENODO_TOKEN` is a Zenodo personal access token
  with `deposit:write` and `deposit:actions`. `ZENODO_URL=https://sandbox.zenodo.org`
  tries the script on Zenodo's sandbox, and `ZENODO_DRAFT=1` stops at the
  draft.

The tar of the entry schema must stay under 2 GiB for GitHub; past that,
split it by table files into several tars.
