//! Bounded-retention `atom_site` aggregation.
//!
//! The accumulator consumes one syntactically complete row at a time. It
//! retains only distinct model numbers and copies of distinct alternate-
//! location identifiers; memory use therefore does not grow with row count.

const std = @import("std");
const tokenizer = @import("../cif/tokenizer.zig");

pub const Value = struct {
    state: tokenizer.ValueState,
    /// Borrowed for the duration of `addRow`. Retained alternate-location IDs
    /// are copied by the accumulator.
    text: []const u8,
    location: ?tokenizer.Location = null,

    pub fn fromToken(token: tokenizer.Token) Value {
        std.debug.assert(token.kind == .value);
        return .{
            .state = token.value_state.?,
            .text = token.text,
            .location = token.location,
        };
    }

    pub fn present(text: []const u8) Value {
        return .{ .state = .present, .text = text };
    }

    pub fn notApplicable() Value {
        return .{ .state = .not_applicable, .text = "." };
    }

    pub fn unknown() Value {
        return .{ .state = .unknown, .text = "?" };
    }
};

/// A null field means that the corresponding column is absent from the loop.
pub const Row = struct {
    model_num: ?Value = null,
    altloc_id: ?Value = null,
};

pub const DiagnosticCode = enum {
    invalid_integer,
    invalid_altloc_id,
};

pub const Diagnostic = struct {
    code: DiagnosticCode,
    location: ?tokenizer.Location,

    pub fn message(self: Diagnostic) []const u8 {
        return switch (self.code) {
            .invalid_integer => "model number must be a valid integer",
            .invalid_altloc_id => "alternate-location identifier must not be empty",
        };
    }
};

pub const Error = error{
    OutOfMemory,
    InvalidInteger,
    InvalidAltlocId,
};

pub const ModelCount = union(enum) {
    unknown,
    present: usize,
};

pub const Result = struct {
    row_count: u64,
    model_count: ModelCount,
    has_altloc: bool,
    altloc_id_count: usize,
    altloc_row_count: u64,
};

pub const Accumulator = struct {
    allocator: std.mem.Allocator,
    model_numbers: std.AutoHashMapUnmanaged(i64, void) = .empty,
    altloc_ids: std.StringHashMapUnmanaged(void) = .empty,
    row_count: u64 = 0,
    altloc_row_count: u64 = 0,
    last_diagnostic: ?Diagnostic = null,

    pub fn init(allocator: std.mem.Allocator) Accumulator {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Accumulator) void {
        var iterator = self.altloc_ids.keyIterator();
        while (iterator.next()) |key| self.allocator.free(key.*);
        self.altloc_ids.deinit(self.allocator);
        self.model_numbers.deinit(self.allocator);
        self.* = undefined;
    }

    /// Adds one syntactically complete `atom_site` row.
    ///
    /// Missing columns and CIF `.`/`?` values are accepted. Present model
    /// numbers must parse as signed base-10 integers, and a present alternate-
    /// location identifier must not be empty.
    pub fn addRow(self: *Accumulator, row: Row) Error!void {
        self.last_diagnostic = null;

        const parsed_model: ?i64 = if (row.model_num) |value| switch (value.state) {
            .not_applicable, .unknown => null,
            .present => std.fmt.parseInt(i64, value.text, 10) catch {
                return self.fail(.invalid_integer, value.location, error.InvalidInteger);
            },
        } else null;

        const altloc: ?[]const u8 = if (row.altloc_id) |value| switch (value.state) {
            .not_applicable, .unknown => null,
            .present => if (value.text.len == 0) {
                return self.fail(.invalid_altloc_id, value.location, error.InvalidAltlocId);
            } else value.text,
        } else null;

        const model_is_new = if (parsed_model) |model|
            !self.model_numbers.contains(model)
        else
            false;
        const altloc_is_new = if (altloc) |id|
            !self.altloc_ids.contains(id)
        else
            false;

        // Complete all fallible work before changing semantic state. Capacity
        // growth after a failed call is harmless; counts and distinct values
        // remain exactly as they were before the row.
        var owned_altloc: ?[]u8 = if (altloc_is_new)
            try self.allocator.dupe(u8, altloc.?)
        else
            null;
        errdefer if (owned_altloc) |id| self.allocator.free(id);
        if (model_is_new) try self.model_numbers.ensureUnusedCapacity(self.allocator, 1);
        if (altloc_is_new) try self.altloc_ids.ensureUnusedCapacity(self.allocator, 1);

        if (model_is_new) self.model_numbers.putAssumeCapacityNoClobber(parsed_model.?, {});
        if (altloc_is_new) {
            self.altloc_ids.putAssumeCapacityNoClobber(owned_altloc.?, {});
            owned_altloc = null;
        }
        if (altloc != null) self.altloc_row_count += 1;
        self.row_count += 1;
    }

    pub fn result(self: *const Accumulator) Result {
        return .{
            .row_count = self.row_count,
            .model_count = if (self.model_numbers.count() == 0)
                .unknown
            else
                .{ .present = self.model_numbers.count() },
            .has_altloc = self.altloc_row_count != 0,
            .altloc_id_count = self.altloc_ids.count(),
            .altloc_row_count = self.altloc_row_count,
        };
    }

    pub fn diagnostic(self: *const Accumulator) ?Diagnostic {
        return self.last_diagnostic;
    }

    fn fail(
        self: *Accumulator,
        code: DiagnosticCode,
        location: ?tokenizer.Location,
        err: Error,
    ) Error {
        self.last_diagnostic = .{ .code = code, .location = location };
        return err;
    }
};

fn expectPresentModelCount(expected: usize, result_value: Result) !void {
    switch (result_value.model_count) {
        .unknown => return error.TestUnexpectedResult,
        .present => |actual| try std.testing.expectEqual(expected, actual),
    }
}

fn expectUnknownModelCount(result_value: Result) !void {
    try std.testing.expect(result_value.model_count == .unknown);
}

test "synthetic atom summary counts distinct models and alternate locations" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    const rows = [_]Row{
        .{ .model_num = Value.present("1"), .altloc_id = Value.notApplicable() },
        .{ .model_num = Value.present("1"), .altloc_id = Value.unknown() },
        .{ .model_num = Value.present("2"), .altloc_id = Value.present("A") },
        .{ .model_num = Value.present("2"), .altloc_id = Value.present("A") },
        .{ .model_num = Value.present("2"), .altloc_id = Value.present("B") },
        .{ .model_num = Value.present("2"), .altloc_id = Value.present("C") },
    };
    for (rows) |row| try accumulator.addRow(row);

    const actual = accumulator.result();
    try std.testing.expectEqual(6, actual.row_count);
    try expectPresentModelCount(2, actual);
    try std.testing.expect(actual.has_altloc);
    try std.testing.expectEqual(3, actual.altloc_id_count);
    try std.testing.expectEqual(4, actual.altloc_row_count);
}

test "synthetic all-null model column yields unknown model count" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    try accumulator.addRow(.{
        .model_num = Value.notApplicable(),
        .altloc_id = Value.notApplicable(),
    });
    try accumulator.addRow(.{
        .model_num = Value.unknown(),
        .altloc_id = Value.unknown(),
    });

    const actual = accumulator.result();
    try std.testing.expectEqual(2, actual.row_count);
    try expectUnknownModelCount(actual);
    try std.testing.expect(!actual.has_altloc);
    try std.testing.expectEqual(0, actual.altloc_id_count);
    try std.testing.expectEqual(0, actual.altloc_row_count);
}

test "synthetic absent model column yields unknown model count" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    try accumulator.addRow(.{ .altloc_id = Value.notApplicable() });
    try accumulator.addRow(.{ .altloc_id = Value.present("A") });

    const actual = accumulator.result();
    try std.testing.expectEqual(2, actual.row_count);
    try expectUnknownModelCount(actual);
    try std.testing.expect(actual.has_altloc);
    try std.testing.expectEqual(1, actual.altloc_id_count);
    try std.testing.expectEqual(1, actual.altloc_row_count);
}

test "real fixture expected atom fact patterns" {
    const FactPattern = struct {
        row_count: u64,
        model_count: usize,
        altloc_a_rows: u64 = 0,
        altloc_b_rows: u64 = 0,
    };
    const patterns = [_]FactPattern{
        .{ .row_count = 327, .model_count = 1 }, // 1CRN
        .{ .row_count = 660, .model_count = 1 }, // 1UBQ
        .{ .row_count = 4_779, .model_count = 1 }, // 4HHB
        .{ .row_count = 1_104, .model_count = 1, .altloc_a_rows = 17, .altloc_b_rows = 17 }, // 5PTI
        .{ .row_count = 12_310, .model_count = 10 }, // 1D3Z
    };

    for (patterns) |pattern| {
        var accumulator = Accumulator.init(std.testing.allocator);
        defer accumulator.deinit();

        var row_index: u64 = 0;
        while (row_index < pattern.row_count) : (row_index += 1) {
            const model = if (pattern.model_count == 1)
                "1"
            else
                // The 1D3Z oracle has ten equal groups of 1,231 rows.
                switch (row_index / 1_231) {
                    0 => "1",
                    1 => "2",
                    2 => "3",
                    3 => "4",
                    4 => "5",
                    5 => "6",
                    6 => "7",
                    7 => "8",
                    8 => "9",
                    else => "10",
                };
            const altloc = if (row_index < pattern.altloc_a_rows)
                Value.present("A")
            else if (row_index < pattern.altloc_a_rows + pattern.altloc_b_rows)
                Value.present("B")
            else
                Value.notApplicable();
            try accumulator.addRow(.{
                .model_num = Value.present(model),
                .altloc_id = altloc,
            });
        }

        const actual = accumulator.result();
        try std.testing.expectEqual(pattern.row_count, actual.row_count);
        try expectPresentModelCount(pattern.model_count, actual);
        try std.testing.expectEqual(pattern.altloc_a_rows + pattern.altloc_b_rows, actual.altloc_row_count);
        try std.testing.expectEqual(@as(usize, if (pattern.altloc_a_rows == 0) 0 else 2), actual.altloc_id_count);
    }
}

test "invalid values return typed errors and preserve source location" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    const model_location: tokenizer.Location = .{ .byte_offset = 85, .line = 6, .column = 3 };
    try std.testing.expectError(error.InvalidInteger, accumulator.addRow(.{
        .model_num = .{ .state = .present, .text = "not-an-integer", .location = model_location },
    }));
    const model_diagnostic = accumulator.diagnostic().?;
    try std.testing.expectEqual(DiagnosticCode.invalid_integer, model_diagnostic.code);
    try std.testing.expectEqual(model_location, model_diagnostic.location.?);
    try std.testing.expectEqualStrings("model number must be a valid integer", model_diagnostic.message());

    const altloc_location: tokenizer.Location = .{ .byte_offset = 87, .line = 6, .column = 5 };
    try std.testing.expectError(error.InvalidAltlocId, accumulator.addRow(.{
        .altloc_id = .{ .state = .present, .text = "", .location = altloc_location },
    }));
    const altloc_diagnostic = accumulator.diagnostic().?;
    try std.testing.expectEqual(DiagnosticCode.invalid_altloc_id, altloc_diagnostic.code);
    try std.testing.expectEqual(altloc_location, altloc_diagnostic.location.?);
    try std.testing.expectEqualStrings("alternate-location identifier must not be empty", altloc_diagnostic.message());
    try std.testing.expectEqual(0, accumulator.result().row_count);
}

test "retained alternate-location identifiers are copied once per distinct value" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    var borrowed = [_]u8{'A'};
    try accumulator.addRow(.{ .altloc_id = Value.present(&borrowed) });
    borrowed[0] = 'B';
    try accumulator.addRow(.{ .altloc_id = Value.present(&borrowed) });
    try accumulator.addRow(.{ .altloc_id = Value.present(&borrowed) });

    const actual = accumulator.result();
    try std.testing.expectEqual(3, actual.row_count);
    try std.testing.expectEqual(2, actual.altloc_id_count);
    try std.testing.expectEqual(3, actual.altloc_row_count);
}

fn addRowsWithAllocationFailures(allocator: std.mem.Allocator) !void {
    var accumulator = Accumulator.init(allocator);
    defer accumulator.deinit();

    try accumulator.addRow(.{
        .model_num = Value.present("1"),
        .altloc_id = Value.present("A"),
    });
    const before = accumulator.result();

    accumulator.addRow(.{
        .model_num = Value.present("2"),
        .altloc_id = Value.present("B"),
    }) catch |err| {
        const after_failure = accumulator.result();
        try std.testing.expectEqual(before.row_count, after_failure.row_count);
        try std.testing.expectEqual(before.model_count, after_failure.model_count);
        try std.testing.expectEqual(before.has_altloc, after_failure.has_altloc);
        try std.testing.expectEqual(before.altloc_id_count, after_failure.altloc_id_count);
        try std.testing.expectEqual(before.altloc_row_count, after_failure.altloc_row_count);
        return err;
    };

    const complete = accumulator.result();
    try std.testing.expectEqual(2, complete.row_count);
    try expectPresentModelCount(2, complete);
    try std.testing.expectEqual(2, complete.altloc_id_count);
    try std.testing.expectEqual(2, complete.altloc_row_count);
}

test "allocator failure does not partially add an atom row" {
    try std.testing.checkAllAllocationFailures(
        std.testing.allocator,
        addRowsWithAllocationFailures,
        .{},
    );
}

test "token values adapt without retaining tokenizer storage" {
    var reader = std.Io.Reader.fixed("1 A");
    var scanner = tokenizer.Tokenizer.init(std.testing.allocator, &reader);
    defer scanner.deinit();
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    const model = Value.fromToken((try scanner.next()).?);
    try accumulator.addRow(.{ .model_num = model });
    const altloc = Value.fromToken((try scanner.next()).?);
    try accumulator.addRow(.{ .altloc_id = altloc });

    const actual = accumulator.result();
    try std.testing.expectEqual(2, actual.row_count);
    try expectPresentModelCount(1, actual);
    try std.testing.expectEqual(1, actual.altloc_id_count);
}
