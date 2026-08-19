//! PostgreSQL COPY vertical-slice integration test.
//!
//! This is a separate test root so normal unit tests never require a database.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");

test "synthetic ingest results round-trip through binary COPY" {
    const allocator = std.testing.allocator;
    var environment = try std.testing.environ.createMap(allocator);
    defer environment.deinit();

    const host = environment.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = environment.get("PGPORT") orelse return error.MissingPgPort;
    const username = environment.get("PGUSER") orelse return error.MissingPgUser;
    const database = environment.get("PGDATABASE") orelse return error.MissingPgDatabase;
    const port = try std.fmt.parseInt(u16, port_text, 10);
    // libpq treats PGHOST as a socket directory. pg.zig accepts a complete
    // Unix-domain socket path, so construct PostgreSQL's conventional name.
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
            .application_name = "zmine-integration-test",
        },
    );
    defer conn.deinit();

    // Keep destructive setup/cleanup inside a test-only PostgreSQL schema.
    // A fixed schema name intentionally makes an accidental concurrent/direct
    // run fail closed rather than touching an existing zmine installation.
    _ = try conn.exec("create schema zmine_test_synthetic", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_synthetic cascade", .{}) catch |err|
            std.debug.panic("failed to remove synthetic test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_synthetic", .{});
    try zmine.postgres.createSchema(&conn);

    const cif =
        \\data_copy
        \\_entry.id COPY1
        \\_struct.entry_id COPY1
        \\_struct.title 'Synthetic title'
        \\_struct.pdbx_descriptor ?
        \\loop_
        \\_entity.id
        \\_entity.type
        \\_entity.pdbx_description
        \\1 polymer 'first entity'
        \\2 non-polymer .
        \\loop_
        \\_struct_asym.id
        \\_struct_asym.entity_id
        \\_struct_asym.details
        \\A 1 ?
        \\B 2 .
        \\loop_
        \\_atom_site.id
        \\_atom_site.pdbx_PDB_model_num
        \\_atom_site.label_alt_id
        \\1 1 .
        \\2 1 ?
        \\3 2 A
        \\
    ;
    var reader = std.Io.Reader.fixed(cif);
    const outcome = try zmine.ingest.ingestReader(allocator, &reader, "copy.cif");
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();

    try zmine.postgres.importResults(&conn, &results);
    try expectTableCounts(&conn);
    try expectAtomSummary(&conn);
    try expectNullStates(&conn);

    // The primary-key error occurs inside the block transaction. The rollback
    // must leave the first successful import unchanged and the connection
    // usable for the following golden queries.
    try std.testing.expectError(error.PG, zmine.postgres.importResults(&conn, &results));
    try expectTableCounts(&conn);
    try expectAtomSummary(&conn);
}

fn expectTableCounts(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_block)::int8,
        \\    (select count(*) from zmine_entry)::int8,
        \\    (select count(*) from zmine_struct)::int8,
        \\    (select count(*) from zmine_entity)::int8,
        \\    (select count(*) from zmine_struct_asym)::int8
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingCountRow;
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 3));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 4));
    try std.testing.expectEqual(null, try result.next());
}

fn expectAtomSummary(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select block_name, block_ordinal, atom_summary_present,
        \\       atom_row_count, model_count_state, model_count,
        \\       has_altloc, altloc_id_count, altloc_row_count
        \\from zmine_block
        \\order by block_ordinal
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingSummaryRow;
    try std.testing.expectEqualStrings("copy", try row.get([]const u8, 0));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 1));
    try std.testing.expect(try row.get(bool, 2));
    try std.testing.expectEqual(@as(i64, 3), try row.get(i64, 3));
    try std.testing.expectEqualStrings("present", try row.get([]const u8, 4));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 5));
    try std.testing.expect(try row.get(bool, 6));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 7));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 8));
    try std.testing.expectEqual(null, try result.next());
}

fn expectNullStates(conn: *pg.Conn) !void {
    var struct_result = try conn.query(
        \\select pdbx_descriptor_state, pdbx_descriptor_value
        \\from zmine_struct
        \\where block_name = 'copy' and ordinal = 0
    , .{});
    defer struct_result.deinit();

    const struct_row = (try struct_result.next()) orelse return error.MissingStructRow;
    try std.testing.expectEqualStrings("unknown", try struct_row.get([]const u8, 0));
    try std.testing.expectEqual(null, try struct_row.get(?[]const u8, 1));
    try std.testing.expectEqual(null, try struct_result.next());

    var entity_result = try conn.query(
        \\select ordinal, id_value, type_value,
        \\       pdbx_description_state, pdbx_description_value
        \\from zmine_entity
        \\where block_name = 'copy'
        \\order by ordinal
    , .{});
    defer entity_result.deinit();

    const first = (try entity_result.next()) orelse return error.MissingEntityRow;
    try std.testing.expectEqual(@as(i64, 0), try first.get(i64, 0));
    try std.testing.expectEqualStrings("1", try first.get([]const u8, 1));
    try std.testing.expectEqualStrings("polymer", try first.get([]const u8, 2));
    try std.testing.expectEqualStrings("present", try first.get([]const u8, 3));
    try std.testing.expectEqualStrings("first entity", try first.get([]const u8, 4));

    const second = (try entity_result.next()) orelse return error.MissingEntityRow;
    try std.testing.expectEqual(@as(i64, 1), try second.get(i64, 0));
    try std.testing.expectEqualStrings("2", try second.get([]const u8, 1));
    try std.testing.expectEqualStrings("non-polymer", try second.get([]const u8, 2));
    try std.testing.expectEqualStrings("not_applicable", try second.get([]const u8, 3));
    try std.testing.expectEqual(null, try second.get(?[]const u8, 4));
    try std.testing.expectEqual(null, try entity_result.next());
}

test {
    _ = @import("postgres_real_fixture_test.zig");
}
