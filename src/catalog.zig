//! Catalog of PDBx/mmCIF categories and items.
//!
//! The data lives in `catalog/generated.zig`, produced from the PDBx/mmCIF
//! dictionary by `tools/catalog/generate_catalog.py`. A category becomes one
//! table named after it, and an item one column. Column names are the item
//! names made usable in SQL without quoting: lower case, matrix brackets
//! dropped, and any other character outside `[a-z0-9_]` replaced by an
//! underscore. The generator fails if two items of a category would collide.

const std = @import("std");
const generated = @import("catalog/generated.zig");

pub const dictionary_title = generated.dictionary_title;
/// What the dictionaries say about categories and items: descriptions,
/// units, enumerated values, category groups, and the links from child to
/// parent categories (tools/catalog/generate_dictionary.py).
pub const dictionary_json = @embedFile("catalog/dictionary.json");
pub const source_sha256 = generated.source_sha256;
pub const dictionary_version = generated.dictionary_version;
/// Extension dictionaries, which add categories the main dictionary does
/// not define (`mmcif_pdbx_vrpt.dic`, the validation reports).
pub const extensions = generated.extensions;

pub const Extension = struct {
    title: []const u8,
    version: []const u8,
    source_sha256: []const u8,
};

/// Categories of the validation reports, defined by `mmcif_pdbx_vrpt.dic`.
pub const validation_prefix = "pdbx_vrpt_";

pub fn isValidationCategory(name: []const u8) bool {
    return std.ascii.startsWithIgnoreCase(name, validation_prefix);
}

/// How zmine stores an item's values. Dictionary type codes that are not
/// plain integers, floats, calendar dates, or YES/NO flags are stored as text.
pub const ColumnType = enum {
    text,
    integer,
    float,
    date,
    boolean,

    /// The PostgreSQL type of a column that stores this kind of item.
    pub fn pgName(self: ColumnType) []const u8 {
        return switch (self) {
            .text => "text",
            .integer => "bigint",
            .float => "double precision",
            .date => "date",
            .boolean => "boolean",
        };
    }
};

/// Column that holds the entry identifier in every category table of an
/// entry layout. A chem layout uses `block_id`, which no dictionary item is
/// named; `storedColumn` renames items in both layouts alike.
pub const entry_key_column = "pdbid";

pub const Item = struct {
    /// Item name without the category prefix, spelled as in the dictionary.
    name: []const u8,
    /// Column name derived from `name`; matches `[a-z0-9_]+`.
    column: []const u8,
    /// The dictionary's `_item_type.code`.
    type_code: []const u8,
    column_type: ColumnType,
    /// Whether the dictionary requires the item in every row.
    mandatory: bool,

    /// Column of the category table that stores the item. It is `column`,
    /// except that an item itself named like the entry key column is stored
    /// as `pdbid_item`.
    pub fn storedColumn(self: *const Item) []const u8 {
        return if (std.mem.eql(u8, self.column, entry_key_column)) "pdbid_item" else self.column;
    }
};

pub const Category = struct {
    /// Category name in ASCII lower case; also the table name.
    name: []const u8,
    /// Columns of the dictionary's category key, in dictionary order.
    keys: []const []const u8,
    items: []const Item,

    /// Whether the category key can be a primary key. A key with an item of
    /// the dictionary's free-text type cannot: such a value has no bounded
    /// length, and a PostgreSQL B-tree index refuses entries above about
    /// 2.7 KB. `pdbx_struct_assembly_gen.asym_id_list`, a key item that
    /// lists chain identifiers, reaches 24 KB in the archive.
    pub fn keyIsIndexable(self: *const Category) bool {
        for (self.keys) |column| {
            const item = self.items[self.findColumn(column).?];
            if (std.mem.eql(u8, item.type_code, "text")) return false;
        }
        return true;
    }

    /// Index of the item with this mmCIF name, compared ASCII
    /// case-insensitively.
    pub fn findItem(self: *const Category, name: []const u8) ?usize {
        for (self.items, 0..) |item, index| {
            if (std.ascii.eqlIgnoreCase(item.name, name)) return index;
        }
        return null;
    }

    /// Index of the item stored in this column.
    pub fn findColumn(self: *const Category, column: []const u8) ?usize {
        for (self.items, 0..) |item, index| {
            if (std.mem.eql(u8, item.column, column)) return index;
        }
        return null;
    }
};

/// Every category of the dictionary, in ASCII case-insensitive name order.
pub const categories: []const Category = &generated.categories;

/// The category with this name, compared ASCII case-insensitively.
pub fn findCategory(name: []const u8) ?*const Category {
    return &categories[findCategoryIndex(name) orelse return null];
}

/// Index in `categories` of the category with this name, compared ASCII
/// case-insensitively.
pub fn findCategoryIndex(name: []const u8) ?usize {
    var low: usize = 0;
    var high: usize = categories.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        switch (orderIgnoreCase(categories[middle].name, name)) {
            .eq => return middle,
            .lt => low = middle + 1,
            .gt => high = middle,
        }
    }
    return null;
}

/// Orders an already lower-case name against a name of any letter case.
fn orderIgnoreCase(lower: []const u8, name: []const u8) std.math.Order {
    const shared = @min(lower.len, name.len);
    for (lower[0..shared], name[0..shared]) |left, right| {
        const folded = std.ascii.toLower(right);
        if (left != folded) return std.math.order(left, folded);
    }
    return std.math.order(lower.len, name.len);
}

/// Splits `_category.item` into its two parts. The leading underscore is
/// required and the first period separates the parts.
pub fn splitItemName(name: []const u8) ?struct { category: []const u8, item: []const u8 } {
    if (name.len < 4 or name[0] != '_') return null;
    const period = std.mem.indexOfScalar(u8, name, '.') orelse return null;
    if (period == 1 or period + 1 == name.len) return null;
    return .{ .category = name[1..period], .item = name[period + 1 ..] };
}

test "generated catalog matches its recorded counts and order" {
    try std.testing.expectEqual(@as(usize, generated.category_count), categories.len);
    var items: usize = 0;
    for (categories, 0..) |category, index| {
        items += category.items.len;
        try std.testing.expect(category.items.len != 0);
        for (category.name) |byte| try std.testing.expect(!std.ascii.isUpper(byte));
        if (index != 0) {
            try std.testing.expectEqual(
                std.math.Order.lt,
                std.mem.order(u8, categories[index - 1].name, category.name),
            );
        }
        for (category.items, 0..) |item, item_index| {
            try std.testing.expect(item.column.len != 0 and item.column.len <= 63);
            for (item.column) |byte| {
                try std.testing.expect(std.ascii.isLower(byte) or std.ascii.isDigit(byte) or byte == '_');
            }
            // Names and columns are each unique within their category.
            try std.testing.expectEqual(item_index, category.findItem(item.name).?);
            try std.testing.expectEqual(item_index, category.findColumn(item.column).?);
        }
        for (category.keys) |key| try std.testing.expect(category.findColumn(key) != null);
    }
    try std.testing.expectEqual(@as(usize, generated.item_count), items);
}

test "categories and items are found without regard to letter case" {
    const entity = findCategory("ENTITY").?;
    try std.testing.expectEqualStrings("entity", entity.name);
    try std.testing.expectEqual(@as(usize, 1), entity.keys.len);
    try std.testing.expectEqualStrings("id", entity.keys[0]);
    const weight = entity.items[entity.findItem("Formula_Weight").?];
    try std.testing.expectEqual(ColumnType.float, weight.column_type);
    try std.testing.expectEqualStrings("float", weight.type_code);

    const atom_site = findCategory("atom_site").?;
    const b_iso = atom_site.items[atom_site.findItem("b_iso_or_equiv").?];
    try std.testing.expectEqualStrings("B_iso_or_equiv", b_iso.name);
    try std.testing.expectEqualStrings("b_iso_or_equiv", b_iso.column);
    try std.testing.expectEqual(ColumnType.float, b_iso.column_type);

    const status = findCategory("pdbx_database_status").?;
    const deposited = status.items[status.findItem("recvd_initial_deposition_date").?];
    try std.testing.expectEqual(ColumnType.date, deposited.column_type);

    const anisotrop = findCategory("atom_site_anisotrop").?;
    const u_11 = anisotrop.items[anisotrop.findItem("U[1][1]").?];
    try std.testing.expectEqualStrings("u11", u_11.column);
    const symmetry = findCategory("symmetry").?;
    const hm = symmetry.items[symmetry.findItem("space_group_name_h-m").?];
    try std.testing.expectEqualStrings("space_group_name_H-M", hm.name);
    try std.testing.expectEqualStrings("space_group_name_h_m", hm.column);
    const em = findCategory("em_specimen").?;
    try std.testing.expectEqual(
        ColumnType.boolean,
        em.items[em.findItem("staining_applied").?].column_type,
    );

    try std.testing.expectEqual(null, findCategory("entit"));
    try std.testing.expectEqual(null, findCategory("entity_"));
    try std.testing.expectEqual(null, findCategory(""));
    try std.testing.expectEqual(null, entity.findItem("no_such_item"));
    // First and last categories exercise the search bounds.
    try std.testing.expect(findCategory(categories[0].name) != null);
    try std.testing.expect(findCategory(categories[categories.len - 1].name) != null);
}

test "only four validation categories have an item named like the entry key" {
    var renamed: usize = 0;
    for (categories) |category| {
        for (category.items) |*item| {
            if (std.mem.eql(u8, item.storedColumn(), item.column)) continue;
            renamed += 1;
            try std.testing.expect(std.mem.startsWith(u8, category.name, "pdbx_dcc_"));
            try std.testing.expectEqual(null, category.findColumn(item.storedColumn()));
        }
        try std.testing.expectEqual(null, category.findColumn("pdbid_item"));
    }
    try std.testing.expectEqual(@as(usize, 4), renamed);
}

test "seventeen categories have a free-text key item and no indexable key" {
    var unindexable: usize = 0;
    for (categories) |*category| {
        try std.testing.expect(category.keys.len != 0);
        if (!category.keyIsIndexable()) unindexable += 1;
    }
    try std.testing.expectEqual(@as(usize, 17), unindexable);
    try std.testing.expect(!findCategory("pdbx_struct_assembly_gen").?.keyIsIndexable());
    try std.testing.expect(!findCategory("struct_site_keywords").?.keyIsIndexable());
    try std.testing.expect(findCategory("entity").?.keyIsIndexable());
    // Single-line text is a key item of many categories and stays indexable.
    try std.testing.expect(findCategory("struct_site").?.keyIsIndexable());
}

test "item names split at the first period" {
    const parts = splitItemName("_atom_site.aniso_B[1][1]").?;
    try std.testing.expectEqualStrings("atom_site", parts.category);
    try std.testing.expectEqualStrings("aniso_B[1][1]", parts.item);
    try std.testing.expectEqual(null, splitItemName("atom_site.id"));
    try std.testing.expectEqual(null, splitItemName("_atom_site"));
    try std.testing.expectEqual(null, splitItemName("_.id"));
    try std.testing.expectEqual(null, splitItemName("_atom_site."));
}
