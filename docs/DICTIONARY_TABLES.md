# The dictionary in the database

Status: **implemented in schema version 27**.

Every zmine schema, of either layout, carries the PDBx/mmCIF dictionaries it
was created with, so that a SQL user can find what a table or column means,
which categories link to which, and which ones the schema loaded, without
leaving PostgreSQL. `zmine serve` shows the same facts on its category pages
(`GUI.md#categories`).

## Source

The rows come from two generated files embedded in the executable
(`CATALOG.md`):

- `src/catalog/generated.zig`: every category and item, the category keys,
  the dictionary type codes, and the column types;
- `src/catalog/dictionary.json`: descriptions, units, enumerated values
  (lists of up to 80 values), category groups, and links, written by
  `tools/catalog/generate_dictionary.py`.

Descriptions are the dictionary's text with runs of white space made one
space. An item's description is its `_pdbx_item_description.description`
where the dictionary has one, and its `_item_description.description`
otherwise.

A link is one link group of the dictionary's `pdbx_item_linked_group_list`:
the child category's items that hold the values of the parent category's
items. A group of several items is one composite link. The main dictionary
has 715 such groups and the validation report dictionary 39; after the
groups that are listed twice are merged, 753 links remain.

The tables and the comments are auxiliary objects
(`POSTGRES_LIFECYCLE.md#auxiliary-objects`): they are written with a new
schema, and an executable that would write them differently, because of a
new description, link, or comment, replaces them in place at the next
`load` or `sync`. A new dictionary version that changes the catalog still
changes the category tables, and so the schema version.

## Tables

`zmine_dictionary`: one row per dictionary.

| Column | Meaning |
| --- | --- |
| `dictionary` | file name, `mmcif_pdbx.dic` or `mmcif_pdbx_vrpt.dic` |
| `version` | the dictionary's version |
| `source_sha256` | SHA-256 of the mmJSON file the catalog was generated from |

`zmine_dictionary_group`: the category groups.

| Column | Meaning |
| --- | --- |
| `group_id` | for example `refine_group` |
| `parent_id` | the enclosing group; `inclusive_group` holds every category |
| `description` | the dictionary's description |

`zmine_dictionary_category`: every category of the dictionaries, loaded or
not.

| Column | Meaning |
| --- | --- |
| `category` | the category name, which is also its table name |
| `dictionary` | the dictionary that defines it |
| `description` | the dictionary's description |
| `groups` | its groups |
| `key_columns` | the columns of its category key |
| `loaded` | whether this schema has its table |

`zmine_dictionary_item`: every item, by the column that stores it.

| Column | Meaning |
| --- | --- |
| `category`, `column_name` | the table and column (`CATALOG.md#names`); the primary key |
| `ordinal` | the column's position in the table, from 1, after the entry key |
| `item_name` | the item as the dictionary writes it, for example `_atom_site_anisotrop.U[1][1]` |
| `type_code` | the dictionary's `_item_type.code` |
| `stored_type` | the PostgreSQL type of the column |
| `mandatory` | whether the dictionary requires the item |
| `units` | the dictionary's units code, or null |
| `description` | the item's description |
| `enumeration` | the allowed values, or null |

`zmine_dictionary_link`: the links between categories.

| Column | Meaning |
| --- | --- |
| `child_category`, `child_columns` | the category and columns that point |
| `parent_category`, `parent_columns` | the category and columns they point to, in the same order |

A link names columns, not values. Rows of different entries never match, so
a join on a link also matches the entry key `pdbid` (`block_id` in a chem
layout), which the dictionary does not name:

```sql
select c.*, p.*
from entity_poly c
join entity p on p.pdbid = c.pdbid and p.id = c.entity_id;
```

## Comments

The schema also puts the descriptions where PostgreSQL tools show them
(`\d+` in psql, or a database browser's column view):

- `comment on table` for each dictionary table, and for each selected
  category's table that has a description;
- `comment on column` for each column of those tables whose item has a
  description or units; units are added at the end as `Units: angstroms.`

## Queries

The items whose description mentions resolution, with their units:

```sql
select category, column_name, units, description
from zmine_dictionary_item
where description ilike '%resolution%'
order by category, ordinal;
```

The categories that point to `entity`, and whether this schema has them:

```sql
select l.child_category, l.child_columns, c.loaded
from zmine_dictionary_link l
join zmine_dictionary_category c on c.category = l.child_category
where l.parent_category = 'entity'
order by 1;
```
