//! End-to-end checks over the committed compressed PDB fixture corpus.

const std = @import("std");
const compression = @import("compression.zig");
const ingest = @import("ingest.zig");
const atom_site = @import("summary/atom_site.zig");

const Expected = struct {
    entry: []const u8,
    entity_count: usize,
    struct_asym_count: usize,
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
};

test "real cif.gz fixtures flow through gzip, parser, transform, and summary" {
    const cases = [_]Expected{
        .{ .entry = "1crn", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 327, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 3.38, .b_iso_maximum = 28.98, .bounds_minimum = .{ .x = -3.097, .y = -0.516, .z = -7.422 }, .bounds_maximum = .{ .x = 24.284, .y = 20.937, .z = 19.58 } },
        .{ .entry = "1d3z", .entity_count = 1, .struct_asym_count = 1, .atom_rows = 12_310, .model_count = 10, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 0, .b_iso_maximum = 42.75, .bounds_minimum = .{ .x = 35.63, .y = -95.405, .z = -29.806 }, .bounds_maximum = .{ .x = 68.279, .y = -64.988, .z = 17.911 } },
        .{ .entry = "1ubq", .entity_count = 2, .struct_asym_count = 2, .atom_rows = 660, .model_count = 1, .occupancy_minimum = 0.25, .occupancy_maximum = 1, .b_iso_minimum = 2, .b_iso_maximum = 46.9, .bounds_minimum = .{ .x = 14.882, .y = 13.048, .z = -1.744 }, .bounds_maximum = .{ .x = 45.747, .y = 46.814, .z = 36.251 } },
        .{ .entry = "4hhb", .entity_count = 5, .struct_asym_count = 14, .atom_rows = 4_779, .model_count = 1, .occupancy_minimum = 1, .occupancy_maximum = 1, .b_iso_minimum = 4.91, .b_iso_maximum = 80.12, .bounds_minimum = .{ .x = -24.242, .y = -15.297, .z = 10.19 }, .bounds_maximum = .{ .x = 46.081, .y = 41.915, .z = 70.977 } },
        .{ .entry = "5pti", .entity_count = 4, .struct_asym_count = 4, .atom_rows = 1_104, .model_count = 1, .altloc_id_count = 2, .altloc_rows = 34, .occupancy_minimum = 0.3, .occupancy_maximum = 1, .b_iso_minimum = 5.77, .b_iso_maximum = 91.84, .bounds_minimum = .{ .x = 15.833, .y = -4.018, .z = -15.922 }, .bounds_maximum = .{ .x = 41.738, .y = 24.661, .z = 18.071 } },
    };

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

        const outcome = try ingest.ingestReader(std.testing.allocator, gzip.reader(), path);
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
        try std.testing.expectEqual(1, block.entries.len);
        try std.testing.expectEqual(1, block.structs.len);
        try std.testing.expectEqual(expected.entity_count, block.entities.len);
        try std.testing.expectEqual(expected.struct_asym_count, block.struct_asym.len);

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

        try gzip.finish();
        try std.testing.expectEqual(null, gzip.failure());
    }
}

test {
    _ = atom_site;
}
