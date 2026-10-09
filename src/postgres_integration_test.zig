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
    try zmine.postgres.createSchema(&conn, &zmine.category.Selection.none);
    try expectAtomSiteColumnsMatchProfile(&conn);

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
        \\_struct_conn.id
        \\_struct_conn.conn_type_id
        \\_struct_conn.ptnr1_label_asym_id
        \\_struct_conn.ptnr2_label_asym_id
        \\c1 disulf B A
        \\loop_
        \\_pdbx_unobs_or_zero_occ_atoms.id
        \\_pdbx_unobs_or_zero_occ_atoms.occupancy_flag
        \\_pdbx_unobs_or_zero_occ_atoms.polymer_flag
        \\1 1 Y
        \\_pdbx_struct_assembly.id 1
        \\_struct_conf.id CONF1
        \\loop_
        \\_atom_site.id
        \\_atom_site.pdbx_PDB_model_num
        \\_atom_site.label_alt_id
        \\_atom_site.pdbx_PDB_ins_code
        \\1 1 . .
        \\2 1 ? .
        \\3 2 A .
        \\
    ;
    var reader = std.Io.Reader.fixed(cif);
    const outcome = try zmine.ingest.ingestReader(allocator, &reader, "copy.cif");
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();

    const initial_receipt = try zmine.postgres.importResults(
        &conn,
        &results,
        testImportOptions("copy.cif", .@"error"),
    );
    try std.testing.expectEqual(@as(usize, 1), initial_receipt.blocks_loaded);
    try expectTableCounts(&conn);
    try expectAtomSummary(&conn);
    try expectMetadataSummary(&conn);
    try expectNullStates(&conn);
    try expectNumericSummaryConstraints(&conn);
    try expectMetadataSummaryConstraints(&conn);

    // The primary-key error occurs inside the input transaction. The rollback
    // must leave the first successful import unchanged and the connection
    // usable for the following golden queries.
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &results, testImportOptions("duplicate.cif", .@"error")),
    );
    try expectTableCounts(&conn);
    try expectAtomSummary(&conn);

    const partial_cif =
        \\data_new_block
        \\_entry.id NEW
        \\data_copy
        \\_entry.id DUPLICATE
        \\
    ;
    var partial_reader = std.Io.Reader.fixed(partial_cif);
    const partial_outcome = try zmine.ingest.ingestReader(
        allocator,
        &partial_reader,
        "partial.cif",
    );
    var partial = switch (partial_outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer partial.deinit();
    try std.testing.expectEqual(@as(usize, 2), partial.blocks.len);
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &partial, testImportOptions("partial.cif", .@"error")),
    );

    var partial_count = try conn.query(
        "select count(*)::int8 from zmine_block where block_name = 'new_block'",
        .{},
    );
    defer partial_count.deinit();
    const partial_row = (try partial_count.next()) orelse return error.MissingPartialCount;
    try std.testing.expectEqual(@as(i64, 0), try partial_row.get(i64, 0));
    try std.testing.expectEqual(null, try partial_count.next());
    try expectTableCounts(&conn);

    const replacement_cif =
        \\data_copy
        \\_entry.id REPLACED
        \\_struct.entry_id REPLACED
        \\_struct.title 'Replacement title'
        \\loop_
        \\_atom_site.id
        \\_atom_site.pdbx_PDB_model_num
        \\_atom_site.label_alt_id
        \\1 7 .
        \\
    ;
    var replacement_reader = std.Io.Reader.fixed(replacement_cif);
    const replacement_outcome = try zmine.ingest.ingestReader(
        allocator,
        &replacement_reader,
        "replacement.cif",
    );
    var replacement = switch (replacement_outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer replacement.deinit();

    const warnings = [_]zmine.postgres.ImportWarning{
        .{
            .code = "missing_optional_item",
            .message = "optional item was absent",
            .location = .{ .line = 4, .column = 2 },
        },
        .{
            .code = "source_notice",
            .message = "source-level warning without a location",
        },
    };
    var replacement_options = testImportOptions("replacement.cif", .replace);
    replacement_options.provenance.manifest_source = "synthetic-manifest.txt";
    replacement_options.input_ordinal = 7;
    replacement_options.warnings = &warnings;
    const replacement_receipt = try zmine.postgres.importResults(
        &conn,
        &replacement,
        replacement_options,
    );
    try expectReplacementState(&conn, replacement_receipt.run_id);

    // Force a failure after the replacement transaction deletes the old block
    // and inserts the new parent row. PostgreSQL must restore the previous
    // block and child rows when the following binary COPY fails.
    {
        _ = try conn.exec(
            \\create function zmine_test_reject_entry() returns trigger
            \\language plpgsql as $$
            \\begin
            \\    raise exception 'forced replacement failure';
            \\end
            \\$$
        , .{});
        _ = try conn.exec(
            \\create trigger zmine_test_reject_entry
            \\before insert on zmine_entry
            \\for each row execute function zmine_test_reject_entry()
        , .{});
        defer {
            _ = conn.exec("drop trigger zmine_test_reject_entry on zmine_entry", .{}) catch {};
            _ = conn.exec("drop function zmine_test_reject_entry()", .{}) catch {};
        }
        try std.testing.expectError(
            error.PG,
            zmine.postgres.importResults(
                &conn,
                &results,
                testImportOptions("forced-failure.cif", .replace),
            ),
        );
    }
    try expectReplacementState(&conn, replacement_receipt.run_id);

    const invalid_warnings = [_]zmine.postgres.ImportWarning{.{
        .code = "invalid_location",
        .message = "location zero must violate the database constraint",
        .location = .{ .line = 0, .column = 1 },
    }};
    var invalid_warning_options = testImportOptions("must-roll-back.cif", .replace);
    invalid_warning_options.warnings = &invalid_warnings;
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &results, invalid_warning_options),
    );
    try expectReplacementState(&conn, replacement_receipt.run_id);

    var unknown_profile_options = testImportOptions("unknown-profile.cif", .replace);
    unknown_profile_options.provenance.profile_name = "not-the-resolved-name";
    try std.testing.expectError(
        error.UnknownProfile,
        zmine.postgres.importResults(&conn, &results, unknown_profile_options),
    );
    try expectImportRuns(&conn, initial_receipt.run_id, replacement_receipt.run_id);
    try expectBlockWithoutAtomSite(allocator, &conn);
    try expectCaseInsensitiveBlockIdentity(allocator, &conn);
    try expectSingleStoredProfile(allocator, &conn);
    try expectHistoryPruning(&conn);
}

test "PostgreSQL schema version 10 fails closed under version 11 binary" {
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
            .application_name = "zmine-schema-version-test",
        },
    );
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_schema_version", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_schema_version cascade", .{}) catch |err|
            std.debug.panic("failed to remove schema-version test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_schema_version", .{});
    try zmine.postgres.createSchema(&conn, &zmine.category.Selection.none);
    _ = try conn.exec(
        "update zmine_schema_metadata set schema_version = 10 where schema_key = 'zmine'",
        .{},
    );

    var reader = std.Io.Reader.fixed("data_rejected\n_entry.id REJECTED\n");
    const outcome = try zmine.ingest.ingestReader(allocator, &reader, "rejected.cif");
    var rejected = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer rejected.deinit();

    try std.testing.expectError(error.UnsupportedSchemaVersion, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));
    try std.testing.expectError(
        error.UnsupportedSchemaVersion,
        zmine.postgres.importResults(
            &conn,
            &rejected,
            testImportOptions("must-not-be-recorded.cif", .@"error"),
        ),
    );

    var result = try conn.query(
        \\select
        \\    (select schema_version from zmine_schema_metadata where schema_key = 'zmine'),
        \\    (select count(*) from zmine_import_run)::int8,
        \\    (select count(*) from zmine_block)::int8
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingSchemaVersionRow;
    try std.testing.expectEqual(@as(i64, 10), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 2));
    try std.testing.expectEqual(null, try result.next());
}

test "writers to one schema serialize on the metadata row" {
    const allocator = std.testing.allocator;
    var environment = try std.testing.environ.createMap(allocator);
    defer environment.deinit();

    var writer = try openTestConnection(allocator, &environment, "zmine-writer-lock-test");
    defer writer.deinit();
    var holder = try openTestConnection(allocator, &environment, "zmine-writer-lock-holder");
    defer holder.deinit();

    _ = try writer.exec("create schema zmine_test_writer_lock", .{});
    defer {
        holder.rollback() catch {};
        _ = writer.exec("drop schema zmine_test_writer_lock cascade", .{}) catch |err|
            std.debug.panic("failed to remove writer-lock test schema: {s}", .{@errorName(err)});
    }
    _ = try writer.exec("set search_path to zmine_test_writer_lock", .{});
    try zmine.postgres.createSchema(&writer, &zmine.category.Selection.none);
    _ = try writer.exec("set lock_timeout = '200ms'", .{});

    // Stand in for another writer that is inside its import transaction.
    _ = try holder.exec("set search_path to zmine_test_writer_lock", .{});
    try holder.begin();
    {
        var held = try holder.query(
            "select schema_version from zmine_schema_metadata where schema_key = 'zmine' for update",
            .{},
        );
        defer held.deinit();
        while (try held.next()) |_| {}
    }

    try std.testing.expectError(
        error.PG,
        importSingleEntryBlock(allocator, &writer, "queued", .@"error"),
    );
    // lock_not_available: the import waited for the other writer.
    try std.testing.expectEqualStrings("55P03", writer.err.?.code);

    try holder.rollback();
    try importSingleEntryBlock(allocator, &writer, "queued", .@"error");

    var result = try writer.query(
        \\select
        \\    (select count(*) from zmine_import_run)::int8,
        \\    (select count(*) from zmine_block where block_name = 'queued')::int8
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingWriterLockRow;
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 1));
    try std.testing.expectEqual(null, try result.next());
}

fn openTestConnection(
    allocator: std.mem.Allocator,
    environment: anytype,
    application_name: []const u8,
) !pg.Conn {
    const host = environment.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = environment.get("PGPORT") orelse return error.MissingPgPort;
    const username = environment.get("PGUSER") orelse return error.MissingPgUser;
    const database = environment.get("PGDATABASE") orelse return error.MissingPgDatabase;
    const socket_path = try std.fmt.allocPrint(
        allocator,
        "{s}/.s.PGSQL.{s}",
        .{ host, port_text },
    );
    defer allocator.free(socket_path);

    return pg.Conn.openAndAuth(
        allocator,
        .{
            .host = socket_path,
            .port = try std.fmt.parseInt(u16, port_text, 10),
            .io = std.testing.io,
        },
        .{
            .username = username,
            .database = database,
            .password = environment.get("PGPASSWORD"),
            .application_name = application_name,
        },
    );
}

test "unversioned PostgreSQL layout fails closed" {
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
            .application_name = "zmine-unversioned-schema-test",
        },
    );
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_unversioned_schema", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_unversioned_schema cascade", .{}) catch |err|
            std.debug.panic("failed to remove unversioned-schema test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_unversioned_schema", .{});
    _ = try conn.exec("create table zmine_block (block_name text primary key)", .{});

    try std.testing.expectError(error.SchemaVersionMissing, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));

    {
        var result = try conn.query(
            "select to_regclass('zmine_schema_metadata') is null, count(*)::int8 from zmine_block",
            .{},
        );
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingUnversionedState;
        try std.testing.expect(try row.get(bool, 0));
        try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 1));
        try std.testing.expectEqual(null, try result.next());
    }

    _ = try conn.exec(
        \\create table zmine_schema_metadata (
        \\    schema_key text primary key check (schema_key = 'zmine'),
        \\    schema_version bigint not null check (schema_version > 0),
        \\    categories text not null
        \\)
    , .{});
    _ = try conn.exec(
        "insert into zmine_schema_metadata values ('zmine', $1, '')",
        .{zmine.postgres.schema_version},
    );
    try std.testing.expectError(error.IncompleteSchema, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));
    var incomplete = try conn.query("select to_regclass('zmine_entry') is null", .{});
    defer incomplete.deinit();
    const incomplete_row = (try incomplete.next()) orelse return error.MissingIncompleteState;
    try std.testing.expect(try incomplete_row.get(bool, 0));
    try std.testing.expectEqual(null, try incomplete.next());
}

test "schema setup does not mix search-path or temporary namespaces" {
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
            .application_name = "zmine-schema-shadow-test",
        },
    );
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_shadow_target", .{});
    _ = try conn.exec("create schema zmine_test_shadow_front", .{});
    _ = try conn.exec("create schema zmine_test_temp_target", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_temp_target cascade", .{}) catch |err|
            std.debug.panic("failed to remove temp-target test schema: {s}", .{@errorName(err)});
        _ = conn.exec("drop schema zmine_test_shadow_front cascade", .{}) catch |err|
            std.debug.panic("failed to remove shadow-front test schema: {s}", .{@errorName(err)});
        _ = conn.exec("drop schema zmine_test_shadow_target cascade", .{}) catch |err|
            std.debug.panic("failed to remove shadow-target test schema: {s}", .{@errorName(err)});
    }

    _ = try conn.exec("set search_path to zmine_test_shadow_target", .{});
    try zmine.postgres.createSchema(&conn, &zmine.category.Selection.none);
    _ = try conn.exec("set search_path to zmine_test_shadow_front", .{});
    _ = try conn.exec("create table zmine_block (block_name text primary key)", .{});
    _ = try conn.exec(
        "set search_path to zmine_test_shadow_front, zmine_test_shadow_target",
        .{},
    );

    try std.testing.expectError(error.SchemaVersionMissing, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));

    {
        var result = try conn.query(
            \\select
            \\    to_regclass('zmine_test_shadow_front.zmine_schema_metadata') is null,
            \\    (select schema_version from
            \\        zmine_test_shadow_target.zmine_schema_metadata
            \\     where schema_key = 'zmine')
        , .{});
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingShadowState;
        try std.testing.expect(try row.get(bool, 0));
        try std.testing.expectEqual(zmine.postgres.schema_version, try row.get(i64, 1));
        try std.testing.expectEqual(null, try result.next());
    }

    _ = try conn.exec("set search_path to zmine_test_temp_target", .{});
    _ = try conn.exec("create temporary table zmine_block (block_name text primary key)", .{});
    defer {
        _ = conn.exec("drop table if exists pg_temp.zmine_block", .{}) catch {};
    }
    try std.testing.expectError(error.SchemaNamespaceMismatch, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));

    {
        var temp_result = try conn.query(
            "select to_regclass('zmine_test_temp_target.zmine_schema_metadata') is null",
            .{},
        );
        defer temp_result.deinit();
        const temp_row = (try temp_result.next()) orelse return error.MissingTempShadowState;
        try std.testing.expect(try temp_row.get(bool, 0));
        try std.testing.expectEqual(null, try temp_result.next());
    }

    _ = try conn.exec("set search_path to pg_temp, zmine_test_temp_target", .{});
    try std.testing.expectError(error.ForbiddenTargetSchema, zmine.postgres.createSchema(&conn, &zmine.category.Selection.none));

    var explicit_temp_result = try conn.query(
        \\select
        \\    to_regclass('pg_temp.zmine_schema_metadata') is null,
        \\    to_regclass('zmine_test_temp_target.zmine_schema_metadata') is null
    , .{});
    defer explicit_temp_result.deinit();
    const explicit_temp_row = (try explicit_temp_result.next()) orelse
        return error.MissingExplicitTempState;
    try std.testing.expect(try explicit_temp_row.get(bool, 0));
    try std.testing.expect(try explicit_temp_row.get(bool, 1));
    try std.testing.expectEqual(null, try explicit_temp_result.next());
}

/// The atom-site summary columns are, in order, the resolved profile's
/// `atom_site.<column>` derived-field names.
fn expectAtomSiteColumnsMatchProfile(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select column_name::text
        \\from information_schema.columns
        \\where table_schema = current_schema()
        \\  and table_name = 'zmine_atom_site_summary'
        \\  and column_name <> 'block_name'
        \\order by ordinal_position
    , .{});
    defer result.deinit();

    const prefix = "atom_site.";
    const resolved = try zmine.profile.resolve(zmine.profile.default_name);
    var matched: usize = 0;
    for (resolved.derived_fields) |field| {
        if (!std.mem.startsWith(u8, field.name, prefix)) continue;
        const row = (try result.next()) orelse return error.MissingAtomSiteColumn;
        try std.testing.expectEqualStrings(field.name[prefix.len..], try row.get([]const u8, 0));
        matched += 1;
    }
    try std.testing.expect(matched != 0);
    try std.testing.expectEqual(null, try result.next());
}

fn expectTableCounts(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_block)::int8,
        \\    (select count(*) from zmine_entry)::int8,
        \\    (select count(*) from zmine_struct)::int8,
        \\    (select count(*) from zmine_entity)::int8,
        \\    (select count(*) from zmine_struct_asym)::int8,
        \\    (select count(*) from zmine_import_run)::int8,
        \\    (select count(*) from zmine_import_run_block)::int8,
        \\    (select count(*) from zmine_struct_conn_summary)::int8,
        \\    (select count(*) from zmine_struct_conn_edge)::int8,
        \\    (select count(*) from zmine_unobserved_summary)::int8,
        \\    (select count(*) from zmine_composition_summary)::int8,
        \\    (select count(*) from zmine_assembly_summary)::int8,
        \\    (select count(*) from zmine_secondary_structure_summary)::int8,
        \\    (select count(*) from zmine_atom_site_summary)::int8,
        \\    (select count(*) from zmine_nonpoly_summary)::int8
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingCountRow;
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 3));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 4));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 5));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 6));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 7));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 8));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 9));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 10));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 11));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 12));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 13));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 14));
    try std.testing.expectEqual(null, try result.next());
}

fn expectMetadataSummary(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select c.entity_state, c.entity_row_count,
        \\       c.entity_polymer_row_count, c.entity_nonpolymer_row_count,
        \\       c.struct_asym_state, c.struct_asym_row_count,
        \\       c.struct_asym_polymer_row_count,
        \\       c.struct_asym_nonpolymer_row_count,
        \\       sc.state, sc.row_count,
        \\       u.residue_state, u.residue_row_count,
        \\       a.assembly_state, a.assembly_row_count,
        \\       s.struct_conf_state, s.struct_conf_row_count,
        \\       u.atom_state, u.atom_row_count, u.atom_unobserved_row_count,
        \\       u.atom_polymer_row_count,
        \\       a.operator_list_state, a.operator_list_row_count,
        \\       n.entity_mapping_state, n.entity_mapping_row_count,
        \\       n.scheme_state, n.distinct_present_comp_id_count
        \\from zmine_composition_summary c
        \\join zmine_struct_conn_summary sc using (block_name)
        \\join zmine_unobserved_summary u using (block_name)
        \\join zmine_assembly_summary a using (block_name)
        \\join zmine_secondary_structure_summary s using (block_name)
        \\join zmine_nonpoly_summary n using (block_name)
        \\where block_name = 'copy'
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingMetadataSummary;
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 0));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 3));
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 4));
    try std.testing.expectEqual(@as(i64, 2), try row.get(i64, 5));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 6));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 7));
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 8));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 9));
    try std.testing.expectEqualStrings("not_reported", try row.get([]const u8, 10));
    try std.testing.expectEqual(null, try row.get(?i64, 11));
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 12));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 13));
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 14));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 15));
    try std.testing.expectEqualStrings("reported", try row.get([]const u8, 16));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 17));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 18));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 19));
    try std.testing.expectEqualStrings("not_reported", try row.get([]const u8, 20));
    try std.testing.expectEqual(null, try row.get(?i64, 21));
    try std.testing.expectEqualStrings("not_reported", try row.get([]const u8, 22));
    try std.testing.expectEqual(null, try row.get(?i64, 23));
    try std.testing.expectEqualStrings("not_reported", try row.get([]const u8, 24));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 25));
    try std.testing.expectEqual(null, try result.next());

    var edges = try conn.query(
        \\select conn_type, label_asym_id_a, label_asym_id_b, row_count
        \\from zmine_struct_conn_edge where block_name = 'copy'
    , .{});
    defer edges.deinit();
    const edge = (try edges.next()) orelse return error.MissingStructConnEdge;
    try std.testing.expectEqualStrings("disulfide", try edge.get([]const u8, 0));
    try std.testing.expectEqualStrings("A", try edge.get([]const u8, 1));
    try std.testing.expectEqualStrings("B", try edge.get([]const u8, 2));
    try std.testing.expectEqual(@as(i64, 1), try edge.get(i64, 3));
    try std.testing.expectEqual(null, try edges.next());
}

fn expectAtomSummary(conn: *pg.Conn) !void {
    var result = try conn.query(
        \\select b.block_name, b.block_ordinal, a.block_name is not null,
        \\       row_count, model_count_state, model_count,
        \\       has_altloc, altloc_id_count, altloc_row_count,
        \\       occupancy_state, occupancy_value_count, occupancy_minimum,
        \\       occupancy_maximum, occupancy_out_of_range_row_count,
        \\       b_iso_or_equiv_state, b_iso_or_equiv_value_count,
        \\       b_iso_or_equiv_minimum, b_iso_or_equiv_maximum,
        \\       b_iso_or_equiv_mean, b_iso_or_equiv_negative_row_count,
        \\       cartn_bounds_state, cartn_point_count,
        \\       cartn_x_minimum, cartn_x_maximum,
        \\       cartn_y_minimum, cartn_y_maximum,
        \\       cartn_z_minimum, cartn_z_maximum, cartn_missing_row_count,
        \\       pdb_ins_code_state, has_pdb_ins_code, pdb_ins_code_row_count,
        \\       pdb_ins_code_unreported_row_count,
        \\       group_pdb_atom_row_count, group_pdb_hetatm_row_count,
        \\       group_pdb_unknown_row_count,
        \\       element_hydrogen_row_count, element_deuterium_row_count,
        \\       element_heavy_atom_row_count, element_unknown_type_symbol_row_count,
        \\       label_asym_id_count_state, label_asym_id_count,
        \\       auth_asym_id_count_state, auth_asym_id_count
        \\from zmine_block b
        \\left join zmine_atom_site_summary a using (block_name)
        \\order by b.block_ordinal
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
    try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 9));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 10));
    try std.testing.expectEqual(null, try row.get(?f64, 11));
    try std.testing.expectEqual(null, try row.get(?f64, 12));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 13));
    try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 14));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 15));
    try std.testing.expectEqual(null, try row.get(?f64, 16));
    try std.testing.expectEqual(null, try row.get(?f64, 17));
    try std.testing.expectEqual(null, try row.get(?f64, 18));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 19));
    try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 20));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 21));
    inline for (22..28) |column| try std.testing.expectEqual(null, try row.get(?f64, column));
    try std.testing.expectEqual(@as(i64, 3), try row.get(i64, 28));
    try std.testing.expectEqualStrings("none", try row.get([]const u8, 29));
    try std.testing.expect(!(try row.get(bool, 30)));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 31));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 32));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 33));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 34));
    try std.testing.expectEqual(@as(i64, 3), try row.get(i64, 35));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 36));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 37));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 38));
    try std.testing.expectEqual(@as(i64, 3), try row.get(i64, 39));
    try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 40));
    try std.testing.expectEqual(null, try row.get(?i64, 41));
    try std.testing.expectEqualStrings("unknown", try row.get([]const u8, 42));
    try std.testing.expectEqual(null, try row.get(?i64, 43));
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

fn expectNumericSummaryConstraints(conn: *pg.Conn) !void {
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set occupancy_state = 'present', occupancy_value_count = 1, occupancy_minimum = 'NaN', occupancy_maximum = 1, occupancy_out_of_range_row_count = 0 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set occupancy_value_count = row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set b_iso_or_equiv_state = 'present', b_iso_or_equiv_value_count = 1, b_iso_or_equiv_minimum = 0, b_iso_or_equiv_maximum = 1, b_iso_or_equiv_mean = 2, b_iso_or_equiv_negative_row_count = 0 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set cartn_bounds_state = 'present', cartn_point_count = 1, cartn_x_minimum = '-Infinity', cartn_x_maximum = 1, cartn_y_minimum = 0, cartn_y_maximum = 1, cartn_z_minimum = 0, cartn_z_maximum = 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set has_pdb_ins_code = true where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set group_pdb_unknown_row_count = row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set label_asym_id_count_state = 'present', label_asym_id_count = null where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set has_altloc = false where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_atom_site_summary set altloc_id_count = altloc_row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try expectAtomSummary(conn);
}

fn expectMetadataSummaryConstraints(conn: *pg.Conn) !void {
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_struct_conn_summary set partner3_row_count = row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_unobserved_summary set residue_unobserved_row_count = 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_composition_summary set entity_polymer_row_count = entity_polymer_row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_composition_summary set struct_asym_unresolved_entity_reference_row_count = struct_asym_unknown_type_row_count + 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_composition_summary set entity_poly_polypeptide_l_row_count = 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_nonpoly_summary set distinct_present_comp_id_count = 1 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_assembly_summary set operator_list_row_count = 0 where block_name = 'copy'",
        .{},
    ));
    try std.testing.expectError(error.PG, conn.exec(
        "update zmine_secondary_structure_summary set struct_sheet_order_parallel_row_count = 1 where block_name = 'copy'",
        .{},
    ));
    try expectMetadataSummary(conn);
}

/// A block that does not report `atom_site` keeps its parent row and every
/// non-atom summary row, but has no atom-site summary row.
fn expectBlockWithoutAtomSite(allocator: std.mem.Allocator, conn: *pg.Conn) !void {
    var reader = std.Io.Reader.fixed("data_no_atoms\n_entry.id NOATOMS\n");
    const outcome = try zmine.ingest.ingestReader(allocator, &reader, "no-atoms.cif");
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();
    _ = try zmine.postgres.importResults(conn, &results, testImportOptions("no-atoms.cif", .@"error"));

    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_block where block_name = 'no_atoms')::int8,
        \\    (select count(*) from zmine_atom_site_summary
        \\     where block_name = 'no_atoms')::int8,
        \\    (select count(*) from zmine_composition_summary
        \\     where block_name = 'no_atoms' and entity_state = 'not_reported'
        \\       and entity_row_count is null)::int8,
        \\    (select count(*) from zmine_nonpoly_summary
        \\     where block_name = 'no_atoms' and scheme_state = 'not_reported'
        \\       and scheme_row_count is null)::int8
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingNoAtomSiteRow;
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 3));
    try std.testing.expectEqual(null, try result.next());
}

fn importSingleEntryBlock(
    allocator: std.mem.Allocator,
    conn: *pg.Conn,
    comptime block_name: []const u8,
    on_conflict: zmine.postgres.ConflictPolicy,
) !void {
    var reader = std.Io.Reader.fixed("data_" ++ block_name ++ "\n_entry.id " ++ block_name ++ "\n");
    const outcome = try zmine.ingest.ingestReader(allocator, &reader, block_name ++ ".cif");
    var results = switch (outcome) {
        .results => |value| value,
        .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();
    _ = try zmine.postgres.importResults(
        conn,
        &results,
        testImportOptions(block_name ++ ".cif", on_conflict),
    );
}

/// Block names that differ only in ASCII letter case identify one block.
fn expectCaseInsensitiveBlockIdentity(allocator: std.mem.Allocator, conn: *pg.Conn) !void {
    try importSingleEntryBlock(allocator, conn, "CaseBlock", .@"error");
    try std.testing.expectError(
        error.PG,
        importSingleEntryBlock(allocator, conn, "caseblock", .@"error"),
    );
    try std.testing.expect(conn.err.?.isUnique());
    try expectCaseBlock(conn, "CaseBlock", "CaseBlock");

    try importSingleEntryBlock(allocator, conn, "CASEBLOCK", .replace);
    try expectCaseBlock(conn, "CASEBLOCK", "CASEBLOCK");
}

fn expectCaseBlock(conn: *pg.Conn, block_name: []const u8, entry_id: []const u8) !void {
    var result = try conn.query(
        \\select b.block_name, e.id_value
        \\from zmine_block b
        \\join zmine_entry e on e.block_name = b.block_name
        \\where lower(b.block_name collate "C") = 'caseblock'
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingCaseBlock;
    try std.testing.expectEqualStrings(block_name, try row.get([]const u8, 0));
    try std.testing.expectEqualStrings(entry_id, try row.get([]const u8, 1));
    try std.testing.expectEqual(null, try result.next());
}

/// Every run made with one resolved profile references the same stored row.
fn expectSingleStoredProfile(allocator: std.mem.Allocator, conn: *pg.Conn) !void {
    const canonical = try zmine.profile.canonicalJsonAlloc(allocator, zmine.profile.default_name, &zmine.category.Selection.none);
    defer allocator.free(canonical);
    const digest = zmine.profile.digestHex(canonical);

    var result = try conn.query(
        \\select
        \\    (select count(*) from zmine_profile)::int8,
        \\    (select count(*) from zmine_import_run)::int8,
        \\    (select count(distinct profile_id) from zmine_import_run)::int8,
        \\    (select profile_digest from zmine_profile),
        \\    (select profile_name from zmine_profile)
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingProfileRow;
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 0));
    try std.testing.expect(try row.get(i64, 1) > 1);
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqualStrings(&digest, try row.get([]const u8, 3));
    try std.testing.expectEqualStrings(zmine.profile.default_name, try row.get([]const u8, 4));
    try std.testing.expectEqual(null, try result.next());
}

/// The documented prune statement removes exactly the runs that no live block
/// points to, with their block mappings and warnings, and nothing else.
fn expectHistoryPruning(conn: *pg.Conn) !void {
    const Counts = struct {
        runs: i64,
        current_runs: i64,
        run_blocks: i64,
        warnings: i64,
        blocks: i64,

        fn read(connection: *pg.Conn) !@This() {
            var result = try connection.query(
                \\select
                \\    (select count(*) from zmine_import_run)::int8,
                \\    (select count(distinct current_run_id) from zmine_block)::int8,
                \\    (select count(*) from zmine_import_run_block)::int8,
                \\    (select count(*) from zmine_import_warning)::int8,
                \\    (select count(*) from zmine_block)::int8
            , .{});
            defer result.deinit();
            const row = (try result.next()) orelse return error.MissingHistoryCounts;
            const counts: @This() = .{
                .runs = try row.get(i64, 0),
                .current_runs = try row.get(i64, 1),
                .run_blocks = try row.get(i64, 2),
                .warnings = try row.get(i64, 3),
                .blocks = try row.get(i64, 4),
            };
            try std.testing.expectEqual(null, try result.next());
            return counts;
        }
    };

    const before = try Counts.read(conn);
    // The earlier replacements left runs that no block points to any more.
    try std.testing.expect(before.runs > before.current_runs);

    // A run that produced a live block cannot be deleted.
    try std.testing.expectError(error.PG, conn.exec(
        "delete from zmine_import_run where run_id in (select current_run_id from zmine_block)",
        .{},
    ));

    const deleted = try conn.exec(
        \\delete from zmine_import_run r
        \\where not exists (
        \\    select 1 from zmine_block b where b.current_run_id = r.run_id
        \\)
    , .{});
    try std.testing.expectEqual(before.runs - before.current_runs, deleted.?);

    const after = try Counts.read(conn);
    try std.testing.expectEqual(before.current_runs, after.runs);
    try std.testing.expectEqual(before.current_runs, after.current_runs);
    try std.testing.expectEqual(before.blocks, after.blocks);
    try std.testing.expect(after.run_blocks < before.run_blocks);
    // The warnings belong to the run that still owns the `copy` block.
    try std.testing.expectEqual(before.warnings, after.warnings);

    var orphans = try conn.query(
        \\select count(*)::int8 from zmine_import_run_block rb
        \\where not exists (select 1 from zmine_import_run r where r.run_id = rb.run_id)
    , .{});
    defer orphans.deinit();
    const orphan_row = (try orphans.next()) orelse return error.MissingOrphanCount;
    try std.testing.expectEqual(@as(i64, 0), try orphan_row.get(i64, 0));
    try std.testing.expectEqual(null, try orphans.next());
}

fn expectReplacementState(conn: *pg.Conn, current_run_id: i64) !void {
    var result = try conn.query(
        \\select b.block_ordinal, b.current_run_id,
        \\       a.row_count, a.model_count,
        \\       e.id_value, s.title_value,
        \\       (select count(*) from zmine_entity where block_name = b.block_name)::int8,
        \\       (select count(*) from zmine_struct_asym where block_name = b.block_name)::int8
        \\from zmine_block b
        \\join zmine_atom_site_summary a on a.block_name = b.block_name
        \\join zmine_entry e on e.block_name = b.block_name and e.ordinal = 0
        \\join zmine_struct s on s.block_name = b.block_name and s.ordinal = 0
        \\where b.block_name = 'copy'
    , .{});
    defer result.deinit();

    const row = (try result.next()) orelse return error.MissingReplacementRow;
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 0));
    try std.testing.expectEqual(current_run_id, try row.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 2));
    try std.testing.expectEqual(@as(i64, 1), try row.get(i64, 3));
    try std.testing.expectEqualStrings("REPLACED", try row.get([]const u8, 4));
    try std.testing.expectEqualStrings("Replacement title", try row.get([]const u8, 5));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 6));
    try std.testing.expectEqual(@as(i64, 0), try row.get(i64, 7));
    try std.testing.expectEqual(null, try result.next());
}

fn expectImportRuns(conn: *pg.Conn, initial_run: i64, replacement_run: i64) !void {
    var runs = try conn.query(
        \\select run_id, source, manifest_source, input_ordinal, on_conflict, block_count,
        \\       p.profile_name, p.resolved_profile ->> 'name',
        \\       jsonb_array_length(p.resolved_profile -> 'source_items')::int8,
        \\       jsonb_array_length(p.resolved_profile -> 'derived_fields')::int8,
        \\       tool, tool_version, schema_version,
        \\       (select count(*) from zmine_import_warning w where w.run_id = r.run_id)::int8
        \\from zmine_import_run r
        \\join zmine_profile p using (profile_id)
        \\order by run_id
    , .{});
    defer runs.deinit();

    const first = (try runs.next()) orelse return error.MissingImportRun;
    try std.testing.expectEqual(initial_run, try first.get(i64, 0));
    try std.testing.expectEqualStrings("copy.cif", try first.get([]const u8, 1));
    try std.testing.expectEqual(null, try first.get(?[]const u8, 2));
    try std.testing.expectEqual(null, try first.get(?i64, 3));
    try std.testing.expectEqualStrings("error", try first.get([]const u8, 4));
    try std.testing.expectEqual(@as(i64, 1), try first.get(i64, 5));
    try std.testing.expectEqualStrings("core-summary-v4", try first.get([]const u8, 6));
    try std.testing.expectEqualStrings("core-summary-v4", try first.get([]const u8, 7));
    try std.testing.expectEqual(@as(i64, 56), try first.get(i64, 8));
    try std.testing.expectEqual(@as(i64, 52), try first.get(i64, 9));
    try std.testing.expectEqualStrings("zmine-test", try first.get([]const u8, 10));
    try std.testing.expectEqualStrings("0.1.0-test", try first.get([]const u8, 11));
    try std.testing.expectEqual(zmine.postgres.schema_version, try first.get(i64, 12));
    try std.testing.expectEqual(@as(i64, 0), try first.get(i64, 13));

    const with_warnings = (try runs.next()) orelse return error.MissingImportRun;
    try std.testing.expectEqual(replacement_run, try with_warnings.get(i64, 0));
    try std.testing.expectEqualStrings("replacement.cif", try with_warnings.get([]const u8, 1));
    try std.testing.expectEqualStrings(
        "synthetic-manifest.txt",
        try with_warnings.get([]const u8, 2),
    );
    try std.testing.expectEqual(@as(i64, 7), try with_warnings.get(i64, 3));
    try std.testing.expectEqualStrings("replace", try with_warnings.get([]const u8, 4));
    try std.testing.expectEqual(@as(i64, 1), try with_warnings.get(i64, 5));
    try std.testing.expectEqual(@as(i64, 2), try with_warnings.get(i64, 13));
    try std.testing.expectEqual(null, try runs.next());

    var run_blocks = try conn.query(
        \\select run_id, source_block_ordinal, block_ordinal, block_name
        \\from zmine_import_run_block
        \\order by run_id
    , .{});
    defer run_blocks.deinit();
    const initial_block = (try run_blocks.next()) orelse return error.MissingImportRunBlock;
    try std.testing.expectEqual(initial_run, try initial_block.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 0), try initial_block.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 0), try initial_block.get(i64, 2));
    try std.testing.expectEqualStrings("copy", try initial_block.get([]const u8, 3));
    const replacement_block = (try run_blocks.next()) orelse return error.MissingImportRunBlock;
    try std.testing.expectEqual(replacement_run, try replacement_block.get(i64, 0));
    try std.testing.expectEqual(@as(i64, 0), try replacement_block.get(i64, 1));
    try std.testing.expectEqual(@as(i64, 0), try replacement_block.get(i64, 2));
    try std.testing.expectEqualStrings("copy", try replacement_block.get([]const u8, 3));
    try std.testing.expectEqual(null, try run_blocks.next());

    var warnings = try conn.query(
        \\select ordinal, code, message, line_number, column_number
        \\from zmine_import_warning
        \\where run_id = $1
        \\order by ordinal
    , .{replacement_run});
    defer warnings.deinit();

    const located = (try warnings.next()) orelse return error.MissingImportWarning;
    try std.testing.expectEqual(@as(i64, 0), try located.get(i64, 0));
    try std.testing.expectEqualStrings("missing_optional_item", try located.get([]const u8, 1));
    try std.testing.expectEqualStrings("optional item was absent", try located.get([]const u8, 2));
    try std.testing.expectEqual(@as(i64, 4), try located.get(i64, 3));
    try std.testing.expectEqual(@as(i64, 2), try located.get(i64, 4));

    const unlocated = (try warnings.next()) orelse return error.MissingImportWarning;
    try std.testing.expectEqual(@as(i64, 1), try unlocated.get(i64, 0));
    try std.testing.expectEqualStrings("source_notice", try unlocated.get([]const u8, 1));
    try std.testing.expectEqual(null, try unlocated.get(?i64, 3));
    try std.testing.expectEqual(null, try unlocated.get(?i64, 4));
    try std.testing.expectEqual(null, try warnings.next());
}

fn testImportOptions(
    source: []const u8,
    on_conflict: zmine.postgres.ConflictPolicy,
) zmine.postgres.ImportOptions {
    return .{
        .provenance = .{
            .source = source,
            .profile_name = "core-summary-v4",
            .tool = "zmine-test",
            .tool_version = "0.1.0-test",
        },
        .on_conflict = on_conflict,
    };
}

test {
    _ = @import("postgres_real_fixture_test.zig");
    _ = @import("postgres_category_test.zig");
}
