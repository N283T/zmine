//! Bounded-retention `atom_site` aggregation.
//!
//! The accumulator consumes one syntactically complete row at a time. It
//! retains distinct model/alternate-location identifiers plus fixed-size
//! numeric envelopes; memory use therefore does not grow with row count.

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

pub const ParsedNumeric = union(enum) {
    absent,
    missing,
    present: struct { value: f64, location: ?tokenizer.Location },
    invalid: ?tokenizer.Location,

    /// Parse into fixed-size row state without retaining token text.
    pub fn fromValue(input: ?Value) ParsedNumeric {
        const value = input orelse return .absent;
        return switch (value.state) {
            .not_applicable, .unknown => .missing,
            .present => blk: {
                const parsed = parsePdbxFloat(value.text) catch break :blk .{ .invalid = value.location };
                if (!std.math.isFinite(parsed)) break :blk .{ .invalid = value.location };
                break :blk .{ .present = .{
                    .value = canonicalZero(parsed),
                    .location = value.location,
                } };
            },
        };
    }

    pub fn fromPresent(text: []const u8) ParsedNumeric {
        return fromValue(Value.present(text));
    }

    pub fn notApplicable() ParsedNumeric {
        return .missing;
    }

    pub fn unknown() ParsedNumeric {
        return .missing;
    }
};

pub const InsertionCodeValue = enum {
    absent,
    not_applicable,
    unknown,
    present,
    invalid,

    pub fn fromValue(input: ?Value) InsertionCodeValue {
        const value = input orelse return .absent;
        return switch (value.state) {
            .not_applicable => .not_applicable,
            .unknown => .unknown,
            .present => if (value.text.len == 0) .invalid else .present,
        };
    }
};

pub const GroupPdbValue = enum {
    absent,
    not_applicable,
    unknown,
    atom,
    hetatm,
    other,

    pub fn fromValue(input: ?Value) GroupPdbValue {
        const value = input orelse return .absent;
        return switch (value.state) {
            .not_applicable => .not_applicable,
            .unknown => .unknown,
            .present => if (std.mem.eql(u8, value.text, "ATOM"))
                .atom
            else if (std.mem.eql(u8, value.text, "HETATM"))
                .hetatm
            else
                .other,
        };
    }
};

pub const ElementValue = enum {
    absent,
    not_applicable,
    unknown,
    hydrogen,
    deuterium,
    heavy,
    other,

    pub fn fromValue(input: ?Value) ElementValue {
        const value = input orelse return .absent;
        return switch (value.state) {
            .not_applicable => .not_applicable,
            .unknown => .unknown,
            .present => classifyElement(value.text),
        };
    }
};

/// A null text field means that the corresponding column is absent from the
/// loop. Numeric fields use fixed-size parsed state instead of retained text.
pub const Row = struct {
    model_num: ?Value = null,
    altloc_id: ?Value = null,
    occupancy: ParsedNumeric = .absent,
    b_iso_or_equiv: ParsedNumeric = .absent,
    cartn_x: ParsedNumeric = .absent,
    cartn_y: ParsedNumeric = .absent,
    cartn_z: ParsedNumeric = .absent,
    insertion_code: InsertionCodeValue = .absent,
    group_pdb: GroupPdbValue = .absent,
    type_symbol: ElementValue = .absent,
    label_asym_id: ?Value = null,
    auth_asym_id: ?Value = null,
};

pub const DiagnosticCode = enum {
    invalid_integer,
    invalid_altloc_id,
    invalid_occupancy,
    invalid_b_iso_or_equiv,
    invalid_cartn_x,
    invalid_cartn_y,
    invalid_cartn_z,
    invalid_label_asym_id,
    invalid_auth_asym_id,
};

pub const Diagnostic = struct {
    code: DiagnosticCode,
    location: ?tokenizer.Location,

    pub fn message(self: Diagnostic) []const u8 {
        return switch (self.code) {
            .invalid_integer => "model number must be a valid integer",
            .invalid_altloc_id => "alternate-location identifier must not be empty",
            .invalid_occupancy => "occupancy must be a finite number",
            .invalid_b_iso_or_equiv => "B_iso_or_equiv must be a finite number",
            .invalid_cartn_x => "Cartn_x must be a finite number",
            .invalid_cartn_y => "Cartn_y must be a finite number",
            .invalid_cartn_z => "Cartn_z must be a finite number",
            .invalid_label_asym_id => "label_asym_id must not be empty",
            .invalid_auth_asym_id => "auth_asym_id must not be empty",
        };
    }
};

pub const Error = error{
    OutOfMemory,
    InvalidInteger,
    InvalidAltlocId,
    InvalidAsymId,
    InvalidFloat,
};

pub const ModelCount = union(enum) {
    unknown,
    present: usize,
};

pub const NumericState = enum { unknown, present };

pub const OccupancyEnvelope = struct {
    state: NumericState,
    value_count: u64,
    minimum: ?f64,
    maximum: ?f64,
    out_of_range_row_count: u64,
};

pub const BFactorEnvelope = struct {
    state: NumericState,
    value_count: u64,
    minimum: ?f64,
    maximum: ?f64,
    mean: ?f64,
    negative_row_count: u64,
};

pub const Point = struct { x: f64, y: f64, z: f64 };

pub const CoordinateBounds = struct {
    state: NumericState,
    point_count: u64,
    missing_row_count: u64,
    minimum: ?Point,
    maximum: ?Point,
};

pub const InsertionCodeSummary = struct {
    state: InsertionCodeState,
    has_pdb_ins_code: bool,
    pdb_ins_code_row_count: u64,
    unreported_row_count: u64,
};

pub const InsertionCodeState = enum { unknown, none, present };

pub const GroupPdbSummary = struct {
    atom_row_count: u64,
    hetatm_row_count: u64,
    unknown_row_count: u64,
};

pub const ElementSummary = struct {
    hydrogen_row_count: u64,
    deuterium_row_count: u64,
    heavy_atom_row_count: u64,
    unknown_type_symbol_row_count: u64,
};

pub const Result = struct {
    row_count: u64,
    model_count: ModelCount,
    has_altloc: bool,
    altloc_id_count: usize,
    altloc_row_count: u64,
    occupancy: OccupancyEnvelope,
    b_iso_or_equiv: BFactorEnvelope,
    cartn_bounds: CoordinateBounds,
    insertion_code: InsertionCodeSummary,
    group_pdb: GroupPdbSummary,
    element: ElementSummary,
    label_asym_id_count: ModelCount,
    auth_asym_id_count: ModelCount,
};

pub const Accumulator = struct {
    allocator: std.mem.Allocator,
    model_numbers: std.AutoHashMapUnmanaged(i64, void) = .empty,
    altloc_ids: std.StringHashMapUnmanaged(void) = .empty,
    label_asym_ids: std.StringHashMapUnmanaged(void) = .empty,
    auth_asym_ids: std.StringHashMapUnmanaged(void) = .empty,
    row_count: u64 = 0,
    altloc_row_count: u64 = 0,
    occupancy_value_count: u64 = 0,
    occupancy_minimum: f64 = 0,
    occupancy_maximum: f64 = 0,
    occupancy_out_of_range_row_count: u64 = 0,
    b_iso_value_count: u64 = 0,
    b_iso_minimum: f64 = 0,
    b_iso_maximum: f64 = 0,
    b_iso_mean: f64 = 0,
    negative_b_iso_row_count: u64 = 0,
    cartn_row_count: u64 = 0,
    cartn_minimum: Point = .{ .x = 0, .y = 0, .z = 0 },
    cartn_maximum: Point = .{ .x = 0, .y = 0, .z = 0 },
    insertion_code_value_row_count: u64 = 0,
    insertion_code_not_applicable_row_count: u64 = 0,
    insertion_code_unreported_row_count: u64 = 0,
    atom_group_row_count: u64 = 0,
    hetatm_group_row_count: u64 = 0,
    unknown_group_row_count: u64 = 0,
    hydrogen_row_count: u64 = 0,
    deuterium_row_count: u64 = 0,
    heavy_atom_row_count: u64 = 0,
    unknown_type_symbol_row_count: u64 = 0,
    last_diagnostic: ?Diagnostic = null,

    pub fn init(allocator: std.mem.Allocator) Accumulator {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Accumulator) void {
        var iterator = self.altloc_ids.keyIterator();
        while (iterator.next()) |key| self.allocator.free(key.*);
        self.altloc_ids.deinit(self.allocator);
        var label_iterator = self.label_asym_ids.keyIterator();
        while (label_iterator.next()) |key| self.allocator.free(key.*);
        self.label_asym_ids.deinit(self.allocator);
        var auth_iterator = self.auth_asym_ids.keyIterator();
        while (auth_iterator.next()) |key| self.allocator.free(key.*);
        self.auth_asym_ids.deinit(self.allocator);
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

        const label_asym_id = try self.presentCodeOrFail(row.label_asym_id, .invalid_label_asym_id);
        const auth_asym_id = try self.presentCodeOrFail(row.auth_asym_id, .invalid_auth_asym_id);

        const occupancy = try self.numericOrFail(row.occupancy, .invalid_occupancy);
        const b_iso = try self.numericOrFail(row.b_iso_or_equiv, .invalid_b_iso_or_equiv);
        const cartn_x = try self.numericOrFail(row.cartn_x, .invalid_cartn_x);
        const cartn_y = try self.numericOrFail(row.cartn_y, .invalid_cartn_y);
        const cartn_z = try self.numericOrFail(row.cartn_z, .invalid_cartn_z);
        const next_b_mean: ?f64 = if (b_iso) |value| blk: {
            const next_count = self.b_iso_value_count + 1;
            const mean = if (self.b_iso_value_count == 0)
                value
            else blk_mean: {
                const divisor: f64 = @floatFromInt(next_count);
                const delta = value - self.b_iso_mean;
                if (std.math.isFinite(delta)) {
                    break :blk_mean self.b_iso_mean + delta / divisor;
                }
                // Opposite-sign finite extremes can overflow the subtraction
                // even though their weighted mean is finite. Divide before
                // multiplying in this rare fallback to keep both terms finite.
                break :blk_mean self.b_iso_mean / divisor *
                    @as(f64, @floatFromInt(self.b_iso_value_count)) + value / divisor;
            };
            if (!std.math.isFinite(mean)) {
                const location = switch (row.b_iso_or_equiv) {
                    .present => |present| present.location,
                    else => null,
                };
                return self.fail(.invalid_b_iso_or_equiv, location, error.InvalidFloat);
            }
            break :blk canonicalZero(mean);
        } else null;

        const model_is_new = if (parsed_model) |model|
            !self.model_numbers.contains(model)
        else
            false;
        const altloc_is_new = if (altloc) |id|
            !self.altloc_ids.contains(id)
        else
            false;
        const label_asym_is_new = if (label_asym_id) |id|
            !self.label_asym_ids.contains(id)
        else
            false;
        const auth_asym_is_new = if (auth_asym_id) |id|
            !self.auth_asym_ids.contains(id)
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
        var owned_label_asym: ?[]u8 = if (label_asym_is_new)
            try self.allocator.dupe(u8, label_asym_id.?)
        else
            null;
        errdefer if (owned_label_asym) |id| self.allocator.free(id);
        var owned_auth_asym: ?[]u8 = if (auth_asym_is_new)
            try self.allocator.dupe(u8, auth_asym_id.?)
        else
            null;
        errdefer if (owned_auth_asym) |id| self.allocator.free(id);
        if (model_is_new) try self.model_numbers.ensureUnusedCapacity(self.allocator, 1);
        if (altloc_is_new) try self.altloc_ids.ensureUnusedCapacity(self.allocator, 1);
        if (label_asym_is_new) try self.label_asym_ids.ensureUnusedCapacity(self.allocator, 1);
        if (auth_asym_is_new) try self.auth_asym_ids.ensureUnusedCapacity(self.allocator, 1);

        if (model_is_new) self.model_numbers.putAssumeCapacityNoClobber(parsed_model.?, {});
        if (altloc_is_new) {
            self.altloc_ids.putAssumeCapacityNoClobber(owned_altloc.?, {});
            owned_altloc = null;
        }
        if (label_asym_is_new) {
            self.label_asym_ids.putAssumeCapacityNoClobber(owned_label_asym.?, {});
            owned_label_asym = null;
        }
        if (auth_asym_is_new) {
            self.auth_asym_ids.putAssumeCapacityNoClobber(owned_auth_asym.?, {});
            owned_auth_asym = null;
        }
        if (altloc != null) self.altloc_row_count += 1;
        if (occupancy) |value| {
            updateRange(
                &self.occupancy_value_count,
                &self.occupancy_minimum,
                &self.occupancy_maximum,
                value,
            );
            if (value < 0 or value > 1) self.occupancy_out_of_range_row_count += 1;
        }
        if (b_iso) |value| {
            updateRange(
                &self.b_iso_value_count,
                &self.b_iso_minimum,
                &self.b_iso_maximum,
                value,
            );
            self.b_iso_mean = next_b_mean.?;
            if (value < 0) self.negative_b_iso_row_count += 1;
        }
        if (cartn_x != null and cartn_y != null and cartn_z != null) {
            updatePointBounds(
                &self.cartn_row_count,
                &self.cartn_minimum,
                &self.cartn_maximum,
                .{ .x = cartn_x.?, .y = cartn_y.?, .z = cartn_z.? },
            );
        }
        switch (row.insertion_code) {
            .present => self.insertion_code_value_row_count += 1,
            .not_applicable => self.insertion_code_not_applicable_row_count += 1,
            .absent, .unknown, .invalid => self.insertion_code_unreported_row_count += 1,
        }
        switch (row.group_pdb) {
            .atom => self.atom_group_row_count += 1,
            .hetatm => self.hetatm_group_row_count += 1,
            .absent, .not_applicable, .unknown, .other => self.unknown_group_row_count += 1,
        }
        switch (row.type_symbol) {
            .hydrogen => self.hydrogen_row_count += 1,
            .deuterium => self.deuterium_row_count += 1,
            .heavy => self.heavy_atom_row_count += 1,
            .absent, .not_applicable, .unknown, .other => self.unknown_type_symbol_row_count += 1,
        }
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
            .occupancy = occupancyResult(self),
            .b_iso_or_equiv = bFactorResult(self),
            .cartn_bounds = coordinateResult(self),
            .insertion_code = insertionCodeResult(self),
            .group_pdb = groupPdbResult(self),
            .element = elementResult(self),
            .label_asym_id_count = distinctCount(&self.label_asym_ids),
            .auth_asym_id_count = distinctCount(&self.auth_asym_ids),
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

    fn numericOrFail(
        self: *Accumulator,
        input: ParsedNumeric,
        code: DiagnosticCode,
    ) Error!?f64 {
        return switch (input) {
            .absent, .missing => null,
            .present => |present| present.value,
            .invalid => |location| self.fail(code, location, error.InvalidFloat),
        };
    }

    fn presentCodeOrFail(
        self: *Accumulator,
        input: ?Value,
        code: DiagnosticCode,
    ) Error!?[]const u8 {
        const value = input orelse return null;
        return switch (value.state) {
            .not_applicable, .unknown => null,
            .present => if (value.text.len == 0)
                self.fail(code, value.location, error.InvalidAsymId)
            else
                value.text,
        };
    }
};

fn updateRange(count: *u64, minimum: *f64, maximum: *f64, value: f64) void {
    if (count.* == 0) {
        minimum.* = value;
        maximum.* = value;
    } else {
        minimum.* = @min(minimum.*, value);
        maximum.* = @max(maximum.*, value);
    }
    count.* += 1;
}

fn updatePointBounds(count: *u64, minimum: *Point, maximum: *Point, point: Point) void {
    if (count.* == 0) {
        minimum.* = point;
        maximum.* = point;
    } else {
        minimum.* = .{
            .x = @min(minimum.x, point.x),
            .y = @min(minimum.y, point.y),
            .z = @min(minimum.z, point.z),
        };
        maximum.* = .{
            .x = @max(maximum.x, point.x),
            .y = @max(maximum.y, point.y),
            .z = @max(maximum.z, point.z),
        };
    }
    count.* += 1;
}

fn state(value_count: u64) NumericState {
    return if (value_count == 0) .unknown else .present;
}

fn occupancyResult(self: *const Accumulator) OccupancyEnvelope {
    return .{
        .state = state(self.occupancy_value_count),
        .value_count = self.occupancy_value_count,
        .minimum = if (self.occupancy_value_count == 0) null else self.occupancy_minimum,
        .maximum = if (self.occupancy_value_count == 0) null else self.occupancy_maximum,
        .out_of_range_row_count = self.occupancy_out_of_range_row_count,
    };
}

fn bFactorResult(self: *const Accumulator) BFactorEnvelope {
    return .{
        .state = state(self.b_iso_value_count),
        .value_count = self.b_iso_value_count,
        .minimum = if (self.b_iso_value_count == 0) null else self.b_iso_minimum,
        .maximum = if (self.b_iso_value_count == 0) null else self.b_iso_maximum,
        .mean = if (self.b_iso_value_count == 0) null else self.b_iso_mean,
        .negative_row_count = self.negative_b_iso_row_count,
    };
}

fn coordinateResult(self: *const Accumulator) CoordinateBounds {
    return .{
        .state = state(self.cartn_row_count),
        .point_count = self.cartn_row_count,
        .missing_row_count = self.row_count - self.cartn_row_count,
        .minimum = if (self.cartn_row_count == 0) null else self.cartn_minimum,
        .maximum = if (self.cartn_row_count == 0) null else self.cartn_maximum,
    };
}

fn insertionCodeResult(self: *const Accumulator) InsertionCodeSummary {
    return .{
        .state = if (self.insertion_code_value_row_count != 0)
            .present
        else if (self.row_count != 0 and self.insertion_code_not_applicable_row_count == self.row_count)
            .none
        else
            .unknown,
        .has_pdb_ins_code = self.insertion_code_value_row_count != 0,
        .pdb_ins_code_row_count = self.insertion_code_value_row_count,
        .unreported_row_count = self.insertion_code_unreported_row_count,
    };
}

fn groupPdbResult(self: *const Accumulator) GroupPdbSummary {
    return .{
        .atom_row_count = self.atom_group_row_count,
        .hetatm_row_count = self.hetatm_group_row_count,
        .unknown_row_count = self.unknown_group_row_count,
    };
}

fn elementResult(self: *const Accumulator) ElementSummary {
    return .{
        .hydrogen_row_count = self.hydrogen_row_count,
        .deuterium_row_count = self.deuterium_row_count,
        .heavy_atom_row_count = self.heavy_atom_row_count,
        .unknown_type_symbol_row_count = self.unknown_type_symbol_row_count,
    };
}

fn distinctCount(values: *const std.StringHashMapUnmanaged(void)) ModelCount {
    return if (values.count() == 0) .unknown else .{ .present = values.count() };
}

fn classifyElement(text: []const u8) ElementValue {
    if (std.ascii.eqlIgnoreCase(text, "H")) return .hydrogen;
    if (std.ascii.eqlIgnoreCase(text, "D")) return .deuterium;
    const heavy_symbols = [_][]const u8{
        "He", "Li", "Be", "B", "C", "N", "O", "F", "Ne", "Na", "Mg", "Al", "Si", "P", "S", "Cl", "Ar", "K", "Ca", "Sc", "Ti", "V", "Cr", "Mn", "Fe", "Co", "Ni", "Cu", "Zn", "Ga", "Ge", "As", "Se", "Br", "Kr", "Rb", "Sr", "Y", "Zr", "Nb", "Mo", "Tc", "Ru", "Rh", "Pd", "Ag", "Cd", "In", "Sn", "Sb", "Te", "I", "Xe", "Cs", "Ba", "La", "Ce", "Pr", "Nd", "Pm", "Sm", "Eu", "Gd", "Tb", "Dy", "Ho", "Er", "Tm", "Yb", "Lu", "Hf", "Ta", "W", "Re", "Os", "Ir", "Pt", "Au", "Hg", "Tl", "Pb", "Bi", "Po", "At", "Rn", "Fr", "Ra", "Ac", "Th", "Pa", "U", "Np", "Pu", "Am", "Cm", "Bk", "Cf", "Es", "Fm", "Md", "No", "Lr", "Rf", "Db", "Sg", "Bh", "Hs", "Mt", "Ds", "Rg", "Cn", "Nh", "Fl", "Mc", "Lv", "Ts", "Og",
    };
    for (heavy_symbols) |symbol| {
        if (std.ascii.eqlIgnoreCase(text, symbol)) return .heavy;
    }
    return .other;
}

fn canonicalZero(value: f64) f64 {
    return if (value == 0) 0 else value;
}

/// Parses the PDBx dictionary float construct, including an optional
/// parenthesized standard uncertainty such as `1.23(4)e2`. The returned value
/// is the central value; the uncertainty is not retained by this summary.
pub fn parsePdbxFloat(text: []const u8) !f64 {
    if (text.len == 0) return error.InvalidFloat;

    var index: usize = 0;
    if (text[index] == '-') index += 1;
    if (index == text.len) return error.InvalidFloat;

    var digits_before: usize = 0;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
        digits_before += 1;
    }
    if (index < text.len and text[index] == '.') {
        index += 1;
        var digits_after: usize = 0;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {
            digits_after += 1;
        }
        if (digits_before == 0 and digits_after == 0) return error.InvalidFloat;
    } else if (digits_before == 0) return error.InvalidFloat;

    const mantissa_end = index;
    var uncertainty_present = false;
    if (index < text.len and text[index] == '(') {
        uncertainty_present = true;
        index += 1;
        const uncertainty_start = index;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {}
        if (index == uncertainty_start or index == text.len or text[index] != ')') {
            return error.InvalidFloat;
        }
        index += 1;
    }

    var exponent: i32 = 0;
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        const exponent_start = index;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
        const exponent_digits = index;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) {}
        if (index == exponent_digits) return error.InvalidFloat;
        exponent = std.fmt.parseInt(i32, text[exponent_start..index], 10) catch return error.InvalidFloat;
    }
    if (index != text.len) return error.InvalidFloat;

    if (!uncertainty_present) return std.fmt.parseFloat(f64, text);
    const mantissa = try std.fmt.parseFloat(f64, text[0..mantissa_end]);
    return mantissa * std.math.pow(f64, 10, @as(f64, @floatFromInt(exponent)));
}

fn expectPresentModelCount(expected: usize, result_value: Result) !void {
    switch (result_value.model_count) {
        .unknown => return error.TestUnexpectedResult,
        .present => |actual| try std.testing.expectEqual(expected, actual),
    }
}

fn expectUnknownModelCount(result_value: Result) !void {
    try std.testing.expect(result_value.model_count == .unknown);
}

fn expectPresentCount(expected: usize, actual: ModelCount) !void {
    switch (actual) {
        .unknown => return error.TestUnexpectedResult,
        .present => |count| try std.testing.expectEqual(expected, count),
    }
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

test "identity and composition facts partition every atom row" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    const Inputs = struct {
        ins: Value,
        group: Value,
        element: Value,
        label: Value,
        auth: Value,
    };
    const inputs = [_]Inputs{
        .{ .ins = Value.notApplicable(), .group = Value.present("ATOM"), .element = Value.present("C"), .label = Value.present("A"), .auth = Value.present("X") },
        .{ .ins = Value.unknown(), .group = Value.present("ATOM"), .element = Value.present("H"), .label = Value.present("A"), .auth = Value.present("X") },
        .{ .ins = Value.present("A"), .group = Value.present("HETATM"), .element = Value.present("D"), .label = Value.present("B"), .auth = Value.present("X") },
        .{ .ins = Value.present("A"), .group = Value.present("HETATM"), .element = Value.present("FE"), .label = Value.present("C"), .auth = Value.present("Y") },
        .{ .ins = Value.present("B"), .group = Value.present("OTHER"), .element = Value.present("X"), .label = Value.present("C"), .auth = Value.present("Y") },
        .{ .ins = Value.present("C"), .group = Value.unknown(), .element = Value.unknown(), .label = Value.unknown(), .auth = Value.unknown() },
    };
    for (inputs) |input| try accumulator.addRow(.{
        .insertion_code = InsertionCodeValue.fromValue(input.ins),
        .group_pdb = GroupPdbValue.fromValue(input.group),
        .type_symbol = ElementValue.fromValue(input.element),
        .label_asym_id = input.label,
        .auth_asym_id = input.auth,
    });

    const actual = accumulator.result();
    try std.testing.expectEqual(InsertionCodeState.present, actual.insertion_code.state);
    try std.testing.expect(actual.insertion_code.has_pdb_ins_code);
    try std.testing.expectEqual(4, actual.insertion_code.pdb_ins_code_row_count);
    try std.testing.expectEqual(1, actual.insertion_code.unreported_row_count);
    try std.testing.expectEqual(2, actual.group_pdb.atom_row_count);
    try std.testing.expectEqual(2, actual.group_pdb.hetatm_row_count);
    try std.testing.expectEqual(2, actual.group_pdb.unknown_row_count);
    try std.testing.expectEqual(1, actual.element.hydrogen_row_count);
    try std.testing.expectEqual(1, actual.element.deuterium_row_count);
    try std.testing.expectEqual(2, actual.element.heavy_atom_row_count);
    try std.testing.expectEqual(2, actual.element.unknown_type_symbol_row_count);
    try std.testing.expectEqual(6, actual.cartn_bounds.missing_row_count);
    try expectPresentCount(3, actual.label_asym_id_count);
    try expectPresentCount(2, actual.auth_asym_id_count);
}

test "explicit not-applicable insertion codes produce known none" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    try accumulator.addRow(.{ .insertion_code = .not_applicable });
    try accumulator.addRow(.{ .insertion_code = .not_applicable });
    const actual = accumulator.result().insertion_code;
    try std.testing.expectEqual(InsertionCodeState.none, actual.state);
    try std.testing.expect(!actual.has_pdb_ins_code);
    try std.testing.expectEqual(0, actual.pdb_ins_code_row_count);
    try std.testing.expectEqual(0, actual.unreported_row_count);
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

    const asym_location: tokenizer.Location = .{ .byte_offset = 91, .line = 6, .column = 9 };
    try std.testing.expectError(error.InvalidAsymId, accumulator.addRow(.{
        .label_asym_id = .{ .state = .present, .text = "", .location = asym_location },
    }));
    const asym_diagnostic = accumulator.diagnostic().?;
    try std.testing.expectEqual(DiagnosticCode.invalid_label_asym_id, asym_diagnostic.code);
    try std.testing.expectEqual(asym_location, asym_diagnostic.location.?);
    try std.testing.expectEqualStrings("label_asym_id must not be empty", asym_diagnostic.message());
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
        .insertion_code = .not_applicable,
        .group_pdb = .atom,
        .type_symbol = .heavy,
        .label_asym_id = Value.present("L1"),
        .auth_asym_id = Value.present("A1"),
    });
    const before = accumulator.result();

    accumulator.addRow(.{
        .model_num = Value.present("2"),
        .altloc_id = Value.present("B"),
        .insertion_code = .present,
        .group_pdb = .hetatm,
        .type_symbol = .deuterium,
        .label_asym_id = Value.present("L2"),
        .auth_asym_id = Value.present("A2"),
    }) catch |err| {
        const after_failure = accumulator.result();
        try std.testing.expectEqual(before, after_failure);
        return err;
    };

    const complete = accumulator.result();
    try std.testing.expectEqual(2, complete.row_count);
    try expectPresentModelCount(2, complete);
    try std.testing.expectEqual(2, complete.altloc_id_count);
    try std.testing.expectEqual(2, complete.altloc_row_count);
    try expectPresentCount(2, complete.label_asym_id_count);
    try expectPresentCount(2, complete.auth_asym_id_count);
    try std.testing.expectEqual(InsertionCodeState.present, complete.insertion_code.state);
    try std.testing.expectEqual(1, complete.group_pdb.hetatm_row_count);
    try std.testing.expectEqual(1, complete.element.deuterium_row_count);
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

test "finite numeric envelope includes all model and altloc rows" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();

    const rows = [_]Row{
        .{ .occupancy = ParsedNumeric.fromPresent("1.0"), .b_iso_or_equiv = ParsedNumeric.fromPresent("10"), .cartn_x = ParsedNumeric.fromPresent("1"), .cartn_y = ParsedNumeric.fromPresent("2"), .cartn_z = ParsedNumeric.fromPresent("3") },
        .{ .occupancy = ParsedNumeric.fromPresent("0.5"), .b_iso_or_equiv = ParsedNumeric.fromPresent("20.0(5)"), .cartn_x = ParsedNumeric.fromPresent("-4"), .cartn_y = ParsedNumeric.fromPresent("5"), .cartn_z = ParsedNumeric.fromPresent("6") },
        .{ .occupancy = ParsedNumeric.notApplicable(), .b_iso_or_equiv = ParsedNumeric.unknown(), .cartn_x = ParsedNumeric.notApplicable(), .cartn_y = ParsedNumeric.fromPresent("8"), .cartn_z = ParsedNumeric.fromPresent("9") },
        .{ .occupancy = ParsedNumeric.fromPresent("-0.1"), .b_iso_or_equiv = ParsedNumeric.fromPresent("-1"), .cartn_x = ParsedNumeric.fromPresent("10"), .cartn_y = ParsedNumeric.fromPresent("-2"), .cartn_z = ParsedNumeric.fromPresent("7") },
        .{ .occupancy = ParsedNumeric.fromPresent("1.2"), .b_iso_or_equiv = ParsedNumeric.fromPresent("80"), .cartn_x = ParsedNumeric.fromPresent("0"), .cartn_y = ParsedNumeric.fromPresent("1"), .cartn_z = ParsedNumeric.fromPresent("20") },
    };
    for (rows) |row| try accumulator.addRow(row);

    const actual = accumulator.result();
    try std.testing.expectEqual(NumericState.present, actual.occupancy.state);
    try std.testing.expectEqual(4, actual.occupancy.value_count);
    try std.testing.expectEqual(@as(f64, -0.1), actual.occupancy.minimum.?);
    try std.testing.expectEqual(@as(f64, 1.2), actual.occupancy.maximum.?);
    try std.testing.expectEqual(2, actual.occupancy.out_of_range_row_count);
    try std.testing.expectEqual(4, actual.b_iso_or_equiv.value_count);
    try std.testing.expectEqual(@as(f64, -1), actual.b_iso_or_equiv.minimum.?);
    try std.testing.expectEqual(@as(f64, 80), actual.b_iso_or_equiv.maximum.?);
    try std.testing.expectEqual(@as(f64, 27.25), actual.b_iso_or_equiv.mean.?);
    try std.testing.expectEqual(1, actual.b_iso_or_equiv.negative_row_count);
    try std.testing.expectEqual(4, actual.cartn_bounds.point_count);
    try std.testing.expectEqual(Point{ .x = -4, .y = -2, .z = 3 }, actual.cartn_bounds.minimum.?);
    try std.testing.expectEqual(Point{ .x = 10, .y = 5, .z = 20 }, actual.cartn_bounds.maximum.?);
}

test "absent and CIF null numeric values collapse to unknown" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addRow(.{});
    try accumulator.addRow(.{
        .occupancy = ParsedNumeric.notApplicable(),
        .b_iso_or_equiv = ParsedNumeric.unknown(),
        .cartn_x = ParsedNumeric.notApplicable(),
        .cartn_y = ParsedNumeric.unknown(),
        .cartn_z = ParsedNumeric.notApplicable(),
    });
    const actual = accumulator.result();
    try std.testing.expectEqual(NumericState.unknown, actual.occupancy.state);
    try std.testing.expectEqual(NumericState.unknown, actual.b_iso_or_equiv.state);
    try std.testing.expectEqual(NumericState.unknown, actual.cartn_bounds.state);
    try std.testing.expectEqual(null, actual.occupancy.minimum);
    try std.testing.expectEqual(null, actual.b_iso_or_equiv.mean);
    try std.testing.expectEqual(null, actual.cartn_bounds.minimum);
}

test "malformed and non-finite numeric values fail atomically" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    const cases = [_]struct { row: Row, code: DiagnosticCode }{
        .{ .row = .{ .occupancy = ParsedNumeric.fromPresent("NaN") }, .code = .invalid_occupancy },
        .{ .row = .{ .b_iso_or_equiv = ParsedNumeric.fromPresent("nope") }, .code = .invalid_b_iso_or_equiv },
        .{ .row = .{ .cartn_x = ParsedNumeric.fromPresent("Inf") }, .code = .invalid_cartn_x },
        .{ .row = .{ .cartn_y = ParsedNumeric.fromPresent("-Inf") }, .code = .invalid_cartn_y },
        .{ .row = .{ .cartn_z = ParsedNumeric.fromPresent("1e9999") }, .code = .invalid_cartn_z },
    };
    for (cases) |case| {
        try std.testing.expectError(error.InvalidFloat, accumulator.addRow(case.row));
        try std.testing.expectEqual(case.code, accumulator.diagnostic().?.code);
        try std.testing.expectEqual(0, accumulator.result().row_count);
    }
}

test "PDBx float grammar and central values are explicit" {
    const valid = [_]struct { text: []const u8, value: f64 }{
        .{ .text = "12", .value = 12 },
        .{ .text = "12.", .value = 12 },
        .{ .text = ".5", .value = 0.5 },
        .{ .text = "-1.25e+2", .value = -125 },
        .{ .text = "1.23(4)e2", .value = 123 },
        .{ .text = "-0.0", .value = 0 },
    };
    for (valid) |case| {
        try std.testing.expectEqual(case.value, canonicalZero(try parsePdbxFloat(case.text)));
    }
    for ([_][]const u8{ "+1.0", ".", "1.2()", "1.2(3", "1e", "NaN", "Inf" }) |text| {
        try std.testing.expectError(error.InvalidFloat, parsePdbxFloat(text));
    }
}

test "B-factor mean handles opposite finite extremes" {
    var accumulator = Accumulator.init(std.testing.allocator);
    defer accumulator.deinit();
    try accumulator.addRow(.{ .b_iso_or_equiv = ParsedNumeric.fromPresent("1.7976931348623157e308") });
    try accumulator.addRow(.{ .b_iso_or_equiv = ParsedNumeric.fromPresent("-1.7976931348623157e308") });
    const result_value = accumulator.result().b_iso_or_equiv;
    try std.testing.expectEqual(@as(f64, 0), result_value.mean.?);
    try std.testing.expectEqual(1, result_value.negative_row_count);
}
