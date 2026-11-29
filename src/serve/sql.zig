//! The SQL console of `zmine serve`: the request a client sends and how a
//! result in PostgreSQL's text format becomes JSON or CSV (docs/GUI.md).

const std = @import("std");

pub const max_sql_bytes = 32 * 1024;

pub const Format = enum { json, csv };

pub const Request = struct {
    sql: []const u8,
    format: Format,
};

pub const Parsed = union(enum) {
    request: Request,
    refusal: []const u8,
};

/// `{"sql": "...", "format": "json" | "csv"}`; `format` defaults to json.
pub fn parse(arena: std.mem.Allocator, body: []const u8) !Parsed {
    const value = std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{}) catch
        return .{ .refusal = "the request body is not JSON" };
    const object = switch (value) {
        .object => |object| object,
        else => return .{ .refusal = "the request body must be an object" },
    };
    var iterator = object.iterator();
    while (iterator.next()) |member| {
        const key = member.key_ptr.*;
        if (!std.mem.eql(u8, key, "sql") and !std.mem.eql(u8, key, "format"))
            return .{ .refusal = "unknown request member" };
    }
    const sql = switch (object.get("sql") orelse return .{ .refusal = "the request lacks sql" }) {
        .string => |text| text,
        else => return .{ .refusal = "sql must be a string" },
    };
    if (std.mem.trim(u8, sql, " \t\r\n;").len == 0) return .{ .refusal = "the statement is empty" };
    if (sql.len > max_sql_bytes) return .{ .refusal = "the statement is longer than 32 KiB" };
    var format: Format = .json;
    if (object.get("format")) |format_value| {
        const name = switch (format_value) {
            .string => |text| text,
            else => return .{ .refusal = "format must be json or csv" },
        };
        format = std.meta.stringToEnum(Format, name) orelse return .{ .refusal = "format must be json or csv" };
    }
    return .{ .request = .{ .sql = sql, .format = format } };
}

/// How a column's text values are written in JSON.
pub const JsonKind = enum { number, boolean, string };

pub fn jsonKind(oid: i32) JsonKind {
    return switch (oid) {
        // int2, int4, int8, oid, float4, float8, numeric
        21, 23, 20, 26, 700, 701, 1700 => .number,
        16 => .boolean,
        else => .string,
    };
}

/// Write one value in PostgreSQL's text format as JSON. A number becomes a
/// JSON number when JavaScript reads it exactly enough: at most 15
/// significant digits and finite; otherwise it stays a string.
pub fn writeJsonValue(stringify: *std.json.Stringify, kind: JsonKind, text: ?[]const u8) !void {
    const value = text orelse return stringify.write(null);
    switch (kind) {
        .boolean => return stringify.write(std.mem.eql(u8, value, "t")),
        .number => if (isPlainNumber(value)) {
            try stringify.beginWriteRaw();
            try stringify.writer.writeAll(value);
            stringify.endWriteRaw();
            return;
        },
        .string => {},
    }
    try stringify.write(value);
}

fn isPlainNumber(text: []const u8) bool {
    var digits: usize = 0;
    var index: usize = 0;
    if (index < text.len and text[index] == '-') index += 1;
    const start = index;
    while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) digits += 1;
    if (index == start) return false;
    // JSON allows no leading zero before further digits.
    if (text[start] == '0' and index - start > 1) return false;
    if (index < text.len and text[index] == '.') {
        index += 1;
        const fraction = index;
        while (index < text.len and std.ascii.isDigit(text[index])) : (index += 1) digits += 1;
        if (index == fraction) return false;
    }
    if (index < text.len and (text[index] == 'e' or text[index] == 'E')) {
        index += 1;
        if (index < text.len and (text[index] == '+' or text[index] == '-')) index += 1;
        const exponent = index;
        while (index < text.len and std.ascii.isDigit(text[index])) index += 1;
        if (index == exponent) return false;
    }
    return index == text.len and digits <= 15;
}

/// Write one CSV field (RFC 4180): quoted when it holds a comma, quote, or
/// line break, or begins or ends with a space. NULL is an empty field.
pub fn writeCsvField(writer: *std.Io.Writer, text: ?[]const u8) !void {
    const value = text orelse return;
    const needs_quotes = std.mem.indexOfAny(u8, value, ",\"\r\n") != null or
        (value.len > 0 and (value[0] == ' ' or value[value.len - 1] == ' '));
    if (!needs_quotes) return writer.writeAll(value);
    try writer.writeByte('"');
    for (value) |byte| {
        if (byte == '"') try writer.writeByte('"');
        try writer.writeByte(byte);
    }
    try writer.writeByte('"');
}

test "requests are parsed and checked" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const allocator = arena.allocator();
    const plain = (try parse(allocator, "{\"sql\": \"select 1\"}")).request;
    try std.testing.expectEqualStrings("select 1", plain.sql);
    try std.testing.expectEqual(Format.json, plain.format);
    try std.testing.expectEqual(Format.csv, (try parse(allocator, "{\"sql\": \"select 1\", \"format\": \"csv\"}")).request.format);
    try std.testing.expectEqualStrings("the statement is empty", (try parse(allocator, "{\"sql\": \" ; \"}")).refusal);
    try std.testing.expectEqualStrings("format must be json or csv", (try parse(allocator, "{\"sql\": \"x\", \"format\": \"xml\"}")).refusal);
    try std.testing.expectEqualStrings("unknown request member", (try parse(allocator, "{\"sql\": \"x\", \"x\": 1}")).refusal);
    try std.testing.expectEqualStrings("the request lacks sql", (try parse(allocator, "{}")).refusal);
    try std.testing.expectEqualStrings("the request body is not JSON", (try parse(allocator, "select 1")).refusal);
}

test "text values become JSON" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    var stringify: std.json.Stringify = .{ .writer = &out.writer };
    try stringify.beginArray();
    try writeJsonValue(&stringify, jsonKind(23), "42");
    try writeJsonValue(&stringify, jsonKind(701), "-1.5e-3");
    try writeJsonValue(&stringify, jsonKind(701), "NaN");
    try writeJsonValue(&stringify, jsonKind(20), "9007199254740993");
    try writeJsonValue(&stringify, jsonKind(1700), "007");
    try writeJsonValue(&stringify, jsonKind(16), "t");
    try writeJsonValue(&stringify, jsonKind(16), "f");
    try writeJsonValue(&stringify, jsonKind(25), "a\"b");
    try writeJsonValue(&stringify, jsonKind(25), null);
    try stringify.endArray();
    try std.testing.expectEqualStrings(
        "[42,-1.5e-3,\"NaN\",\"9007199254740993\",\"007\",true,false,\"a\\\"b\",null]",
        out.written(),
    );
}

test "CSV fields are quoted when they must be" {
    var out: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    for ([_]?[]const u8{ "plain", "a,b", "say \"hi\"", "line\nbreak", " pad", null, "" }) |field| {
        try writeCsvField(&out.writer, field);
        try out.writer.writeByte('|');
    }
    try std.testing.expectEqualStrings("plain|\"a,b\"|\"say \"\"hi\"\"\"|\"line\nbreak\"|\" pad\"|||", out.written());
}
