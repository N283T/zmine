//! PostgreSQL integration coverage over the committed compressed PDB corpus.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const Selection = zmine.category.Selection;

const Expected = struct {
    block_name: []const u8,
    fixture_name: []const u8,
    entity_count: i64,
    struct_asym_count: i64,
};

const expected = [_]Expected{
    .{ .block_name = "1CRN", .fixture_name = "1crn", .entity_count = 1, .struct_asym_count = 1 },
    .{ .block_name = "1D3Z", .fixture_name = "1d3z", .entity_count = 1, .struct_asym_count = 1 },
    .{ .block_name = "1UBQ", .fixture_name = "1ubq", .entity_count = 2, .struct_asym_count = 2 },
    .{ .block_name = "4HHB", .fixture_name = "4hhb", .entity_count = 5, .struct_asym_count = 14 },
    .{ .block_name = "5PTI", .fixture_name = "5pti", .entity_count = 4, .struct_asym_count = 4 },
};

test "real cif.gz corpus round-trips through PostgreSQL binary COPY" {
    const allocator = std.testing.allocator;
    var environment = try std.testing.environ.createMap(allocator);
    defer environment.deinit();

    const host = environment.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = environment.get("PGPORT") orelse return error.MissingPgPort;
    const username = environment.get("PGUSER") orelse return error.MissingPgUser;
    const database = environment.get("PGDATABASE") orelse return error.MissingPgDatabase;
    const port = try std.fmt.parseInt(u16, port_text, 10);
    const socket_path = try std.fmt.allocPrint(
        allocator,
        "{s}/.s.PGSQL.{s}",
        .{ host, port_text },
    );
    defer allocator.free(socket_path);

    var conn = try pg.Conn.openAndAuth(
        allocator,
        .{
            .host = socket_path,
            .port = port,
            .io = std.testing.io,
        },
        .{
            .username = username,
            .database = database,
            .password = environment.get("PGPASSWORD"),
            .application_name = "zmine-real-fixture-test",
        },
    );
    defer conn.deinit();

    // Isolate destructive setup/cleanup from any pre-existing public tables.
    _ = try conn.exec("create schema zmine_test_real_corpus", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_real_corpus cascade", .{}) catch |err|
            std.debug.panic("failed to remove real-corpus test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_real_corpus", .{});
    var selection = Selection.none;
    for ([_][]const u8{ "entry", "struct", "entity", "struct_asym" }) |name| try selection.add(name);
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    for (expected) |fixture| {
        try importFixture(allocator, &conn, &selection, fixture.fixture_name);
    }

    try expectGoldenRows(&conn);
    for (expected) |fixture| {
        try expectGoldenCategoryRows(allocator, &conn, fixture.fixture_name);
        try expectGoldenSummaryTables(allocator, &conn, fixture.fixture_name);
    }
    try expectTotalRows(&conn);
}

fn importFixture(
    allocator: std.mem.Allocator,
    conn: *pg.Conn,
    selection: *const Selection,
    fixture_name: []const u8,
) !void {
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(
        &path_buffer,
        "tests/fixtures/pdb/{s}.cif.gz",
        .{fixture_name},
    );

    const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
    defer file.close(std.testing.io);
    var file_buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(std.testing.io, &file_buffer);
    var gzip: zmine.compression.GzipReader = undefined;
    gzip.init(&file_reader.interface);

    const outcome = try zmine.ingest.ingestReaderWithOptions(
        allocator,
        gzip.reader(),
        path,
        .{ .categories = selection },
    );
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic => |diagnostic| {
            std.debug.print(
                "unexpected parser diagnostic {s}:{d}:{d}: {s}\n",
                .{ diagnostic.source, diagnostic.location.line, diagnostic.location.column, diagnostic.message },
            );
            return error.UnexpectedDiagnostic;
        },
        .summary_diagnostic => |diagnostic| {
            std.debug.print(
                "unexpected summary diagnostic in {s}: {s}\n",
                .{ diagnostic.source, diagnostic.message },
            );
            return error.UnexpectedDiagnostic;
        },
    };
    defer results.deinit();

    try std.testing.expectEqual(1, results.blocks.len);
    _ = try zmine.postgres.importResults(conn, &results, .{
        .provenance = .{
            .source = path,
            .profile_name = "core-summary-v6",
            .tool = "zmine-test",
            .tool_version = "0.1.0-test",
        },
        .categories = selection,
    });
    try gzip.finish();
    try std.testing.expectEqual(null, gzip.failure());
}

fn expectGoldenRows(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select b.block_name,
        \\       (select count(*) from entry where pdbid = b.pdbid)::int8,
        \\       (select count(*) from "struct" where pdbid = b.pdbid)::int8,
        \\       (select count(*) from entity where pdbid = b.pdbid)::int8,
        \\       (select count(*) from struct_asym where pdbid = b.pdbid)::int8,
        \\       b.pdbid
        \\from zmine_block b
        \\order by b.pdbid
    , .{});
    defer result.deinit();

    for (expected) |want| {
        const row = (try result.next()) orelse return error.MissingGoldenRow;
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 0));
        try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 1));
        try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
        try std.testing.expectEqual(want.entity_count, try row.get(i64, 3));
        try std.testing.expectEqual(want.struct_asym_count, try row.get(i64, 4));
        var pdbid_buffer: [16]u8 = undefined;
        try std.testing.expectEqualStrings(
            std.ascii.lowerString(&pdbid_buffer, want.block_name),
            try row.get([]const u8, 5),
        );
    }
    try std.testing.expectEqual(null, try result.next());
}

const structure = zmine.summary.structure;

/// The `structure_summary` of a golden document, which the Gemmi oracle
/// computes on its own.
const GoldenSummary = struct {
    entry: ?structure.Entry,
    chains: []structure.Chain,
    entities: []structure.Entity,
    assemblies: []Assembly,
    elements: []structure.Element,

    const Assembly = struct {
        assembly_id: []const u8,
        oligomeric_count: ?i64,
        chain_count: ?u64,
        polymer_chain_count: ?u64,
        atom_count: ?u64,
        entities: []structure.AssemblyEntity,
    };
};

fn byText(comptime T: type, comptime field: []const u8) fn (void, T, T) bool {
    return struct {
        fn lessThan(_: void, a: T, b: T) bool {
            return std.mem.lessThan(u8, @field(a, field), @field(b, field));
        }
    }.lessThan;
}

/// One JSON document a query builds from the summary tables, parsed as `T`.
fn queryJson(comptime T: type, allocator: std.mem.Allocator, conn: *pg.Conn, comptime sql: []const u8, pdbid: []const u8) !std.json.Parsed(T) {
    var result = try conn.query(sql, .{pdbid});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingSummaryJson;
    const parsed = try std.json.parseFromSlice(T, allocator, try row.get([]const u8, 0), .{ .allocate = .alloc_always });
    errdefer parsed.deinit();
    if (try result.next() != null) return error.UnexpectedSummaryJson;
    return parsed;
}

/// The stored summaries of one entry equal the oracle's, with rows compared
/// in key order, because a table keeps no row order.
fn expectGoldenSummaryTables(allocator: std.mem.Allocator, conn: *pg.Conn, fixture_name: []const u8) !void {
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/golden/real/{s}.json", .{fixture_name});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(1024 * 1024));
    defer allocator.free(bytes);
    const Document = struct { structure_summary: GoldenSummary };
    const document = try std.json.parseFromSlice(Document, allocator, bytes, .{ .ignore_unknown_fields = true });
    defer document.deinit();
    const golden = document.value.structure_summary;
    std.mem.sort(structure.Chain, golden.chains, {}, byText(structure.Chain, "label_asym_id"));
    std.mem.sort(structure.Entity, golden.entities, {}, byText(structure.Entity, "entity_id"));
    std.mem.sort(GoldenSummary.Assembly, golden.assemblies, {}, byText(GoldenSummary.Assembly, "assembly_id"));
    for (golden.assemblies) |assembly| {
        std.mem.sort(structure.AssemblyEntity, assembly.entities, {}, byText(structure.AssemblyEntity, "entity_id"));
    }

    var pdbid_buffer: [16]u8 = undefined;
    const pdbid = std.ascii.lowerString(&pdbid_buffer, fixture_name);

    const entry = try queryJson(?structure.Entry, allocator, conn,
        \\select coalesce((select (to_jsonb(a) - 'pdbid')::text from zmine_atom_site_summary a where a.pdbid = $1), 'null')
    , pdbid);
    defer entry.deinit();
    try std.testing.expectEqualDeep(golden.entry, entry.value);

    const chains = try queryJson([]structure.Chain, allocator, conn,
        \\select coalesce(jsonb_agg(to_jsonb(c) - 'pdbid' order by c.label_asym_id collate "C"), '[]')::text
        \\from zmine_chain_summary c where c.pdbid = $1
    , pdbid);
    defer chains.deinit();
    try std.testing.expectEqualDeep(golden.chains, chains.value);

    const entities = try queryJson([]structure.Entity, allocator, conn,
        \\select coalesce(jsonb_agg(to_jsonb(e) - 'pdbid' order by e.entity_id collate "C"), '[]')::text
        \\from zmine_entity_summary e where e.pdbid = $1
    , pdbid);
    defer entities.deinit();
    try std.testing.expectEqualDeep(golden.entities, entities.value);

    const assemblies = try queryJson([]GoldenSummary.Assembly, allocator, conn,
        \\select coalesce(jsonb_agg(
        \\    (to_jsonb(a) - 'pdbid') || jsonb_build_object('entities', coalesce((
        \\        select jsonb_agg(to_jsonb(e) - 'pdbid' - 'assembly_id' order by e.entity_id collate "C")
        \\        from zmine_assembly_entity e
        \\        where e.pdbid = a.pdbid and e.assembly_id = a.assembly_id
        \\    ), '[]'::jsonb))
        \\    order by a.assembly_id collate "C"
        \\), '[]')::text
        \\from zmine_assembly_summary a where a.pdbid = $1
    , pdbid);
    defer assemblies.deinit();
    try std.testing.expectEqualDeep(golden.assemblies, assemblies.value);

    const elements = try queryJson([]structure.Element, allocator, conn,
        \\select coalesce(jsonb_agg(to_jsonb(x) - 'pdbid' order by x.type_symbol collate "C"), '[]')::text
        \\from zmine_atom_site_element x where x.pdbid = $1
    , pdbid);
    defer elements.deinit();
    try std.testing.expectEqualDeep(golden.elements, elements.value);
}

/// One item of a golden record: its CIF value state and, when present, its
/// text.
const GoldenField = struct {
    state: []const u8,
    value: ?[]const u8 = null,
};

/// The part of a golden document that describes category rows. The first
/// field of each record is the key that identifies its row within an entry.
const Golden = struct {
    data_block: []const u8,
    records: struct {
        entry: []const struct { id: GoldenField },
        @"struct": []const struct {
            entry_id: GoldenField,
            title: GoldenField,
            pdbx_descriptor: GoldenField,
        },
        entity: []const struct {
            id: GoldenField,
            type: GoldenField,
            pdbx_description: GoldenField,
        },
        struct_asym: []const struct {
            id: GoldenField,
            entity_id: GoldenField,
            details: GoldenField,
        },
    },
};

/// Compares the four category tables of one entry with its golden records.
/// A present value equals its column; absent, `.`, and `?` are all NULL.
fn expectGoldenCategoryRows(allocator: std.mem.Allocator, conn: *pg.Conn, fixture_name: []const u8) !void {
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/golden/real/{s}.json", .{fixture_name});
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(1024 * 1024));
    defer allocator.free(text);
    const parsed = try std.json.parseFromSlice(Golden, allocator, text, .{ .ignore_unknown_fields = true });
    defer parsed.deinit();
    const golden = &parsed.value;
    // The goldens name the block as the file does; rows are keyed in lower
    // case.
    const pdbid: []const u8 = try std.ascii.allocLowerString(allocator, golden.data_block);
    defer allocator.free(pdbid);

    inline for (@typeInfo(@TypeOf(golden.records)).@"struct".fields) |category| {
        const records = @field(golden.records, category.name);
        try std.testing.expect(records.len != 0);
        try expectCount(
            conn,
            "select count(*)::int8 from \"" ++ category.name ++ "\" where pdbid = $1",
            .{pdbid},
            records.len,
        );
        const fields = @typeInfo(@TypeOf(records[0])).@"struct".fields;
        for (records) |record| {
            const key: GoldenField = @field(record, fields[0].name);
            try std.testing.expectEqualStrings("present", key.state);
            inline for (fields) |field| {
                const want: GoldenField = @field(record, field.name);
                const is_present = std.mem.eql(u8, want.state, "present");
                try std.testing.expectEqual(is_present, want.value != null);
                if (!is_present) {
                    try std.testing.expect(std.mem.eql(u8, want.state, "absent") or
                        std.mem.eql(u8, want.state, "not_applicable") or
                        std.mem.eql(u8, want.state, "unknown"));
                }
                try expectCount(
                    conn,
                    "select count(*)::int8 from \"" ++ category.name ++ "\" where pdbid = $1 and \"" ++
                        fields[0].name ++ "\" = $2 and \"" ++ field.name ++ "\" is not distinct from $3::text",
                    .{ pdbid, key.value.?, want.value },
                    1,
                );
            }
        }
    }
}

fn expectCount(conn: *pg.Conn, comptime sql: []const u8, values: anytype, want: usize) !void {
    var result = try conn.query(sql, values);
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingCountRow;
    try std.testing.expectEqual(@as(i64, @intCast(want)), try row.get(i64, 0));
    try std.testing.expectEqual(null, try result.next());
}

fn expectTotalRows(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_block)::int8,
        \\    (select count(*) from entry)::int8,
        \\    (select count(*) from "struct")::int8,
        \\    (select count(*) from entity)::int8,
        \\    (select count(*) from struct_asym)::int8,
        \\    (select sum(row_count) from zmine_atom_site_summary)::int8,
        \\    (select count(*) from struct_asym where details is null)::int8
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingTotalRow;
    try std.testing.expectEqual(@as(i64, 5), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 5), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 5), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 13), try row.get(i64, 3));
    try std.testing.expectEqual(@as(i64, 22), try row.get(i64, 4));
    try std.testing.expectEqual(@as(i64, 19_180), try row.get(i64, 5));
    try std.testing.expectEqual(@as(i64, 22), try row.get(i64, 6));
    try std.testing.expectEqual(null, try result.next());
}
