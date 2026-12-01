//! Aggregate of what a corpus holds in each mmCIF category and item.
//!
//! `Survey.add` folds the category rows of one parsed input into running
//! totals; `jsonAlloc` renders them as one deterministic JSON document. The
//! totals are additive across inputs and independent of the order they are
//! added in, except for the recorded examples and `*_source` paths, which
//! come from the first input that sets them.
//!
//! The survey also checks each category against the dictionary's category
//! key: within one block, the key items together must be present, non-null,
//! and different for every row. Key values are compared as stored, so two
//! integers written differently are equal and text differs by letter case.

const std = @import("std");
const zmine = @import("zmine");
const catalog = zmine.catalog;
const rows = zmine.category.rows;
const Failure = zmine.category.value.Failure;

const failure_count = @typeInfo(Failure).@"enum".field_names.len;
const mib = 1024 * 1024;

const FailureStats = struct {
    count: u64 = 0,
    blocks: u64 = 0,
    /// Owned; set by the first block that reported the failure.
    example: ?[]u8 = null,
    source: ?[]u8 = null,
    line: u64 = 0,
    column: u64 = 0,
};

const ItemStats = struct {
    blocks: u64 = 0,
    /// Rows of tables that carry the item.
    rows: u64 = 0,
    /// Rows whose value was stored, that is, neither `.`, `?`, nor rejected.
    stored: u64 = 0,
    failures: [failure_count]FailureStats = @splat(.{}),
    /// Serial of the last block counted in `blocks`.
    last_block: u64 = 0,
};

/// Rows that break the category key, and the blocks that have such rows.
const KeyStats = struct {
    /// Rows of tables that lack at least one key item.
    absent_rows: u64 = 0,
    absent_blocks: u64 = 0,
    /// Rows with `.` or `?`, or a rejected value, in a key item.
    null_rows: u64 = 0,
    null_blocks: u64 = 0,
    /// Rows whose complete key repeats an earlier row of the block.
    duplicate_rows: u64 = 0,
    duplicate_blocks: u64 = 0,
    /// Owned; the first input with any of the three.
    source: ?[]u8 = null,
    /// Most bytes the key items of one row hold together, as stored.
    max_bytes: u64 = 0,
    /// Owned; the input with that row.
    max_bytes_source: ?[]u8 = null,
};

/// Key items of the widest category key in the catalog fit this.
const max_key_items = 32;

const CategoryStats = struct {
    blocks: u64 = 0,
    rows: u64 = 0,
    bytes: u64 = 0,
    key: KeyStats = .{},
    /// Item index of each key column; allocated with `items`.
    key_items: []u16 = &.{},
    max_rows: u64 = 0,
    max_rows_source: ?[]u8 = null,
    max_bytes: u64 = 0,
    max_bytes_source: ?[]u8 = null,
    /// One per catalog item; allocated when the category is first seen.
    items: ?[]ItemStats = null,
};

const UnknownStats = struct {
    occurrences: u64 = 0,
    blocks: u64 = 0,
    source: []u8,
    last_block: u64 = 0,
};

pub const InputCounts = struct {
    total: usize = 0,
    /// Inputs that reached a result; fewer than `total` only when cancelled.
    completed: usize = 0,
    succeeded: usize = 0,
    input_failed: usize = 0,
    data_failed: usize = 0,
    internal_failed: usize = 0,
    cancelled: bool = false,
};

pub const Survey = struct {
    allocator: std.mem.Allocator,
    categories: []CategoryStats,
    /// Keyed by the data name in ASCII lower case.
    unknown_items: std.StringArrayHashMapUnmanaged(UnknownStats) = .empty,
    blocks: u64 = 0,
    block_bytes: u64 = 0,
    max_block_bytes: u64 = 0,
    max_block_bytes_source: ?[]u8 = null,
    /// Blocks whose category rows exceed 1, 16, 64, and 256 MiB.
    blocks_over: [4]u64 = @splat(0),
    /// Hashes of the complete keys seen so far in one category of one block.
    seen_keys: std.AutoHashMapUnmanaged(u128, void) = .empty,
    /// For each field of the current table, its position in the key.
    key_positions: std.ArrayListUnmanaged(?u8) = .empty,

    const thresholds = [4]u64{ 1 * mib, 16 * mib, 64 * mib, 256 * mib };

    pub fn init(allocator: std.mem.Allocator) !Survey {
        const categories = try allocator.alloc(CategoryStats, catalog.categories.len);
        @memset(categories, .{});
        return .{ .allocator = allocator, .categories = categories };
    }

    pub fn deinit(self: *Survey) void {
        for (self.categories) |category| {
            if (category.max_rows_source) |source| self.allocator.free(source);
            if (category.max_bytes_source) |source| self.allocator.free(source);
            if (category.key.source) |source| self.allocator.free(source);
            if (category.key.max_bytes_source) |source| self.allocator.free(source);
            self.allocator.free(category.key_items);
            const items = category.items orelse continue;
            for (items) |item| for (item.failures) |failure| {
                if (failure.example) |example| self.allocator.free(example);
                if (failure.source) |source| self.allocator.free(source);
            };
            self.allocator.free(items);
        }
        self.allocator.free(self.categories);
        for (self.unknown_items.keys(), self.unknown_items.values()) |name, stats| {
            self.allocator.free(name);
            self.allocator.free(stats.source);
        }
        self.unknown_items.deinit(self.allocator);
        if (self.max_block_bytes_source) |source| self.allocator.free(source);
        self.seen_keys.deinit(self.allocator);
        self.key_positions.deinit(self.allocator);
        self.* = undefined;
    }

    /// Folds in every block of one parsed input. `source` names the input in
    /// examples and is copied where it is kept.
    pub fn add(self: *Survey, source: []const u8, results: *const zmine.ingest.Results) !void {
        for (results.blocks) |*block| try self.addBlock(source, &block.categories);
    }

    fn addBlock(self: *Survey, source: []const u8, block: *const rows.BlockRows) !void {
        self.blocks += 1;
        const serial = self.blocks;

        const bytes: u64 = block.byteCount();
        self.block_bytes += bytes;
        if (bytes > self.max_block_bytes) {
            self.max_block_bytes = bytes;
            try self.replaceSource(&self.max_block_bytes_source, source);
        }
        for (thresholds, &self.blocks_over) |threshold, *over| {
            if (bytes > threshold) over.* += 1;
        }

        // Tables are ordered by category, so the tables of one category are
        // adjacent and can be totalled before the maxima are compared.
        var start: usize = 0;
        while (start < block.tables.len) {
            const category_index = block.tables[start].category;
            var end = start;
            var category_rows: u64 = 0;
            var category_bytes: u64 = 0;
            // A key must be unique across every table of the category.
            var broken: KeyStats = .{};
            self.seen_keys.clearRetainingCapacity();
            while (end < block.tables.len and block.tables[end].category == category_index) : (end += 1) {
                category_rows += block.tables[end].row_count;
                category_bytes += block.tables[end].bytes.len;
                try self.addTable(serial, &block.tables[end], &broken);
            }
            start = end;

            const stats = &self.categories[category_index];
            stats.key.absent_rows += broken.absent_rows;
            stats.key.null_rows += broken.null_rows;
            stats.key.duplicate_rows += broken.duplicate_rows;
            stats.key.absent_blocks += @intFromBool(broken.absent_rows != 0);
            stats.key.null_blocks += @intFromBool(broken.null_rows != 0);
            stats.key.duplicate_blocks += @intFromBool(broken.duplicate_rows != 0);
            if (broken.max_bytes > stats.key.max_bytes) {
                stats.key.max_bytes = broken.max_bytes;
                try self.replaceSource(&stats.key.max_bytes_source, source);
            }
            if (stats.key.source == null and
                broken.absent_rows + broken.null_rows + broken.duplicate_rows != 0)
            {
                stats.key.source = try self.allocator.dupe(u8, source);
            }
            stats.blocks += 1;
            stats.rows += category_rows;
            stats.bytes += category_bytes;
            if (category_rows > stats.max_rows) {
                stats.max_rows = category_rows;
                try self.replaceSource(&stats.max_rows_source, source);
            }
            if (category_bytes > stats.max_bytes) {
                stats.max_bytes = category_bytes;
                try self.replaceSource(&stats.max_bytes_source, source);
            }
        }

        for (block.issues) |issue| {
            const stats = &self.categories[issue.category].items.?[issue.item].failures[@backingInt(issue.failure)];
            stats.count += issue.count;
            stats.blocks += 1;
            if (stats.example == null) {
                const example = try self.allocator.dupe(u8, issue.example);
                errdefer self.allocator.free(example);
                stats.source = try self.allocator.dupe(u8, source);
                stats.example = example;
                stats.line = issue.line;
                stats.column = issue.column;
            }
        }

        for (block.unknown_items) |name| try self.addUnknown(serial, source, name);
    }

    fn addTable(self: *Survey, serial: u64, table: *const rows.Table, broken: *KeyStats) !void {
        const category = catalog.categories[table.category];
        const stats = &self.categories[table.category];
        if (stats.items == null) {
            const key_items = try self.allocator.alloc(u16, category.keys.len);
            errdefer self.allocator.free(key_items);
            for (key_items, category.keys) |*item, column| item.* = @intCast(category.findColumn(column).?);
            const items = try self.allocator.alloc(ItemStats, category.items.len);
            @memset(items, .{});
            stats.key_items = key_items;
            stats.items = items;
        }
        const items = stats.items.?;
        for (table.items) |item_index| {
            const item = &items[item_index];
            item.rows += table.row_count;
            if (item.last_block != serial) {
                item.last_block = serial;
                item.blocks += 1;
            }
        }

        // Where each field of this table sits in the key, if it does.
        try self.key_positions.resize(self.allocator, table.items.len);
        @memset(self.key_positions.items, null);
        var key_items_present: usize = 0;
        for (stats.key_items, 0..) |key_item, position| {
            const field = std.mem.indexOfScalar(u16, table.items, key_item) orelse continue;
            self.key_positions.items[field] = @intCast(position);
            key_items_present += 1;
        }
        const has_key = key_items_present == stats.key_items.len;
        if (!has_key) broken.absent_rows += table.row_count;

        var key: [max_key_items]?[]const u8 = undefined;
        var reader = table.reader();
        while (reader.nextRow()) |_| {
            _ = reader.nextField();
            for (table.items, self.key_positions.items) |item_index, position| {
                const field = reader.nextField();
                if (field != null) items[item_index].stored += 1;
                if (position) |index| key[index] = field;
            }
            if (!has_key) continue;

            // Each field is hashed with its length, in key order, so that
            // neighbouring values cannot run together.
            var low = std.hash.Wyhash.init(0);
            var high = std.hash.Wyhash.init(0x9e3779b97f4a7c15);
            var key_bytes: u64 = 0;
            const complete = for (key[0..stats.key_items.len]) |field| {
                const bytes = field orelse break false;
                key_bytes += bytes.len;
                const length = std.mem.toBytes(@as(u64, bytes.len));
                low.update(&length);
                low.update(bytes);
                high.update(&length);
                high.update(bytes);
            } else true;
            if (!complete) {
                broken.null_rows += 1;
                continue;
            }
            broken.max_bytes = @max(broken.max_bytes, key_bytes);
            const hash = @as(u128, high.final()) << 64 | low.final();
            const entry = try self.seen_keys.getOrPut(self.allocator, hash);
            if (entry.found_existing) broken.duplicate_rows += 1;
        }
    }

    fn addUnknown(self: *Survey, serial: u64, source: []const u8, name: []const u8) !void {
        const key = try std.ascii.allocLowerString(self.allocator, name);
        var key_owned = true;
        defer if (key_owned) self.allocator.free(key);

        const entry = try self.unknown_items.getOrPut(self.allocator, key);
        if (!entry.found_existing) {
            errdefer _ = self.unknown_items.pop();
            entry.value_ptr.* = .{ .source = try self.allocator.dupe(u8, source) };
            key_owned = false;
        }
        entry.value_ptr.occurrences += 1;
        if (entry.value_ptr.last_block != serial) {
            entry.value_ptr.last_block = serial;
            entry.value_ptr.blocks += 1;
        }
    }

    fn replaceSource(self: *Survey, destination: *?[]u8, source: []const u8) !void {
        const copy = try self.allocator.dupe(u8, source);
        if (destination.*) |previous| self.allocator.free(previous);
        destination.* = copy;
    }

    /// One compact JSON document. Categories and items follow catalog order,
    /// which for items is the dictionary's, and list only what occurred;
    /// unknown data names are sorted.
    pub fn jsonAlloc(self: *const Survey, allocator: std.mem.Allocator, inputs: InputCounts) ![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        var categories: std.ArrayListUnmanaged(CategoryJson) = .empty;
        for (self.categories, catalog.categories) |stats, category| {
            if (stats.blocks == 0) continue;
            var items: std.ArrayListUnmanaged(ItemJson) = .empty;
            for (stats.items.?, category.items) |item_stats, item| {
                if (item_stats.blocks == 0) continue;
                var failures: std.ArrayListUnmanaged(FailureJson) = .empty;
                var failed: u64 = 0;
                for (item_stats.failures, 0..) |failure, index| {
                    if (failure.count == 0) continue;
                    failed += failure.count;
                    try failures.append(arena, .{
                        .reason = @tagName(@as(Failure, @fromBackingInt(@intCast(index)))),
                        .count = failure.count,
                        .blocks = failure.blocks,
                        .example = failure.example.?,
                        .source = failure.source.?,
                        .line = failure.line,
                        .column = failure.column,
                    });
                }
                try items.append(arena, .{
                    .name = item.name,
                    .column = item.column,
                    .type = @tagName(item.column_type),
                    .blocks = item_stats.blocks,
                    .rows = item_stats.rows,
                    .stored = item_stats.stored,
                    .failed = failed,
                    .failures = failures.items,
                });
            }
            try categories.append(arena, .{
                .name = category.name,
                .key = category.keys,
                .key_violations = .{
                    .absent_rows = stats.key.absent_rows,
                    .absent_blocks = stats.key.absent_blocks,
                    .null_rows = stats.key.null_rows,
                    .null_blocks = stats.key.null_blocks,
                    .duplicate_rows = stats.key.duplicate_rows,
                    .duplicate_blocks = stats.key.duplicate_blocks,
                    .source = stats.key.source,
                },
                .key_max_bytes = stats.key.max_bytes,
                .key_max_bytes_source = stats.key.max_bytes_source,
                .blocks = stats.blocks,
                .rows = stats.rows,
                .max_rows = stats.max_rows,
                .max_rows_source = stats.max_rows_source.?,
                .bytes = stats.bytes,
                .max_bytes = stats.max_bytes,
                .max_bytes_source = stats.max_bytes_source.?,
                .items = items.items,
            });
        }

        const unknown = try arena.alloc(UnknownJson, self.unknown_items.count());
        for (unknown, self.unknown_items.keys(), self.unknown_items.values()) |*out, name, stats| {
            out.* = .{
                .name = name,
                .occurrences = stats.occurrences,
                .blocks = stats.blocks,
                .source = stats.source,
            };
        }
        std.mem.sort(UnknownJson, unknown, {}, struct {
            fn lessThan(_: void, left: UnknownJson, right: UnknownJson) bool {
                return std.mem.order(u8, left.name, right.name) == .lt;
            }
        }.lessThan);

        return std.json.Stringify.valueAlloc(allocator, DocumentJson{
            .dictionary_version = catalog.dictionary_version,
            .inputs = inputs,
            .blocks = self.blocks,
            .block_bytes = .{
                .total = self.block_bytes,
                .max = self.max_block_bytes,
                .max_source = self.max_block_bytes_source,
                .over_1_mib = self.blocks_over[0],
                .over_16_mib = self.blocks_over[1],
                .over_64_mib = self.blocks_over[2],
                .over_256_mib = self.blocks_over[3],
            },
            .categories = categories.items,
            .unknown_items = unknown,
        }, .{});
    }
};

const FailureJson = struct {
    reason: []const u8,
    count: u64,
    blocks: u64,
    example: []const u8,
    source: []const u8,
    line: u64,
    column: u64,
};

const ItemJson = struct {
    name: []const u8,
    column: []const u8,
    type: []const u8,
    blocks: u64,
    rows: u64,
    stored: u64,
    failed: u64,
    failures: []const FailureJson,
};

const CategoryJson = struct {
    name: []const u8,
    /// Columns of the dictionary's category key.
    key: []const []const u8,
    key_violations: struct {
        absent_rows: u64,
        absent_blocks: u64,
        null_rows: u64,
        null_blocks: u64,
        duplicate_rows: u64,
        duplicate_blocks: u64,
        source: ?[]const u8,
    },
    /// Most bytes the key items of one complete key hold together.
    key_max_bytes: u64,
    key_max_bytes_source: ?[]const u8,
    blocks: u64,
    rows: u64,
    max_rows: u64,
    max_rows_source: []const u8,
    bytes: u64,
    max_bytes: u64,
    max_bytes_source: []const u8,
    items: []const ItemJson,
};

const UnknownJson = struct {
    name: []const u8,
    occurrences: u64,
    blocks: u64,
    source: []const u8,
};

const DocumentJson = struct {
    schema_version: u8 = 3,
    type: []const u8 = "category_survey",
    dictionary_version: []const u8,
    inputs: InputCounts,
    blocks: u64,
    block_bytes: struct {
        total: u64,
        max: u64,
        max_source: ?[]const u8,
        over_1_mib: u64,
        over_16_mib: u64,
        over_64_mib: u64,
        over_256_mib: u64,
    },
    categories: []const CategoryJson,
    unknown_items: []const UnknownJson,
};

fn surveyText(survey: *Survey, source: []const u8, text: []const u8) !void {
    const selection = zmine.category.Selection.everything();
    var reader = std.Io.Reader.fixed(text);
    var results = switch (try zmine.ingest.ingestReaderWithOptions(
        std.testing.allocator,
        &reader,
        source,
        .{ .categories = &selection },
    )) {
        .results => |results| results,
        else => return error.TestUnexpectedResult,
    };
    defer results.deinit();
    try survey.add(source, &results);
}

test "survey totals rows, stored values, failures, and unknown names" {
    var survey = try Survey.init(std.testing.allocator);
    defer survey.deinit();

    try surveyText(&survey, "first.cif",
        \\data_first
        \\_entity.id 1
        \\_entity.formula_weight heavy
        \\_local.note x
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\1 two GLY
        \\1 ? SER
        \\
    );
    try surveyText(&survey, "second.cif",
        \\data_second
        \\loop_
        \\_entity.id
        \\_entity.formula_weight
        \\1 10.5
        \\2 .
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.Mon_ID
        \\_LOCAL.note
        \\_local.note
        \\2 x ALA a b
        \\
    );

    const json = try survey.jsonAlloc(std.testing.allocator, .{ .total = 2, .completed = 2, .succeeded = 2 });
    defer std.testing.allocator.free(json);
    const expected =
        "{\"schema_version\":3,\"type\":\"category_survey\",\"dictionary_version\":\"" ++ catalog.dictionary_version ++ "\"," ++
        "\"inputs\":{\"total\":2,\"completed\":2,\"succeeded\":2,\"input_failed\":0,\"data_failed\":0,\"internal_failed\":0,\"cancelled\":false}," ++
        "\"blocks\":2," ++
        "\"block_bytes\":{\"total\":223,\"max\":114,\"max_source\":\"second.cif\",\"over_1_mib\":0,\"over_16_mib\":0,\"over_64_mib\":0,\"over_256_mib\":0}," ++
        "\"categories\":[" ++
        "{\"name\":\"entity\",\"key\":[\"id\"],\"key_violations\":{\"absent_rows\":0,\"absent_blocks\":0,\"null_rows\":0,\"null_blocks\":0,\"duplicate_rows\":0,\"duplicate_blocks\":0,\"source\":null}," ++
        "\"key_max_bytes\":1,\"key_max_bytes_source\":\"first.cif\",\"blocks\":2,\"rows\":3,\"max_rows\":2,\"max_rows_source\":\"second.cif\"," ++
        "\"bytes\":70,\"max_bytes\":50,\"max_bytes_source\":\"second.cif\",\"items\":[" ++
        "{\"name\":\"formula_weight\",\"column\":\"formula_weight\",\"type\":\"float\",\"blocks\":2,\"rows\":3,\"stored\":1,\"failed\":1," ++
        "\"failures\":[{\"reason\":\"invalid_float\",\"count\":1,\"blocks\":1,\"example\":\"heavy\",\"source\":\"first.cif\",\"line\":3,\"column\":24}]}," ++
        "{\"name\":\"id\",\"column\":\"id\",\"type\":\"text\",\"blocks\":2,\"rows\":3,\"stored\":3,\"failed\":0,\"failures\":[]}]}," ++
        "{\"name\":\"entity_poly_seq\",\"key\":[\"entity_id\",\"num\",\"mon_id\"]," ++
        "\"key_violations\":{\"absent_rows\":0,\"absent_blocks\":0,\"null_rows\":3,\"null_blocks\":2,\"duplicate_rows\":0,\"duplicate_blocks\":0,\"source\":\"first.cif\"}," ++
        "\"key_max_bytes\":12,\"key_max_bytes_source\":\"first.cif\",\"blocks\":2,\"rows\":5,\"max_rows\":3,\"max_rows_source\":\"first.cif\"," ++
        "\"bytes\":153,\"max_bytes\":89,\"max_bytes_source\":\"first.cif\",\"items\":[" ++
        "{\"name\":\"mon_id\",\"column\":\"mon_id\",\"type\":\"text\",\"blocks\":2,\"rows\":5,\"stored\":5,\"failed\":0,\"failures\":[]}," ++
        "{\"name\":\"entity_id\",\"column\":\"entity_id\",\"type\":\"text\",\"blocks\":2,\"rows\":5,\"stored\":5,\"failed\":0,\"failures\":[]}," ++
        "{\"name\":\"num\",\"column\":\"num\",\"type\":\"integer\",\"blocks\":2,\"rows\":5,\"stored\":2,\"failed\":2," ++
        "\"failures\":[{\"reason\":\"invalid_integer\",\"count\":2,\"blocks\":2,\"example\":\"two\",\"source\":\"first.cif\",\"line\":10,\"column\":3}]}]}]," ++
        "\"unknown_items\":[{\"name\":\"_local.note\",\"occurrences\":3,\"blocks\":2,\"source\":\"first.cif\"}]}";
    try std.testing.expectEqualStrings(expected, json);
}

test "survey counts rows that break the category key" {
    var survey = try Survey.init(std.testing.allocator);
    defer survey.deinit();
    try surveyText(&survey, "clean.cif",
        \\data_clean
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\1 2 ALA
        \\
    );
    try surveyText(&survey, "keys.cif",
        \\data_keys
        \\_entity.id 1
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\1 01 ALA
        \\1 2 ALA
        \\1 2 ala
        \\1 ? ALA
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 2 ALA
        \\loop_
        \\_struct_asym.entity_id
        \\_struct_asym.details
        \\1 x
        \\1 y
        \\
    );
    // The same keys in another block are not duplicates.
    try surveyText(&survey, "again.cif",
        \\data_again
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\1 2 ALA
        \\
    );

    const json = try survey.jsonAlloc(std.testing.allocator, .{ .total = 3, .completed = 3, .succeeded = 3 });
    defer std.testing.allocator.free(json);
    // `01` and `1` are one integer, so that row repeats an earlier one
    // exactly and is dropped as a load drops it; `ALA` and `ala` are two
    // texts; and the key spans both loops of the block.
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"name\":\"entity_poly_seq\",\"key\":[\"entity_id\",\"num\",\"mon_id\"]," ++
        "\"key_violations\":{\"absent_rows\":0,\"absent_blocks\":0,\"null_rows\":1,\"null_blocks\":1," ++
        "\"duplicate_rows\":1,\"duplicate_blocks\":1,\"source\":\"keys.cif\"}," ++
        "\"key_max_bytes\":12,\"key_max_bytes_source\":\"clean.cif\",\"blocks\":3,\"rows\":9,") != null);
    // A table without its key item cannot satisfy the key at all.
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"name\":\"struct_asym\",\"key\":[\"id\"]," ++
        "\"key_violations\":{\"absent_rows\":2,\"absent_blocks\":1,\"null_rows\":0,\"null_blocks\":0," ++
        "\"duplicate_rows\":0,\"duplicate_blocks\":0,\"source\":\"keys.cif\"}," ++
        "\"key_max_bytes\":0,\"key_max_bytes_source\":null,\"blocks\":1,\"rows\":2,") != null);
    try std.testing.expect(std.mem.indexOf(u8, json, "{\"name\":\"entity\",\"key\":[\"id\"]," ++
        "\"key_violations\":{\"absent_rows\":0,\"absent_blocks\":0,\"null_rows\":0,\"null_blocks\":0," ++
        "\"duplicate_rows\":0,\"duplicate_blocks\":0,\"source\":null},") != null);
}

test "the widest category key fits the key buffer" {
    for (catalog.categories) |category| {
        try std.testing.expect(category.keys.len != 0);
        try std.testing.expect(category.keys.len <= max_key_items);
    }
}

test "an empty survey lists nothing" {
    var survey = try Survey.init(std.testing.allocator);
    defer survey.deinit();
    const json = try survey.jsonAlloc(std.testing.allocator, .{});
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.endsWith(
        u8,
        json,
        "\"blocks\":0,\"block_bytes\":{\"total\":0,\"max\":0,\"max_source\":null,\"over_1_mib\":0,\"over_16_mib\":0,\"over_64_mib\":0,\"over_256_mib\":0},\"categories\":[],\"unknown_items\":[]}",
    ));
}
