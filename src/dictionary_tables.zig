//! The PDBx/mmCIF dictionary inside every zmine schema: what each category
//! and item means, how they link to each other, and which categories the
//! schema loaded, as tables a SQL user can query and as PostgreSQL comments
//! on the category tables (docs/DICTIONARY_TABLES.md).
//!
//! The rows come from the catalog (`catalog/generated.zig`) and the
//! dictionary document (`catalog/dictionary.json`), both generated from the
//! dictionaries and embedded in the executable. They depend on nothing a
//! load writes, so they are auxiliary objects: `postgres.createSchema`
//! writes them with a new schema and replaces them in place in an existing
//! one whenever their statements change (docs/POSTGRES_LIFECYCLE.md).

const std = @import("std");
const catalog = @import("catalog.zig");
const Selection = @import("category/selection.zig").Selection;

pub const schema_sql =
    \\create table if not exists zmine_dictionary (
    \\    dictionary text primary key,
    \\    version text not null,
    \\    source_sha256 text not null check (source_sha256 ~ '^[0-9a-f]{64}$')
    \\);
    \\create table if not exists zmine_dictionary_group (
    \\    group_id text primary key,
    \\    parent_id text,
    \\    description text not null
    \\);
    \\create table if not exists zmine_dictionary_category (
    \\    category text primary key,
    \\    dictionary text not null references zmine_dictionary,
    \\    description text not null,
    \\    groups text[] not null,
    \\    key_columns text[] not null,
    \\    loaded boolean not null
    \\);
    \\create table if not exists zmine_dictionary_item (
    \\    category text not null references zmine_dictionary_category,
    \\    column_name text not null,
    \\    ordinal integer not null check (ordinal > 0),
    \\    item_name text not null unique,
    \\    type_code text not null,
    \\    stored_type text not null,
    \\    mandatory boolean not null,
    \\    units text,
    \\    description text not null,
    \\    enumeration text[],
    \\    primary key (category, column_name)
    \\);
    \\create table if not exists zmine_dictionary_link (
    \\    child_category text not null references zmine_dictionary_category,
    \\    child_columns text[] not null,
    \\    parent_category text not null references zmine_dictionary_category,
    \\    parent_columns text[] not null,
    \\    check (cardinality(child_columns) > 0),
    \\    check (cardinality(child_columns) = cardinality(parent_columns))
    \\);
    \\create index if not exists zmine_dictionary_link_parent on zmine_dictionary_link (parent_category);
    \\create index if not exists zmine_dictionary_link_child on zmine_dictionary_link (child_category);
    \\
;

pub const drop_sql =
    \\drop table if exists zmine_dictionary_link;
    \\drop table if exists zmine_dictionary_item;
    \\drop table if exists zmine_dictionary_category;
    \\drop table if exists zmine_dictionary_group;
    \\drop table if exists zmine_dictionary;
    \\
;

const table_comments = [_][2][]const u8{
    .{ "zmine_dictionary", "The PDBx/mmCIF dictionaries this schema was created with." },
    .{ "zmine_dictionary_group", "Category groups of the PDBx/mmCIF dictionary." },
    .{ "zmine_dictionary_category", "Every category of the dictionaries; loaded tells whether this schema has its table." },
    .{ "zmine_dictionary_item", "Every item of the dictionaries, by the category table and column that store it." },
    .{ "zmine_dictionary_link", "Child columns that hold the values of parent columns, as the dictionary links them; join on them and on the entry key." },
};

/// The dictionary document: groups and, per category, its description,
/// groups, links to parents, and item descriptions keyed by column.
pub const Document = struct {
    groups: std.json.ArrayHashMap(Group),
    categories: std.json.ArrayHashMap(CategoryText),

    pub const Group = struct {
        parent: ?[]const u8 = null,
        description: []const u8,
    };
    pub const CategoryText = struct {
        description: []const u8,
        groups: []const []const u8,
        links: []const Link,
        items: std.json.ArrayHashMap(ItemText),
    };
    pub const Link = struct {
        parent: []const u8,
        columns: []const []const u8,
        parent_columns: []const []const u8,
    };
    pub const ItemText = struct {
        description: []const u8,
        units: ?[]const u8 = null,
        values: ?[]const []const u8 = null,
    };
};

pub fn parseDocument(arena: std.mem.Allocator) !Document {
    return std.json.parseFromSliceLeaky(Document, arena, catalog.dictionary_json, .{});
}

/// The column of `category` that stores the dictionary item column `column`.
pub fn storedColumn(category: *const catalog.Category, column: []const u8) ?[]const u8 {
    const index = category.findColumn(column) orelse return null;
    return category.items[index].storedColumn();
}

fn dictionaryOf(name: []const u8) []const u8 {
    return if (catalog.isValidationCategory(name)) catalog.extensions[0].title else catalog.dictionary_title;
}

/// Write `text` as a SQL string literal that does not depend on
/// `standard_conforming_strings`.
fn writeLiteral(writer: *std.Io.Writer, text: []const u8) !void {
    if (std.mem.indexOfScalar(u8, text, 0) != null) return error.InvalidDictionaryText;
    try writer.writeAll("E'");
    for (text) |byte| switch (byte) {
        '\'' => try writer.writeAll("''"),
        '\\' => try writer.writeAll("\\\\"),
        else => try writer.writeByte(byte),
    };
    try writer.writeByte('\'');
}

fn writeOptional(writer: *std.Io.Writer, text: ?[]const u8) !void {
    if (text) |value| try writeLiteral(writer, value) else try writer.writeAll("null");
}

fn writeArray(writer: *std.Io.Writer, values: []const []const u8) !void {
    try writer.writeAll("array[");
    for (values, 0..) |value, index| {
        if (index != 0) try writer.writeByte(',');
        try writeLiteral(writer, value);
    }
    try writer.writeAll("]::text[]");
}

/// What goes between a description and a sentence after it.
fn sentenceGap(text: []const u8) []const u8 {
    if (text.len == 0) return "";
    return switch (text[text.len - 1]) {
        '.', '!', '?' => " ",
        else => ". ",
    };
}

/// Statements that fill the dictionary tables and comment on them and on the
/// tables of the selected categories.
pub fn fillSqlAlloc(allocator: std.mem.Allocator, selection: *const Selection) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const document = try parseDocument(arena);

    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const w = &sql.writer;

    try w.writeAll("insert into zmine_dictionary (dictionary, version, source_sha256) values (");
    try writeLiteral(w, catalog.dictionary_title);
    try w.writeByte(',');
    try writeLiteral(w, catalog.dictionary_version);
    try w.writeByte(',');
    try writeLiteral(w, catalog.source_sha256);
    try w.writeByte(')');
    for (catalog.extensions) |extension| {
        try w.writeAll(",(");
        try writeLiteral(w, extension.title);
        try w.writeByte(',');
        try writeLiteral(w, extension.version);
        try w.writeByte(',');
        try writeLiteral(w, extension.source_sha256);
        try w.writeByte(')');
    }
    try w.writeAll(";\n");

    if (document.groups.map.count() != 0) {
        try w.writeAll("insert into zmine_dictionary_group (group_id, parent_id, description) values\n");
        var groups = document.groups.map.iterator();
        var first = true;
        while (groups.next()) |group| {
            if (!first) try w.writeAll(",\n");
            first = false;
            try w.writeByte('(');
            try writeLiteral(w, group.key_ptr.*);
            try w.writeByte(',');
            try writeOptional(w, group.value_ptr.parent);
            try w.writeByte(',');
            try writeLiteral(w, group.value_ptr.description);
            try w.writeByte(')');
        }
        try w.writeAll(";\n");
    }

    try w.writeAll("insert into zmine_dictionary_category (category, dictionary, description, groups, key_columns, loaded) values\n");
    for (catalog.categories, 0..) |*category, index| {
        const text = document.categories.map.get(category.name);
        if (index != 0) try w.writeAll(",\n");
        try w.writeByte('(');
        try writeLiteral(w, category.name);
        try w.writeByte(',');
        try writeLiteral(w, dictionaryOf(category.name));
        try w.writeByte(',');
        try writeLiteral(w, if (text) |t| t.description else "");
        try w.writeByte(',');
        try writeArray(w, if (text) |t| t.groups else &.{});
        try w.writeByte(',');
        const keys = try arena.alloc([]const u8, category.keys.len);
        for (category.keys, keys) |key, *stored| stored.* = storedColumn(category, key).?;
        try writeArray(w, keys);
        try w.writeAll(if (selection.contains(index)) ",true)" else ",false)");
    }
    try w.writeAll(";\n");

    for (catalog.categories) |*category| {
        if (category.items.len == 0) continue;
        const text = document.categories.map.get(category.name);
        try w.writeAll("insert into zmine_dictionary_item (category, column_name, ordinal, item_name, type_code, stored_type, mandatory, units, description, enumeration) values\n");
        for (category.items, 0..) |*item, ordinal| {
            const item_text: ?Document.ItemText = if (text) |t| t.items.map.get(item.column) else null;
            if (ordinal != 0) try w.writeAll(",\n");
            try w.writeByte('(');
            try writeLiteral(w, category.name);
            try w.writeByte(',');
            try writeLiteral(w, item.storedColumn());
            try w.print(",{d},", .{ordinal + 1});
            try writeLiteral(w, try std.fmt.allocPrint(arena, "_{s}.{s}", .{ category.name, item.name }));
            try w.writeByte(',');
            try writeLiteral(w, item.type_code);
            try w.writeByte(',');
            try writeLiteral(w, item.column_type.pgName());
            try w.writeAll(if (item.mandatory) ",true," else ",false,");
            try writeOptional(w, if (item_text) |t| t.units else null);
            try w.writeByte(',');
            try writeLiteral(w, if (item_text) |t| t.description else "");
            try w.writeByte(',');
            const values: ?[]const []const u8 = if (item_text) |t| t.values else null;
            if (values) |list| try writeArray(w, list) else try w.writeAll("null");
            try w.writeByte(')');
        }
        try w.writeAll(";\n");
    }

    var first_link = true;
    for (catalog.categories) |*category| {
        const text = document.categories.map.get(category.name) orelse continue;
        for (text.links) |link| {
            const parent = catalog.findCategory(link.parent) orelse return error.UnknownDictionaryLink;
            const columns = try arena.alloc([]const u8, link.columns.len);
            for (link.columns, columns) |column, *stored| stored.* = storedColumn(category, column) orelse return error.UnknownDictionaryLink;
            const parent_columns = try arena.alloc([]const u8, link.parent_columns.len);
            for (link.parent_columns, parent_columns) |column, *stored| stored.* = storedColumn(parent, column) orelse return error.UnknownDictionaryLink;
            try w.writeAll(if (first_link) "insert into zmine_dictionary_link (child_category, child_columns, parent_category, parent_columns) values\n(" else ",\n(");
            first_link = false;
            try writeLiteral(w, category.name);
            try w.writeByte(',');
            try writeArray(w, columns);
            try w.writeByte(',');
            try writeLiteral(w, parent.name);
            try w.writeByte(',');
            try writeArray(w, parent_columns);
            try w.writeByte(')');
        }
    }
    if (!first_link) try w.writeAll(";\n");

    for (table_comments) |comment| {
        try w.print("comment on table {s} is ", .{comment[0]});
        try writeLiteral(w, comment[1]);
        try w.writeAll(";\n");
    }
    for (catalog.categories, 0..) |*category, index| {
        if (!selection.contains(index)) continue;
        const text = document.categories.map.get(category.name) orelse continue;
        if (text.description.len != 0) {
            try w.print("comment on table \"{s}\" is ", .{category.name});
            try writeLiteral(w, text.description);
            try w.writeAll(";\n");
        }
        for (category.items) |*item| {
            const item_text = text.items.map.get(item.column) orelse continue;
            if (item_text.description.len == 0 and item_text.units == null) continue;
            try w.print("comment on column \"{s}\".\"{s}\" is ", .{ category.name, item.storedColumn() });
            const comment = if (item_text.units) |units|
                try std.fmt.allocPrint(arena, "{s}{s}Units: {s}.", .{ item_text.description, sentenceGap(item_text.description), units })
            else
                item_text.description;
            try writeLiteral(w, comment);
            try w.writeAll(";\n");
        }
    }
    return sql.toOwnedSlice();
}

/// A statement that removes every comment on the tables of the selected
/// categories and on their columns, so that a replaced dictionary leaves none
/// of its old text behind.
pub fn clearCommentsSqlAlloc(allocator: std.mem.Allocator, selection: *const Selection) ![]u8 {
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    var names: std.ArrayList([]const u8) = .empty;
    for (catalog.categories, 0..) |*category, index| {
        if (selection.contains(index)) try names.append(arena_state.allocator(), category.name);
    }
    if (names.items.len == 0) return allocator.alloc(u8, 0);

    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const w = &sql.writer;
    try w.writeAll(
        \\do $clear$
        \\declare r record;
        \\begin
        \\    for r in
        \\        select c.relname, a.attname
        \\        from pg_catalog.pg_class c
        \\        join pg_catalog.pg_namespace n on n.oid = c.relnamespace
        \\        left join pg_catalog.pg_attribute a
        \\          on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
        \\        where n.nspname = current_schema() and c.relkind = 'r'
        \\          and c.relname = any(
    );
    try writeArray(w, names.items);
    try w.writeAll(
        \\)
        \\    loop
        \\        if r.attname is null then continue; end if;
        \\        execute pg_catalog.format('comment on column %I.%I is null', r.relname, r.attname);
        \\    end loop;
        \\    for r in
        \\        select c.relname, null::name as attname
        \\        from pg_catalog.pg_class c
        \\        join pg_catalog.pg_namespace n on n.oid = c.relnamespace
        \\        where n.nspname = current_schema() and c.relkind = 'r'
        \\          and c.relname = any(
    );
    try writeArray(w, names.items);
    try w.writeAll(
        \\)
        \\    loop
        \\        execute pg_catalog.format('comment on table %I is null', r.relname);
        \\    end loop;
        \\end
        \\$clear$;
        \\
    );
    return sql.toOwnedSlice();
}

/// Lower-case hexadecimal SHA-256 of the statements that create and fill the
/// dictionary tables of a schema. A schema whose stored digest differs has
/// an older dictionary.
pub fn digest(fill_sql: []const u8) [std.crypto.hash.sha2.Sha256.digest_length * 2]u8 {
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    hasher.update(schema_sql);
    hasher.update(fill_sql);
    return std.fmt.bytesToHex(hasher.finalResult(), .lower);
}

test "every link and item text names a catalog category and column" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const document = try parseDocument(arena_state.allocator());
    try std.testing.expectEqual(catalog.categories.len, document.categories.map.count());
    var iterator = document.categories.map.iterator();
    while (iterator.next()) |entry| {
        const category = catalog.findCategory(entry.key_ptr.*).?;
        var items = entry.value_ptr.items.map.iterator();
        while (items.next()) |item| try std.testing.expect(category.findColumn(item.key_ptr.*) != null);
        for (entry.value_ptr.links) |link| {
            const parent = catalog.findCategory(link.parent).?;
            try std.testing.expectEqual(link.columns.len, link.parent_columns.len);
            for (link.columns) |column| try std.testing.expect(storedColumn(category, column) != null);
            for (link.parent_columns) |column| try std.testing.expect(storedColumn(parent, column) != null);
        }
    }
}

test "the fill statements quote text and mark the loaded categories" {
    var selection: Selection = .none;
    try selection.add("entity_poly");
    const sql = try fillSqlAlloc(std.testing.allocator, &selection);
    defer std.testing.allocator.free(sql);
    try std.testing.expect(std.mem.indexOf(u8, sql, "(E'entity_poly',E'mmcif_pdbx.dic',") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "comment on table \"entity_poly\" is E'") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "comment on table \"entity\" is") == null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "(E'entity_poly',array[E'entity_id']::text[],E'entity',array[E'id']::text[])") != null);
}

test "a literal doubles quotes and backslashes" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try writeLiteral(&out.writer, "it's a\\b");
    try std.testing.expectEqualStrings("E'it''s a\\\\b'", out.written());
}
