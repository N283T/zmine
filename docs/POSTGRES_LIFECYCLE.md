# Provisional PostgreSQL lifecycle contract

Status: **schema version 29 implemented; schema changes are applied by rebuilding, auxiliary objects are replaced in place**.

## Schema ownership and versioning

`zmine_schema_metadata` contains the single supported schema version. Every
schema creation, import, replacement, and provenance write verifies that exact
version, together with the layout and the category selection the schema was
created with.
An existing zmine-shaped database without metadata and a database with an
unknown version both fail closed. A current-version metadata row with
missing tables is treated as an incomplete/corrupt layout rather than silently
repaired; the executable never guesses a migration.
The target schema is the one `load --schema NAME` names, created if
missing, or else the connection's current schema. At transaction start, the
sink pins unqualified SQL to that target schema and verifies that no resolved `zmine_*` relation comes from a
different search-path or temporary namespace. A temporary, `pg_catalog`, or
`information_schema` current target is rejected before DDL.

## Schema changes

The policy is **rebuild, not migrate**. Any change to the table layout
increments the schema version, and a binary accepts exactly one version.
Version 10 and earlier databases are rejected by the current binary. There is
no in-place upgrade command and no ordered migration system, by decision
rather than omission.

The reason is that a zmine database is derived data. Every block, selected
record, and summary can be reproduced by loading the same PDBx/mmCIF inputs
again with the same profile, so an upgrade path would only duplicate what
`zmine load` already does while adding commands and per-change SQL to
maintain. The one thing a rebuild does not reproduce is the import history in
`zmine_import_run`, `zmine_import_run_block`, and `zmine_import_warning`:
run identifiers, timestamps, and replaced-block mappings start over.

To rebuild, drop every `zmine_*` table and every category table in the target
schema, or point the load at a new empty schema or database, and load the
inputs again. The category tables of a schema are the names listed, separated
by commas, in `zmine_schema_metadata.categories`. zmine has no
command that drops an older-version layout; that step is done with PostgreSQL
tools.

This policy is to be revisited when either holds:

- rebuilding the intended corpus takes longer than is acceptable for a schema
  change; or
- the database holds data that cannot be reproduced from the inputs, such as
  enrichment records produced by other tools.

Until then a schema version carries no compatibility promise beyond failing
closed, and new derived fields can be added at the cost of a rebuild.

### Auxiliary objects

Some objects depend on nothing a load writes, so a rebuild would only write
them again. They are **auxiliary objects**, and they are kept apart from the
schema version: every `load` and `sync` that opens a schema of the current
version compares a SHA-256 digest of the statements that make each set with
the digest stored for it in `zmine_auxiliary`, and when the two differ it
removes the set and makes it again, in the same transaction and under the
same lock as the rest of the run. A schema of the current version that lacks
them gets them the same way. A change to an auxiliary set therefore needs no
new schema version and no rebuild; the next load or sync applies it, in well
under a second for the complete mirror.

| `auxiliary_key` | What the set holds |
| --- | --- |
| `dictionary` | the dictionary tables, and the comments on the tables of the selected categories and on their columns ([`DICTIONARY_TABLES.md`](DICTIONARY_TABLES.md)); the old comments are removed before the new ones are written |

An object belongs here only if making it reads no table a load writes and no
other object reads it in a way a load depends on. Views over category or
summary tables, indexes, and functions stay part of the schema version for
now.

`zmine serve` never writes, so it shows a schema's auxiliary objects as the
last load or sync left them. `sync --dry-run` opens the schema as a sync
does and so applies a change without loading anything.

For scale: on 2026-10-09 one rebuild of the complete local legacy mirror
(250,059 entries, 80.6 GiB compressed) with the default category set took 23
minutes with eight jobs on one workstation and produced a 26.6 GB database.
Without category tables it took 12 minutes and 1.6 GB on 2026-10-08. The conditions and caveats are in
[`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-load-observation).

Version 6 stored the version-5 facts under one naming rule. It renamed tables
and columns, moved the atom-site summary and the non-polymer inventory into
their own tables, and added the missing consistency constraints. Version 7
added the case-insensitive block-name uniqueness described below. Version 8
stores each resolved profile once in `zmine_profile` instead of in every run
row, and indexes `zmine_block.current_run_id`. None of those adds a derived
field. Version 9 adds the sheet-order sense columns to
`zmine_secondary_structure_summary` for profile `core-summary-v4`. Version 10
adds one table per selected mmCIF category and records the selection in
`zmine_schema_metadata.categories`. Version 11 removes the foreign key from
the category tables to `zmine_block`. Version 12 removes the four hand-wired
record tables (`zmine_entry`, `zmine_struct`, `zmine_entity`,
`zmine_struct_asym`), which the category tables `entry`, `struct`, `entity`,
and `struct_asym` replace. Version 13 adds `block_name`, `data_name`, and
`occurrences` to `zmine_import_warning` for the first warning producers.
Version 14 declares the category keys as primary keys. Version 15 makes the
lower-case `pdbid` the entry key of every table: `zmine_block`, the summary
tables, and `zmine_import_warning` are keyed by it instead of by the block
name as written, which `zmine_block.block_name` keeps. Version 16 adds the
layout to `zmine_schema_metadata` and the chem layout described below.
Version 17 adds `zmine_chem_smiles` and `zmine_chem_smiles_import` to the
chem layout. Version 18 adds the view `zmine_compound`. Version 19 adds
`zmine_chem_mol`, which `import-smiles` rebuilds when the RDKit cartridge
is installed. Version 20 adds `zmine_block.content_digest` and the `sync`
policy. Version 21 replaces the summary tables with those of
[`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md) and turns
the category inventories into views. Version 22 keys an entry by its
four-character PDB ID whichever form its block name has, adds
`zmine_block.extended_pdbid`, and adds the function `zmine_pdbid`. Version 23 records the input file in `zmine_import_run`
(`source_path`, `source_size`, `source_modified_at`) and adds the view
`zmine_block_source`. Version 24 adds `zmine_sync_run` and
`zmine_sync_change`, the record of `zmine sync` ([`SYNC.md`](SYNC.md)).
Version 25 adds `zmine_import_run_file`, the validation reports and plus
files merged into a run's blocks, which `sync` compares as well. Version 26
has the chem load compute the SMILES itself with zchem: `zmine_chem_smiles`
loses `sanitized` and `import_id` and gains `warnings`,
`zmine_chem_smiles_import` and `import-smiles` are gone, and
`zmine_chem_mol` is kept by `load` with the zchem extension instead of the
RDKit cartridge. Version 27 adds the dictionary tables `zmine_dictionary`,
`zmine_dictionary_group`, `zmine_dictionary_category`,
`zmine_dictionary_item`, and `zmine_dictionary_link` to both layouts, and
comments on the selected category tables
([`DICTIONARY_TABLES.md`](DICTIONARY_TABLES.md)). Version 28 adds
`zmine_chem_descriptor` to the chem layout, the descriptors zchem computes
from each component's molecule ([`CHEM_DOMAIN.md`](CHEM_DOMAIN.md)).
Version 29 adds `compare`, `fetch_source`, `fetched_files`,
`fetched_bytes`, and `fetch_deleted` to `zmine_sync_run`
([`SYNC.md`](SYNC.md#the-record-of-what-changed)).
Version 28 and earlier databases are rejected.

## Layouts

A schema holds one of two layouts, chosen by the profile of the load that
creates it and stored in `zmine_schema_metadata.layout`. A load whose profile
has the other layout is refused with `LayoutMismatch`.

| Layout | Profile | Block key column | Block key value | Summary tables |
| --- | --- | --- | --- | --- |
| `entry` | `core-summary-v6` | `pdbid` | the entry key of the block name (see [Block identity](#block-identity)) | yes |
| `chem` | `chem-v1` | `block_id` | the block name as written | none |

The chem layout holds the chemistry reference data (`CHEM_DOMAIN.md`).
Everything below that names `pdbid` applies to it with `block_id`, except
that it has no summary tables and that `pdbx_chem_comp_audit` has an index
on `block_id` instead of a primary key, because two CCD components break its
key with dates the `date` type rejects. A chem schema whose selection has
`chem_comp` and `pdbx_reference_molecule` also has the view
`zmine_prd_component` and `zmine_compound`, which `dropSchema` drops first. Instead of the summary
tables a chem layout has `zmine_chem_smiles`, one canonical SMILES per
component block, written and deleted with the block, and, when the
database has the zchem extension, `zmine_chem_mol`, which every load brings
up to date after its inputs (`CHEM_DOMAIN.md#smiles`). Entry and chem schemas are separate
PostgreSQL schemas; nothing links them but the ids queries join on.

## Tables

| Kind | Tables |
| --- | --- |
| lifecycle | `zmine_schema_metadata`, `zmine_profile`, `zmine_import_run`, `zmine_import_run_block`, `zmine_import_warning`, and the view `zmine_block_source` |
| block identity | `zmine_block` |
| derived summaries | `zmine_atom_site_summary`, `zmine_chain_summary`, `zmine_entity_summary`, `zmine_assembly_summary`, `zmine_assembly_entity`, `zmine_atom_site_element`, and the views below |
| dictionary (auxiliary) | `zmine_dictionary`, `zmine_dictionary_group`, `zmine_dictionary_category`, `zmine_dictionary_item`, `zmine_dictionary_link` ([`DICTIONARY_TABLES.md`](DICTIONARY_TABLES.md)), and `zmine_auxiliary`, the digest of each auxiliary set ([Auxiliary objects](#auxiliary-objects)) |
| sync record (entry layout) | `zmine_sync_run`, `zmine_sync_change` ([`SYNC.md`](SYNC.md#the-record-of-what-changed)) |
| selected mmCIF categories | one table per selected category, named after it, for example `entity` or `struct_conn` |

`zmine_block` holds only the entry key `pdbid`, the extended PDB ID
`extended_pdbid`, the block name as written, its load-stream ordinal, its
content digest, and the run that produced its current contents.
Every other `zmine_*` data table is cascade-owned by its block through
`pdbid`. Category tables belong to their block through `pdbid` without a
foreign key; see below.

### Category tables

A selected category has a table with the category's name in lower case, and
no prefix. zmine's own tables keep the `zmine_` prefix, which no mmCIF
category has.

- `pdbid text not null` is the entry key, the same value as
  `zmine_block.pdbid`: the four-character PDB ID in lower case when the
  entry has one (see [Block identity](#block-identity)). It is lower case
  because PDB identifiers are case-insensitive and both the archive's file
  names and PDBj's Mine write them in lower case. Items that repeat the
  entry identifier inside the data, such as `entry.id` and
  `struct.entry_id`, keep the file's spelling: upper case in the current
  PDB archive and the extended ID (`pdb_00001abc`) in the beta archive, so
  they differ from `pdbid`. Tables are joined on `pdbid`.
- The primary key is `pdbid` followed by the columns of the dictionary's
  category key, for example `(pdbid, id)` for `entity`. Its index is the
  table's only index and also serves lookups by `pdbid`. Every entry of the
  PDB archive satisfies every category key
  ([`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-key-survey)).
- Seventeen categories have a key item of the dictionary's free-text type
  `text`, among them `pdbx_struct_assembly_gen`, whose `asym_id_list`
  reaches 24 KB in the archive. PostgreSQL cannot index values of that size,
  so these tables have no primary key and a plain index on `pdbid` instead.
- An input with a row that repeats a category key, lacks a key item, or has
  `.`, `?`, or a rejected value in one is rejected whole: the COPY fails,
  the input's transaction rolls back, and the load reports a database error
  with PostgreSQL's message. A key value too long to index fails the same
  way.
- `pdbid` has no foreign key to `zmine_block`. The check a foreign key adds
  to every inserted row doubled the load time of a sample with every
  category selected
  ([`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#category-load-calibration)). zmine
  writes category rows only in the transaction that writes their block, and
  a replacement deletes the old block's rows from every selected category
  table by its `pdbid`. Someone who deletes a row of `zmine_block` by hand
  must delete that entry's category rows too.
- Every item of the category in the catalog is a nullable column, in
  dictionary order, named and typed as in [`CATALOG.md`](CATALOG.md):
  `text`, `bigint`, `double precision`, `date`, or `boolean`. Four
  `pdbx_dcc_*` categories have an item itself named `pdbid`; it is stored as
  `pdbid_item`.
- CIF `.` and `?` are NULL, and so is an item the block did not report.
  Provisionally, a value that does not fit its column type is NULL too.
- There is no ordinal column: rows are identified by their key, not by
  their position in the file.
- A category the block does not report has no rows for it. A table that
  exists and has no row for a block therefore means "not reported".

All identifiers are quoted in the statements zmine issues. In queries only
six columns need quotes, because they are reserved words: `end`, `group`,
`offset`, and `order`.

### One selection per schema

The selection is fixed when the schema is created and stored, as the
category names in catalog order separated by commas, in
`zmine_schema_metadata.categories`. Every later schema check and import
compares its own selection with the stored one and fails with
`CategorySelectionMismatch`, changing nothing, when they differ. Changing the
selection is a schema change and is applied by rebuilding.

This is deliberately the strict choice. Adding a table to a loaded schema
would leave earlier blocks without rows in it, indistinguishable from blocks
that do not report the category. It can be relaxed later; a relaxed rule
could not be tightened without invalidating databases.

Category tables are created with a plain `create table`. If the target
schema already has a relation with the name of a selected category, schema
creation fails and creates nothing; an existing relation is never adopted.
A current-version layout in which a selected category table is missing is
incomplete and is not repaired.

### Summary table and column names

Summary tables and columns are named after the result types and fields of
`src/summary/structure.zig`, which the inspect JSON document uses as well,
so that one name identifies a fact on every surface. Their definitions are
in [`STRUCTURE_SUMMARY_CONTRACT.md`](STRUCTURE_SUMMARY_CONTRACT.md).

| Table | One row per | Key after `pdbid` |
| --- | --- | --- |
| `zmine_atom_site_summary` | block with `atom_site` | none |
| `zmine_chain_summary` | chain (`label_asym_id`) | `label_asym_id` |
| `zmine_entity_summary` | entity | `entity_id` |
| `zmine_assembly_summary` | assembly | `assembly_id` |
| `zmine_assembly_entity` | entity of an assembly | `assembly_id`, `entity_id` |
| `zmine_atom_site_element` | element | `type_symbol` |

`zmine_atom_site_summary` columns are the resolved profile's
`atom_site.<column>` derived-field names. Every table references
`zmine_block(pdbid)` with `on delete cascade`, except
`zmine_assembly_entity`, which references its assembly row. Counts are
`bigint`, means `double precision`, and check constraints enforce the
orderings and couplings the contract implies: a part never exceeds its
whole, a null value is null together with the values derived alongside it,
and a mean is finite.

### Views

An entry schema always has `zmine_composition_summary` and
`zmine_chain_completeness`, which read only the summary tables. The views
`zmine_struct_conn_summary`, `zmine_struct_conn_edge`, and
`zmine_secondary_structure_summary` read category tables; each exists only
in a schema whose selection loads every category it reads, and
`dropSchema` drops them before the category tables.

## Block identity

A live block is identified by `pdbid`, the entry key of its CIF data block
name, which ingestion computes once per block (`src/pdb_id.zig`):

| Block name | `pdbid` | `extended_pdbid` |
| --- | --- | --- |
| a four-character PDB ID, a digit 1-9 and three letters or digits (`1ABC`) | the ID in lower case (`1abc`) | `pdb_0000` and the key (`pdb_00001abc`) |
| an extended PDB ID with a four-character ID inside (`pdb_00001abc`) | that ID (`1abc`) | the name in lower case |
| any other extended PDB ID, `pdb_` and eight letters or digits (`pdb_00012abc`) | the name in lower case | the name in lower case |
| anything else | the name with ASCII letters lower-cased, every other byte unchanged | NULL |

wwPDB is extending PDB IDs to the `pdb_` form. The beta archive
(`https://www.wwpdb.org/ftp/pdb-beta-ftp-sites`), which is to replace the
current archive, uses it for file names, data block names, and `entry_id`
items; IDs issued once the four-character ones run out will have only that
form. Keying by the four-character ID gives an entry the same key from
either archive and keeps the IDs people already use, and recording the
extended ID beside it lets either form be looked up. CIF block codes are
case-insensitive, so names that differ only in ASCII letter case are the
same block as well.

`zmine_pdbid(id text)` maps either form, in any letter case and with
surrounding blanks, to the key, so `where pdbid = zmine_pdbid('PDB_00001ABC')`
finds `1abc`. It folds letters with PostgreSQL's `lower`, which agrees with
the ingest folding on PDB IDs; for other names it may also fold non-ASCII
letters. `extended_pdbid` is unique and is checked to be either `pdbid`
itself or `pdb_0000` and `pdbid`.

`zmine_block.pdbid` is the primary key, and every summary table references
it. That primary key is what enforces the case-insensitive identity; there is
no separate index on a folded name. `zmine_block.block_name` keeps the name
with the letter case of the input that produced the current contents, and
nothing references it.

`_entry.id` is stored only as a column of the `entry` category table, when
that category is selected, and is not part of the identity. Apart from the
letter case and the two PDB ID forms, zmine does not normalize identifiers.
Two blocks of one input that name the same entry in the two forms have one
key, so the second fails the import as a duplicate.

Within one input the parser rejects a repeated block name before any database
work. A manifest load can write several inputs in one transaction; two of
them with the same key fail it, also under `replace`, and the load then
writes its inputs one transaction each, in manifest order, so the later
input fails under `error` and wins under `replace`.

## Duplicate blocks

The conflict policy is named `on_conflict` in the CLI option, the JSON output,
the sink options, and `zmine_import_run.on_conflict`. The default policy is
`error`: the primary key of `zmine_block` rejects a second import of the same
`pdbid`, whatever the letter case of the block name. The import layer also
provides `replace`. Replacement deletes the existing block with the new
block's `pdbid`, its cascade-owned records, and its rows in every selected
category table, then performs the same binary COPY insertion in one
PostgreSQL transaction, so `zmine_block.block_name` takes the new input's
spelling. Any COPY or constraint failure rolls the transaction back and
restores the complete previous block.

Replacement is whole-block replacement, not a field merge. It is also
unconditional: no source revision or timestamp is compared, and the last
committed import of a block defines its contents. Deciding which source should
win is the caller's responsibility, exercised through what is loaded and in
which order. A revision-aware policy would need revision items in a new
profile version and is not part of this schema version.

The deletes of an input run as one statement per table over all the keys
being replaced, so replacing the 49,613 blocks of the CCD takes 48 seconds.

`sync`, for chem layouts, compares `zmine_block.content_digest`, the SHA-256
of a block's key and of everything its category tables store, with the
digest of each block of the input. A block written last from the same
source path with an equal digest is left alone; any other block of the
input is replaced or inserted; blocks written last from that source path
that the input no longer has are deleted. The source path is the input's
identity, so a moved file is a new source. Entry layouts refuse `sync`
because their summaries are not part of the digest.

## Concurrent writers

Every write transaction (schema creation, drop, and import) locks the
`zmine_schema_metadata` row with `SELECT ... FOR UPDATE` while it verifies the
schema version, and holds the lock until it commits or rolls back. Writers to
one zmine schema therefore run one at a time, in the order they acquire the
lock, and readers are not blocked. Two processes loading the same block under
`replace` each commit a complete block and the later commit wins; under
`error` the later one fails cleanly.

zmine sets no lock timeout. A waiting writer blocks until the lock is free
unless the session or server configures `lock_timeout`, in which case the
import fails as a database error and changes nothing.

## Import provenance and warnings

`zmine_import_run` represents one successfully committed input import,
also when a manifest load committed it in a transaction with other inputs. It
records the input source, paired nullable manifest source and input ordinal,
conflict policy, the resolved profile it used, tool identity/version, schema
version, and database timestamp. Single-file loads store both manifest fields
as null; manifest loads store both. A failed transaction leaves no run row;
run existence is therefore the committed status rather than a caller-supplied
status string.

The CLI also records the file it read, as it found it when it opened it:
`source_path`, the absolute path, made absolute against the working
directory and lexically normalized without resolving symbolic links;
`source_size` in bytes; and `source_modified_at`, the file's modification
time truncated to microseconds. The three are null together, for results
that did not come from a file. `source` keeps the path as given.

`zmine_block_source` shows, for every live block, its key (and in an entry
layout `extended_pdbid`), `block_name`, the three file columns of the run
that produced its current contents, that run's `recorded_at` as
`loaded_at`, and `run_id`. It answers "which file is this entry from, how
old was that file, and when was it loaded" without a join:

```sql
select source_path, source_modified_at, loaded_at
from zmine_block_source where pdbid = zmine_pdbid('pdb_00001crn');
```

`zmine_import_run_file` (entry layout) lists the other files whose rows
the run merged into its blocks: `role` (`validation` or `plus`), the
absolute `path`, `size`, and `modified_at`, recorded the same way.

`zmine_profile` holds each distinct resolved profile once: its name, the
complete validated JSON, and `profile_digest`. Runs reference it through
`profile_id`. The digest is the lowercase hexadecimal SHA-256 of the canonical
JSON, the bytes `zmine profile show` prints without the trailing newline, so
the profile behind a run can be checked against a binary and compared between
databases. Identity is by content, not by name: a profile name that resolves
to a different record gets its own row. The first run that uses a profile
inserts it in the same transaction as the run.

`zmine_import_run_block` retains every source-block name as written, its
`source_block_ordinal`, and its `block_ordinal` for that run. It is historical
and is not deleted when a later run replaces the current block; it has no
`pdbid` column.
`zmine_block.current_run_id` stores the run that produced its current
contents. Consequently a replacement keeps both historical run/block mappings
while the live block points only to the new run.

Source-block ordinals restart at zero for each input. `block_ordinal` is the
zero-based attempted position in the CLI load stream and has the same meaning
in `zmine_block` and `zmine_import_run_block`; a failed manifest input reserves
its attempted positions, so later committed ordinals may have gaps.
Single-file loading starts at zero.

The storage API accepts a profile name, resolves it through the executable
profile catalog, and writes that catalog's canonical complete JSON; callers
cannot supply an abbreviated or contradictory profile document.

`zmine_import_warning` stores the warnings of a run in order. A warning has a
`code`, a `message`, the `pdbid` of the block it is about (NULL for the input
as a whole), the mmCIF `data_name` it is about if any, the number of
`occurrences`, and the one-based `line_number`/`column_number` of the first
occurrence when it has a position. Run and warning rows are written together
with block replacement/insertion in the same transaction, using binary COPY
for warning and run-block batches.

A load produces a warning, and still loads the input, for:

| Code | Meaning | `data_name` | Position |
| --- | --- | --- | --- |
| `invalid_integer`, `integer_out_of_range`, `invalid_float`, `invalid_date`, `invalid_boolean`, `invalid_text` | values of one item of one block did not fit the item's column type and were stored as NULL | the item, as `_category.item` in dictionary spelling | the first such value |
| `duplicate_rows` | rows of one category of one block repeated an earlier row of the same loop exactly, as stored, and were not stored | none; the message names the category | none |
| `undefined_data_name` | a data name that the mmCIF dictionary does not define was not stored | the name as first written | none |

There is one warning per item and reason per block, with `occurrences`
counting the values, one per category per block with duplicate rows, with
`occurrences` counting the rows dropped, and one per undefined name per block, with
`occurrences` counting its scalar items and loop headers. The message of a
type warning ends with the first rejected value, cut to 64 source bytes and
with non-printable bytes shown as `\xNN`. A data name of a category that is
in the dictionary but not selected is not examined and produces nothing. The
PDB archive produced no warning of either kind in the survey of 2026-10-09.
Duplicate rows are dropped only in categories with a key, and only when the
whole row matches: integers and other typed values compare as stored, so
`1` and `01` match, and text compares by exact bytes. Rows that share a key
but differ elsewhere are kept and the load fails on the key, as before. The
first full-archive load of 2026-12-01 found one such input: the validation
report of 3zw1 lists the `pdbx_vrpt_asym` row of chain E four times.

The parser and the summaries still report what they reject as fatal
diagnostics, not as warnings. The sink API also accepts warnings from its
caller, which the CLI does not use.

Single-file load commits all source blocks as one run. Manifest load commits
one parsed input at a time, preserving input order and bounded parsing. If any
block or warning in that input fails, its run, warnings, run-block mappings,
and all block changes roll back together. Earlier successful manifest inputs
remain committed and later inputs continue.

## Run history growth and pruning

History is kept until someone removes it. Each committed input adds one
`zmine_import_run` row and one `zmine_import_run_block` row per block, and
`replace` does not delete the runs it supersedes. In the full-mirror load a
run cost about 340 bytes including its index, with a 62-byte input path and a
manifest path of about 140 bytes, plus about 125 bytes of block mapping per
block. A thousand replaced entries therefore add roughly half a megabyte.

zmine has no retention setting and no prune command. Runs that no live block
points to can be removed with:

```sql
delete from zmine_import_run r
where not exists (
    select 1 from zmine_block b where b.current_run_id = r.run_id
);
```

Their block mappings and warnings are removed by cascade. A run that produced
a live block cannot be deleted, because `zmine_block.current_run_id`
references it, and stored profiles are untouched. Run the statement while no
load is in progress; it does not take the writer lock described above.

## Tested failure behavior

- unknown schema versions reject writes without changing metadata or data,
  including a layout from before the selection was stored;
- a selection other than the stored one rejects schema checks and imports
  without changing anything;
- a relation named like a selected category makes schema creation fail and
  create nothing, and a missing category table makes the layout incomplete;
- replacing a block removes its rows from every category table, a failed
  duplicate import leaves them in place, and a replacement that fails after
  deleting them restores them;
- an input that repeats a category key, or lacks a key item, is rejected
  whole and leaves the database unchanged;
- dropping the schema removes the category tables it was created with;
- unversioned, incomplete, and cross-namespace layouts fail without being
  adopted or repaired;
- duplicate `error` preserves the original block;
- successful `replace` removes obsolete child records;
- successful replacement preserves historical run/block provenance while the
  current block points to the replacement run;
- failed replacement restores the previous parent, children, and current-run
  link without leaving a run row;
- a block that does not report `atom_site` has no atom-site summary row but
  keeps every non-atom summary row;
- a block name differing only in letter case is rejected under `error` and
  replaces the existing block under `replace`, after which `block_name` holds
  the new spelling and `pdbid` is unchanged;
- a block named in upper case has the lower-case `pdbid` in its category
  tables, summary tables, and warnings, and is found by it;
- an import waits for another writer's metadata-row lock and fails without
  changes when `lock_timeout` expires;
- runs made with one resolved profile share one `zmine_profile` row whose
  digest matches the binary's canonical JSON;
- the prune statement removes exactly the runs no live block points to, with
  their mappings, and deleting a run that owns a live block fails;
- inconsistent atom-site and non-atom summary rows are rejected by check
  constraints; and
- a value that does not fit its column type and an undefined data name each
  become one warning of the run, with the block's `pdbid`, data name, count,
  and first position;
- zero-warning and located/unlocated warning records round-trip through a real
  Pixi-provided PostgreSQL server.
