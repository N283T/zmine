# Category catalog

Status: **generated and tested. Selected categories are collected, typed,
and loaded into one table each from it**.

The catalog lists every PDBx/mmCIF category and item, the key items of each
category, and how zmine stores each item. It is the basis for loading any
category the user selects into its own table, instead of wiring items into
the code one by one.

## Source and regeneration

The catalog is generated from the PDBx/mmCIF dictionary and committed. The
build uses the committed file and needs neither the dictionary nor Python.

- Dictionary: `mmcif_pdbx.dic` version 5.410.
- Input file: PDBj's mmJSON rendering of it, `mmcif_pdbx.json.gz`, published
  under `https://data.pdbj.org/pdbjplus/dictionaries/`. Its SHA-256 is
  recorded at the top of the generated file.
- Result: 604 categories and 6,766 items.

```sh
python3 tools/catalog/generate_catalog.py /path/to/mmcif_pdbx.json.gz \
    > src/catalog/generated.zig
```

`src/catalog/generated.zig` is generated and must not be edited.
`src/catalog.zig` is handwritten: the types, case-insensitive lookup of
categories and items, and the tests that check the generated data.

## Names

| mmCIF | zmine | Rule |
| --- | --- | --- |
| category `entity_poly` | table `entity_poly` | the category name in lower case |
| item `_entity_poly.type` | column `type` | the item name in lower case |
| item `_atom_site_anisotrop.U[1][1]` | column `u11` | matrix brackets are dropped, as Mine does |
| item `_symmetry.space_group_name_H-M` | column `space_group_name_h_m` | any other character outside `[a-z0-9_]` becomes `_` |

The entry identifier of every category table is the column `pdbid`. Four
`pdbx_dcc_*` categories have an item of that name; its column is
`pdbid_item`.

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

Deliberately text for now: the range codes `int-range` and `float-range`,
whose values may be one number or `low-high`, and the date-time codes
`yyyy-mm-dd:hh:mm` and `yyyy-mm-dd:hh:mm-flex`, whose conversion has not
been defined.

## Collected rows

With a category selection, ingestion keeps the rows of the selected
categories of each data block (`src/category/`). Every category of the
catalog can be selected except `atom_site`, which is read as a stream and
summarized instead.

- A row starts with the entry identifier, which is the data block name, and
  then has one field per item the block reported for that category.
- CIF `.` and `?` both become NULL. A quoted `'?'` is a present value.
- A category reported as scalar items is one row. A category reported in
  several loops, or as scalar items and a loop, yields one group of rows per
  appearance, each with its own item list.
- A loop may mix categories; each gets its own rows.
- A data name repeated within a loop, or repeated as a scalar item within a
  block, keeps its first occurrence.
- A data name that the catalog does not define is not stored. It is
  recorded, unless its category is in the catalog and not selected.

Rows are held in PostgreSQL's binary COPY tuple layout, so that they can be
sent to the database unchanged and their memory use is the sum of their
bytes.

### Typed values

| Column type | Accepted text | Stored as |
| --- | --- | --- |
| text | valid UTF-8 without a NUL byte | the bytes |
| integer | an optional `+` or `-` and decimal digits, within 64 bits | `bigint` |
| float | the PDBx float construct, finite as binary64; a parenthesized standard uncertainty is dropped | `double precision` |
| date | `yyyy-mm-dd` with a four-digit year, a calendar date | `date` |
| boolean | `YES` or `NO` | `boolean` |

**Provisional:** a present value that does not fit its column type is stored
as NULL and counted per item, with the position and text of the first such
value in the block. Whether such a value should instead reject the entry is
decided from a survey of the archive; see below.

## Survey

`zmine survey --manifest FILE` parses every input with all categories
selected and prints one JSON document: for each category the blocks, rows,
and bytes it accounts for and its largest block, for each item the rows,
stored values, and rejected values with an example, and the data names the
catalog does not define. It writes nothing to a database. The format is in
[`CLI_CONTRACT.md`](CLI_CONTRACT.md#survey).

On the five committed fixtures and on a 100-entry sample of the local mirror
the category rows, item rows, and non-null counts equal those counted
independently with Gemmi 0.7.5 (174 categories and 2,096 items in the
sample), with no rejected value and no undefined data name.

Over the complete local mirror on 2026-10-09, 232 categories and 2,604 items
occur in 1.47 billion rows, no value was rejected for its column type, and
no data name was undefined. The numbers are in
[`MIRROR_SMOKE.md`](MIRROR_SMOKE.md#full-mirror-category-survey).

## Keys

Each category records the columns of the dictionary's category key. Together
with the entry identifier they are the natural primary key of the table. The
tables do not declare it yet: whether every entry of the archive satisfies
its keys has not been checked.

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

## Not decided yet

- What happens when a value does not fit its column type. The survey found
  none in the archive, so the rule only matters for other inputs. The value
  still becomes NULL and is counted; nothing reports the count to the user
  yet, and whether to store it as an import warning or to reject the entry
  is the owner's decision.
- Dates with a two-digit year or one-digit month or day, which the
  dictionary's `yyyy-mm-dd` pattern allows, do not occur in the archive and
  stay rejected.
- The conversion of the date-time codes.
- Which categories form the default set. It is empty for now. The survey
  gives each category's frequency and size.
- Whether category tables declare the dictionary's keys as primary keys.
