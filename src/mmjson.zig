//! Supplementary categories of an entry in PDBj's mmJSON format.
//!
//! PDBj distributes per-entry "plus" files beside the archive, such as
//! `pdbjplus/data/pdb_nextgen/mmjson-plus/XXXX-plus.json.gz`, which carry the
//! SIFTS categories of the wwPDB NextGen archive. An mmJSON document is one
//! object with one key, `data_` and the block name, whose value maps each
//! category name to an object of item names, each item an array of the
//! column's values. Strings and numbers are values as written; `null` is an
//! unknown value.
//!
//! The categories are collected the way the mmCIF parser's loops are, so
//! they are selected, typed, and encoded exactly like the entry's own; see
//! `docs/SIFTS.md`.

const std = @import("std");
const cif = @import("cif/parser.zig");
const category_rows = @import("category/rows.zig");
const Selection = @import("category/selection.zig").Selection;

pub const Failure = enum {
    /// Not JSON.
    invalid_json,
    /// Not an object with exactly one `data_` key.
    not_one_block,
    /// The block is not the entry's: its name, ASCII lower-cased, is not the
    /// entry key.
    block_mismatch,
    /// A category or item is not an object or array, or a category's items
    /// do not have the same number of values.
    invalid_category,
    /// A value is an array, object, or boolean.
    invalid_value,
};

pub const Result = union(enum) {
    rows: category_rows.BlockRows,
    failure: Failure,
};

/// Collect the selected categories of one mmJSON document for the entry
/// `key`. Location fields of issues hold the one-based row and column of
/// the value within its category.
pub fn collect(
    allocator: std.mem.Allocator,
    text: []const u8,
    key: []const u8,
    selection: *const Selection,
) error{OutOfMemory}!Result {
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, text, .{ .parse_numbers = false }) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failure = .invalid_json },
    };
    defer parsed.deinit();

    const root = switch (parsed.value) {
        .object => |object| object,
        else => return .{ .failure = .not_one_block },
    };
    if (root.count() != 1) return .{ .failure = .not_one_block };
    const block_name = root.keys()[0];
    if (!std.mem.startsWith(u8, block_name, "data_")) return .{ .failure = .not_one_block };
    if (!std.ascii.eqlIgnoreCase(block_name["data_".len..], key)) return .{ .failure = .block_mismatch };
    const categories = switch (root.values()[0]) {
        .object => |object| object,
        else => return .{ .failure = .invalid_category },
    };

    var collector = try category_rows.Collector.init(allocator, selection, key);
    defer collector.deinit();
    var headers: std.ArrayListUnmanaged(cif.Header) = .empty;
    defer {
        for (headers.items) |header| allocator.free(header.name);
        headers.deinit(allocator);
    }
    var columns: std.ArrayListUnmanaged([]const std.json.Value) = .empty;
    defer columns.deinit(allocator);
    var selected: std.ArrayListUnmanaged(bool) = .empty;
    defer selected.deinit(allocator);

    var category_iterator = categories.iterator();
    while (category_iterator.next()) |category| {
        const items = switch (category.value_ptr.*) {
            .object => |object| object,
            else => return .{ .failure = .invalid_category },
        };
        for (headers.items) |header| allocator.free(header.name);
        headers.clearRetainingCapacity();
        columns.clearRetainingCapacity();
        var row_count: ?usize = null;
        var item_iterator = items.iterator();
        while (item_iterator.next()) |item| {
            const values = switch (item.value_ptr.*) {
                .array => |array| array.items,
                else => return .{ .failure = .invalid_category },
            };
            if (row_count) |count| {
                if (count != values.len) return .{ .failure = .invalid_category };
            } else row_count = values.len;
            const name = try std.fmt.allocPrint(allocator, "_{s}.{s}", .{ category.key_ptr.*, item.key_ptr.* });
            errdefer allocator.free(name);
            try headers.append(allocator, .{ .name = name, .location = zero_location });
            try columns.append(allocator, values);
        }
        const rows = row_count orelse continue;
        try selected.resize(allocator, headers.items.len);
        @memset(selected.items, false);
        try collector.configureLoop(headers.items, selected.items);
        for (0..rows) |row| {
            for (columns.items, 0..) |values, column| {
                if (!selected.items[column]) continue;
                const cif_value = toValue(values[row], row, column) orelse return .{ .failure = .invalid_value };
                try collector.acceptLoopValue(.{ .column_index = column, .value = cif_value });
            }
        }
    }
    return .{ .rows = try collector.finish() };
}

const zero_location: cif.Location = .{ .byte_offset = 0, .line = 0, .column = 0 };

fn toValue(json: std.json.Value, row: usize, column: usize) ?cif.Value {
    const location: cif.Location = .{ .byte_offset = 0, .line = row + 1, .column = column + 1 };
    return switch (json) {
        .null => .{ .state = .unknown, .text = "", .form = null, .location = location },
        .string, .number_string => |text| .{ .state = .present, .text = text, .form = null, .location = location },
        else => null,
    };
}

fn testSelection(names: []const []const u8) !Selection {
    var selection: Selection = .{};
    for (names) |name| try selection.add(name);
    return selection;
}

test "a plus document becomes category tables keyed by the entry" {
    const allocator = std.testing.allocator;
    const text =
        \\{"data_3AD6":{"pdbx_sifts_unp_segments":{"entity_id":["1","1"],"asym_id":["A","A"],
        \\"unp_acc":["P06239","P06239-2"],"segment_id":[1,1],"best_mapping":["y","n"],"identity":[1,0.99]},
        \\"pdbx_sifts_xref_db_segments":{"entity_id":["1"],"xref_db":["CATH"],"domain_name":[null]},
        \\"struct":{"title":["not selected"]}}}
    ;
    const selection = try testSelection(&.{ "pdbx_sifts_unp_segments", "pdbx_sifts_xref_db_segments" });
    const result = try collect(allocator, text, "3ad6", &selection);
    var rows = result.rows;
    defer rows.deinit();
    try std.testing.expectEqual(@as(usize, 2), rows.tables.len);
    const segments = rows.tables[0];
    try std.testing.expectEqual(@as(u64, 2), segments.row_count);
    try std.testing.expectEqual(@as(usize, 6), segments.items.len);
    var reader = segments.reader();
    try std.testing.expectEqual(@as(usize, 7), reader.nextRow().?);
    try std.testing.expectEqualStrings("3ad6", reader.nextField().?);
    try std.testing.expectEqualStrings("1", reader.nextField().?);
    try std.testing.expectEqual(@as(usize, 0), rows.issues.len);

    var domains = rows.tables[1].reader();
    _ = domains.nextRow();
    _ = domains.nextField();
    _ = domains.nextField();
    _ = domains.nextField();
    try std.testing.expectEqual(null, domains.nextField());
}

test "malformed plus documents are reported" {
    const allocator = std.testing.allocator;
    const selection = try testSelection(&.{"pdbx_sifts_unp_segments"});
    const cases = [_]struct { text: []const u8, failure: Failure }{
        .{ .text = "{", .failure = .invalid_json },
        .{ .text = "[]", .failure = .not_one_block },
        .{ .text = "{\"data_1ABC\":{},\"data_2ABC\":{}}", .failure = .not_one_block },
        .{ .text = "{\"1ABC\":{}}", .failure = .not_one_block },
        .{ .text = "{\"data_2ABC\":{}}", .failure = .block_mismatch },
        .{ .text = "{\"data_1ABC\":[]}", .failure = .invalid_category },
        .{ .text = "{\"data_1ABC\":{\"pdbx_sifts_unp_segments\":{\"entity_id\":[\"1\"],\"asym_id\":[]}}}", .failure = .invalid_category },
        .{ .text = "{\"data_1ABC\":{\"pdbx_sifts_unp_segments\":{\"entity_id\":[true]}}}", .failure = .invalid_value },
    };
    for (cases) |case| {
        const result = try collect(allocator, case.text, "1abc", &selection);
        try std.testing.expectEqual(case.failure, result.failure);
    }
}
