//! PostgreSQL integration coverage over the committed compressed PDB corpus.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");

const Expected = struct {
    block_name: []const u8,
    fixture_name: []const u8,
    entity_count: i64,
    struct_asym_count: i64,
    atom_rows: i64,
    model_count: i64,
    has_altloc: bool = false,
    altloc_id_count: i64 = 0,
    altloc_rows: i64 = 0,
    occupancy_minimum: f64,
    occupancy_maximum: f64,
    b_iso_minimum: f64,
    b_iso_maximum: f64,
    b_iso_mean: f64,
    bounds_minimum: [3]f64,
    bounds_maximum: [3]f64,
    group_atom_rows: i64,
    group_hetatm_rows: i64 = 0,
    hydrogen_rows: i64 = 0,
    deuterium_rows: i64 = 0,
    heavy_atom_rows: i64,
    unknown_element_rows: i64 = 0,
    label_asym_count: i64,
    auth_asym_count: i64,
    struct_conn_rows: i64 = 0,
    unobserved_atom_rows: i64 = 0,
    entity_poly_seq_rows: i64,
    nonpoly_scheme_rows: i64 = 0,
    struct_conf_rows: i64,
    sheet_range_rows: i64,
    /// Null when the entry does not report `struct_sheet_order`.
    sheet_order_rows: ?i64,
    sheet_order_parallel_rows: i64 = 0,
    sheet_order_antiparallel_rows: i64 = 0,
};

const expected = [_]Expected{
    .{ .block_name = "1CRN", .fixture_name = "1crn", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 327, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 3.38, .b_iso_maximum = 28.98, .b_iso_mean = 6.921559633027523, .bounds_minimum = .{ -3.097, -0.516, -7.422 }, .bounds_maximum = .{ 24.284, 20.937, 19.58 }, .group_atom_rows = 327, .heavy_atom_rows = 327, .label_asym_count = 1, .auth_asym_count = 1, .struct_conn_rows = 3, .entity_poly_seq_rows = 46, .struct_conf_rows = 2, .sheet_range_rows = 2, .sheet_order_rows = 1, .sheet_order_antiparallel_rows = 1 },
    .{ .block_name = "1D3Z", .fixture_name = "1d3z", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 12_310, .model_count = 10, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 0, .b_iso_maximum = 42.75, .b_iso_mean = 6.500641754671001, .bounds_minimum = .{ 35.63, -95.405, -29.806 }, .bounds_maximum = .{ 68.279, -64.988, 17.911 }, .group_atom_rows = 12_310, .hydrogen_rows = 6_290, .heavy_atom_rows = 6_020, .label_asym_count = 1, .auth_asym_count = 1, .entity_poly_seq_rows = 76, .struct_conf_rows = 3, .sheet_range_rows = 5, .sheet_order_rows = 4, .sheet_order_parallel_rows = 1, .sheet_order_antiparallel_rows = 3 },
    .{ .block_name = "1UBQ", .fixture_name = "1ubq", .entity_count = 2, .struct_asym_count = 2, .atom_rows = 660, .model_count = 1, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 2, .b_iso_maximum = 46.9, .b_iso_mean = 14.316651515151527, .bounds_minimum = .{ 14.882, 13.048, -1.744 }, .bounds_maximum = .{ 45.747, 46.814, 36.251 }, .group_atom_rows = 602, .group_hetatm_rows = 58, .heavy_atom_rows = 660, .label_asym_count = 2, .auth_asym_count = 1, .entity_poly_seq_rows = 76, .nonpoly_scheme_rows = 58, .struct_conf_rows = 2, .sheet_range_rows = 5, .sheet_order_rows = 4, .sheet_order_parallel_rows = 1, .sheet_order_antiparallel_rows = 3 },
    .{ .block_name = "4HHB", .fixture_name = "4hhb", .entity_count = 5, .struct_asym_count = 14, .atom_rows = 4_779, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 4.91, .b_iso_maximum = 80.12, .b_iso_mean = 24.796112157355036, .bounds_minimum = .{ -24.242, -15.297, 10.19 }, .bounds_maximum = .{ 46.081, 41.915, 70.977 }, .group_atom_rows = 4_384, .group_hetatm_rows = 395, .heavy_atom_rows = 4_779, .label_asym_count = 14, .auth_asym_count = 4, .struct_conn_rows = 4, .unobserved_atom_rows = 8, .entity_poly_seq_rows = 287, .nonpoly_scheme_rows = 227, .struct_conf_rows = 32, .sheet_range_rows = 0, .sheet_order_rows = null },
    .{ .block_name = "5PTI", .fixture_name = "5pti", .entity_count = 4, .struct_asym_count = 4, .atom_rows = 1_104, .model_count = 1, .has_altloc = true, .altloc_id_count = 2, .altloc_rows = 34, .occupancy_minimum = 0.3, .occupancy_maximum = 1, .b_iso_minimum = 5.77, .b_iso_maximum = 91.84, .b_iso_mean = 19.09660326086957, .bounds_minimum = .{ 15.833, -4.018, -15.922 }, .bounds_maximum = .{ 41.738, 24.661, 18.071 }, .group_atom_rows = 909, .group_hetatm_rows = 195, .hydrogen_rows = 344, .deuterium_rows = 229, .heavy_atom_rows = 530, .unknown_element_rows = 1, .label_asym_count = 4, .auth_asym_count = 1, .struct_conn_rows = 3, .entity_poly_seq_rows = 58, .nonpoly_scheme_rows = 65, .struct_conf_rows = 2, .sheet_range_rows = 3, .sheet_order_rows = 2, .sheet_order_antiparallel_rows = 2 },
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
    try zmine.postgres.createSchema(&conn, &zmine.category.Selection.none);

    for (expected) |fixture| {
        try importFixture(allocator, &conn, fixture.fixture_name);
    }

    try expectGoldenRows(&conn);
    try expectMetadataGoldenRows(&conn);
    try expectSelectedFieldStatesAndValues(&conn);
    try expectTotalRows(&conn);
}

fn expectMetadataGoldenRows(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select c.block_name, sc.row_count, u.atom_row_count,
        \\       c.entity_poly_seq_row_count, n.scheme_row_count,
        \\       s.struct_conf_row_count, s.struct_sheet_range_row_count,
        \\       (select coalesce(sum(e.row_count), 0)::int8
        \\        from zmine_struct_conn_edge e where e.block_name = c.block_name),
        \\       s.struct_sheet_order_row_count,
        \\       s.struct_sheet_order_parallel_row_count,
        \\       s.struct_sheet_order_antiparallel_row_count,
        \\       s.struct_sheet_order_unknown_sense_row_count
        \\from zmine_composition_summary c
        \\join zmine_struct_conn_summary sc using (block_name)
        \\join zmine_unobserved_summary u using (block_name)
        \\join zmine_secondary_structure_summary s using (block_name)
        \\join zmine_nonpoly_summary n using (block_name)
        \\order by c.block_name
    , .{});
    defer result.deinit();
    for (expected) |want| {
        const row = (try result.next()) orelse return error.MissingMetadataGoldenRow;
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 0));
        try std.testing.expectEqual(want.struct_conn_rows, (try row.get(?i64, 1)) orelse 0);
        try std.testing.expectEqual(want.unobserved_atom_rows, (try row.get(?i64, 2)) orelse 0);
        try std.testing.expectEqual(want.entity_poly_seq_rows, try row.get(i64, 3));
        try std.testing.expectEqual(want.nonpoly_scheme_rows, (try row.get(?i64, 4)) orelse 0);
        try std.testing.expectEqual(want.struct_conf_rows, try row.get(i64, 5));
        try std.testing.expectEqual(want.sheet_range_rows, (try row.get(?i64, 6)) orelse 0);
        try std.testing.expectEqual(want.struct_conn_rows, try row.get(i64, 7));
        try std.testing.expectEqual(want.sheet_order_rows, try row.get(?i64, 8));
        try std.testing.expectEqual(want.sheet_order_parallel_rows, try row.get(i64, 9));
        try std.testing.expectEqual(want.sheet_order_antiparallel_rows, try row.get(i64, 10));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 11));
    }
    try std.testing.expectEqual(null, try result.next());
}

fn importFixture(allocator: std.mem.Allocator, conn: *pg.Conn, fixture_name: []const u8) !void {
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

    const outcome = try zmine.ingest.ingestReader(allocator, gzip.reader(), path);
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
            .profile_name = "core-summary-v4",
            .tool = "zmine-test",
            .tool_version = "0.1.0-test",
        },
    });
    try gzip.finish();
    try std.testing.expectEqual(null, gzip.failure());
}

fn expectGoldenRows(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select b.block_name,
        \\       (select count(*) from zmine_entry where block_name = b.block_name)::int8,
        \\       (select count(*) from zmine_struct where block_name = b.block_name)::int8,
        \\       (select count(*) from zmine_entity where block_name = b.block_name)::int8,
        \\       (select count(*) from zmine_struct_asym where block_name = b.block_name)::int8,
        \\       a.block_name is not null, row_count, model_count_state,
        \\       model_count, has_altloc, altloc_id_count, altloc_row_count,
        \\       occupancy_state, occupancy_value_count, occupancy_minimum,
        \\       occupancy_maximum, occupancy_out_of_range_row_count,
        \\       b_iso_or_equiv_state, b_iso_or_equiv_value_count,
        \\       b_iso_or_equiv_minimum, b_iso_or_equiv_maximum,
        \\       b_iso_or_equiv_mean, b_iso_or_equiv_negative_row_count,
        \\       cartn_bounds_state, cartn_point_count,
        \\       cartn_x_minimum, cartn_y_minimum, cartn_z_minimum,
        \\       cartn_x_maximum, cartn_y_maximum, cartn_z_maximum,
        \\       cartn_missing_row_count, pdb_ins_code_state,
        \\       has_pdb_ins_code, pdb_ins_code_row_count,
        \\       pdb_ins_code_unreported_row_count,
        \\       group_pdb_atom_row_count, group_pdb_hetatm_row_count,
        \\       group_pdb_unknown_row_count,
        \\       element_hydrogen_row_count, element_deuterium_row_count,
        \\       element_heavy_atom_row_count, element_unknown_type_symbol_row_count,
        \\       label_asym_id_count_state, label_asym_id_count,
        \\       auth_asym_id_count_state, auth_asym_id_count
        \\from zmine_block b
        \\left join zmine_atom_site_summary a using (block_name)
        \\order by b.block_name
    , .{});
    defer result.deinit();

    for (expected) |want| {
        const row = (try result.next()) orelse return error.MissingGoldenRow;
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 0));
        try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 1));
        try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
        try std.testing.expectEqual(want.entity_count, try row.get(i64, 3));
        try std.testing.expectEqual(want.struct_asym_count, try row.get(i64, 4));
        try std.testing.expect(try row.get(bool, 5));
        try std.testing.expectEqual(want.atom_rows, try row.get(i64, 6));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 7));
        try std.testing.expectEqual(want.model_count, try row.get(i64, 8));
        try std.testing.expectEqual(want.has_altloc, try row.get(bool, 9));
        try std.testing.expectEqual(want.altloc_id_count, try row.get(i64, 10));
        try std.testing.expectEqual(want.altloc_rows, try row.get(i64, 11));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 12));
        try std.testing.expectEqual(want.atom_rows, try row.get(i64, 13));
        try std.testing.expectEqual(want.occupancy_minimum, try row.get(f64, 14));
        try std.testing.expectEqual(want.occupancy_maximum, try row.get(f64, 15));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 16));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 17));
        try std.testing.expectEqual(want.atom_rows, try row.get(i64, 18));
        try std.testing.expectEqual(want.b_iso_minimum, try row.get(f64, 19));
        try std.testing.expectEqual(want.b_iso_maximum, try row.get(f64, 20));
        try std.testing.expectEqual(want.b_iso_mean, try row.get(f64, 21));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 22));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 23));
        try std.testing.expectEqual(want.atom_rows, try row.get(i64, 24));
        inline for (0..3) |axis| {
            try std.testing.expectEqual(want.bounds_minimum[axis], try row.get(f64, 25 + axis));
            try std.testing.expectEqual(want.bounds_maximum[axis], try row.get(f64, 28 + axis));
        }
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 31));
        try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 32));
        try std.testing.expect(!(try row.get(bool, 33)));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 34));
        try std.testing.expectEqual(want.atom_rows, try row.get(i64, 35));
        try std.testing.expectEqual(want.group_atom_rows, try row.get(i64, 36));
        try std.testing.expectEqual(want.group_hetatm_rows, try row.get(i64, 37));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 38));
        try std.testing.expectEqual(want.hydrogen_rows, try row.get(i64, 39));
        try std.testing.expectEqual(want.deuterium_rows, try row.get(i64, 40));
        try std.testing.expectEqual(want.heavy_atom_rows, try row.get(i64, 41));
        try std.testing.expectEqual(want.unknown_element_rows, try row.get(i64, 42));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 43));
        try std.testing.expectEqual(want.label_asym_count, try row.get(i64, 44));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 45));
        try std.testing.expectEqual(want.auth_asym_count, try row.get(i64, 46));
    }
    try std.testing.expectEqual(null, try result.next());
}

fn expectSelectedFieldStatesAndValues(conn: *pg.Conn) !void {
    var primary_records = try conn.query(
        \\select b.block_name, e.id_state, e.id_value,
        \\       s.entry_id_state, s.entry_id_value, s.title_state,
        \\       s.pdbx_descriptor_state, s.pdbx_descriptor_value
        \\from zmine_block b
        \\join zmine_entry e on e.block_name = b.block_name and e.ordinal = 0
        \\join zmine_struct s on s.block_name = b.block_name and s.ordinal = 0
        \\order by b.block_name
    , .{});
    defer primary_records.deinit();

    for (expected) |want| {
        const row = (try primary_records.next()) orelse return error.MissingPrimaryRecordRow;
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 0));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 1));
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 2));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 3));
        try std.testing.expectEqualStrings(want.block_name, try row.get([]const u8, 4));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 5));
        // The source files omit this optional item entirely. The ingest
        // contract preserves that distinction instead of normalizing it to ?.
        try std.testing.expectEqualStrings("absent", try row.get([]const u8, 6));
        try std.testing.expectEqual(null, try row.get(?[]const u8, 7));
    }
    try std.testing.expectEqual(null, try primary_records.next());

    var selected_entities = try conn.query(
        \\select block_name, ordinal, id_state, id_value,
        \\       type_state, type_value,
        \\       pdbx_description_state, pdbx_description_value
        \\from zmine_entity
        \\where (block_name = '1UBQ' and ordinal = 1)
        \\   or (block_name = '4HHB' and ordinal = 4)
        \\   or (block_name = '5PTI' and ordinal = 3)
        \\order by block_name
    , .{});
    defer selected_entities.deinit();

    const water_entities = [_]struct { block: []const u8, ordinal: i64, id: []const u8 }{
        .{ .block = "1UBQ", .ordinal = 1, .id = "2" },
        .{ .block = "4HHB", .ordinal = 4, .id = "5" },
        .{ .block = "5PTI", .ordinal = 3, .id = "4" },
    };
    for (water_entities) |want| {
        const row = (try selected_entities.next()) orelse return error.MissingWaterEntityRow;
        try std.testing.expectEqualStrings(want.block, try row.get([]const u8, 0));
        try std.testing.expectEqual(want.ordinal, try row.get(i64, 1));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 2));
        try std.testing.expectEqualStrings(want.id, try row.get([]const u8, 3));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 4));
        try std.testing.expectEqualStrings("water", try row.get([]const u8, 5));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 6));
        try std.testing.expectEqualStrings("water", try row.get([]const u8, 7));
    }
    try std.testing.expectEqual(null, try selected_entities.next());

    var selected_asym = try conn.query(
        \\select block_name, id_state, id_value,
        \\       entity_id_state, entity_id_value, details_state, details_value
        \\from zmine_struct_asym
        \\where (block_name = '1UBQ' and ordinal = 1)
        \\   or (block_name = '4HHB' and ordinal = 13)
        \\   or (block_name = '5PTI' and ordinal = 3)
        \\order by block_name
    , .{});
    defer selected_asym.deinit();

    const asym_records = [_]struct { block: []const u8, id: []const u8, entity_id: []const u8 }{
        .{ .block = "1UBQ", .id = "B", .entity_id = "2" },
        .{ .block = "4HHB", .id = "N", .entity_id = "5" },
        .{ .block = "5PTI", .id = "D", .entity_id = "4" },
    };
    for (asym_records) |want| {
        const row = (try selected_asym.next()) orelse return error.MissingStructAsymRow;
        try std.testing.expectEqualStrings(want.block, try row.get([]const u8, 0));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 1));
        try std.testing.expectEqualStrings(want.id, try row.get([]const u8, 2));
        try std.testing.expectEqualStrings("present", try row.get([]const u8, 3));
        try std.testing.expectEqualStrings(want.entity_id, try row.get([]const u8, 4));
        try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 5));
        try std.testing.expectEqual(null, try row.get(?[]const u8, 6));
    }
    try std.testing.expectEqual(null, try selected_asym.next());
}

fn expectTotalRows(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_block)::int8,
        \\    (select count(*) from zmine_entry)::int8,
        \\    (select count(*) from zmine_struct)::int8,
        \\    (select count(*) from zmine_entity)::int8,
        \\    (select count(*) from zmine_struct_asym)::int8,
        \\    (select sum(row_count) from zmine_atom_site_summary)::int8,
        \\    (select count(*) from zmine_struct_asym
        \\     where details_state = 'unknown' and details_value is null)::int8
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
