# Keeping a database up to date: `zmine sync`

> [!NOTE]
> The user guide is on the website: [Keeping up to date](https://n283t.github.io/zmine/docs/sync/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **implemented** (schema version 24; fetching with rsync and the
choice of what is compared added in version 29, on 2026-12-14). Written on 2026-11-09 from the
owner's request for a sync that people who are not engineers can follow and
that leaves a record of what changed and when. The choices marked
*decided* below were made by the implementer while the owner was away and
are open to review.

## In short

1. Run

   ```sh
   zmine sync /path/to/the/mirror --schema pdb --fetch pdbj
   ```

   `--fetch pdbj` first brings the folder up to date from PDBj with
   `rsync` (see [Fetching](#fetching); `rcsb` and `pdbe` work too). zmine
   then looks at every entry file in the folder and changes the database
   so that it matches. Running it again when nothing has changed takes a
   few seconds per 100,000 entries and changes nothing.

2. Without `--fetch`, zmine syncs the folder as it is, however it was
   kept.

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
missed; `touch` it, or use `--reload-all`, to force a reload.

`--compare LIST` chooses which of these properties count, as a
comma-separated list of

| Name | The entry is changed when |
| --- | --- |
| `path` | it was last loaded from another path |
| `size` | the file's size differs |
| `time` | the file's modification time differs |
| `merged` | the files merged into it differ, by the properties above |

The default is `path,size,time,merged`. Some cases for fewer:

- `--compare size,time,merged` after moving the mirror (or mounting it
  elsewhere): the entries keep their rows and only their recorded path is
  out of date until they next change.
- `--compare path,size,merged` when the mirror was copied without keeping
  times (`cp` without `-p`), which would otherwise reload everything.

`--reload-all` loads every entry found again, whatever is compared: after a
change to zmine that loads entries differently, for instance. Each run
records what it compared (`compare` in `zmine_sync_run`, `all` for
`--reload-all`). Contents are not compared (*decided*): reading 250,000
files to find the few that changed costs more than loading them again, and
`--reload-all` covers the case.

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
| `compare` | what was compared (`path,size,time,merged` unless `--compare` said otherwise), or `all` for `--reload-all` |
| `fetch_source` | the site or rsync source fetched from first; NULL when the run did not fetch |
| `fetched_files`, `fetched_bytes`, `fetch_deleted` | new and changed files rsync fetched, their size, and the files it deleted, reports included; NULL without a fetch |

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
| `--compare LIST` | what tells a changed entry ([above](#how-an-entry-is-compared)) |
| `--reload-all` | load every entry found again; not with `--compare` |
| `--fetch SOURCE` | bring the folder up to date with rsync first ([Fetching](#fetching)) |
| `--fetch-validation SOURCE` | where the validation reports are fetched from, in place of the site's |
| `--rsync PATH` | the rsync program (default `rsync`, found on `PATH`) |
| `--rsync-arg ARG` | one more option for rsync, such as `--bwlimit=20m`; up to 16 |

The database is reached through the same `PG*` variables as `load`.

With `--json` the output is one line:

```json
{"schema_version":1,"type":"sync_result","result":{"root":"/data/pdb","dry_run":false,"sync_id":7,"files":250123,"duplicates":0,"new":123,"changed":45,"gone":2,"unchanged":249953,"added":123,"updated":45,"removed":2,"failures":[],"cancelled":false,"compare":"path,size,time,merged","reload_all":false,"fetch":{"source":"pdbj","entries":{"files":168,"created":123,"deleted":2,"bytes":81234567},"validation":null}}}
```

`new`, `changed`, `gone`, and `unchanged` are the plan; `added`, `updated`,
and `removed` what was committed; `failures` lists `pdbid`, `path`, and
`reason` per failed file. `fetch` is null without `--fetch`; `entries` and
`validation` give what rsync fetched (`files`, new and changed, of which
`created` new), `deleted`, and the `bytes` of the files fetched, for the
entry files and the validation reports (null when they were not fetched).
A run that stops before the plan (no entry files, too many removals, an
unreadable folder, a fetch that failed or was stopped) writes
`{"schema_version":1,"type":"sync_error","root":...,"code":...,"detail":...}`
with `code` one of `cannot_read_folder`, `no_entry_files`,
`too_many_removals`, `remove_failed`, `fetch_failed`, `cancelled`.

## Fetching

`--fetch SOURCE` runs `rsync` before the sync, from

| SOURCE | Entry files from | Validation reports from |
| --- | --- | --- |
| `pdbj` | `rsync://data.pdbj.org/ftp_data/structures/divided/mmCIF/` | `rsync://data.pdbj.org/ftp/validation_reports/` |
| `rcsb` | `rsync://rsync.rcsb.org:33444/ftp_data/structures/divided/mmCIF/` | `rsync://rsync.rcsb.org:33444/ftp/validation_reports/` |
| `pdbe` | `rsync://rsync.ebi.ac.uk/pub/databases/pdb/data/structures/divided/mmCIF/` | `rsync://rsync.ebi.ac.uk/pub/databases/pdb/validation_reports/` |
| `rsync://HOST[:PORT]/MODULE/PATH`, `HOST::MODULE/PATH`, or an absolute folder | that | `--fetch-validation SOURCE` |

(checked with `rsync --list-only` on 2026-12-14; the hosts and module names
are the sites' to change, and any of them can be given in full instead).
The sites serve the current archive's layout (`cr/1crn.cif.gz`); the beta
archive is fetched by giving its source and, as below, its filter as
`--rsync-arg` options.

The command zmine runs is

```sh
rsync -rlpt --delete --stats --no-motd [--dry-run] [--rsync-arg ...] SOURCE/ DIR/
```

`-t` keeps the modification times that zmine compares, so a file rsync did
not update is unchanged for the sync too, and `--delete` removes withdrawn
entries, which the sync then removes from the database. `--rsync-arg`
options come after zmine's own, so they can add to them: `--bwlimit=20m`
to leave bandwidth for others, `-z` to compress, `--checksum` to have rsync
compare contents (slow), `--contimeout=60`.

rsync 3 is expected. macOS ships openrsync as `/usr/bin/rsync`, which
fetches the same files, but its `--stats` gives no counts of new and
deleted files: with it the report and `zmine_sync_run` count every fetched
file as changed and none as deleted. `--rsync PATH` picks another rsync
(Nix, Homebrew, or conda-forge's `rsync`, which the Pixi environment
has).

When the schema loads the validation reports (`pdbx_vrpt_*` categories) and
`--validation DIR` is given, the reports are fetched into that folder too,
`*_validation.cif.gz` only: the sites keep a PDF, XML, images, and map
coefficients beside each report, ten times its size, which zmine does not
read.

*Decided:*

- zmine runs rsync rather than downloading itself: rsync resumes, compares
  in place, and is on every system a mirror runs on. rsync's output, its
  `--stats` summary unless `--rsync-arg` asks for more, goes to the error
  stream (the operations page's log), and zmine reads the summary for the
  record.
- A fetch that fails (rsync missing, the host unreachable, rsync's exit
  code other than 0 or 24) stops the run before the database is touched,
  with exit code 3 and rsync's reason. What rsync fetched stays, and the
  next run carries on from there. Code 24 (files that vanished on the
  server while it was read) happens while the archive is being updated; the
  run goes on, and the next fetch gets them.
- With `--dry-run`, rsync runs with `--dry-run` too and reports what it
  would fetch; the sync then compares the folder as it is, since nothing
  was fetched.
- Ctrl-C stops rsync and the run, and the operations page's Stop does the
  same: the sync runs in its own process group there, and the signal goes
  to the group.

A first fetch of the whole archive is about 250,000 files and 90 GB; an
update a few months behind was about 34,000 files and 20 GB in December
2026, and a weekly one is a few thousand files.

## Keeping the mirror yourself

Without `--fetch`, zmine reads the folder as it is, however it is kept.
wwPDB documents the commands for the beta archive at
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

- zmine does not read the archive's holdings files. A local folder is
  enough to know what changed, and `rsync` already decides what to
  download.
- zmine shows no progress of its own while rsync runs; give
  `--rsync-arg --info=progress2` to have rsync write its progress to the
  error stream.
- An entry file whose data block names another entry than its file name
  (which the archive does not do) is loaded under the block's key and
  looks new on every run.
