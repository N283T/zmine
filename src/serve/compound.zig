//! Compound search for `zmine serve` over a chem schema (docs/GUI.md): by
//! name or ID through `zmine_compound`, and, with the zchem extension, by
//! substructure, SMARTS, or similarity through `zmine_chem_mol`. Every
//! mode can be narrowed and sorted by the descriptors of
//! `zmine_chem_descriptor`.

const std = @import("std");
const catalog = @import("zmine").catalog;

pub const Mode = enum { text, substructure, smarts, similarity };

pub const max_query_bytes = 2000;
pub const default_threshold = "0.5";

/// What the SQL needs to know about the schemas; every name is already a
/// quoted identifier.
pub const Schemas = struct {
    /// The chem schema.
    chem: []const u8,
    /// The schema of the zchem extension, when `zmine_chem_mol` exists.
    extension: ?[]const u8,
    /// Whether the entry schema has these categories, which say which
    /// entries contain a component or a PRD.
    entry_chem_comp: bool,
    entry_pdbx_molecule: bool,
};

pub const Request = struct {
    sql: []const u8,
    params: []const ?[]const u8,
};

pub const Result = union(enum) {
    request: Request,
    refusal: []const u8,
};

pub const max_limit = 100;
const default_limit = 24;
const max_filters = 24;

/// The columns of `zmine_chem_descriptor` a search can narrow and sort by.
pub const properties = [_][]const u8{
    "mol_weight",          "exact_mass",                "formal_charge",      "heavy_atoms",
    "heteroatoms",         "rings",                     "aromatic_rings",     "rotatable_bonds",
    "h_bond_donors",       "h_bond_acceptors",          "lipinski_donors",    "lipinski_acceptors",
    "tpsa",                "logp",                      "molar_refractivity", "fraction_csp3",
    "stereocenters",       "unspecified_stereocenters", "qed",                "sa_score",
    "lipinski_violations",
};

fn property(name: []const u8) ?[]const u8 {
    for (properties) |known| {
        if (std.mem.eql(u8, known, name)) return known;
    }
    return null;
}

const Filter = struct { name: []const u8, min: ?[]const u8, max: ?[]const u8 };
const Sort = struct { name: []const u8, descending: bool };
const Bound = union(enum) { absent, bad, number: []const u8 };

/// A bound of a filter, as the text of a finite number.
fn bound(arena: std.mem.Allocator, value: ?std.json.Value) !Bound {
    const given = value orelse return .absent;
    const text = switch (given) {
        .null => return .absent,
        .string => |text| text,
        .number_string => |text| text,
        .float => |number| try std.fmt.allocPrint(arena, "{d}", .{number}),
        .integer => |number| try std.fmt.allocPrint(arena, "{d}", .{number}),
        else => return .bad,
    };
    const trimmed = std.mem.trim(u8, text, " ");
    if (trimmed.len == 0) return .absent;
    const number = std.fmt.parseFloat(f64, trimmed) catch return .bad;
    if (!std.math.isFinite(number)) return .bad;
    return .{ .number = try std.fmt.allocPrint(arena, "{d}", .{number}) };
}

/// Build the SQL of a search request body:
///
/// ```json
/// {"mode": "text"|"substructure"|"smarts"|"similarity", "query": "...",
///  "threshold": "0.5", "offset": 0, "limit": 24,
///  "filters": [{"name": "mol_weight", "min": 100, "max": 500}],
///  "sort": {"name": "logp", "order": "asc"|"desc"}}
/// ```
///
/// A filter keeps the compounds whose descriptor lies within its bounds,
/// either of which may be left out; a compound without descriptors fails
/// every filter. A text search with filters may have an empty query, which
/// matches every compound. Without `sort` the order is the mode's own.
///
/// The SQL returns one text column holding `{"total": N, "compounds": [...]}`;
/// each compound carries its descriptors as `properties`, or null.
pub fn build(arena: std.mem.Allocator, body: []const u8, schemas: Schemas) !Result {
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch
        return .{ .refusal = "the request body is not JSON" };
    const object = switch (value) {
        .object => |object| object,
        else => return .{ .refusal = "the request body must be an object" },
    };
    var iterator = object.iterator();
    while (iterator.next()) |member| {
        const known = [_][]const u8{ "mode", "query", "threshold", "offset", "limit", "filters", "sort" };
        for (known) |name| {
            if (std.mem.eql(u8, member.key_ptr.*, name)) break;
        } else return .{ .refusal = "unknown request member" };
    }
    const mode_name = stringMember(object, "mode") orelse return .{ .refusal = "mode must be text, substructure, smarts, or similarity" };
    const mode = std.meta.stringToEnum(Mode, mode_name) orelse
        return .{ .refusal = "mode must be text, substructure, smarts, or similarity" };
    const query = std.mem.trim(u8, stringMember(object, "query") orelse return .{ .refusal = "query must be a string" }, " \t\r\n");

    var filters: std.ArrayListUnmanaged(Filter) = .empty;
    if (object.get("filters")) |given| {
        const items = switch (given) {
            .array => |array| array.items,
            else => return .{ .refusal = "filters must be an array" },
        };
        if (items.len > max_filters) return .{ .refusal = "there are more than 24 filters" };
        for (items) |item| {
            const filter = switch (item) {
                .object => |filter| filter,
                else => return .{ .refusal = "a filter must be an object" },
            };
            var members = filter.iterator();
            while (members.next()) |member| {
                const key = member.key_ptr.*;
                if (!std.mem.eql(u8, key, "name") and !std.mem.eql(u8, key, "min") and !std.mem.eql(u8, key, "max"))
                    return .{ .refusal = "unknown filter member" };
            }
            const name = property(stringMember(filter, "name") orelse "") orelse
                return .{ .refusal = "a filter names no known property" };
            const min = switch (try bound(arena, filter.get("min"))) {
                .absent => null,
                .bad => return .{ .refusal = "a filter bound must be a number" },
                .number => |text| text,
            };
            const max = switch (try bound(arena, filter.get("max"))) {
                .absent => null,
                .bad => return .{ .refusal = "a filter bound must be a number" },
                .number => |text| text,
            };
            if (min == null and max == null) continue;
            try filters.append(arena, .{ .name = name, .min = min, .max = max });
        }
    }
    var sort: ?Sort = null;
    if (object.get("sort")) |given| {
        const order = switch (given) {
            .object => |order| order,
            else => return .{ .refusal = "sort must be an object" },
        };
        const name = property(stringMember(order, "name") orelse "") orelse
            return .{ .refusal = "sort names no known property" };
        const direction = stringMember(order, "order") orelse "asc";
        if (!std.mem.eql(u8, direction, "asc") and !std.mem.eql(u8, direction, "desc"))
            return .{ .refusal = "sort order must be asc or desc" };
        sort = .{ .name = name, .descending = std.mem.eql(u8, direction, "desc") };
    }

    // Filters alone are a search of every compound by name or ID.
    if (query.len == 0 and (mode != .text or filters.items.len == 0)) return .{ .refusal = "the query is empty" };
    if (query.len > max_query_bytes) return .{ .refusal = "the query is longer than 2000 bytes" };
    if (mode != .text and schemas.extension == null)
        return .{ .refusal = "structure search needs the zchem extension in the database" };
    const offset = integerMember(object, "offset", 0, std.math.maxInt(i32)) orelse
        return .{ .refusal = "offset must be a non-negative integer" };
    const limit = integerMember(object, "limit", default_limit, max_limit) orelse
        return .{ .refusal = "limit must be an integer from 0 to 100" };
    var threshold: []const u8 = default_threshold;
    if (object.get("threshold")) |given| {
        if (mode != .similarity) return .{ .refusal = "threshold applies to similarity search only" };
        threshold = switch (given) {
            .string => |text| text,
            .number_string => |text| text,
            .float => |number| try std.fmt.allocPrint(arena, "{d}", .{number}),
            .integer => |number| try std.fmt.allocPrint(arena, "{d}", .{number}),
            else => return .{ .refusal = "threshold must be a number from 0 to 1" },
        };
        const number = std.fmt.parseFloat(f64, threshold) catch return .{ .refusal = "threshold must be a number from 0 to 1" };
        if (!(number >= 0 and number <= 1)) return .{ .refusal = "threshold must be a number from 0 to 1" };
    }

    var sql: std.Io.Writer.Allocating = .init(arena);
    const writer = &sql.writer;
    const chem = schemas.chem;
    var params: std.ArrayListUnmanaged(?[]const u8) = .empty;
    try params.append(arena, query);
    switch (mode) {
        .text => {
            try params.append(arena, try likePattern(arena, query));
            try writer.print(
                \\with base as (
                \\    select c.compound_id, c.source, c.name, c.formula, c.canonical_smiles,
                \\        null::double precision as similarity,
                \\        upper(c.compound_id) = upper($1::text) as exact
                \\    from {s}.zmine_compound c
                \\    where c.compound_id ilike $2::text or c.name ilike $2::text
                \\)
            , .{chem});
        },
        .substructure, .smarts => {
            const ext = schemas.extension.?;
            try writer.print(
                \\with base as (
                \\    select m.comp_id as compound_id,
                \\        case when m.comp_id like 'PRD\_%' then 'prd' else 'ccd' end as source,
                \\        c.name, c.formula, m.canonical_smiles,
                \\        null::double precision as similarity, false as exact
                \\    from {s}.zmine_chem_mol m
                \\    left join {s}.chem_comp c on c.block_id = m.block_id
                \\    where m.mol operator({s}.@>) $1::text::{s}.{s}
                \\)
            , .{ chem, chem, ext, ext, if (mode == .smarts) "qmol" else "mol" });
        },
        .similarity => {
            const ext = schemas.extension.?;
            try params.append(arena, threshold);
            try writer.print(
                \\with q as (
                \\    select {s}.morganbv_fp($1::text::{s}.mol) as fp
                \\), scored as (
                \\    select m.comp_id as compound_id, m.block_id, m.canonical_smiles,
                \\        {s}.tanimoto_sml(m.morgan_fp, q.fp) as similarity
                \\    from {s}.zmine_chem_mol m cross join q
                \\), base as (
                \\    select s.compound_id,
                \\        case when s.compound_id like 'PRD\_%' then 'prd' else 'ccd' end as source,
                \\        c.name, c.formula, s.canonical_smiles, s.similarity, false as exact
                \\    from scored s
                \\    left join {s}.chem_comp c on c.block_id = s.block_id
                \\    where s.similarity >= $2::text::double precision
                \\)
            , .{ ext, ext, ext, chem, chem });
        },
    }
    // A compound's descriptors are those of its own component, or for a PRD
    // those of its first definition, the PRDCC one before a CCD one. Only
    // the page turns them into JSON.
    try writer.print(
        \\, hits as materialized (
        \\    select b.*, d.block_id as descriptor_block, {s} as sort_value
        \\    from base b
        \\    left join lateral (
        \\        select x.* from (
        \\            (select d.* from {s}.zmine_chem_descriptor d where d.comp_id = b.compound_id order by d.block_id limit 1)
        \\            union all
        \\            (select d.* from {s}.zmine_prd_component p
        \\                join {s}.zmine_chem_descriptor d on d.comp_id = p.comp_id
        \\                where b.source = 'prd' and p.prd_id = b.compound_id
        \\                order by p.via = 'prdcc' desc, p.comp_id limit 1)
        \\        ) x limit 1
        \\    ) d on true
        \\    where true
        \\
    , .{ if (sort) |given| try std.fmt.allocPrint(arena, "d.{s}::double precision", .{given.name}) else "null::double precision", chem, chem, chem });
    for (filters.items) |filter| {
        if (filter.min) |min| {
            try params.append(arena, min);
            try writer.print("        and d.{s} >= ${d}::text::double precision\n", .{ filter.name, params.items.len });
        }
        if (filter.max) |max| {
            try params.append(arena, max);
            try writer.print("        and d.{s} <= ${d}::text::double precision\n", .{ filter.name, params.items.len });
        }
    }
    const order: []const []const u8 = if (sort) |given|
        (if (given.descending) &.{ "sort_value desc nulls last", "compound_id" } else &.{ "sort_value asc nulls last", "compound_id" })
    else switch (mode) {
        .text => &.{ "exact desc", "length(compound_id)", "compound_id" },
        .substructure, .smarts => &.{ "length(canonical_smiles)", "compound_id" },
        .similarity => &.{ "similarity desc", "compound_id" },
    };
    try writer.writeAll("), page as (\n    select * from hits order by ");
    for (order, 0..) |term, index| try writer.print("{s}{s}", .{ if (index == 0) "" else ", ", term });
    try writer.print("\n    offset {d} limit {d}\n)", .{ offset, limit });
    try writeEntryCounts(writer, schemas);
    try writer.print(
        \\
        \\select json_build_object(
        \\    'total', (select count(*) from hits),
        \\    'compounds', coalesce((select json_agg(json_build_object(
        \\        'compound_id', p.compound_id, 'source', p.source, 'name', p.name,
        \\        'formula', p.formula, 'canonical_smiles', p.canonical_smiles,
        \\        'similarity', p.similarity, 'properties', (select to_jsonb(x) - 'block_id' - 'comp_id'
        \\            from {s}.zmine_chem_descriptor x where x.block_id = p.descriptor_block), 'entries',
        \\
    , .{chem});
    // Zero where the entry category is loaded and names no entry; null
    // where it is not loaded.
    try writer.print("            case p.source when 'ccd' then {s} else {s} end)\n", .{
        if (schemas.entry_chem_comp) "coalesce(n.entries, 0)" else "null",
        if (schemas.entry_pdbx_molecule) "coalesce(n.entries, 0)" else "null",
    });
    try writer.writeAll("        order by ");
    for (order, 0..) |term, index| {
        // `length(compound_id)` becomes `length(p.compound_id)`.
        const open = std.mem.indexOfScalar(u8, term, '(');
        if (open) |at| {
            try writer.print("{s}{s}p.{s}", .{ if (index == 0) "" else ", ", term[0 .. at + 1], term[at + 1 ..] });
        } else {
            try writer.print("{s}p.{s}", .{ if (index == 0) "" else ", ", term });
        }
    }
    try writer.writeAll(")");
    try writer.writeAll(
        \\
        \\        from page p left join counts n on n.compound_id = p.compound_id), '[]'::json)
        \\)::text
    );
    return .{ .request = .{ .sql = sql.written(), .params = params.items } };
}

/// `counts (compound_id, entries)` for the page: the entries whose
/// `chem_comp` names a CCD component, or whose `pdbx_molecule` names a PRD.
/// Each is one scan of the entry table, grouped, rather than one per row.
fn writeEntryCounts(writer: *std.Io.Writer, schemas: Schemas) !void {
    try writer.writeAll(", counts as (\n    select null::text as compound_id, null::bigint as entries where false\n");
    if (schemas.entry_chem_comp) try writer.writeAll(
        \\    union all
        \\    select e.id, count(distinct e.pdbid) from chem_comp e
        \\    where e.id in (select compound_id from page where source = 'ccd') group by e.id
        \\
    );
    if (schemas.entry_pdbx_molecule) try writer.writeAll(
        \\    union all
        \\    select e.prd_id, count(distinct e.pdbid) from pdbx_molecule e
        \\    where e.prd_id in (select compound_id from page where source = 'prd') group by e.prd_id
        \\
    );
    try writer.writeAll(")");
}

/// One compound: its `zmine_compound` row, its `chem_comp` row, the SMILES
/// and the zchem descriptors of its definitions, the dictionary descriptors
/// when that category is loaded, and the entries that contain it (the first
/// 1,000 and their number). `$1` is the compound ID in upper case.
pub fn detailSqlAlloc(arena: std.mem.Allocator, schemas: Schemas, chem_descriptors: bool) ![]const u8 {
    var sql: std.Io.Writer.Allocating = .init(arena);
    const writer = &sql.writer;
    const chem = schemas.chem;
    try writer.print(
        \\with c as (
        \\    select * from {s}.zmine_compound where compound_id = $1::text
        \\), e as (
        \\    select null::text as pdbid where false
        \\
    , .{chem});
    if (schemas.entry_chem_comp) try writer.writeAll(
        \\    union select x.pdbid from chem_comp x where x.id = $1::text and exists (select 1 from c where c.source = 'ccd')
        \\
    );
    if (schemas.entry_pdbx_molecule) try writer.writeAll(
        \\    union select x.pdbid from pdbx_molecule x where x.prd_id = $1::text and exists (select 1 from c where c.source = 'prd')
        \\
    );
    try writer.print(
        \\)
        \\select json_build_object(
        \\    'compound', (select row_to_json(c) from c),
        \\    'chem_comp', (select to_jsonb(x) - 'block_id' from {s}.chem_comp x where x.id = $1::text order by x.block_id limit 1),
        \\    'smiles', (select coalesce(json_agg(json_build_object('block_id', s.block_id, 'comp_id', s.comp_id,
        \\            'canonical_smiles', s.canonical_smiles, 'warnings', s.warnings, 'error', s.error) order by s.block_id), '[]'::json)
        \\        from {s}.zmine_chem_smiles s, c where s.comp_id = any (c.comp_ids)),
        \\    'properties', (select coalesce(json_agg(to_jsonb(d) - 'block_id'
        \\            order by array_position(c.comp_ids, d.comp_id), d.block_id), '[]'::json)
        \\        from {s}.zmine_chem_descriptor d, c where d.comp_id = any (c.comp_ids)),
        \\
    , .{ chem, chem, chem });
    if (chem_descriptors) {
        try writer.print(
            \\    'descriptors', (select coalesce(json_agg(json_build_object('comp_id', d.comp_id, 'type', d.type,
            \\            'program', d.program, 'program_version', d.program_version, 'descriptor', d.descriptor)
            \\            order by d.comp_id, d.type, d.program), '[]'::json)
            \\        from {s}.pdbx_chem_comp_descriptor d, c where d.comp_id = any (c.comp_ids)),
            \\
        , .{chem});
    } else {
        try writer.writeAll("    'descriptors', '[]'::json,\n");
    }
    try writer.print(
        \\    'entries_known', {s},
        \\    'entry_count', (select count(*) from e),
        \\    'entries', (select coalesce(json_agg(pdbid order by pdbid), '[]'::json) from (select pdbid from e order by pdbid limit 1000) f)
        \\)::text
        \\where exists (select 1 from c)
    , .{if (schemas.entry_chem_comp or schemas.entry_pdbx_molecule) "true" else "false"});
    return sql.written();
}

fn stringMember(object: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    return switch (object.get(key) orelse return null) {
        .string => |text| text,
        else => null,
    };
}

fn integerMember(object: std.json.ObjectMap, key: []const u8, default: i64, max: i64) ?i64 {
    const value = object.get(key) orelse return default;
    return switch (value) {
        .integer => |number| if (number >= 0 and number <= max) number else null,
        else => null,
    };
}

fn likePattern(arena: std.mem.Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    try out.append(arena, '%');
    for (text) |byte| {
        if (byte == '\\' or byte == '%' or byte == '_') try out.append(arena, '\\');
        try out.append(arena, byte);
    }
    try out.append(arena, '%');
    return out.items;
}

const test_schemas: Schemas = .{
    .chem = "\"chem\"",
    .extension = "\"public\"",
    .entry_chem_comp = true,
    .entry_pdbx_molecule = true,
};

/// Every row of every loaded category of a compound's definition blocks,
/// for reading the definition as the file: the compound's own block (a CCD
/// component or a PRD) and the blocks of its `comp_ids`, in load order,
/// each with its categories in catalog order, a category's rows as
/// `row_to_json` objects in the stored column order. `categories` is the
/// schema's comma-separated list from `zmine_schema_metadata`; `$1` is the
/// compound ID in upper case. No row when the compound does not exist.
pub fn definitionSqlAlloc(arena: std.mem.Allocator, chem: []const u8, categories: []const u8) ![]const u8 {
    var sql: std.Io.Writer.Allocating = .init(arena);
    const writer = &sql.writer;
    try writer.print(
        \\with c as (select compound_id, comp_ids from {0s}.zmine_compound where compound_id = $1::text),
        \\bl as (
        \\    select b.block_id, b.block_name, b.block_ordinal from {0s}.zmine_block b, c
        \\    where b.block_name = c.compound_id
        \\        or b.block_id in (select x.block_id from {0s}.chem_comp x where x.id = any(c.comp_ids))
        \\)
        \\select json_build_object('compound_id', c.compound_id, 'blocks', coalesce((select json_agg(json_build_object(
        \\    'block', bl.block_name,
        \\    'categories', (select coalesce(json_agg(json_build_object('category', k.name, 'items', k.items, 'rows', k.rows) order by k.ord), '[]'::json) from (
    , .{chem});
    var names = std.mem.splitScalar(u8, categories, ',');
    var ordinal: usize = 0;
    while (names.next()) |raw| {
        const name = std.mem.trim(u8, raw, " ");
        // Stored names are lower-case letters, digits, and underscores.
        if (name.len == 0 or !storedName(name)) continue;
        const category = catalog.findCategoryIndex(name) orelse continue;
        try writer.print("\n        {s}select {d} as ord, '{s}' as name, '{{", .{ if (ordinal == 0) "" else "union all ", ordinal, name });
        // Each stored column and the item it holds, spelled as in the
        // dictionary (`model_Cartn_x`), for writing the rows back as mmCIF.
        for (catalog.categories[category].items, 0..) |item, index| {
            try writer.print("{s}\"{s}\":\"{s}\"", .{ if (index == 0) "" else ",", item.storedColumn(), item.name });
        }
        try writer.print("}}'::json as items, (select json_agg(row_to_json(x)) from {s}.\"{s}\" x where x.block_id = bl.block_id) as rows", .{ chem, name });
        ordinal += 1;
    }
    if (ordinal == 0) try writer.writeAll("\n        select 0 as ord, null::text as name, null::json as items, null::json as rows");
    try writer.writeAll(
        \\
        \\    ) k where k.rows is not null)
        \\) order by bl.block_ordinal) from bl), '[]'::json))::text
        \\from c
    );
    return sql.written();
}

fn storedName(name: []const u8) bool {
    for (name) |char| switch (char) {
        'a'...'z', '0'...'9', '_' => {},
        else => return false,
    };
    return true;
}

test "the definition SQL reads every listed category of the blocks" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const sql = try definitionSqlAlloc(arena.allocator(), "\"chem\"", "chem_comp,chem_comp_atom,Bad-Name");
    try std.testing.expect(std.mem.indexOf(u8, sql, "\"chem\".\"chem_comp_atom\" x where x.block_id = bl.block_id") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "union all select 1 as ord, 'chem_comp_atom'") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "\"model_cartn_x\":\"model_Cartn_x\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "Bad-Name") == null);
}

test "text search matches the ID or the name" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const result = try build(arena.allocator(), "{\"mode\": \"text\", \"query\": \" heme_% \"}", test_schemas);
    const request = result.request;
    try std.testing.expectEqualStrings("heme_%", request.params[0].?);
    try std.testing.expectEqualStrings("%heme\\_\\%%", request.params[1].?);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "from \"chem\".zmine_compound c") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "from chem_comp e") != null);
    try std.testing.expect(std.mem.indexOf(u8, request.sql, "heme") == null);
}

test "structure searches use the extension's schema" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const smarts = (try build(arena.allocator(), "{\"mode\": \"smarts\", \"query\": \"[OH]\"}", test_schemas)).request;
    try std.testing.expect(std.mem.indexOf(u8, smarts.sql, "m.mol operator(\"public\".@>) $1::text::\"public\".qmol") != null);
    const similar = (try build(arena.allocator(), "{\"mode\": \"similarity\", \"query\": \"CCO\", \"threshold\": 0.7, \"limit\": 5}", test_schemas)).request;
    try std.testing.expectEqualStrings("0.7", similar.params[1].?);
    try std.testing.expect(std.mem.indexOf(u8, similar.sql, "offset 0 limit 5") != null);
}

test "bad compound requests are refused" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const no_extension: Schemas = .{ .chem = "\"chem\"", .extension = null, .entry_chem_comp = false, .entry_pdbx_molecule = false };
    const cases = [_]struct { body: []const u8, schemas: Schemas, message: []const u8 }{
        .{ .body = "{\"mode\": \"text\"}", .schemas = test_schemas, .message = "query must be a string" },
        .{ .body = "{\"mode\": \"x\", \"query\": \"a\"}", .schemas = test_schemas, .message = "mode must be text, substructure, smarts, or similarity" },
        .{ .body = "{\"mode\": \"text\", \"query\": \"  \"}", .schemas = test_schemas, .message = "the query is empty" },
        .{ .body = "{\"mode\": \"substructure\", \"query\": \"c1ccccc1\"}", .schemas = no_extension, .message = "structure search needs the zchem extension in the database" },
        .{ .body = "{\"mode\": \"similarity\", \"query\": \"C\", \"threshold\": 2}", .schemas = test_schemas, .message = "threshold must be a number from 0 to 1" },
        .{ .body = "{\"mode\": \"text\", \"query\": \"C\", \"threshold\": 0.5}", .schemas = test_schemas, .message = "threshold applies to similarity search only" },
        .{ .body = "{\"mode\": \"text\", \"query\": \"C\", \"limit\": 1000}", .schemas = test_schemas, .message = "limit must be an integer from 0 to 100" },
    };
    for (cases) |case| {
        try std.testing.expectEqualStrings(case.message, (try build(allocator, case.body, case.schemas)).refusal);
    }
}

test "the detail SQL reads entries only from loaded categories" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const none: Schemas = .{ .chem = "\"chem\"", .extension = null, .entry_chem_comp = false, .entry_pdbx_molecule = false };
    const sql = try detailSqlAlloc(arena.allocator(), none, false);
    try std.testing.expect(std.mem.indexOf(u8, sql, "pdbx_molecule") == null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "'entries_known', false") != null);
    const full = try detailSqlAlloc(arena.allocator(), test_schemas, true);
    try std.testing.expect(std.mem.indexOf(u8, full, "from pdbx_molecule x where x.prd_id = $1::text") != null);
    try std.testing.expect(std.mem.indexOf(u8, full, "pdbx_chem_comp_descriptor") != null);
}
