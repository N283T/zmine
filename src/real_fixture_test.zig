//! End-to-end checks over the committed compressed PDB fixture corpus.

const std = @import("std");
const compression = @import("compression.zig");
const ingest = @import("ingest.zig");
const structure = @import("summary/structure.zig");
const catalog = @import("catalog.zig");
const Selection = @import("category/selection.zig").Selection;

/// The `structure_summary` of a golden document, which the Gemmi oracle
/// (`tools/oracle/generate_real_golden.py`) computes on its own.
pub const GoldenSummary = struct {
    entry: ?structure.Entry,
    chains: []const structure.Chain,
    entities: []const structure.Entity,
    assemblies: []const structure.Assembly,
    elements: []const structure.Element,
};

pub fn readGoldenSummary(allocator: std.mem.Allocator, entry: []const u8) !std.json.Parsed(GoldenSummary) {
    var path_buffer: [128]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/golden/real/{s}.json", .{entry});
    const bytes = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, allocator, .limited(1024 * 1024));
    defer allocator.free(bytes);
    const Document = struct { structure_summary: GoldenSummary };
    const document = try std.json.parseFromSlice(Document, allocator, bytes, .{
        .ignore_unknown_fields = true,
        .allocate = .alloc_always,
    });
    defer document.deinit();
    // Re-parse the inner object alone so the result owns only it.
    const inner = try std.json.Stringify.valueAlloc(allocator, document.value.structure_summary, .{});
    defer allocator.free(inner);
    return std.json.parseFromSlice(GoldenSummary, allocator, inner, .{ .allocate = .alloc_always });
}

const fixtures = [_][]const u8{ "1crn", "1d3z", "1ubq", "4hhb", "5pti" };

test "real cif.gz fixtures give the oracle's structure summaries" {
    var selection = Selection.none;
    for ([_][]const u8{ "entry", "struct", "entity", "struct_asym" }) |name| try selection.add(name);

    for (fixtures) |entry| {
        var path_buffer: [128]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buffer, "tests/fixtures/pdb/{s}.cif.gz", .{entry});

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
        try std.testing.expect(std.ascii.eqlIgnoreCase(entry, block.name));
        try std.testing.expectEqual(4, block.categories.tables.len);

        var golden = try readGoldenSummary(std.testing.allocator, entry);
        defer golden.deinit();
        const summary = block.summary.?;
        try std.testing.expectEqualDeep(golden.value.entry, summary.entry);
        try std.testing.expectEqualDeep(golden.value.chains, summary.chains);
        try std.testing.expectEqualDeep(golden.value.entities, summary.entities);
        try std.testing.expectEqualDeep(golden.value.assemblies, summary.assemblies);
        try std.testing.expectEqualDeep(golden.value.elements, summary.elements);
        try std.testing.expectEqual(rowCount(block, "entity"), summary.entities.len);

        try gzip.finish();
        try std.testing.expectEqual(null, gzip.failure());
    }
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
        // Collecting every category leaves the summaries as they were.
        var golden = try readGoldenSummary(std.testing.allocator, expected.entry);
        defer golden.deinit();
        try std.testing.expectEqualDeep(golden.value.chains, block.summary.?.chains);
        try std.testing.expectEqual(rowCount(block, "struct_asym"), block.summary.?.chains.len);
    }
}
