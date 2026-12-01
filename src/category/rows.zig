//! Rows of the selected mmCIF categories of one data block.
//!
//! `Collector` receives parser events and writes every row straight into
//! PostgreSQL binary COPY tuples: a big-endian `i16` field count, the entry
//! identifier as a text field, then one field per item in the layout
//! described in `value.zig`. CIF `.` and `?` both become NULL. A present
//! value that does not fit its column type also becomes NULL and is counted
//! in an `Issue`.
//!
//! A category normally yields one `Table`. It yields more than one when a
//! block reports it in several loops, or as both scalar items and a loop;
//! each table then lists the items its own rows carry.
//!
//! Within a table of a category that has a key, a row that repeats an
//! earlier row exactly, as stored, is dropped and counted in a `Duplicate`.
//! Such a row adds nothing, and some wwPDB files carry them: the validation
//! report of 3zw1 lists one `pdbx_vrpt_asym` row four times. Rows that
//! share a key but differ elsewhere are kept, and the load refuses them.

const std = @import("std");
const catalog = @import("../catalog.zig");
const cif = @import("../cif/parser.zig");
const value = @import("value.zig");
const Selection = @import("selection.zig").Selection;

/// Bytes of a rejected value kept as an example.
pub const max_example_bytes = 64;

pub const Table = struct {
    /// Index of the category in `catalog.categories`.
    category: u16,
    /// Index in the category's `items` of each field after the entry
    /// identifier, in field order. No item appears twice.
    items: []u16,
    row_count: u64,
    /// `row_count` binary COPY tuples of `1 + items.len` fields each.
    bytes: []u8,

    pub fn reader(self: *const Table) Reader {
        return .{ .bytes = self.bytes };
    }
};

/// Sequential decoder for a table's tuples.
pub const Reader = struct {
    bytes: []const u8,
    offset: usize = 0,

    /// Starts the next row and returns its field count, or null after the
    /// last row.
    pub fn nextRow(self: *Reader) ?usize {
        if (self.offset == self.bytes.len) return null;
        const count = std.mem.readInt(i16, self.bytes[self.offset..][0..2], .big);
        self.offset += 2;
        return @intCast(count);
    }

    /// The next field of the current row; null is SQL NULL.
    pub fn nextField(self: *Reader) ?[]const u8 {
        const length = std.mem.readInt(i32, self.bytes[self.offset..][0..4], .big);
        self.offset += 4;
        if (length == value.null_length) return null;
        const size: usize = @intCast(length);
        defer self.offset += size;
        return self.bytes[self.offset..][0..size];
    }
};

/// Present values of one item that could not be stored in its column.
pub const Issue = struct {
    category: u16,
    item: u16,
    failure: value.Failure,
    count: u64,
    /// Position of the first such value.
    line: u64,
    column: u64,
    /// The first such value, cut to `max_example_bytes` source bytes, with
    /// every byte outside printable ASCII and every backslash written as
    /// `\xNN`.
    example: []u8,
};

/// Rows of one category dropped because they repeated an earlier row of
/// their table exactly.
pub const Duplicate = struct {
    category: u16,
    count: u64,
};

pub const BlockRows = struct {
    allocator: std.mem.Allocator,
    /// Ordered by category, then by first appearance in the block. Their
    /// `items` and `bytes` live in `storage`.
    tables: []Table,
    /// One allocation for every table's items and tuples. A block with tens
    /// of small tables would otherwise hold tens of allocations, each
    /// rounded up to its allocator size class; over the CCD's 49,613 blocks
    /// that rounding was about 40% of the retained memory.
    storage: []align(@alignOf(u16)) u8,
    /// The storage of the rows merged in from each supplementary source.
    supplement_storage: []const []align(@alignOf(u16)) u8 = &.{},
    issues: []Issue,
    /// Exact duplicate rows dropped, one entry per category, in category
    /// order within each source.
    duplicates: []Duplicate = &.{},
    /// Data names the catalog does not define, once per scalar item or loop
    /// header that used them. Names of a category that is in the catalog but
    /// not selected are not examined.
    unknown_items: [][]u8,

    pub fn empty(allocator: std.mem.Allocator) BlockRows {
        return .{ .allocator = allocator, .tables = &.{}, .storage = &.{}, .issues = &.{}, .unknown_items = &.{} };
    }

    pub fn deinit(self: *BlockRows) void {
        self.allocator.free(self.storage);
        for (self.supplement_storage) |storage| self.allocator.free(storage);
        self.allocator.free(self.supplement_storage);
        self.allocator.free(self.tables);
        for (self.issues) |issue| self.allocator.free(issue.example);
        self.allocator.free(self.issues);
        self.allocator.free(self.duplicates);
        for (self.unknown_items) |name| self.allocator.free(name);
        self.allocator.free(self.unknown_items);
        self.* = undefined;
    }

    /// Take over the tables, issues, and unknown names of `supplement`,
    /// rows of the same block from another source. A category present in
    /// both is refused with `error.CategoryOverlap`, and nothing changes.
    /// On success `supplement` is consumed and must not be used again. A
    /// block may take several supplements, one at a time.
    pub fn merge(self: *BlockRows, supplement: *BlockRows) !void {
        std.debug.assert(supplement.supplement_storage.len == 0);
        for (supplement.tables) |added| {
            for (self.tables) |existing| {
                if (existing.category == added.category) return error.CategoryOverlap;
            }
        }
        const allocator = self.allocator;
        const tables = try allocator.alloc(Table, self.tables.len + supplement.tables.len);
        errdefer allocator.free(tables);
        const issues = try std.mem.concat(allocator, Issue, &.{ self.issues, supplement.issues });
        errdefer allocator.free(issues);
        const duplicates = try std.mem.concat(allocator, Duplicate, &.{ self.duplicates, supplement.duplicates });
        errdefer allocator.free(duplicates);
        const unknown_items = try std.mem.concat(allocator, []u8, &.{ self.unknown_items, supplement.unknown_items });
        errdefer allocator.free(unknown_items);
        const supplements = try std.mem.concat(
            allocator,
            []align(@alignOf(u16)) u8,
            &.{ self.supplement_storage, &.{supplement.storage} },
        );
        @memcpy(tables[0..self.tables.len], self.tables);
        @memcpy(tables[self.tables.len..], supplement.tables);
        std.mem.sort(Table, tables, {}, struct {
            fn lessThan(_: void, left: Table, right: Table) bool {
                return left.category < right.category;
            }
        }.lessThan);

        allocator.free(self.tables);
        allocator.free(self.issues);
        allocator.free(self.duplicates);
        allocator.free(self.unknown_items);
        self.tables = tables;
        self.issues = issues;
        self.duplicates = duplicates;
        self.unknown_items = unknown_items;
        allocator.free(self.supplement_storage);
        self.supplement_storage = supplements;
        supplement.allocator.free(supplement.tables);
        supplement.allocator.free(supplement.issues);
        supplement.allocator.free(supplement.duplicates);
        supplement.allocator.free(supplement.unknown_items);
        supplement.* = undefined;
    }

    /// Bytes of every table's tuples.
    pub fn byteCount(self: *const BlockRows) usize {
        var total: usize = 0;
        for (self.tables) |table| total += table.bytes.len;
        return total;
    }
};

const Builder = struct {
    category: u16,
    /// Position among the block's tables before they are ordered.
    sequence: usize,
    items: std.ArrayListUnmanaged(u16) = .empty,
    row_count: u64 = 0,
    /// Complete tuples for a loop; the item fields alone for scalar items.
    bytes: std.ArrayListUnmanaged(u8) = .empty,

    fn deinit(self: *Builder, allocator: std.mem.Allocator) void {
        self.items.deinit(allocator);
        self.bytes.deinit(allocator);
    }

    fn hasItem(self: *const Builder, item: u16) bool {
        return std.mem.indexOfScalar(u16, self.items.items, item) != null;
    }
};

const Target = struct {
    category: u16,
    item: u16,
};

const Route = struct {
    /// Index in `Collector.loops`.
    builder: usize,
    target: Target,
    /// Whether this is the first routed column of its table, where a new
    /// tuple starts.
    starts_row: bool,
};

pub const Collector = struct {
    allocator: std.mem.Allocator,
    selection: *const Selection,
    /// The entry identifier as an encoded text field.
    entry_field: []u8,
    loops: std.ArrayListUnmanaged(Builder) = .empty,
    scalars: std.ArrayListUnmanaged(Builder) = .empty,
    /// One entry per header of the current loop.
    routes: std.ArrayListUnmanaged(?Route) = .empty,
    issues: std.ArrayListUnmanaged(Issue) = .empty,
    unknown_items: std.ArrayListUnmanaged([]u8) = .empty,
    next_sequence: usize = 0,

    /// `selection` is borrowed and must outlive the collector. `key`, the
    /// block key every row starts with, is copied.
    pub fn init(
        allocator: std.mem.Allocator,
        selection: *const Selection,
        key: []const u8,
    ) !Collector {
        var field: std.ArrayListUnmanaged(u8) = .empty;
        errdefer field.deinit(allocator);
        try value.appendText(allocator, &field, key);
        return .{
            .allocator = allocator,
            .selection = selection,
            .entry_field = try field.toOwnedSlice(allocator),
        };
    }

    pub fn deinit(self: *Collector) void {
        for (self.loops.items) |*builder| builder.deinit(self.allocator);
        self.loops.deinit(self.allocator);
        for (self.scalars.items) |*builder| builder.deinit(self.allocator);
        self.scalars.deinit(self.allocator);
        self.routes.deinit(self.allocator);
        for (self.issues.items) |issue| self.allocator.free(issue.example);
        self.issues.deinit(self.allocator);
        for (self.unknown_items.items) |name| self.allocator.free(name);
        self.unknown_items.deinit(self.allocator);
        self.allocator.free(self.entry_field);
        self.* = undefined;
    }

    /// Routes the columns of a new loop and marks the ones it needs in
    /// `selected`, which has one entry per header. A data name repeated
    /// within the loop keeps its first column.
    pub fn configureLoop(self: *Collector, headers: []const cif.Header, selected: []bool) !void {
        std.debug.assert(headers.len == selected.len);
        self.routes.clearRetainingCapacity();
        try self.routes.ensureTotalCapacity(self.allocator, headers.len);
        const first_builder = self.loops.items.len;

        for (headers, selected) |header, *is_selected| {
            const target = try self.resolve(header.name) orelse {
                self.routes.appendAssumeCapacity(null);
                continue;
            };
            const builder_index = for (self.loops.items[first_builder..], first_builder..) |builder, index| {
                if (builder.category == target.category) break index;
            } else blk: {
                try self.loops.append(self.allocator, .{
                    .category = target.category,
                    .sequence = self.takeSequence(),
                });
                break :blk self.loops.items.len - 1;
            };
            const builder = &self.loops.items[builder_index];
            if (builder.hasItem(target.item)) {
                self.routes.appendAssumeCapacity(null);
                continue;
            }
            try builder.items.append(self.allocator, target.item);
            self.routes.appendAssumeCapacity(.{
                .builder = builder_index,
                .target = target,
                .starts_row = builder.items.items.len == 1,
            });
            is_selected.* = true;
        }
    }

    pub fn acceptLoopValue(self: *Collector, loop_value: cif.LoopValue) !void {
        const route = self.routes.items[loop_value.column_index] orelse return;
        const builder = &self.loops.items[route.builder];
        if (route.starts_row) {
            try appendRowStart(self.allocator, &builder.bytes, builder.items.items.len, self.entry_field);
            builder.row_count += 1;
        }
        try self.appendValue(&builder.bytes, route.target, loop_value.value);
    }

    /// A data name repeated within the block keeps its first value.
    pub fn acceptScalar(self: *Collector, item: cif.ScalarItem) !void {
        const target = try self.resolve(item.name) orelse return;
        const builder = for (self.scalars.items) |*builder| {
            if (builder.category == target.category) break builder;
        } else blk: {
            try self.scalars.append(self.allocator, .{
                .category = target.category,
                .sequence = self.takeSequence(),
                .row_count = 1,
            });
            break :blk &self.scalars.items[self.scalars.items.len - 1];
        };
        if (builder.hasItem(target.item)) return;
        try builder.items.append(self.allocator, target.item);
        try self.appendValue(&builder.bytes, target, item.value);
    }

    /// Hands over everything collected. The collector is empty afterwards
    /// and must still be deinitialized.
    pub fn finish(self: *Collector) !BlockRows {
        // Scalar items arrive one at a time, so their tuple can only be
        // completed once the item count is known.
        for (self.scalars.items) |*builder| {
            var tuple: std.ArrayListUnmanaged(u8) = .empty;
            errdefer tuple.deinit(self.allocator);
            try tuple.ensureTotalCapacity(
                self.allocator,
                2 + self.entry_field.len + builder.bytes.items.len,
            );
            try appendRowStart(self.allocator, &tuple, builder.items.items.len, self.entry_field);
            tuple.appendSliceAssumeCapacity(builder.bytes.items);
            builder.bytes.deinit(self.allocator);
            builder.bytes = tuple;
        }
        try self.loops.appendSlice(self.allocator, self.scalars.items);
        self.scalars.clearRetainingCapacity();
        std.mem.sort(Builder, self.loops.items, {}, struct {
            fn lessThan(_: void, left: Builder, right: Builder) bool {
                if (left.category != right.category) return left.category < right.category;
                return left.sequence < right.sequence;
            }
        }.lessThan);

        var duplicates: std.ArrayListUnmanaged(Duplicate) = .empty;
        defer duplicates.deinit(self.allocator);
        for (self.loops.items) |*builder| {
            const dropped = try dropDuplicateRows(self.allocator, builder);
            if (dropped == 0) continue;
            if (duplicates.items.len != 0 and duplicates.items[duplicates.items.len - 1].category == builder.category) {
                duplicates.items[duplicates.items.len - 1].count += dropped;
            } else {
                try duplicates.append(self.allocator, .{ .category = builder.category, .count = dropped });
            }
        }

        const tables = try self.allocator.alloc(Table, self.loops.items.len);
        errdefer self.allocator.free(tables);
        var item_count: usize = 0;
        var byte_count: usize = 0;
        for (self.loops.items) |builder| {
            item_count += builder.items.items.len;
            byte_count += builder.bytes.items.len;
        }
        const storage = try self.allocator.alignedAlloc(
            u8,
            .of(u16),
            item_count * @sizeOf(u16) + byte_count,
        );
        errdefer self.allocator.free(storage);
        const all_items: []u16 = @ptrCast(storage[0 .. item_count * @sizeOf(u16)]);
        const all_bytes = storage[item_count * @sizeOf(u16) ..];
        var item_offset: usize = 0;
        var byte_offset: usize = 0;
        for (self.loops.items, tables) |*builder, *table| {
            const items = all_items[item_offset..][0..builder.items.items.len];
            @memcpy(items, builder.items.items);
            item_offset += items.len;
            const bytes = all_bytes[byte_offset..][0..builder.bytes.items.len];
            @memcpy(bytes, builder.bytes.items);
            byte_offset += bytes.len;
            table.* = .{
                .category = builder.category,
                .items = items,
                .row_count = builder.row_count,
                .bytes = bytes,
            };
        }
        for (self.loops.items) |*builder| builder.deinit(self.allocator);
        self.loops.clearRetainingCapacity();

        const duplicate_slice = try duplicates.toOwnedSlice(self.allocator);
        errdefer self.allocator.free(duplicate_slice);
        const issues = try self.issues.toOwnedSlice(self.allocator);
        errdefer {
            for (issues) |issue| self.allocator.free(issue.example);
            self.allocator.free(issues);
        }
        return .{
            .allocator = self.allocator,
            .tables = tables,
            .storage = storage,
            .issues = issues,
            .duplicates = duplicate_slice,
            .unknown_items = try self.unknown_items.toOwnedSlice(self.allocator),
        };
    }

    fn takeSequence(self: *Collector) usize {
        defer self.next_sequence += 1;
        return self.next_sequence;
    }

    /// The selected catalog item a data name refers to. Names the catalog
    /// does not define are recorded; names of unselected categories are not.
    fn resolve(self: *Collector, name: []const u8) !?Target {
        const parts = catalog.splitItemName(name) orelse return self.unknown(name);
        const category = catalog.findCategoryIndex(parts.category) orelse return self.unknown(name);
        if (!self.selection.contains(category)) return null;
        const item = catalog.categories[category].findItem(parts.item) orelse return self.unknown(name);
        return .{ .category = @intCast(category), .item = @intCast(item) };
    }

    fn unknown(self: *Collector, name: []const u8) !?Target {
        const copy = try self.allocator.dupe(u8, name);
        errdefer self.allocator.free(copy);
        try self.unknown_items.append(self.allocator, copy);
        return null;
    }

    fn appendValue(
        self: *Collector,
        out: *std.ArrayListUnmanaged(u8),
        target: Target,
        cif_value: cif.Value,
    ) !void {
        switch (cif_value.state) {
            .not_applicable, .unknown => try value.appendNull(self.allocator, out),
            .present => {
                const column_type = catalog.categories[target.category].items[target.item].column_type;
                const failure = try value.appendPresent(self.allocator, out, column_type, cif_value.text) orelse return;
                try self.recordIssue(target, failure, cif_value);
            },
        }
    }

    fn recordIssue(self: *Collector, target: Target, failure: value.Failure, cif_value: cif.Value) !void {
        for (self.issues.items) |*issue| {
            if (issue.category == target.category and issue.item == target.item and issue.failure == failure) {
                issue.count += 1;
                return;
            }
        }
        const example = try exampleAlloc(self.allocator, cif_value.text);
        errdefer self.allocator.free(example);
        try self.issues.append(self.allocator, .{
            .category = target.category,
            .item = target.item,
            .failure = failure,
            .count = 1,
            .line = cif_value.location.line,
            .column = cif_value.location.column,
            .example = example,
        });
    }
};

/// Removes the rows of `builder` that repeat an earlier row byte for byte,
/// keeping the first, and returns how many it removed. Only a table that
/// carries every key item of its category takes part, and only rows whose
/// key items are all present: a row without its key fails the load anyway,
/// and two such rows may differ in values that were rejected. Rows are
/// compacted in place, so a kept row never moves past where it was read.
fn dropDuplicateRows(allocator: std.mem.Allocator, builder: *Builder) !u64 {
    if (builder.row_count < 2) return 0;
    const category = &catalog.categories[builder.category];
    if (category.keys.len == 0) return 0;
    // Whether each field after the entry identifier is a key item.
    var is_key_buffer: [256]bool = undefined;
    if (builder.items.items.len > is_key_buffer.len) return 0;
    const is_key = is_key_buffer[0..builder.items.items.len];
    @memset(is_key, false);
    for (category.keys) |column| {
        const item = category.findColumn(column) orelse return 0;
        const field = std.mem.indexOfScalar(u16, builder.items.items, @intCast(item)) orelse return 0;
        is_key[field] = true;
    }
    const bytes = builder.bytes.items;
    const Span = struct { start: usize, len: usize };
    const Context = struct {
        bytes: []const u8,
        pub fn hash(self: @This(), span: Span) u64 {
            return std.hash.Wyhash.hash(0, self.bytes[span.start..][0..span.len]);
        }
        pub fn eql(self: @This(), a: Span, b: Span) bool {
            return std.mem.eql(u8, self.bytes[a.start..][0..a.len], self.bytes[b.start..][0..b.len]);
        }
    };
    const Adapter = struct {
        bytes: []const u8,
        pub fn hash(_: @This(), row: []const u8) u64 {
            return std.hash.Wyhash.hash(0, row);
        }
        pub fn eql(self: @This(), row: []const u8, span: Span) bool {
            return std.mem.eql(u8, row, self.bytes[span.start..][0..span.len]);
        }
    };
    var seen: std.HashMapUnmanaged(Span, void, Context, std.hash_map.default_max_load_percentage) = .empty;
    defer seen.deinit(allocator);
    try seen.ensureTotalCapacityContext(allocator, @intCast(builder.row_count), .{ .bytes = bytes });

    var read: usize = 0;
    var write: usize = 0;
    var dropped: u64 = 0;
    while (read < bytes.len) {
        const start = read;
        const count: usize = @intCast(std.mem.readInt(i16, bytes[read..][0..2], .big));
        read += 2;
        var keyed = true;
        for (0..count) |field| {
            const length = std.mem.readInt(i32, bytes[read..][0..4], .big);
            read += 4;
            if (length != value.null_length) {
                read += @intCast(length);
            } else if (field != 0 and is_key[field - 1]) {
                keyed = false;
            }
        }
        const row = bytes[start..read];
        if (keyed) {
            const entry = seen.getOrPutAssumeCapacityAdapted(row, Adapter{ .bytes = bytes });
            if (entry.found_existing) {
                dropped += 1;
                continue;
            }
            entry.key_ptr.* = .{ .start = write, .len = row.len };
        }
        if (write != start) std.mem.copyForwards(u8, bytes[write..][0..row.len], row);
        write += row.len;
    }
    builder.bytes.shrinkRetainingCapacity(write);
    builder.row_count -= dropped;
    return dropped;
}

fn appendRowStart(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    item_count: usize,
    entry_field: []const u8,
) !void {
    // A table cannot name an item twice, so the count is bounded by the
    // largest category of the catalog.
    const field_count: i16 = @intCast(item_count + 1);
    try out.ensureUnusedCapacity(allocator, 2 + entry_field.len);
    var bytes: [2]u8 = undefined;
    std.mem.writeInt(i16, &bytes, field_count, .big);
    out.appendSliceAssumeCapacity(&bytes);
    out.appendSliceAssumeCapacity(entry_field);
}

fn exampleAlloc(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    const source = text[0..@min(text.len, max_example_bytes)];
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (source) |byte| {
        if (std.ascii.isPrint(byte) and byte != '\\') {
            try out.append(allocator, byte);
        } else {
            var escaped: [4]u8 = undefined;
            _ = std.fmt.bufPrint(&escaped, "\\x{x:0>2}", .{byte}) catch unreachable;
            try out.appendSlice(allocator, &escaped);
        }
    }
    return out.toOwnedSlice(allocator);
}

test "examples are printable ASCII and bounded" {
    const short = try exampleAlloc(std.testing.allocator, "a\\b\xe9\n");
    defer std.testing.allocator.free(short);
    try std.testing.expectEqualStrings("a\\x5cb\\xe9\\x0a", short);

    const long = try exampleAlloc(std.testing.allocator, &@as([max_example_bytes + 10]u8, @splat('x')));
    defer std.testing.allocator.free(long);
    try std.testing.expectEqual(@as(usize, max_example_bytes), long.len);
}

const ingest = @import("../ingest.zig");

fn collect(selection: *const Selection, text: []const u8) !ingest.Results {
    var reader = std.Io.Reader.fixed(text);
    return switch (try ingest.ingestReaderWithOptions(
        std.testing.allocator,
        &reader,
        "test.cif",
        .{ .categories = selection },
    )) {
        .results => |results| results,
        else => error.TestUnexpectedResult,
    };
}

fn select(names: []const []const u8) !Selection {
    var selection = Selection.none;
    for (names) |name| try selection.add(name);
    return selection;
}

fn expectTable(table: *const Table, category: []const u8, items: []const []const u8, row_count: u64) !void {
    const definition = catalog.categories[table.category];
    try std.testing.expectEqualStrings(category, definition.name);
    try std.testing.expectEqual(items.len, table.items.len);
    for (items, table.items) |expected, item| {
        try std.testing.expectEqualStrings(expected, definition.items[item].name);
    }
    try std.testing.expectEqual(row_count, table.row_count);
}

fn expectRow(reader: *Reader, fields: []const ?[]const u8) !void {
    try std.testing.expectEqual(@as(?usize, fields.len), reader.nextRow());
    for (fields) |expected| {
        const actual = reader.nextField();
        if (expected) |bytes| {
            try std.testing.expectEqualSlices(u8, bytes, actual orelse return error.TestUnexpectedResult);
        } else {
            try std.testing.expectEqual(@as(?[]const u8, null), actual);
        }
    }
}

fn bigEndian(comptime T: type, number: T) [@sizeOf(T)]u8 {
    var bytes: [@sizeOf(T)]u8 = undefined;
    std.mem.writeInt(T, &bytes, number, .big);
    return bytes;
}

test "scalar items and loops become typed tuples with NULL for . and ?" {
    const selection = try select(&.{ "entity", "entity_poly_seq", "pdbx_database_status" });
    var results = try collect(&selection,
        \\data_DEMO
        \\_entity.id 1
        \\_entity.type polymer
        \\_entity.formula_weight 1234.5
        \\_entity.pdbx_number_of_molecules ?
        \\_entity.details .
        \\_pdbx_database_status.recvd_initial_deposition_date 2000-01-03
        \\_struct.title 'not selected'
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\_atom_site.id
        \\1 1 ALA 9
        \\1 2 '?' 9
        \\
    );
    defer results.deinit();
    const block = &results.blocks[0].categories;
    try std.testing.expectEqual(@as(usize, 3), block.tables.len);
    try std.testing.expectEqual(@as(usize, 0), block.issues.len);
    try std.testing.expectEqual(@as(usize, 0), block.unknown_items.len);

    try expectTable(&block.tables[0], "entity", &.{
        "id", "type", "formula_weight", "pdbx_number_of_molecules", "details",
    }, 1);
    var entity = block.tables[0].reader();
    try expectRow(&entity, &.{
        "demo", "1", "polymer", &bigEndian(u64, @bitCast(@as(f64, 1234.5))), null, null,
    });
    try std.testing.expectEqual(@as(?usize, null), entity.nextRow());

    // The loop also has an `atom_site` column, which is never collected.
    try expectTable(&block.tables[1], "entity_poly_seq", &.{ "entity_id", "num", "mon_id" }, 2);
    var sequence = block.tables[1].reader();
    try expectRow(&sequence, &.{ "demo", "1", &bigEndian(i64, 1), "ALA" });
    // A quoted question mark is a present value, not an unknown one.
    try expectRow(&sequence, &.{ "demo", "1", &bigEndian(i64, 2), "?" });
    try std.testing.expectEqual(@as(?usize, null), sequence.nextRow());

    try expectTable(&block.tables[2], "pdbx_database_status", &.{"recvd_initial_deposition_date"}, 1);
    var status = block.tables[2].reader();
    try expectRow(&status, &.{ "demo", &bigEndian(i32, 2) });

    try std.testing.expectEqual(
        block.tables[0].bytes.len + block.tables[1].bytes.len + block.tables[2].bytes.len,
        block.byteCount(),
    );
}

test "a value that does not fit its column is NULL and counted once per item" {
    const selection = try select(&.{ "entity", "entity_poly_seq" });
    var results = try collect(&selection,
        \\data_bad
        \\_entity.id 1
        \\_entity.pdbx_number_of_molecules many
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\1 1
        \\1 1a
        \\1 "\x"
        \\
    );
    defer results.deinit();
    const block = &results.blocks[0].categories;

    var entity = block.tables[0].reader();
    try expectRow(&entity, &.{ "bad", "1", null });
    var sequence = block.tables[1].reader();
    try expectRow(&sequence, &.{ "bad", "1", &bigEndian(i64, 1) });
    try expectRow(&sequence, &.{ "bad", "1", null });
    try expectRow(&sequence, &.{ "bad", "1", null });

    try std.testing.expectEqual(@as(usize, 2), block.issues.len);
    const scalar = block.issues[0];
    try std.testing.expectEqualStrings("entity", catalog.categories[scalar.category].name);
    try std.testing.expectEqualStrings(
        "pdbx_number_of_molecules",
        catalog.categories[scalar.category].items[scalar.item].name,
    );
    try std.testing.expectEqual(value.Failure.invalid_integer, scalar.failure);
    try std.testing.expectEqual(@as(u64, 1), scalar.count);
    try std.testing.expectEqual(@as(u64, 3), scalar.line);
    try std.testing.expectEqual(@as(u64, 34), scalar.column);
    try std.testing.expectEqualStrings("many", scalar.example);

    // Two rejected rows of one item share an issue that keeps the first.
    const looped = block.issues[1];
    try std.testing.expectEqualStrings("entity_poly_seq", catalog.categories[looped.category].name);
    try std.testing.expectEqual(@as(u64, 2), looped.count);
    try std.testing.expectEqual(@as(u64, 8), looped.line);
    try std.testing.expectEqual(@as(u64, 3), looped.column);
    try std.testing.expectEqualStrings("1a", looped.example);
}

test "a row that repeats an earlier row of its loop exactly is dropped and counted" {
    const selection = try select(&.{ "entity_poly_seq", "struct_asym" });
    var results = try collect(&selection,
        \\data_dup
        \\loop_
        \\_entity_poly_seq.entity_id
        \\_entity_poly_seq.num
        \\_entity_poly_seq.mon_id
        \\1 1 ALA
        \\1 2 GLY
        \\1 01 ALA
        \\1 2 gly
        \\1 ? SER
        \\1 ? SER
        \\1 1 ALA
        \\loop_
        \\_struct_asym.id
        \\_struct_asym.entity_id
        \\A 1
        \\B 1
        \\
    );
    defer results.deinit();
    const block = &results.blocks[0].categories;

    // Integers compare as stored, so `01` repeats `1`; text compares by
    // bytes, so `gly` stays. Rows without their key are all kept.
    try expectTable(&block.tables[0], "entity_poly_seq", &.{ "entity_id", "num", "mon_id" }, 5);
    var sequence = block.tables[0].reader();
    try expectRow(&sequence, &.{ "dup", "1", &bigEndian(i64, 1), "ALA" });
    try expectRow(&sequence, &.{ "dup", "1", &bigEndian(i64, 2), "GLY" });
    try expectRow(&sequence, &.{ "dup", "1", &bigEndian(i64, 2), "gly" });
    try expectRow(&sequence, &.{ "dup", "1", null, "SER" });
    try expectRow(&sequence, &.{ "dup", "1", null, "SER" });
    try std.testing.expectEqual(@as(?usize, null), sequence.nextRow());
    try expectTable(&block.tables[1], "struct_asym", &.{ "id", "entity_id" }, 2);

    try std.testing.expectEqual(@as(usize, 1), block.duplicates.len);
    try std.testing.expectEqualStrings("entity_poly_seq", catalog.categories[block.duplicates[0].category].name);
    try std.testing.expectEqual(@as(u64, 2), block.duplicates[0].count);
}

test "names the catalog does not define are reported and unselected ones ignored" {
    const selection = try select(&.{"entity"});
    var results = try collect(&selection,
        \\data_names
        \\_entity.id 1
        \\_entity.no_such_item x
        \\_local_category.id 1
        \\_struct.no_such_item x
        \\_nodot 1
        \\loop_
        \\_entity.ID
        \\_entity.Other_Unknown
        \\2 y
        \\
    );
    defer results.deinit();
    const block = &results.blocks[0].categories;

    try std.testing.expectEqual(@as(usize, 4), block.unknown_items.len);
    try std.testing.expectEqualStrings("_entity.no_such_item", block.unknown_items[0]);
    try std.testing.expectEqualStrings("_local_category.id", block.unknown_items[1]);
    try std.testing.expectEqualStrings("_nodot", block.unknown_items[2]);
    try std.testing.expectEqualStrings("_entity.Other_Unknown", block.unknown_items[3]);

    // Scalar items and a loop of one category stay separate tables, in the
    // order the block reported them.
    try std.testing.expectEqual(@as(usize, 2), block.tables.len);
    var scalar = block.tables[0].reader();
    try expectRow(&scalar, &.{ "names", "1" });
    var looped = block.tables[1].reader();
    try expectRow(&looped, &.{ "names", "2" });
}

test "a loop may mix categories and a repeated name keeps its first column" {
    const selection = try select(&.{ "entity", "struct_asym" });
    var results = try collect(&selection,
        \\data_mixed
        \\_struct_asym.id Z
        \\_struct_asym.id Y
        \\loop_
        \\_struct_asym.id
        \\_entity.id
        \\_struct_asym.entity_id
        \\_entity.id
        \\_entity.type
        \\A 1 1 9 polymer
        \\B 2 2 9 water
        \\
    );
    defer results.deinit();
    const block = &results.blocks[0].categories;
    try std.testing.expectEqual(@as(usize, 3), block.tables.len);

    try expectTable(&block.tables[0], "entity", &.{ "id", "type" }, 2);
    var entity = block.tables[0].reader();
    try expectRow(&entity, &.{ "mixed", "1", "polymer" });
    try expectRow(&entity, &.{ "mixed", "2", "water" });

    try expectTable(&block.tables[1], "struct_asym", &.{"id"}, 1);
    var scalar = block.tables[1].reader();
    try expectRow(&scalar, &.{ "mixed", "Z" });

    try expectTable(&block.tables[2], "struct_asym", &.{ "id", "entity_id" }, 2);
    var asym = block.tables[2].reader();
    try expectRow(&asym, &.{ "mixed", "A", "1" });
    try expectRow(&asym, &.{ "mixed", "B", "2" });
}

test "nothing is collected without a selection or for an empty one" {
    const text =
        \\data_none
        \\_entity.id 1
        \\_local_category.id 1
        \\
    ;
    var reader = std.Io.Reader.fixed(text);
    var plain = switch (try ingest.ingestReader(std.testing.allocator, &reader, "test.cif")) {
        .results => |results| results,
        else => return error.TestUnexpectedResult,
    };
    defer plain.deinit();
    try std.testing.expectEqual(@as(usize, 0), plain.blocks[0].categories.tables.len);
    try std.testing.expectEqual(@as(usize, 0), plain.blocks[0].categories.unknown_items.len);
    try std.testing.expectEqual(@as(usize, 1), plain.blocks[0].summary.?.entities.len);

    var empty = try collect(&Selection.none, text);
    defer empty.deinit();
    try std.testing.expectEqual(@as(usize, 0), empty.blocks[0].categories.tables.len);
    // A name outside the dictionary is still reported.
    try std.testing.expectEqual(@as(usize, 1), empty.blocks[0].categories.unknown_items.len);
}

test "each block of an input carries its own identifier and tables" {
    const selection = try select(&.{"entity"});
    var results = try collect(&selection,
        \\data_one
        \\_entity.id 1
        \\data_two
        \\loop_
        \\_entity.id
        \\2
        \\3
        \\
    );
    defer results.deinit();
    try std.testing.expectEqual(@as(usize, 2), results.blocks.len);
    var first = results.blocks[0].categories.tables[0].reader();
    try expectRow(&first, &.{ "one", "1" });
    var second = results.blocks[1].categories.tables[0].reader();
    try expectRow(&second, &.{ "two", "2" });
    try expectRow(&second, &.{ "two", "3" });
    try std.testing.expectEqual(@as(?usize, null), second.nextRow());
}

test "collection frees everything when an allocation fails" {
    const selection = try select(&.{ "entity", "entity_poly_seq" });
    try std.testing.checkAllAllocationFailures(std.testing.allocator, struct {
        fn run(allocator: std.mem.Allocator, chosen: *const Selection) !void {
            var reader = std.Io.Reader.fixed(
                \\data_oom
                \\_entity.id 1
                \\_entity.formula_weight heavy
                \\_local_category.id 1
                \\loop_
                \\_entity_poly_seq.entity_id
                \\_entity_poly_seq.num
                \\1 1
                \\1 x
                \\
            );
            var outcome = ingest.ingestReaderWithOptions(allocator, &reader, "oom.cif", .{
                .categories = chosen,
            }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.ReadFailed => return error.TestUnexpectedResult,
            };
            switch (outcome) {
                .results => |*results| results.deinit(),
                else => return error.TestUnexpectedResult,
            }
        }
    }.run, .{&selection});
}
