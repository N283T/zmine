# Keeping up to date

`zmine sync` makes a schema match a mirror folder: it adds new entries, reloads changed ones, and removes withdrawn ones. With `--fetch` it first updates the folder with rsync.

```bash
zmine sync /data/pdb/mmCIF --schema pdb --fetch pdbj \
    --validation /data/pdb/validation_reports
```

Run it again whenever you like (weekly, from cron); when nothing changed it takes a few seconds per 100,000 entries. Add `--dry-run` to see what would change.

```text
Compared with the database:
  new entries to add:      123
  changed entries to load: 45
  entries to remove:       2
  unchanged:               249,953
...
This sync is recorded as sync 7. To see what changed:
  select * from zmine_sync_change where sync_id = 7;
```

## Fetching

| `--fetch` | Entry files from | Validation reports from |
| --- | --- | --- |
| `pdbj` | `rsync://data.pdbj.org/ftp_data/structures/divided/mmCIF/` | `rsync://data.pdbj.org/ftp/validation_reports/` |
| `rcsb` | `rsync://rsync.rcsb.org:33444/ftp_data/structures/divided/mmCIF/` | `rsync://rsync.rcsb.org:33444/ftp/validation_reports/` |
| `pdbe` | `rsync://rsync.ebi.ac.uk/pub/databases/pdb/data/structures/divided/mmCIF/` | `rsync://rsync.ebi.ac.uk/pub/databases/pdb/validation_reports/` |
| an rsync source or folder | that | `--fetch-validation SOURCE` |

- zmine runs `rsync -rlpt --delete --stats --no-motd SOURCE/ DIR/`: `-t` keeps the times it compares, `--delete` removes withdrawn entries.
- Validation reports are fetched into `--validation DIR`, `*_validation.cif.gz` only.
- `--rsync-arg` adds rsync options: `--bwlimit=20m`, `--info=progress2`.
- A failed fetch stops the run before the database is touched (exit 3).
- First fetch: about 250,000 files, 90 GB. A weekly update: a few thousand files.

Without `--fetch`, zmine syncs the folder as it is, however you keep it.

## What counts

- **Entry files:** `1crn.cif.gz` (current archive) or `pdb_00001crn.cif.gz` (beta archive), `.cif` or `.cif.gz`, at any depth. Assembly, validation, enriched and PDB-format files are not entries. When both forms exist, the beta file wins.
- **Changed:** another path, size, or modification time than at its last load, or a file merged into it (validation report, plus file) changed. Contents are not compared.
- **Removed:** the entry was loaded from under the folder and its file is gone. Entries loaded from elsewhere are never touched.

| Option | Use |
| --- | --- |
| `--compare LIST` | what makes an entry changed: `path,size,time,merged` (default) |
| `--compare size,time,merged` | after moving the mirror |
| `--compare path,size,merged` | after copying it without times (`cp` without `-p`) |
| `--reload-all` | reload everything, after a zmine change that loads entries differently |
| `--keep-removed` | keep entries whose file is gone |
| `--json` | one JSON document instead of the text report |
| `--jobs N` | files parsed at once (default 4) |

`--categories`, `--plus` and `--validation` work as for [`load`](load.md#options).

## Safety

- A folder with no entry files changes nothing.
- More removals than 1/20 of the folder's entries (and at least 100) stop the run; `--allow-many-removals` lets it go on.
- Each file loads in its own transaction; a file that fails is listed and its entry left as it was.
- One sync per schema at a time (an advisory lock); a second exits with code 2.
- Ctrl-C stops after the current file; the next run carries on.

## The record

| Table | One row per |
| --- | --- |
| `zmine_sync_run` | run: folder, start and end, counts, what was compared, what rsync fetched |
| `zmine_sync_change` | entry changed in a run: `added`, `updated`, `removed` or `failed`, with the file |
| `zmine_block_source` | loaded entry: the file it came from, its size and time |

```sql
-- What did the last run do?
select action, count(*) from zmine_sync_change
where sync_id = (select max(sync_id) from zmine_sync_run)
group by action;
```

The [GUI's Operations page](gui.md#operations) shows the same record and can start a sync.
