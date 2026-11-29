# Keeping a database up to date: `zmine sync`

Status: **implemented** (schema version 24). Written on 2026-11-09 from the
owner's request for a sync that people who are not engineers can follow and
that leaves a record of what changed and when. The choices marked
*decided* below were made by the implementer while the owner was away and
are open to review.

## In short

1. Keep a copy (mirror) of the PDB on disk with `rsync` (see below).
2. Run

   ```sh
   zmine sync /path/to/the/mirror --schema pdb
   ```

   zmine looks at every entry file in the folder and changes the database
   so that it matches. Running it again when nothing has changed takes a
   few seconds per 100,000 entries and changes nothing.

3. Add `--dry-run` to see what would change without changing anything.

A run prints what it found and what it did:

```text
Looking for entry files in /data/pdb/entries ...
Found 250,123 entry files.

Compared with the database:
  new entries to add:      123
  changed entries to load: 45
  entries to remove:       2
  unchanged:               249,953

Removing 2 entries ...

Loading 168 files ...

Finished in 1 min 12 s.
  added:     123
  updated:   45
  removed:   2
  unchanged: 249,953
  failed:    0

This sync is recorded as sync 7. To see what changed:
  select * from zmine_sync_change where sync_id = 7;
```

While it loads, a line like `1,000 / 5,000 files` is written to the error
stream every few seconds. Ctrl-C stops it after the file being loaded;
what was done is kept, and the next run carries on.

## What counts as an entry file

Any file under the folder, at any depth, named with a PDB ID in either form
followed by `.cif` or `.cif.gz`:

| Archive | Example |
| --- | --- |
| current (`pub/pdb/data/structures/divided/mmCIF`) | `cr/1crn.cif.gz` |
| beta (`pub/wwpdb/pdb/data/entries`) | `cr/pdb_00001crn/structures/pdb_00001crn.cif.gz` |

Assembly files (`-assembly1.cif.gz`), validation reports, enriched files
(`_xyz-enrich.cif.gz`), PDB-format files, and hidden files (such as the
temporary files `rsync` writes) are not entry files. Symbolic links are not
followed.

The file name gives the entry key (`POSTGRES_LIFECYCLE.md#block-identity`),
so `1crn.cif.gz` and `pdb_00001crn.cif.gz` are the same entry. When the
folder holds both, the beta-archive file is used (*decided*: it is the
archive that replaces the current one on 2027-07-21), and the other is
counted as skipped. Two files of the same form for one entry are resolved
by path order.

## How an entry is compared

zmine records, for every loaded entry, the file it was read from: its
absolute path, size, and modification time (`zmine_block_source`). An
entry file is

- **new** when the database has no entry with its key;
- **changed** when the entry was last loaded from a different path, or the
  file's size or modification time differs, or the files merged into it (its
  validation report, its plus file) are not the same files with the same
  sizes and times; it is loaded again and replaces the entry, as
  `load --on-conflict replace` would;
- **unchanged** otherwise, and is not read at all.

*Decided:* the comparison uses the file's size and modification time and
not its contents, so a run over an unchanged mirror only lists the folder.
`rsync` keeps modification times, so a file it did not update keeps its
time. A file whose bytes change but whose size and time stay the same is
missed; `touch` it to force a reload.

An entry in the database whose last file was under the folder and is no
longer there is **removed**, with its rows in every table. This is how
entries withdrawn from the PDB (obsoleted) leave the database when the
mirror is kept with `rsync --delete`. Entries loaded from files outside the
folder are never touched, so one schema can hold entries from several
places. `--keep-removed` keeps the entries whose file is gone.

## Safety

- A folder with no entry files changes nothing and is reported, so a wrong
  or unmounted path cannot empty the database.
- If more entries would be removed than a twentieth of those loaded from
  the folder (and at least 100), zmine stops before changing anything and
  says so. `--allow-many-removals` lets the run go ahead.
- Every file is loaded in its own transaction. A file that cannot be read
  or parsed is listed with the reason and its entry is left as it was; the
  run goes on with the next file and ends with a non-zero exit code
  (`CLI_CONTRACT.md#output-and-exit-behavior`).
- Removals are one transaction, done before the loading starts.
- Only one sync of a schema runs at a time. A sync holds an advisory lock
  on the schema while it runs; a second one, from the command line or from
  the operations page of `zmine serve` (`GUI.md`), says so, changes
  nothing, and exits with code 2. A dry run needs no lock.

## The record of what changed

Each run that is not a dry run adds a row to `zmine_sync_run` and one row
per changed entry to `zmine_sync_change`:

| `zmine_sync_run` | |
| --- | --- |
| `sync_id` | the number the run prints |
| `root` | the folder, absolute |
| `started_at`, `finished_at` | `finished_at` is NULL if the run did not finish (it crashed or lost its connection) |
| `cancelled` | stopped with Ctrl-C or a signal |
| `file_count`, `unchanged` | entry files found, and how many were unchanged |
| `added`, `updated`, `removed`, `failed` | written when the run finishes |

| `zmine_sync_change` | |
| --- | --- |
| `sync_id`, `pdbid` | one row per entry and run |
| `action` | `added`, `updated`, `removed`, or `failed` |
| `source_path` | the file loaded, or the file the removed entry came from |
| `run_id` | the import run that loaded it (`added`, `updated`) |
| `detail` | why a file failed |
| `recorded_at` | when |

An added or updated entry's row is written in the same transaction as the
entry, so the record never claims a change that did not happen.

Some questions it answers:

```sql
-- When was 1crn last changed by a sync, and how?
select s.started_at, c.action, c.source_path
from zmine_sync_change c join zmine_sync_run s using (sync_id)
where c.pdbid = zmine_pdbid('pdb_00001crn')
order by s.sync_id desc limit 1;

-- What did the last run do?
select action, count(*) from zmine_sync_change
where sync_id = (select max(sync_id) from zmine_sync_run)
group by action;

-- Which file is an entry from, and when was it loaded?
select source_path, source_modified_at, loaded_at
from zmine_block_source where pdbid = '1crn';
```

## Options

| Option | |
| --- | --- |
| `--dry-run` | report what would change; change nothing, record nothing |
| `--json` | write one JSON document instead of the text report (below) |
| `--jobs N` | files parsed at the same time (default 4) |
| `--schema NAME` | PostgreSQL schema, created if missing |
| `--categories FILE`, `--profile NAME`, `--plus DIR`, `--validation DIR` | as for `load`; the selection must be the schema's |
| `--keep-removed` | do not remove entries whose file is gone |
| `--allow-many-removals` | lift the removal limit above |

The database is reached through the same `PG*` variables as `load`.

With `--json` the output is one line:

```json
{"schema_version":1,"type":"sync_result","result":{"root":"/data/pdb","dry_run":false,"sync_id":7,"files":250123,"duplicates":0,"new":123,"changed":45,"gone":2,"unchanged":249953,"added":123,"updated":45,"removed":2,"failures":[],"cancelled":false}}
```

`new`, `changed`, `gone`, and `unchanged` are the plan; `added`, `updated`,
and `removed` what was committed; `failures` lists `pdbid`, `path`, and
`reason` per failed file. A run that stops before the plan (no entry
files, too many removals, an unreadable folder) writes
`{"schema_version":1,"type":"sync_error","root":...,"code":...,"detail":...}`
with `code` one of `cannot_read_folder`, `no_entry_files`,
`too_many_removals`, `remove_failed`.

## Keeping the mirror

zmine reads a local folder; downloading is left to `rsync`, which already
does it well. wwPDB documents the commands for the beta archive at
`https://www.wwpdb.org/ftp/pdb-beta-ftp-sites`; on 2026-11-09 the one for
the mmCIF entry files was

```sh
rsync -rlpt -v --delete --port=32382 --prune-empty-dirs \
  --include '*/' --include '*/*/structures/*.cif.gz' --exclude '*' \
  rsync-beta.wwpdb.org::pdb_data/entries/ /data/pdb-beta/entries/
```

and the RCSB, PDBe, and PDBj sites serve the same tree (PDBj at
`rsync-beta.pdbj.org`). Check the page before the first run; the hosts,
ports, and module names are the sites' to change. `-t` keeps the
modification times that zmine compares, and `--delete` removes withdrawn
entries, which `zmine sync` then removes from the database. An update is
the two commands in a row:

```sh
rsync ... && zmine sync /data/pdb-beta/entries --schema pdb
```

## Not done yet

- zmine does not run `rsync` itself, and does not read the archive's
  holdings files. A local folder is enough to know what changed, and
  `rsync` already decides what to download.
- An entry file whose data block names another entry than its file name
  (which the archive does not do) is loaded under the block's key and
  looks new on every run.
