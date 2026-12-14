# Category catalog

> [!NOTE]
> The user guide is on the website: [Categories](https://n283t.github.io/zmine/docs/categories/). This file is
> the design record behind it: decisions, details, and measurements.

Status: **generated and tested. Selected categories are collected, typed,
and loaded into one table each from it**.

The catalog lists every PDBx/mmCIF category and item, the key items of each
category, and how zmine stores each item. It is the basis for loading any
category the user selects into its own table, instead of wiring items into
the code one by one.

## Source and regeneration

The catalog is generated from the PDBx/mmCIF dictionary and committed. The
build uses the committed file and needs neither the dictionary nor Python.

- Dictionary: `mmcif_pdbx.dic` version 5.410, 604 categories and 6,766
  items.
- Extension: `mmcif_pdbx_vrpt.dic` version 0.071, the validation reports,
  which adds the 65 `pdbx_vrpt_*` categories and their 553 items
  ([`VALIDATION_REPORTS.md`](VALIDATION_REPORTS.md)). An extension adds only
  categories the main dictionary does not define.
- Input files: PDBj's mmJSON renderings, `mmcif_pdbx.json.gz` and
  `mmcif_pdbx_vrpt.json.gz`, published under
  `https://data.pdbj.org/pdbjplus/dictionaries/`. Their SHA-256 are
  recorded at the top of the generated file.
- Result: 669 categories and 7,319 items.

```sh
python3 tools/catalog/generate_catalog.py /path/to/mmcif_pdbx.json.gz \
    /path/to/mmcif_pdbx_vrpt.json.gz > src/catalog/generated.zig
```

The same dictionaries give the descriptions, units, enumerated values,
category groups, and links between categories that every schema stores in
its dictionary tables (`DICTIONARY_TABLES.md`) and that `zmine serve` shows
(`GUI.md`):

```sh
python3 tools/catalog/generate_dictionary.py /path/to/mmcif_pdbx.json.gz \
    /path/to/mmcif_pdbx_vrpt.json.gz > src/catalog/dictionary.json
```

`src/catalog/generated.zig` and `src/catalog/dictionary.json` are
generated and must not be edited.
`src/catalog.zig` is handwritten: the types, case-insensitive lookup of
categories and items, and the tests that check the generated data.

## Names

| mmCIF | zmine | Rule |
| --- | --- | --- |
| category `entity_poly` | table `entity_poly` | the category name in lower case |
| item `_entity_poly.type` | column `type` | the item name in lower case |
| item `_atom_site_anisotrop.U[1][1]` | column `u11` | matrix brackets are dropped, as Mine does |
| item `_symmetry.space_group_name_H-M` | column `space_group_name_h_m` | any other character outside `[a-z0-9_]` becomes `_` |

The entry key of every category table is the column `pdbid`, the entry key
of the data block name: the four-character PDB ID in lower case when there
is one, whether the name is `1ABC` or `pdb_00001abc`
([`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#block-identity)). Four `pdbx_dcc_*` categories have an item of that name;
its column is `pdbid_item`.

Every table and column name matches `[a-z0-9_]+` and fits PostgreSQL's
63-byte identifier limit, so none needs quoting for its spelling. Six
columns are PostgreSQL reserved words (`end`, `group`, `offset`, and `order`
in various categories) and still need quotes in a query. The
generator fails if two items of one category would get the same column name;
none do. Lookup by mmCIF name ignores ASCII letter case, because mmCIF data
names are case-insensitive.

Compatibility with SQL written for Mine is not a goal. Mine keeps mmCIF
letter case and hyphens in column names, which is why its columns need
quoting.

## Types

The dictionary gives each item a type code. zmine maps the code to a column
type and stores everything else as text.

| Dictionary type code | Column type | Intended PostgreSQL type |
| --- | --- | --- |
| `int`, `positive_int` | integer | `bigint` |
| `float` | float | `double precision` |
| `yyyy-mm-dd` | date | `date` |
| `boolean` (`YES` or `NO`) | boolean | `boolean` |
| every other code | text | `text` |

An item that states no type of its own takes the type of the parent item it
is linked to. After that, no item is left without a type.

Deliberately text: the range codes `int-range` and `float-range`, whose
values may be one number or `low-high`, and the date-time codes
`yyyy-mm-dd:hh:mm` and `yyyy-mm-dd:hh:mm-flex`.

The owner decided on 2026-10-09 to keep the date-time codes as text. Of the
44 items that have them, two occur in the archive, and a scan of all 250,059
entries with Gemmi found no value with a time:

| Item | Value | Count |
| --- | --- | ---: |
| `diffrn_detector.pdbx_collection_date` | `yyyy-mm-dd` | 188,726 |
| | `.` or `?` | 9,895 |
| | `yyyy-mm` | 2,125 |
| | `yyyy` | 258 |
| `pdbx_database_pdb_obs_spr.date` | `yyyy-mm-dd` | 3,590 |

A date column would turn the 2,383 partial dates into NULL. As text nothing
is lost, and because the values are zero-padded ISO dates, comparison and
ordering as text give the chronological result.

## Collected rows

With a category selection, ingestion keeps the rows of the selected
categories of each data block (`src/category/`). Every category of the
catalog can be selected except `atom_site`, which is read as a stream and
summarized instead.

- A row starts with the entry key `pdbid` and then has one field per item
  the block reported for that category.
- CIF `.` and `?` both become NULL. A quoted `'?'` is a present value.
- A category reported as scalar items is one row. A category reported in
  several loops, or as scalar items and a loop, yields one group of rows per
  appearance, each with its own item list.
- A loop may mix categories; each gets its own rows.
- A data name repeated within a loop, or repeated as a scalar item within a
  block, keeps its first occurrence.
- A data name that the catalog does not define is not stored. It is
  recorded and becomes a load warning, unless its category is in the catalog
  and not selected.

Rows are held in PostgreSQL's binary COPY tuple layout, so that they can be
sent to the database unchanged and their memory use is the sum of their
bytes.

### Typed values

| Column type | Accepted text | Stored as |
| --- | --- | --- |
| text | valid UTF-8 without a NUL byte | the bytes |
| integer | an optional `+` or `-` and decimal digits, within 64 bits | `bigint` |
| float | the PDBx float construct, finite as binary64; a parenthesized standard uncertainty is dropped | `double precision` |
| date | `yyyy-mm-dd` with a four-digit year and two-digit month and day, a calendar date | `date` |
| boolean | `YES` or `NO` | `boolean` |

A present value that does not fit its column type is stored as NULL, and
the load records a warning per item with the count and the position and text
of the first such value
([`POSTGRES_LIFECYCLE.md`](POSTGRES_LIFECYCLE.md#import-provenance-and-warnings)).
The entry is still loaded. The owner chose this over rejecting the entry on
2026-10-09: the archive has no such value, so the rule matters for other
inputs, where one odd value should not cost the whole entry.

The dictionary's `yyyy-mm-dd` pattern also allows a two-digit year and a
one-digit month or day. No such date occurs in the archive, and they are
rejected like any other value that does not fit.

## Survey

`zmine survey --manifest FILE` parses every input with all categories
selected and prints one JSON document: for each category the blocks, rows,
and bytes it accounts for, its largest block, and the rows that break the
category key, for each item the rows, stored values, and rejected values
with an example, and the data names the catalog does not define. It writes nothing to a database. The format is in
[`CLI_CONTRACT.md`](CLI_CONTRACT.md#survey).

On the five committed fixtures and on a 100-entry sample of the local mirror
the category rows, item rows, and non-null counts equal those counted
independently with Gemmi 0.7.5 (174 categories and 2,096 items in the
sample), with no rejected value and no undefined data name.

Over the complete local mirror on 2026-10-09, 232 categories and 2,604 items
occur in 1.47 billion rows, no value was rejected for its column type, and
no data name was undefined. The numbers are in
[`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-category-survey).

## Default set

Without a selection file, and as the set a selection file starts from, zmine
loads every category that occurs in the PDB archive except these eight:

| Excluded category | Rows in the archive | GiB as tuples | Why |
| --- | ---: | ---: | --- |
| `atom_site_anisotrop` | 497,204,917 | 72.88 | one row per atom |
| `pdbx_poly_seq_scheme` | 313,920,755 | 26.78 | one row per polymer residue |
| `entity_poly_seq` | 157,841,743 | 5.74 | one row per sequence position; `entity_poly` has the sequence as one string |
| `pdbx_nonpoly_scheme` | 63,563,268 | 4.20 | one row per non-polymer residue, waters included |
| `pdbx_unobs_or_zero_occ_residues` | 42,601,802 | 3.89 | one row per unobserved residue |
| `pdbx_unobs_or_zero_occ_atoms` | 31,823,628 | 3.41 | one row per unobserved atom |
| `chem_comp_atom` | 108,666,217 | 5.10 | each entry's copy of its components' atoms |
| `chem_comp_bond` | 105,294,475 | 5.84 | each entry's copy of its components' bonds |

That leaves 224 categories, 149 million rows and 19.3 GiB of the archive's
1.47 billion rows and 147.2 GiB. The eight are loaded on request by adding
them in a selection file. Categories of the dictionary that the archive does
not use are not in the default set either, so that a default database has no
table that is always empty; `+*` adds them.

The default set also has 25 validation-report categories, those whose rows
are per entry, model, or entity, for 249 categories in all. The report's
per-residue and per-outlier listings are left out by the same rule as the
eight above ([`VALIDATION_REPORTS.md`](VALIDATION_REPORTS.md#which-categories-are-loaded)).

The list is `src/category/default_set.zig`, generated from survey documents
and committed:

```sh
python3 tools/catalog/generate_default_set.py a.json b.json c.json \
    > src/category/default_set.zig
```

It was generated from the survey of 250,059 entries on 2026-10-09
([`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-category-survey)). A
category that first appears in a later archive release is not in the default
set until the list is regenerated.

## Keys

Each category records the columns of the dictionary's category key. Together
with the entry identifier they are the primary key of the category's table.

Over the complete local mirror on 2026-10-09, no row of any of the 232
occurring categories broke its key: the key items were always reported,
never `.` or `?`, and unique within the entry
([`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-key-survey)).

`Category.keyIsIndexable` is false for the seventeen categories whose key has
an item of the dictionary type `text`. That type has no bounded length, and
PostgreSQL's B-tree refuses index entries above about 2.7 KB. In the archive
only `pdbx_struct_assembly_gen` exceeds it, with keys up to 24,833 bytes;
the largest key of any other category is 148 bytes. Those seventeen tables
have no primary key.

## Comparison with Mine

The original Mine definition for PDB entries, `pdbj.def.yml` from
`https://data.pdbj.org/pdbjplus/mine2/schemas/`, was compared with the
catalog on 2026-10-09:

- Mine has 264 tables. 238 are dictionary categories. The other 26 are
  `brief_summary`, 18 `*_pdbmlplus` and 4 `*_pdbjplus` tables that PDBj
  derives, and 3 categories that dictionary 5.410 does not contain
  (`pdbx_exptl_subtype`, `pdbx_exptl_crystal_process`, `pdbx_diffrn_ed`).
- In those 238 tables Mine has 1,129 columns besides `pdbid`. All but three
  (`diffrn_measurement.pdbx_angle_end`,
  `diffrn_measurement.pdbx_exposure_time_per_image`, and
  `diffrn_measurement.method_precession`) are items of the dictionary. The
  dictionary defines 3,147 items for the same categories, so Mine carries
  about a third of them.
- Column types agree for every shared column but one, which Mine stores as
  `timestamp with time zone` and the catalog as text.
- Where Mine declares a primary key, in 131 of the 238 tables, it is `pdbid`
  plus exactly the dictionary's category key. The other 107 have none.

So a catalog derived from the dictionary reproduces Mine's types and keys
and also covers the 366 categories Mine does not have.
