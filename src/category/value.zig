//! Conversion of one mmCIF value to a typed table field.
//!
//! A field is written the way PostgreSQL's binary COPY format carries it: a
//! big-endian `i32` byte length followed by the value, or the length -1 and
//! no bytes for NULL. The layout is used as the in-memory row format too,
//! because it is compact, needs no allocation per value, and can be sent to
//! the database unchanged.
//!
//! | Column type | PostgreSQL type | Field bytes |
//! | --- | --- | --- |
//! | text | `text` | the value's bytes, which must be valid UTF-8 without NUL |
//! | integer | `bigint` | 8, two's complement |
//! | float | `double precision` | 8, IEEE-754 binary64 |
//! | date | `date` | 4, days since 2000-01-01 |
//! | boolean | `boolean` | 1, zero or one |

const std = @import("std");
const catalog = @import("../catalog.zig");
const atom_site = @import("../summary/atom_site.zig");

/// Why a present value could not be stored in its column.
pub const Failure = enum {
    /// Not an optionally signed run of decimal digits.
    invalid_integer,
    /// Decimal digits that do not fit a signed 64-bit integer.
    integer_out_of_range,
    /// Not the PDBx float construct, or not finite as binary64.
    invalid_float,
    /// Not `yyyy-mm-dd` with a four-digit year, or not a calendar date.
    invalid_date,
    /// Neither `YES` nor `NO`.
    invalid_boolean,
    /// Not valid UTF-8, or containing a NUL byte.
    invalid_text,
};

pub const null_length: i32 = -1;

pub fn appendNull(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8)) !void {
    try appendLength(allocator, out, null_length);
}

/// Appends a text field without checking it. Used for values zmine supplies
/// itself, such as the entry identifier.
pub fn appendText(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    text: []const u8,
) !void {
    const length = std.math.cast(i32, text.len) orelse return error.OutOfMemory;
    try out.ensureUnusedCapacity(allocator, 4 + text.len);
    appendLengthAssumeCapacity(out, length);
    out.appendSliceAssumeCapacity(text);
}

/// Appends one present value as a field of `column_type`. A value that does
/// not fit the type is stored as NULL and the reason is returned.
pub fn appendPresent(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    column_type: catalog.ColumnType,
    text: []const u8,
) !?Failure {
    switch (column_type) {
        .text => {
            if (!isStorableText(text)) return try fail(allocator, out, .invalid_text);
            try appendText(allocator, out, text);
        },
        .integer => {
            const value = parseInteger(text) catch |err| return try fail(allocator, out, switch (err) {
                error.InvalidInteger => .invalid_integer,
                error.IntegerOutOfRange => .integer_out_of_range,
            });
            try appendFixed(allocator, out, i64, value);
        },
        .float => {
            const value = parseFloat(text) orelse return try fail(allocator, out, .invalid_float);
            try appendFixed(allocator, out, u64, @bitCast(value));
        },
        .date => {
            const days = parseDate(text) orelse return try fail(allocator, out, .invalid_date);
            try appendFixed(allocator, out, i32, days);
        },
        .boolean => {
            const value = parseBoolean(text) orelse return try fail(allocator, out, .invalid_boolean);
            try appendFixed(allocator, out, u8, @intFromBool(value));
        },
    }
    return null;
}

fn fail(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), failure: Failure) !?Failure {
    try appendNull(allocator, out);
    return failure;
}

fn appendLength(allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), length: i32) !void {
    try out.ensureUnusedCapacity(allocator, 4);
    appendLengthAssumeCapacity(out, length);
}

fn appendLengthAssumeCapacity(out: *std.ArrayListUnmanaged(u8), length: i32) void {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(i32, &bytes, length, .big);
    out.appendSliceAssumeCapacity(&bytes);
}

fn appendFixed(
    allocator: std.mem.Allocator,
    out: *std.ArrayListUnmanaged(u8),
    comptime T: type,
    value: T,
) !void {
    const size = @sizeOf(T);
    try out.ensureUnusedCapacity(allocator, 4 + size);
    appendLengthAssumeCapacity(out, size);
    var bytes: [size]u8 = undefined;
    std.mem.writeInt(T, &bytes, value, .big);
    out.appendSliceAssumeCapacity(&bytes);
}

/// PostgreSQL rejects NUL in text and, in a UTF-8 database, invalid UTF-8.
pub fn isStorableText(text: []const u8) bool {
    return std.mem.indexOfScalar(u8, text, 0) == null and std.unicode.utf8ValidateSlice(text);
}

pub const IntegerError = error{ InvalidInteger, IntegerOutOfRange };

/// The dictionary's `int` construct: an optional sign and decimal digits.
pub fn parseInteger(text: []const u8) IntegerError!i64 {
    const digits = if (text.len != 0 and (text[0] == '+' or text[0] == '-')) text[1..] else text;
    if (digits.len == 0) return error.InvalidInteger;
    for (digits) |byte| if (!std.ascii.isDigit(byte)) return error.InvalidInteger;
    return std.fmt.parseInt(i64, text, 10) catch error.IntegerOutOfRange;
}

/// The PDBx float construct as `atom_site` summaries read it: a parenthesized
/// standard uncertainty is accepted and dropped, and the result must be
/// finite. Negative zero is stored as zero.
pub fn parseFloat(text: []const u8) ?f64 {
    const value = atom_site.parsePdbxFloat(text) catch return null;
    if (!std.math.isFinite(value)) return null;
    return if (value == 0) 0 else value;
}

/// Days from 2000-01-01 to a `yyyy-mm-dd` calendar date. The year must have
/// four digits and the month and day two.
pub fn parseDate(text: []const u8) ?i32 {
    if (text.len != 10 or text[4] != '-' or text[7] != '-') return null;
    const year = parseDigits(text[0..4]) orelse return null;
    const month = parseDigits(text[5..7]) orelse return null;
    const day = parseDigits(text[8..10]) orelse return null;
    if (month < 1 or month > 12 or day < 1 or day > daysInMonth(year, month)) return null;
    return daysFromCivil(year, month, day) - daysFromCivil(2000, 1, 1);
}

fn parseDigits(text: []const u8) ?i32 {
    var value: i32 = 0;
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return null;
        value = value * 10 + (byte - '0');
    }
    return value;
}

fn isLeapYear(year: i32) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

fn daysInMonth(year: i32, month: i32) i32 {
    return switch (month) {
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 31,
    };
}

/// Days from 1970-01-01 in the proleptic Gregorian calendar.
fn daysFromCivil(year: i32, month: i32, day: i32) i32 {
    const shifted_year = if (month <= 2) year - 1 else year;
    const era = @divFloor(shifted_year, 400);
    const year_of_era = shifted_year - era * 400;
    const shifted_month = if (month > 2) month - 3 else month + 9;
    const day_of_year = @divFloor(153 * shifted_month + 2, 5) + day - 1;
    const day_of_era = year_of_era * 365 + @divFloor(year_of_era, 4) -
        @divFloor(year_of_era, 100) + day_of_year;
    return era * 146097 + day_of_era - 719468;
}

/// The dictionary's `boolean` construct, `YES` or `NO`.
pub fn parseBoolean(text: []const u8) ?bool {
    if (std.mem.eql(u8, text, "YES")) return true;
    if (std.mem.eql(u8, text, "NO")) return false;
    return null;
}

fn expectField(
    column_type: catalog.ColumnType,
    text: []const u8,
    expected: []const u8,
    expected_failure: ?Failure,
) !void {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    const failure = try appendPresent(std.testing.allocator, &out, column_type, text);
    try std.testing.expectEqual(expected_failure, failure);
    try std.testing.expectEqualSlices(u8, expected, out.items);
}

const null_field = "\xff\xff\xff\xff";

test "fields use the binary COPY layout" {
    try expectField(.text, "ab", "\x00\x00\x00\x02ab", null);
    try expectField(.text, "", "\x00\x00\x00\x00", null);
    try expectField(.integer, "-2", "\x00\x00\x00\x08\xff\xff\xff\xff\xff\xff\xff\xfe", null);
    try expectField(.float, "1.5", "\x00\x00\x00\x08\x3f\xf8\x00\x00\x00\x00\x00\x00", null);
    try expectField(.date, "2000-01-02", "\x00\x00\x00\x04\x00\x00\x00\x01", null);
    try expectField(.boolean, "YES", "\x00\x00\x00\x01\x01", null);
    try expectField(.boolean, "NO", "\x00\x00\x00\x01\x00", null);

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try appendNull(std.testing.allocator, &out);
    try std.testing.expectEqualSlices(u8, null_field, out.items);
}

test "a value that does not fit its type becomes NULL with a reason" {
    try expectField(.integer, "1.0", null_field, .invalid_integer);
    try expectField(.integer, "", null_field, .invalid_integer);
    try expectField(.integer, "9223372036854775808", null_field, .integer_out_of_range);
    try expectField(.float, "abc", null_field, .invalid_float);
    try expectField(.float, "1e9999", null_field, .invalid_float);
    try expectField(.date, "98-01-02", null_field, .invalid_date);
    try expectField(.boolean, "yes", null_field, .invalid_boolean);
    try expectField(.text, "a\x00b", null_field, .invalid_text);
    try expectField(.text, "\xe9", null_field, .invalid_text);
}

test "integers accept one sign and the full 64-bit range" {
    try std.testing.expectEqual(@as(i64, 12), try parseInteger("+12"));
    try std.testing.expectEqual(@as(i64, 7), try parseInteger("007"));
    try std.testing.expectEqual(std.math.minInt(i64), try parseInteger("-9223372036854775808"));
    for ([_][]const u8{ "+", "-", "--1", "1 ", "1e3", "0x10", "1_000" }) |text| {
        try std.testing.expectError(error.InvalidInteger, parseInteger(text));
    }
    try std.testing.expectError(error.IntegerOutOfRange, parseInteger("-9223372036854775809"));
}

test "floats drop the standard uncertainty and negative zero" {
    try std.testing.expectEqual(@as(?f64, 123), parseFloat("1.23(4)e2"));
    const zero = parseFloat("-0.0").?;
    try std.testing.expect(!std.math.signbit(zero));
    try std.testing.expectEqual(@as(?f64, null), parseFloat("NaN"));
    try std.testing.expectEqual(@as(?f64, null), parseFloat("+1.0"));
}

test "dates are calendar dates counted from 2000-01-01" {
    try std.testing.expectEqual(@as(?i32, 0), parseDate("2000-01-01"));
    try std.testing.expectEqual(@as(?i32, -1), parseDate("1999-12-31"));
    try std.testing.expectEqual(@as(?i32, -10957), parseDate("1970-01-01"));
    try std.testing.expectEqual(@as(?i32, 9412), parseDate("2025-10-08"));
    try std.testing.expectEqual(@as(?i32, 59), parseDate("2000-02-29"));
    try std.testing.expectEqual(@as(?i32, -730119), parseDate("0001-01-01"));
    for ([_][]const u8{
        "1900-02-29", "2001-02-29", "2000-13-01", "2000-00-10",  "2000-04-31",
        "2000-1-01",  "00-01-01",   "2000/01/01", "2000-01-01 ", "2000-01-1a",
    }) |text| {
        try std.testing.expectEqual(@as(?i32, null), parseDate(text));
    }
}
