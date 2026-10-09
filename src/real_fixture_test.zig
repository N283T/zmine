//! End-to-end checks over the committed compressed PDB fixture corpus.

const std = @import("std");
const compression = @import("compression.zig");
const ingest = @import("ingest.zig");
const atom_site = @import("summary/atom_site.zig");
const catalog = @import("catalog.zig");
const Selection = @import("category/selection.zig").Selection;

const Expected = struct {
    entry: []const u8,
    entity_count: u64,
    struct_asym_count: u64,
    atom_rows: u64,
    model_count: usize,
    altloc_id_count: usize = 0,
    altloc_rows: u64 = 0,
    occupancy_minimum: f64,
    occupancy_maximum: f64,
    b_iso_minimum: f64,
    b_iso_maximum: f64,
    bounds_minimum: atom_site.Point,
    bounds_maximum: atom_site.Point,
    group_atom_rows: u64,
    group_hetatm_rows: u64 = 0,
    hydrogen_rows: u64 = 0,
    deuterium_rows: u64 = 0,
    heavy_atom_rows: u64,
    unknown_element_rows: u64 = 0,
    label_asym_count: usize,
    auth_asym_count: usize,
    struct_conn_rows: u64 = 0,
    unobserved_atom_rows: u64 = 0,
    entity_poly_seq_rows: u64,
    nonpoly_scheme_rows: u64 = 0,
    struct_conf_rows: u64,
    sheet_rows: u64,
    sheet_range_rows: u64,
    assembly_rows: u64 = 1,
    assembly_gen_rows: u64 = 1,
    operator_rows: u64 = 1,
};

test "real cif.gz fixtures flow through gzip, parser, transform, and summary" {
    const cases = [_]Expected{
        .{ .entry = "1crn", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 327, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 3.38, .b_iso_maximum = 28.98, .bounds_minimum = .{ .x = -3.097, .y = -0.516, .z = -7.422 }, .bounds_maximum = .{ .x = 24.284, .y = 20.937, .z = 19.58 }, .group_atom_rows = 327, .heavy_atom_rows = 327, .label_asym_count = 1, .auth_asym_count = 1, .struct_conn_rows = 3, .entity_poly_seq_rows = 46, .struct_conf_rows = 2, .sheet_rows = 1, .sheet_range_rows = 2 },
        .{ .entry = "1d3z", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 12_310, .model_count = 10, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 0, .b_iso_maximum = 42.75, .bounds_minimum = .{ .x = 35.63, .y = -95.405, .z = -29.806 }, .bounds_maximum = .{ .x = 68.279, .y = -64.988, .z = 17.911 }, .group_atom_rows = 12_310, .hydrogen_rows = 6_290, .heavy_atom_rows = 6_020, .label_asym_count = 1, .auth_asym_count = 1, .entity_poly_seq_rows = 76, .struct_conf_rows = 3, .sheet_rows = 1, .sheet_range_rows = 5 },
        .{ .entry = "1ubq", .entity_count = 2, .struct_asym_count = 2, .atom_rows = 660, .model_count = 1, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 2, .b_iso_maximum = 46.9, .bounds_minimum = .{ .x = 14.882, .y = 13.048, .z = -1.744 }, .bounds_maximum = .{ .x = 45.747, .y = 46.814, .z = 36.251 }, .group_atom_rows = 602, .group_hetatm_rows = 58, .heavy_atom_rows = 660, .label_asym_count = 2, .auth_asym_count = 1, .entity_poly_seq_rows = 76, .nonpoly_scheme_rows = 58, .struct_conf_rows = 2, .sheet_rows = 1, .sheet_range_rows = 5 },
        .{ .entry = "4hhb", .entity_count = 5, .struct_asym_count = 14, .atom_rows = 4_779, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 4.91, .b_iso_maximum = 80.12, .bounds_minimum = .{ .x = -24.242, .y = -15.297, .z = 10.19 }, .bounds_maximum = .{ .x = 46.081, .y = 41.915, .z = 70.977 }, .group_atom_rows = 4_384, .group_hetatm_rows = 395, .heavy_atom_rows = 4_779, .label_asym_count = 14, .auth_asym_count = 4, .struct_conn_rows = 4, .unobserved_atom_rows = 8, .entity_poly_seq_rows = 287, .nonpoly_scheme_rows = 227, .struct_conf_rows = 32, .sheet_rows = 0, .sheet_range_rows = 0 },
        .{ .entry = "5pti", .entity_count = 4, .struct_asym_count = 4, .atom_rows = 1_104, .model_count = 1, .altloc_id_count = 2, .altloc_rows = 34, .occupancy_minimum = 0.3, .occupancy_maximum = 1, .b_iso_minimum = 5.77, .b_iso_maximum = 91.84, .bounds_minimum = .{ .x = 15.833, .y = -4.018, .z = -15.922 }, .bounds_maximum = .{ .x = 41.738, .y = 24.661, .z = 18.071 }, .group_atom_rows = 909, .group_hetatm_rows = 195, .hydrogen_rows = 344, .deuterium_rows = 229, .heavy_atom_rows = 530, .unknown_element_rows = 1, .label_asym_count = 4, .auth_asym_count = 1, .struct_conn_rows = 3, .entity_poly_seq_rows = 58, .nonpoly_scheme_rows = 65, .struct_conf_rows = 2, .sheet_rows = 1, .sheet_range_rows = 3 },
    };

    var selection = Selection.none;
    for ([_][]const u8{ "entry", "struct", "entity", "struct_asym" }) |name| try selection.add(name);

    for (cases) |expected| {
        var path_buffer: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(
            &path_buffer,
            "tests/fixtures/pdb/{s}.cif.gz",
            .{expected.entry},
        );

        const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
        defer file.close(std.testing.io);
        var file_buffer: [64 * 1024]u8 = undefined;
        var file_reader = file.reader(std.testing.io, &file_buffer);
        var gzip: compression.GzipReader = undefined;
        gzip.init(&file_reader.interface);

        const outcome = try ingest.ingestReaderWithOptions(
            std.testing.allocator,
            gzip.reader(),
            path,
            .{ .categories = &selection },
        );
        var results = switch (outcome) {
            .results => |value| value,
            .parser_diagnostic => |diagnostic| {
                std.debug.print(
                    "unexpected parser diagnostic {s}:{d}:{d}: {s}\n",
                    .{ diagnostic.source, diagnostic.location.line, diagnostic.location.column, diagnostic.message },
                );
                return error.TestUnexpectedResult;
            },
            .summary_diagnostic => |diagnostic| {
                std.debug.print("unexpected summary diagnostic in {s}: {s}\n", .{ diagnostic.source, diagnostic.message });
                return error.TestUnexpectedResult;
            },
        };
        defer results.deinit();

        try std.testing.expectEqual(1, results.blocks.len);
        const block = &results.blocks[0];
        try std.testing.expect(std.ascii.eqlIgnoreCase(expected.entry, block.name));
        try std.testing.expectEqual(4, block.categories.tables.len);
        try std.testing.expectEqual(1, rowCount(block, "entry"));
        try std.testing.expectEqual(1, rowCount(block, "struct"));
        try std.testing.expectEqual(expected.entity_count, rowCount(block, "entity"));
        try std.testing.expectEqual(expected.struct_asym_count, rowCount(block, "struct_asym"));

        const summary = block.atom_summary orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(expected.atom_rows, summary.row_count);
        switch (summary.model_count) {
            .unknown => return error.TestUnexpectedResult,
            .present => |count| try std.testing.expectEqual(expected.model_count, count),
        }
        try std.testing.expectEqual(expected.altloc_id_count, summary.altloc_id_count);
        try std.testing.expectEqual(expected.altloc_rows, summary.altloc_row_count);
        try std.testing.expectEqual(expected.altloc_rows != 0, summary.has_altloc);
        try std.testing.expectEqual(expected.atom_rows, summary.occupancy.value_count);
        try std.testing.expectEqual(expected.occupancy_minimum, summary.occupancy.minimum.?);
        try std.testing.expectEqual(expected.occupancy_maximum, summary.occupancy.maximum.?);
        try std.testing.expectEqual(0, summary.occupancy.out_of_range_row_count);
        try std.testing.expectEqual(expected.atom_rows, summary.b_iso_or_equiv.value_count);
        try std.testing.expectEqual(expected.b_iso_minimum, summary.b_iso_or_equiv.minimum.?);
        try std.testing.expectEqual(expected.b_iso_maximum, summary.b_iso_or_equiv.maximum.?);
        try std.testing.expectEqual(0, summary.b_iso_or_equiv.negative_row_count);
        try std.testing.expectEqual(expected.atom_rows, summary.cartn_bounds.point_count);
        try std.testing.expectEqual(expected.bounds_minimum, summary.cartn_bounds.minimum.?);
        try std.testing.expectEqual(expected.bounds_maximum, summary.cartn_bounds.maximum.?);
        try std.testing.expectEqual(0, summary.cartn_bounds.missing_row_count);
        try std.testing.expect(!summary.insertion_code.has_pdb_ins_code);
        try std.testing.expectEqual(atom_site.InsertionCodeState.unknown, summary.insertion_code.state);
        try std.testing.expectEqual(0, summary.insertion_code.pdb_ins_code_row_count);
        try std.testing.expectEqual(expected.atom_rows, summary.insertion_code.unreported_row_count);
        try std.testing.expectEqual(expected.group_atom_rows, summary.group_pdb.atom_row_count);
        try std.testing.expectEqual(expected.group_hetatm_rows, summary.group_pdb.hetatm_row_count);
        try std.testing.expectEqual(0, summary.group_pdb.unknown_row_count);
        try std.testing.expectEqual(expected.hydrogen_rows, summary.element.hydrogen_row_count);
        try std.testing.expectEqual(expected.deuterium_rows, summary.element.deuterium_row_count);
        try std.testing.expectEqual(expected.heavy_atom_rows, summary.element.heavy_atom_row_count);
        try std.testing.expectEqual(expected.unknown_element_rows, summary.element.unknown_type_symbol_row_count);
        switch (summary.label_asym_id_count) {
            .present => |count| try std.testing.expectEqual(expected.label_asym_count, count),
            .unknown => return error.TestUnexpectedResult,
        }
        switch (summary.auth_asym_id_count) {
            .present => |count| try std.testing.expectEqual(expected.auth_asym_count, count),
            .unknown => return error.TestUnexpectedResult,
        }

        const metadata_summary = block.metadata_summary;
        try std.testing.expectEqual(expected.entity_count, metadata_summary.entity.row_count.?);
        try std.testing.expectEqual(expected.struct_asym_count, metadata_summary.struct_asym.row_count.?);
        try std.testing.expectEqual(
            expected.struct_conn_rows,
            metadata_summary.struct_conn.row_count orelse 0,
        );
        try std.testing.expectEqual(
            expected.unobserved_atom_rows,
            metadata_summary.unobserved_atoms.row_count orelse 0,
        );
        try std.testing.expectEqual(
            expected.entity_poly_seq_rows,
            metadata_summary.entity_poly_seq.row_count.?,
        );
        try std.testing.expectEqual(
            expected.nonpoly_scheme_rows,
            metadata_summary.nonpoly.scheme.row_count orelse 0,
        );
        try std.testing.expectEqual(
            expected.struct_conf_rows,
            metadata_summary.secondary_structure.struct_conf.row_count.?,
        );
        try std.testing.expectEqual(
            expected.sheet_rows,
            metadata_summary.secondary_structure.struct_sheet.row_count orelse 0,
        );
        try std.testing.expectEqual(
            expected.sheet_range_rows,
            metadata_summary.secondary_structure.struct_sheet_range.row_count orelse 0,
        );
        try std.testing.expectEqual(expected.assembly_rows, metadata_summary.assembly.assembly.row_count.?);
        try std.testing.expectEqual(expected.assembly_gen_rows, metadata_summary.assembly.assembly_gen.row_count.?);
        try std.testing.expectEqual(expected.operator_rows, metadata_summary.assembly.operator_list.row_count.?);

        try gzip.finish();
        try std.testing.expectEqual(null, gzip.failure());
    }
}

test {
    _ = atom_site;
}

fn rowCount(block: *const ingest.BlockResult, category: []const u8) u64 {
    const index = catalog.findCategoryIndex(category).?;
    var total: u64 = 0;
    for (block.categories.tables) |table| {
        if (table.category == index) total += table.row_count;
    }
    return total;
}

test "real cif.gz fixtures yield the rows of every category but atom_site" {
    // Category and row totals were counted independently with Gemmi 0.7.5.
    const cases = [_]struct {
        entry: []const u8,
        categories: usize,
        rows: u64,
        entity: u64,
        entity_poly_seq: u64,
        pdbx_poly_seq_scheme: u64,
        chem_comp_atom: u64,
        pdbx_validate_rmsd_angle: u64,
    }{
        .{ .entry = "1crn", .categories = 52, .rows = 730, .entity = 1, .entity_poly_seq = 46, .pdbx_poly_seq_scheme = 46, .chem_comp_atom = 274, .pdbx_validate_rmsd_angle = 2 },
        .{ .entry = "1d3z", .categories = 54, .rows = 996, .entity = 1, .entity_poly_seq = 76, .pdbx_poly_seq_scheme = 76, .chem_comp_atom = 346, .pdbx_validate_rmsd_angle = 0 },
        .{ .entry = "1ubq", .categories = 52, .rows = 1012, .entity = 2, .entity_poly_seq = 76, .pdbx_poly_seq_scheme = 76, .chem_comp_atom = 349, .pdbx_validate_rmsd_angle = 3 },
        .{ .entry = "4hhb", .categories = 66, .rows = 5434, .entity = 5, .entity_poly_seq = 287, .pdbx_poly_seq_scheme = 574, .chem_comp_atom = 448, .pdbx_validate_rmsd_angle = 1479 },
        .{ .entry = "5pti", .categories = 57, .rows = 1026, .entity = 4, .entity_poly_seq = 58, .pdbx_poly_seq_scheme = 58, .chem_comp_atom = 347, .pdbx_validate_rmsd_angle = 20 },
    };
    const selection = Selection.everything();
    const atom_site_index = catalog.findCategoryIndex("atom_site").?;

    for (cases) |expected| {
        var path_buffer: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/pdb/{s}.cif.gz", .{expected.entry});
        const file = try std.Io.Dir.cwd().openFile(std.testing.io, path, .{});
        defer file.close(std.testing.io);
        var file_buffer: [64 * 1024]u8 = undefined;
        var file_reader = file.reader(std.testing.io, &file_buffer);
        var gzip: compression.GzipReader = undefined;
        gzip.init(&file_reader.interface);

        var results = switch (try ingest.ingestReaderWithOptions(
            std.testing.allocator,
            gzip.reader(),
            path,
            .{ .categories = &selection },
        )) {
            .results => |value| value,
            else => return error.TestUnexpectedResult,
        };
        defer results.deinit();
        const block = &results.blocks[0];
        const rows = &block.categories;

        // Every fixture reports each category once, so tables and categories
        // correspond one to one and stay in catalog order.
        try std.testing.expectEqual(expected.categories, rows.tables.len);
        var total: u64 = 0;
        for (rows.tables, 0..) |table, index| {
            total += table.row_count;
            try std.testing.expect(table.category != atom_site_index);
            if (index != 0) try std.testing.expect(rows.tables[index - 1].category < table.category);
        }
        try std.testing.expectEqual(expected.rows, total);
        try std.testing.expectEqual(@as(usize, 0), rows.issues.len);
        try std.testing.expectEqual(@as(usize, 0), rows.unknown_items.len);

        try std.testing.expectEqual(expected.entity, rowCount(block, "entity"));
        try std.testing.expectEqual(expected.entity_poly_seq, rowCount(block, "entity_poly_seq"));
        try std.testing.expectEqual(expected.pdbx_poly_seq_scheme, rowCount(block, "pdbx_poly_seq_scheme"));
        try std.testing.expectEqual(expected.chem_comp_atom, rowCount(block, "chem_comp_atom"));
        try std.testing.expectEqual(expected.pdbx_validate_rmsd_angle, rowCount(block, "pdbx_validate_rmsd_angle"));
        // The composition summary and the collected rows agree.
        try std.testing.expectEqual(block.metadata_summary.entity.row_count.?, rowCount(block, "entity"));
        try std.testing.expectEqual(block.metadata_summary.struct_asym.row_count.?, rowCount(block, "struct_asym"));
        // Collecting categories leaves the atom summary in place.
        try std.testing.expect(block.atom_summary != null);
    }
}
