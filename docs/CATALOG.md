# Category catalog

Status: **generated and tested; nothing loads from it yet**.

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

## Keys

Each category records the columns of the dictionary's category key. Together
with the entry identifier they are the natural primary key of the table.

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

- What happens when a value does not fit its column type. The archive
  contains values that break the dictionary, and the choice between
  rejecting the entry, storing NULL, and something else needs data from a
  full-mirror run.
- The conversion of the date-time codes.
- Which categories form the default set.
