//! Integration tests for the tables of selected mmCIF categories.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const Selection = zmine.category.Selection;

fn openConnection(allocator: std.mem.Allocator, application_name: []const u8) !pg.Conn {
    var environment = try std.testing.environ.createMap(allocator);
    defer environment.deinit();
    const host = environment.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = environment.get("PGPORT") orelse return error.MissingPgPort;
    const socket_path = try allocator.print("{s}/.s.PGSQL.{s}", .{ host, port_text });
    defer allocator.free(socket_path);
    return pg.Conn.openAndAuth(
        allocator,
        .{
            .host = socket_path,
            .port = try std.fmt.parseInt(u16, port_text, 10),
            .io = std.testing.io,
        },
        .{
            .username = environment.get("PGUSER") orelse return error.MissingPgUser,
            .database = environment.get("PGDATABASE") orelse return error.MissingPgDatabase,
            .password = environment.get("PGPASSWORD"),
            .application_name = application_name,
        },
    );
}

fn select(names: []const []const u8) !Selection {
    var selection = Selection.none;
    for (names) |name| try selection.add(name);
    return selection;
}

fn ingestText(allocator: std.mem.Allocator, selection: *const Selection, text: []const u8) !zmine.ingest.Results {
    var reader = std.Io.Reader.fixed(text);
    return switch (try zmine.ingest.ingestReaderWithOptions(allocator, &reader, "category.cif", .{
        .categories = selection,
    })) {
        .results => |results| results,
        .parser_diagnostic, .summary_diagnostic => error.UnexpectedDiagnostic,
    };
}

fn importOptions(
    selection: *const Selection,
    on_conflict: zmine.postgres.ConflictPolicy,
) zmine.postgres.ImportOptions {
    return .{
        .provenance = .{
            .source = "category.cif",
            .profile_name = zmine.profile.default_name,
            .tool = "zmine-test",
            .tool_version = "0.1.0-test",
        },
        .on_conflict = on_conflict,
        .categories = selection,
    };
}

fn expectCount(conn: *pg.Conn, comptime sql: []const u8, expected: i64) !void {
    var result = try conn.query("select (" ++ sql ++ ")::int8", .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingCountRow;
    try std.testing.expectEqual(expected, try row.get(i64, 0));
    try std.testing.expectEqual(null, try result.next());
}

const first_input =
    \\data_CAT1
    \\_entry.id CAT1
    \\_entity.id 1
    \\_entity.type polymer
    \\_entity.formula_weight 1234.5
    \\_entity.pdbx_number_of_molecules ?
    \\_entity.details .
    \\_pdbx_database_status.entry_id CAT1
    \\_pdbx_database_status.recvd_initial_deposition_date 2000-01-03
    \\_em_specimen.id 1
    \\_em_specimen.staining_applied YES
    \\_em_specimen.embedding_applied NO
    \\_em_specimen.shadowing_applied maybe
    \\_em_specimen.experiment_id 1
    \\_pdbx_dcc_density.pdbid CAT1
    \\_local_note.text hello
    \\_Local_Note.TEXT again
    \\loop_
    \\_struct_sheet_order.sheet_id
    \\_struct_sheet_order.range_id_1
    \\_struct_sheet_order.range_id_2
    \\_struct_sheet_order.offset
    \\_struct_sheet_order.sense
    \\A 1 2 3 parallel
    \\A 2 3 ? anti-parallel
    \\loop_
    \\_pdbx_audit_revision_group.ordinal
    \\_pdbx_audit_revision_group.revision_ordinal
    \\_pdbx_audit_revision_group.data_content_type
    \\_pdbx_audit_revision_group.group
    \\1 1 'Structure model' 'Version format compliance'
    \\
;

const replacement_input =
    \\data_cat1
    \\_entry.id CAT1
    \\loop_
    \\_entity.id
    \\_entity.type
    \\1 polymer
    \\2 water
    \\
;

test "selected categories load into typed tables named after them" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category cascade", .{}) catch |err|
            std.debug.panic("failed to remove category test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category", .{});

    const selection = try select(&.{
        "entity",                    "pdbx_database_status", "em_specimen",
        "struct_sheet_order",        "struct_conn",          "pdbx_dcc_density",
        "pdbx_audit_revision_group",
    });
    try zmine.postgres.createSchema(&conn, .entry, &selection);
    // Verifying an existing layout with the same selection changes nothing.
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    try expectCount(&conn,
        \\select count(*) from pg_tables
        \\where schemaname = current_schema() and tablename not like 'zmine\_%'
    , 7);
    try expectCount(&conn,
        \\select count(*) from pg_indexes
        \\where schemaname = current_schema() and tablename = 'entity'
    , 1);
    // Every selected category here has an indexable key, so each table's
    // one index is its primary key.
    try expectCount(&conn,
        \\select count(*) from pg_constraint k
        \\join pg_class c on c.oid = k.conrelid
        \\join pg_namespace n on n.oid = c.relnamespace
        \\where k.contype = 'p' and n.nspname = current_schema()
        \\  and c.relname not like 'zmine\_%'
    , 7);
    try expectCount(&conn,
        \\select count(*) from pg_index i
        \\join pg_class c on c.oid = i.indrelid
        \\join pg_namespace n on n.oid = c.relnamespace
        \\where n.nspname = current_schema() and c.relname = 'struct_sheet_order'
        \\  and i.indisprimary
        \\  and pg_get_indexdef(i.indexrelid) like '%(pdbid, sheet_id, range_id_1, range_id_2)'
    , 1);
    // No category table references another table.
    try expectCount(&conn,
        \\select count(*) from pg_constraint k
        \\join pg_class c on c.oid = k.conrelid
        \\join pg_namespace n on n.oid = c.relnamespace
        \\where k.contype = 'f' and n.nspname = current_schema()
        \\  and c.relname not like 'zmine\_%'
    , 0);
    {
        var result = try conn.query(
            \\select column_name::text, data_type::text
            \\from information_schema.columns
            \\where table_schema = current_schema()
            \\  and (table_name, column_name) in (
            \\      ('entity', 'pdbid'), ('entity', 'formula_weight'),
            \\      ('entity', 'pdbx_number_of_molecules'),
            \\      ('pdbx_database_status', 'recvd_initial_deposition_date'),
            \\      ('em_specimen', 'staining_applied'),
            \\      ('pdbx_dcc_density', 'pdbid_item'))
            \\order by table_name, column_name
        , .{});
        defer result.deinit();
        const expected = [_][2][]const u8{
            .{ "staining_applied", "boolean" },
            .{ "formula_weight", "double precision" },
            .{ "pdbid", "text" },
            .{ "pdbx_number_of_molecules", "bigint" },
            .{ "recvd_initial_deposition_date", "date" },
            .{ "pdbid_item", "text" },
        };
        for (expected) |want| {
            const row = (try result.next()) orelse return error.MissingColumnRow;
            try std.testing.expectEqualStrings(want[0], try row.get([]const u8, 0));
            try std.testing.expectEqualStrings(want[1], try row.get([]const u8, 1));
        }
        try std.testing.expectEqual(null, try result.next());
    }

    var first = try ingestText(allocator, &selection, first_input);
    defer first.deinit();
    // `maybe` is not a boolean; it is stored as NULL and reported.
    try std.testing.expectEqual(@as(usize, 1), first.blocks[0].categories.issues.len);
    const receipt = try zmine.postgres.importResults(&conn, &first, importOptions(&selection, .@"error"));
    // The rejected value and the undefined data name are warnings of the run.
    try std.testing.expectEqual(@as(usize, 2), receipt.warnings);
    {
        var result = try conn.query(
            \\select ordinal, code, message, pdbid, data_name, occurrences,
            \\       line_number, column_number
            \\from zmine_import_warning
            \\where run_id = $1
            \\order by ordinal
        , .{receipt.run_id});
        defer result.deinit();
        const rejected = (try result.next()) orelse return error.MissingWarningRow;
        try std.testing.expectEqual(@as(i64, 0), try rejected.get(i64, 0));
        try std.testing.expectEqualStrings("invalid_boolean", try rejected.get([]const u8, 1));
        try std.testing.expectEqualStrings(
            "1 value(s) do not fit column type boolean and were stored as NULL; first: maybe",
            try rejected.get([]const u8, 2),
        );
        try std.testing.expectEqualStrings("cat1", try rejected.get([]const u8, 3));
        try std.testing.expectEqualStrings("_em_specimen.shadowing_applied", try rejected.get([]const u8, 4));
        try std.testing.expectEqual(@as(i64, 1), try rejected.get(i64, 5));
        try std.testing.expectEqual(@as(?i64, 13), try rejected.get(?i64, 6));
        try std.testing.expectEqual(@as(?i64, 32), try rejected.get(?i64, 7));
        // Both spellings of one undefined name share a warning.
        const undefined_name = (try result.next()) orelse return error.MissingWarningRow;
        try std.testing.expectEqualStrings(zmine.postgres.undefined_data_name_code, try undefined_name.get([]const u8, 1));
        try std.testing.expectEqualStrings("cat1", try undefined_name.get([]const u8, 3));
        try std.testing.expectEqualStrings("_local_note.text", try undefined_name.get([]const u8, 4));
        try std.testing.expectEqual(@as(i64, 2), try undefined_name.get(i64, 5));
        try std.testing.expectEqual(@as(?i64, null), try undefined_name.get(?i64, 6));
        try std.testing.expectEqual(null, try result.next());
    }

    {
        var result = try conn.query(
            \\select pdbid, id, type, formula_weight, pdbx_number_of_molecules, details
            \\from entity
        , .{});
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingEntityRow;
        try std.testing.expectEqualStrings("cat1", try row.get([]const u8, 0));
        try std.testing.expectEqualStrings("1", try row.get([]const u8, 1));
        try std.testing.expectEqualStrings("polymer", try row.get([]const u8, 2));
        try std.testing.expectEqual(@as(?f64, 1234.5), try row.get(?f64, 3));
        try std.testing.expectEqual(@as(?i64, null), try row.get(?i64, 4));
        try std.testing.expectEqual(@as(?[]const u8, null), try row.get(?[]const u8, 5));
        try std.testing.expectEqual(null, try result.next());
    }
    {
        var result = try conn.query(
            \\select
            \\    (select recvd_initial_deposition_date::text from pdbx_database_status),
            \\    (select staining_applied from em_specimen),
            \\    (select embedding_applied from em_specimen),
            \\    (select shadowing_applied from em_specimen),
            \\    (select "group" from pdbx_audit_revision_group),
            \\    (select pdbid_item from pdbx_dcc_density)
        , .{});
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingTypedRow;
        try std.testing.expectEqualStrings("2000-01-03", try row.get([]const u8, 0));
        try std.testing.expectEqual(@as(?bool, true), try row.get(?bool, 1));
        try std.testing.expectEqual(@as(?bool, false), try row.get(?bool, 2));
        try std.testing.expectEqual(@as(?bool, null), try row.get(?bool, 3));
        try std.testing.expectEqualStrings("Version format compliance", try row.get([]const u8, 4));
        try std.testing.expectEqualStrings("CAT1", try row.get([]const u8, 5));
        try std.testing.expectEqual(null, try result.next());
    }
    {
        var result = try conn.query(
            \\select sheet_id, range_id_1, "offset", sense
            \\from struct_sheet_order
            \\order by range_id_1
        , .{});
        defer result.deinit();
        const parallel = (try result.next()) orelse return error.MissingSheetOrderRow;
        try std.testing.expectEqualStrings("A", try parallel.get([]const u8, 0));
        try std.testing.expectEqual(@as(?i64, 3), try parallel.get(?i64, 2));
        try std.testing.expectEqualStrings("parallel", try parallel.get([]const u8, 3));
        const antiparallel = (try result.next()) orelse return error.MissingSheetOrderRow;
        try std.testing.expectEqualStrings("2", try antiparallel.get([]const u8, 1));
        try std.testing.expectEqual(@as(?i64, null), try antiparallel.get(?i64, 2));
        try std.testing.expectEqual(null, try result.next());
    }
    // A selected category the block does not report has a table and no rows.
    try expectCount(&conn, "select count(*) from struct_conn", 0);
    // The run records the selection in its resolved profile.
    try expectCount(&conn,
        \\select jsonb_array_length(p.resolved_profile -> 'categories')
        \\from zmine_import_run r join zmine_profile p using (profile_id)
    , 7);

    // An input that repeats a category key is rejected whole.
    var repeated = try ingestText(allocator, &selection,
        \\data_dup
        \\loop_
        \\_entity.id
        \\_entity.type
        \\7 polymer
        \\7 water
        \\
    );
    defer repeated.deinit();
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &repeated, importOptions(&selection, .@"error")),
    );
    try std.testing.expect(conn.err.?.isUnique());
    // So is one without a key item, which would be NULL.
    var keyless = try ingestText(allocator, &selection, "data_keyless\n_entity.type polymer\n");
    defer keyless.deinit();
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &keyless, importOptions(&selection, .@"error")),
    );
    try expectCount(&conn, "select count(*) from entity", 1);
    try expectCount(&conn, "select count(*) from zmine_block", 1);

    // A second import of the block fails under `error` and changes nothing.
    var replacement = try ingestText(allocator, &selection, replacement_input);
    defer replacement.deinit();
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &replacement, importOptions(&selection, .@"error")),
    );
    try expectCount(&conn, "select count(*) from entity", 1);
    try expectCount(&conn, "select count(*) from struct_sheet_order", 2);

    // A different selection is refused before anything is written.
    const other = try select(&.{"entity"});
    try std.testing.expectError(error.CategorySelectionMismatch, zmine.postgres.createSchema(&conn, .entry, &other));
    try std.testing.expectError(
        error.CategorySelectionMismatch,
        zmine.postgres.importResults(&conn, &replacement, importOptions(&other, .replace)),
    );
    try std.testing.expectError(
        error.CategorySelectionMismatch,
        zmine.postgres.importResults(&conn, &replacement, importOptions(&Selection.none, .replace)),
    );
    try expectCount(&conn, "select count(*) from zmine_import_run", 1);
    try expectCount(&conn, "select count(*) from entity", 1);

    // Replacement removes the block's rows from every category table.
    _ = try zmine.postgres.importResults(&conn, &replacement, importOptions(&selection, .replace));
    try expectCount(&conn, "select count(*) from entity where pdbid = 'cat1'", 2);
    try expectCount(&conn, "select count(*) from entity", 2);
    try expectCount(&conn, "select count(*) from struct_sheet_order", 0);
    try expectCount(&conn, "select count(*) from em_specimen", 0);
    try expectCount(&conn, "select count(*) from pdbx_audit_revision_group", 0);

    // A replacement that fails after the old rows were deleted restores
    // them: the second block needs a category table that is gone.
    // Cascade, because the struct_conn views read it.
    _ = try conn.exec("drop table struct_conn cascade", .{});
    var failing = try ingestText(allocator, &selection,
        \\data_CAT1
        \\_entry.id CAT1
        \\_entity.id 9
        \\data_other
        \\_struct_conn.id c1
        \\
    );
    defer failing.deinit();
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &failing, importOptions(&selection, .replace)),
    );
    try expectCount(&conn, "select count(*) from entity where pdbid = 'cat1'", 2);
    try expectCount(&conn, "select count(*) from entity", 2);
    try expectCount(&conn, "select count(*) from zmine_block", 1);
    try expectCount(&conn, "select count(*) from zmine_import_run", 2);

    // Dropping the schema removes the category tables it was created with.
    try zmine.postgres.dropSchema(&conn);
    try expectCount(&conn, "select count(*) from pg_tables where schemaname = current_schema()", 0);
    try expectCount(&conn, "select count(*) from pg_views where schemaname = current_schema()", 0);
}

const mixed_case_input =
    \\data_1AbC
    \\_cell.entry_id 1AbC
    \\_cell.length_a wide
    \\_local_note.text hello
    \\_entity.id 1
    \\_entity.type polymer
    \\loop_
    \\_struct_conn.id
    \\_struct_conn.conn_type_id
    \\_struct_conn.ptnr1_label_asym_id
    \\_struct_conn.ptnr2_label_asym_id
    \\c1 disulf B A
    \\loop_
    \\_atom_site.id
    \\_atom_site.pdbx_PDB_model_num
    \\_atom_site.label_alt_id
    \\1 1 .
    \\
;

test "an older dictionary is replaced in place and a current one is kept" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_dictionary", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_dictionary cascade", .{}) catch |err|
            std.debug.panic("failed to remove dictionary test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_dictionary", .{});

    const selection = try select(&.{ "refine", "entity" });
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    // A schema with the current dictionary is left alone.
    try conn.begin();
    try std.testing.expect(!try zmine.postgres.refreshDictionary(&conn, &selection, .existing));
    try conn.rollback();

    // Make it look like an older dictionary: another digest, a stale row,
    // a stale comment on a column, and a comment the new text does not have.
    _ = try conn.exec("update zmine_auxiliary set digest = repeat('0', 64)", .{});
    _ = try conn.exec("delete from zmine_dictionary_link", .{});
    _ = try conn.exec("comment on column refine.ls_d_res_high is 'old text'", .{});
    _ = try conn.exec("comment on column entity.pdbid is 'old key text'", .{});
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    try expectCount(&conn, "select count(*) from zmine_dictionary_link", 753);
    try expectCount(&conn,
        \\select count(*) from zmine_auxiliary
        \\where auxiliary_key = 'dictionary' and digest <> repeat('0', 64)
    , 1);
    try expectCount(&conn,
        \\select count(*) from pg_attribute
        \\where attrelid = 'refine'::regclass and attname = 'ls_d_res_high'
        \\  and col_description(attrelid, attnum) like '%Units: angstroms.'
    , 1);
    try expectCount(&conn,
        \\select count(*) from pg_attribute
        \\where attrelid = 'entity'::regclass and attname = 'pdbid'
        \\  and col_description(attrelid, attnum) is not null
    , 0);

    // A versioned schema without the auxiliary tables gets them.
    _ = try conn.exec(zmine.dictionary_tables.drop_sql ++ "drop table zmine_auxiliary;", .{});
    try zmine.postgres.createSchema(&conn, .entry, &selection);
    try expectCount(&conn, "select count(*) from zmine_dictionary_category where loaded", 2);
}

/// The one live block has the key `1abc` and this spelling of its name, as
/// does the history row of the run that produced it.
fn expectMixedCaseBlock(conn: *pg.Conn, block_name: []const u8) !void {
    var result = try conn.query(
        \\select b.pdbid, b.block_name, rb.block_name
        \\from zmine_block b
        \\join zmine_import_run_block rb on rb.run_id = b.current_run_id
    , .{});
    defer result.deinit();
    const row = (try result.next()) orelse return error.MissingBlockRow;
    try std.testing.expectEqualStrings("1abc", try row.get([]const u8, 0));
    try std.testing.expectEqualStrings(block_name, try row.get([]const u8, 1));
    try std.testing.expectEqualStrings(block_name, try row.get([]const u8, 2));
    try std.testing.expectEqual(null, try result.next());
}

test "every table carries the lower-case entry key of a block named in upper case" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-key-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_key", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_key cascade", .{}) catch |err|
            std.debug.panic("failed to remove category key test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_key", .{});

    const selection = try select(&.{ "cell", "entity", "struct_conn" });
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    var mixed = try ingestText(allocator, &selection, mixed_case_input);
    defer mixed.deinit();
    const receipt = try zmine.postgres.importResults(&conn, &mixed, importOptions(&selection, .@"error"));
    try std.testing.expectEqual(@as(usize, 2), receipt.warnings);

    // A query by the lower-case key finds every row the block produced, and
    // no row carries another spelling.
    const keyed_tables = [_]struct { []const u8, i64 }{
        .{ "cell", 1 },
        .{ "entity", 1 },
        .{ "struct_conn", 1 },
        .{ "zmine_atom_site_summary", 1 },
        .{ "zmine_entity_summary", 1 },
        .{ "zmine_struct_conn_summary", 1 },
        .{ "zmine_struct_conn_edge", 1 },
        .{ "zmine_composition_summary", 1 },
        .{ "zmine_import_warning", 2 },
    };
    inline for (keyed_tables) |table| {
        try expectCount(&conn, "select count(*) from " ++ table[0] ++ " where pdbid = '1abc'", table[1]);
        try expectCount(&conn, "select count(*) from " ++ table[0] ++ " where pdbid is distinct from '1abc'", 0);
    }
    try expectMixedCaseBlock(&conn, "1AbC");
    // The views over `struct_conn` exist because it is selected; the one over
    // the secondary-structure categories does not.
    try expectCount(&conn, "select count(*) from zmine_struct_conn_edge where conn_type = 'disulfide' and label_asym_id_a = 'A' and label_asym_id_b = 'B' and row_count = 1", 1);
    try expectCount(&conn, "select count(*) from zmine_struct_conn_summary where disulfide_row_count = 1 and complete_pair_row_count = 1", 1);
    try expectCount(&conn, "select count(*) from pg_class where relname = 'zmine_secondary_structure_summary'", 0);
    // An item that repeats the entry identifier keeps the file's spelling.
    try expectCount(&conn, "select count(*) from cell where pdbid = '1abc' and entry_id = '1AbC'", 1);

    // A name that differs only in letter case is the same entry.
    var respelled = try ingestText(allocator, &selection, "data_1ABC\n_entity.id 2\n_entity.type water\n");
    defer respelled.deinit();
    try std.testing.expectError(
        error.PG,
        zmine.postgres.importResults(&conn, &respelled, importOptions(&selection, .@"error")),
    );
    try std.testing.expect(conn.err.?.isUnique());
    try expectMixedCaseBlock(&conn, "1AbC");
    try expectCount(&conn, "select count(*) from entity where pdbid = '1abc' and id = '1'", 1);

    // Replacement keeps the key, takes the new spelling of the name, and
    // removes the rows stored under the key.
    _ = try zmine.postgres.importResults(&conn, &respelled, importOptions(&selection, .replace));
    try expectMixedCaseBlock(&conn, "1ABC");
    try expectCount(&conn, "select count(*) from entity where pdbid = '1abc' and id = '2'", 1);
    try expectCount(&conn, "select count(*) from entity", 1);
    try expectCount(&conn, "select count(*) from cell", 0);
    try expectCount(&conn, "select count(*) from struct_conn", 0);
    try expectCount(&conn, "select count(*) from zmine_struct_conn_edge", 0);
    try expectCount(&conn, "select count(*) from zmine_atom_site_summary", 0);
    try expectCount(&conn, "select count(*) from zmine_composition_summary where pdbid = '1abc'", 1);
}

fn batchOptions(
    selection: *const Selection,
    on_conflict: zmine.postgres.ConflictPolicy,
    first_block_ordinal: usize,
) zmine.postgres.ImportOptions {
    var options = importOptions(selection, on_conflict);
    options.first_block_ordinal = first_block_ordinal;
    return options;
}

test "a batch commits each input as its own run and fails as a whole" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-batch-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_batch", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_batch cascade", .{}) catch |err|
            std.debug.panic("failed to remove category batch test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_batch", .{});

    const selection = try select(&.{ "entity", "cell" });
    try zmine.postgres.createSchema(&conn, .entry, &selection);

    // The two blocks store different items of `entity`, so that table
    // needs two column lists.
    var first = try ingestText(allocator, &selection,
        \\data_1AAA
        \\_entry.id 1AAA
        \\loop_
        \\_entity.id
        \\_entity.type
        \\1 polymer
        \\2 water
        \\_cell.entry_id 1AAA
        \\_cell.length_a 10.0
        \\_local_note.text hello
        \\
    );
    defer first.deinit();
    var second = try ingestText(allocator, &selection,
        \\data_2BBB
        \\_entry.id 2BBB
        \\_entity.id 1
        \\_entity.type polymer
        \\_entity.formula_weight 99.5
        \\
    );
    defer second.deinit();

    var receipts: [2]zmine.postgres.ImportReceipt = undefined;
    try zmine.postgres.importBatch(&conn, &.{
        .{ .results = &first, .options = batchOptions(&selection, .@"error", 0) },
        .{ .results = &second, .options = batchOptions(&selection, .@"error", 1) },
    }, &receipts);
    try std.testing.expect(receipts[0].run_id != receipts[1].run_id);
    try std.testing.expectEqual(@as(usize, 1), receipts[0].blocks_loaded);
    try std.testing.expectEqual(@as(usize, 1), receipts[0].warnings);
    try std.testing.expectEqual(@as(usize, 0), receipts[1].warnings);

    try expectCount(&conn, "select count(*) from zmine_import_run", 2);
    try expectCount(&conn, "select count(distinct current_run_id) from zmine_block", 2);
    // Each block belongs to its own run, at its manifest-wide ordinal.
    try expectCount(&conn,
        \\select count(*) from zmine_block b
        \\join zmine_import_run_block r
        \\  on r.run_id = b.current_run_id and r.block_name = b.block_name
        \\  and r.block_ordinal = b.block_ordinal
        \\where (b.pdbid, b.block_ordinal) in (('1aaa', 0), ('2bbb', 1))
    , 2);
    try expectCount(&conn,
        \\select count(*) from zmine_import_warning w
        \\join zmine_block b on b.current_run_id = w.run_id
        \\where b.pdbid = '1aaa' and w.pdbid = '1aaa'
    , 1);
    try expectCount(&conn, "select count(*) from entity where pdbid = '1aaa' and formula_weight is null", 2);
    try expectCount(&conn, "select count(*) from entity where pdbid = '2bbb' and formula_weight = 99.5", 1);
    try expectCount(&conn, "select count(*) from cell where pdbid = '1aaa' and length_a = 10.0", 1);

    // A block that is already stored fails the whole batch under `error`,
    // and the new input of the batch is not committed either.
    var third = try ingestText(allocator, &selection, "data_3CCC\n_entry.id 3CCC\n_entity.id 1\n_entity.type polymer\n");
    defer third.deinit();
    try std.testing.expectError(error.PG, zmine.postgres.importBatch(&conn, &.{
        .{ .results = &third, .options = batchOptions(&selection, .@"error", 2) },
        .{ .results = &second, .options = batchOptions(&selection, .@"error", 3) },
    }, &receipts));
    try expectCount(&conn, "select count(*) from zmine_import_run", 2);
    try expectCount(&conn, "select count(*) from zmine_block where pdbid = '3ccc'", 0);
    try expectCount(&conn, "select count(*) from entity where pdbid = '3ccc'", 0);

    // Two inputs of one batch with the same block fail it, also under
    // `replace`, so that the caller writes them in order.
    try std.testing.expectError(error.PG, zmine.postgres.importBatch(&conn, &.{
        .{ .results = &third, .options = batchOptions(&selection, .replace, 2) },
        .{ .results = &third, .options = batchOptions(&selection, .replace, 3) },
    }, &receipts));
    try expectCount(&conn, "select count(*) from zmine_block where pdbid = '3ccc'", 0);

    // `replace` deletes the stored rows of every input of the batch first.
    var replacement = try ingestText(allocator, &selection, "data_1aaa\n_entry.id 1AAA\n_entity.id 7\n_entity.type water\n");
    defer replacement.deinit();
    try zmine.postgres.importBatch(&conn, &.{
        .{ .results = &replacement, .options = batchOptions(&selection, .replace, 4) },
        .{ .results = &second, .options = batchOptions(&selection, .replace, 5) },
    }, &receipts);
    try expectCount(&conn, "select count(*) from zmine_import_run", 4);
    try expectCount(&conn, "select count(*) from entity where pdbid = '1aaa'", 1);
    try expectCount(&conn, "select count(*) from entity where pdbid = '1aaa' and id = '7'", 1);
    try expectCount(&conn, "select count(*) from entity where pdbid = '2bbb'", 1);
    try expectCount(&conn, "select count(*) from cell", 0);
    try expectCount(&conn, "select count(*) from zmine_block", 2);
}

test "a relation named like a selected category is never adopted" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-conflict-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_conflict", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_conflict cascade", .{}) catch |err|
            std.debug.panic("failed to remove category conflict test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_conflict", .{});
    _ = try conn.exec("create table entity (mine integer)", .{});

    const selection = try select(&.{ "cell", "entity" });
    try std.testing.expectError(error.PG, zmine.postgres.createSchema(&conn, .entry, &selection));
    // The failed setup left neither metadata nor the other category table.
    try expectCount(&conn,
        \\select count(*) from pg_tables
        \\where schemaname = current_schema() and tablename <> 'entity'
    , 0);
    try expectCount(&conn,
        \\select count(*) from information_schema.columns
        \\where table_schema = current_schema() and table_name = 'entity'
    , 1);

    // Without the conflicting category the same schema is usable.
    const without = try select(&.{"cell"});
    try zmine.postgres.createSchema(&conn, .entry, &without);
    try expectCount(&conn, "select count(*) from cell", 0);

    // A category table that later disappears makes the layout incomplete.
    _ = try conn.exec("drop table cell", .{});
    try std.testing.expectError(error.IncompleteSchema, zmine.postgres.createSchema(&conn, .entry, &without));
}

test "a chem schema maps PRDs to components and drops cleanly" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-chem-view-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_chem_view", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_chem_view cascade", .{}) catch |err|
            std.debug.panic("failed to remove chem view test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_chem_view", .{});
    const selection = try select(&.{ "chem_comp", "pdbx_reference_molecule" });
    try zmine.postgres.createSchema(&conn, .chem, &selection);
    _ = try conn.exec(
        \\insert into chem_comp (block_id, id) values
        \\    ('PRDCC_000001', 'PRD_000001'), ('0G6', '0G6');
        \\insert into pdbx_reference_molecule (block_id, prd_id, chem_comp_id) values
        \\    ('PRD_000001', 'PRD_000001', null), ('PRD_000020', 'PRD_000020', '0G6')
    , .{});
    try expectCount(&conn, "select count(*) from zmine_prd_component where prd_id = 'PRD_000001' and comp_id = 'PRD_000001' and via = 'prdcc'", 1);
    try expectCount(&conn, "select count(*) from zmine_prd_component where prd_id = 'PRD_000020' and comp_id = '0G6' and via = 'ccd'", 1);
    try expectCount(&conn, "select count(*) from zmine_prd_component", 2);

    try zmine.postgres.dropSchema(&conn);
    try expectCount(&conn,
        \\select count(*) from pg_class c join pg_namespace n on n.oid = c.relnamespace
        \\where n.nspname = current_schema() and c.relkind in ('r', 'v')
    , 0);

    // Without both categories there is nothing to map and no view.
    const without = try select(&.{"chem_comp"});
    try zmine.postgres.createSchema(&conn, .chem, &without);
    try expectCount(&conn, "select count(*) from pg_views where viewname = 'zmine_prd_component' and schemaname = current_schema()", 0);
}

test "a layout from before category selections is reported by its version" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-old-layout-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_old_layout", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_old_layout cascade", .{}) catch |err|
            std.debug.panic("failed to remove old-layout test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_old_layout", .{});
    _ = try conn.exec(
        \\create table zmine_schema_metadata (
        \\    schema_key text primary key check (schema_key = 'zmine'),
        \\    schema_version bigint not null check (schema_version > 0)
        \\)
    , .{});
    _ = try conn.exec(
        "insert into zmine_schema_metadata values ('zmine', $1)",
        .{zmine.postgres.schema_version - 1},
    );

    try std.testing.expectError(
        error.UnsupportedSchemaVersion,
        zmine.postgres.createSchema(&conn, .entry, &Selection.none),
    );
    try std.testing.expectError(error.UnsupportedSchemaVersion, zmine.postgres.dropSchema(&conn));
}

test "real fixtures load every category with the counts that were collected" {
    const allocator = std.testing.allocator;
    var conn = try openConnection(allocator, "zmine-category-real-test");
    defer conn.deinit();

    _ = try conn.exec("create schema zmine_test_category_real", .{});
    defer {
        _ = conn.exec("drop schema zmine_test_category_real cascade", .{}) catch |err|
            std.debug.panic("failed to remove category real test schema: {s}", .{@errorName(err)});
    }
    _ = try conn.exec("set search_path to zmine_test_category_real", .{});

    const selection = Selection.everything();
    try zmine.postgres.createSchema(&conn, .entry, &selection);
    try expectCount(&conn,
        \\select count(*) from pg_tables
        \\where schemaname = current_schema() and tablename not like 'zmine\_%'
    , @intCast(selection.count()));
    // The seventeen categories whose key has a free-text item are indexed
    // by entry instead of having a primary key.
    try expectCount(&conn,
        \\select count(*) from pg_constraint k
        \\join pg_class c on c.oid = k.conrelid
        \\join pg_namespace n on n.oid = c.relnamespace
        \\where k.contype = 'p' and n.nspname = current_schema()
        \\  and c.relname not like 'zmine\_%'
    , @intCast(selection.count() - 17));
    try expectCount(&conn,
        \\select count(*) from pg_indexes
        \\where schemaname = current_schema() and tablename = 'pdbx_struct_assembly_gen'
        \\  and indexdef like '%(pdbid)'
    , 1);

    var loaded_rows: u64 = 0;
    for ([_][]const u8{ "1crn", "1d3z", "1ubq", "4hhb", "5pti" }) |entry| {
        var path_buffer: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/pdb/{s}.cif.gz", .{entry});
        const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
        defer file.close(std.testing.io);
        var file_buffer: [64 * 1024]u8 = undefined;
        var file_reader = file.reader(std.testing.io, &file_buffer);
        var gzip: zmine.compression.GzipReader = undefined;
        gzip.init(&file_reader.interface);
        var results = switch (try zmine.ingest.ingestReaderWithOptions(allocator, gzip.reader(), path, .{
            .categories = &selection,
        })) {
            .results => |value| value,
            .parser_diagnostic, .summary_diagnostic => return error.UnexpectedDiagnostic,
        };
        defer results.deinit();
        _ = try zmine.postgres.importResults(&conn, &results, importOptions(&selection, .@"error"));

        const block = &results.blocks[0];
        for (block.categories.tables) |table| {
            var sql_buffer: [256]u8 = undefined;
            const sql = try std.fmt.bufPrint(
                &sql_buffer,
                "select count(*)::int8 from \"{s}\" where pdbid = $1",
                .{zmine.catalog.categories[table.category].name},
            );
            var result = try conn.query(sql, .{@as([]const u8, block.key)});
            defer result.deinit();
            const row = (try result.next()) orelse return error.MissingCountRow;
            try std.testing.expectEqual(@as(i64, @intCast(table.row_count)), try row.get(i64, 0));
            try std.testing.expectEqual(null, try result.next());
            loaded_rows += table.row_count;
        }
    }
    // The totals counted independently with Gemmi 0.7.5.
    try std.testing.expectEqual(@as(u64, 730 + 996 + 1012 + 5434 + 1026), loaded_rows);

    {
        var result = try conn.query(
            \\select
            \\    (select formula_weight from entity where pdbid = '1crn'),
            \\    (select pdbx_number_of_molecules from entity where pdbid = '1crn'),
            \\    (select details from entity where pdbid = '1crn'),
            \\    (select recvd_initial_deposition_date::text from pdbx_database_status where pdbid = '1crn'),
            \\    (select length_a from cell where pdbid = '1crn'),
            \\    (select z_pdb from cell where pdbid = '1crn'),
            \\    (select length_a_esd from cell where pdbid = '1crn'),
            \\    (select "offset" from struct_sheet_order where pdbid = '1crn'),
            \\    (select sense from struct_sheet_order where pdbid = '1crn'),
            \\    (select count(*) from entity_poly_seq where pdbid = '1crn')::int8,
            \\    (select min(num) from entity_poly_seq where pdbid = '1crn'),
            \\    (select max(num) from entity_poly_seq where pdbid = '1crn'),
            \\    (select count(*) from pdbx_poly_seq_scheme where pdbid = '4hhb')::int8
        , .{});
        defer result.deinit();
        const row = (try result.next()) orelse return error.MissingSpotCheckRow;
        try std.testing.expectEqual(@as(?f64, 4738.447), try row.get(?f64, 0));
        try std.testing.expectEqual(@as(?i64, 1), try row.get(?i64, 1));
        try std.testing.expectEqual(@as(?[]const u8, null), try row.get(?[]const u8, 2));
        try std.testing.expectEqualStrings("1981-04-30", try row.get([]const u8, 3));
        try std.testing.expectEqual(@as(?f64, 40.96), try row.get(?f64, 4));
        try std.testing.expectEqual(@as(?i64, 2), try row.get(?i64, 5));
        try std.testing.expectEqual(@as(?f64, null), try row.get(?f64, 6));
        try std.testing.expectEqual(@as(?i64, null), try row.get(?i64, 7));
        try std.testing.expectEqualStrings("anti-parallel", try row.get([]const u8, 8));
        try std.testing.expectEqual(@as(i64, 46), try row.get(i64, 9));
        try std.testing.expectEqual(@as(?i64, 1), try row.get(?i64, 10));
        try std.testing.expectEqual(@as(?i64, 46), try row.get(?i64, 11));
        try std.testing.expectEqual(@as(i64, 574), try row.get(i64, 12));
        try std.testing.expectEqual(null, try result.next());
    }

    try zmine.postgres.dropSchema(&conn);
    try expectCount(&conn, "select count(*) from pg_tables where schemaname = current_schema()", 0);
}
