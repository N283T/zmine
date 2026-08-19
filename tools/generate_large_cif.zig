//! Deterministic, allocation-free `atom_site` CIF source for tests and benchmarks.
//!
//! `GeneratedReader` emits bytes on demand. The complete input is never held in
//! memory, and every generated row has the same width and maximum token sizes.

const std = @import("std");

pub const header =
    "data_generated\n" ++
    "loop_\n" ++
    "_atom_site.id\n" ++
    "_atom_site.type_symbol\n" ++
    "_atom_site.pdbx_PDB_model_num\n" ++
    "_atom_site.label_alt_id\n";

pub const row_byte_count: u64 = 20;
pub const max_row_count: u64 = 999_999_999_999;

pub fn byteCount(row_count: u64) error{Overflow}!u64 {
    return std.math.add(
        u64,
        header.len,
        try std.math.mul(u64, row_count, row_byte_count),
    );
}

pub fn expectedAltlocRows(row_count: u64) u64 {
    // A appears at row offsets 0, 100, ... and B at 50, 150, ... .
    const a_rows = row_count / 100 + @intFromBool(row_count % 100 != 0);
    const b_rows = row_count / 100 + @intFromBool(row_count % 100 > 50);
    return a_rows + b_rows;
}

/// Initialize in final storage: `interface.buffer` points into this value.
pub const GeneratedReader = struct {
    interface: std.Io.Reader,
    storage: [4096]u8,
    row: [row_byte_count]u8,
    row_count: u64,
    row_index: u64 = 0,
    header_offset: usize = 0,
    row_offset: usize = row_byte_count,
    bytes_emitted: u64 = 0,

    pub fn init(self: *GeneratedReader, row_count: u64) void {
        std.debug.assert(row_count <= max_row_count);
        self.* = .{
            .interface = .{
                .vtable = &.{ .stream = stream },
                .buffer = &self.storage,
                .seek = 0,
                .end = 0,
            },
            .storage = undefined,
            .row = undefined,
            .row_count = row_count,
        };
        // The aggregate literal above is allowed to move `self`; assign the
        // self-referential slice only after the value is in final storage.
        self.interface.buffer = &self.storage;
    }

    fn stream(reader: *std.Io.Reader, _: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *GeneratedReader = @alignCast(@fieldParentPtr("interface", reader));
        std.debug.assert(reader.seek == reader.end);
        reader.seek = 0;
        reader.end = 0;

        const destination = limit.slice(self.storage[0..]);
        var written: usize = 0;
        while (written < destination.len) {
            if (self.header_offset < header.len) {
                const count = @min(destination.len - written, header.len - self.header_offset);
                @memcpy(
                    destination[written..][0..count],
                    header[self.header_offset..][0..count],
                );
                self.header_offset += count;
                written += count;
                continue;
            }

            if (self.row_index == self.row_count) break;
            if (self.row_offset == row_byte_count) self.prepareRow();

            const count = @min(destination.len - written, row_byte_count - self.row_offset);
            @memcpy(
                destination[written..][0..count],
                self.row[self.row_offset..][0..count],
            );
            self.row_offset += count;
            written += count;
            if (self.row_offset == row_byte_count) self.row_index += 1;
        }

        if (written == 0) return error.EndOfStream;
        reader.end = written;
        self.bytes_emitted += written;
        // Bytes were made available through Reader.buffer, rather than copied
        // into the caller's Writer.
        return 0;
    }

    fn prepareRow(self: *GeneratedReader) void {
        const model: u8 = if (self.row_index % 2 == 0) 1 else 2;
        const altloc: u8 = switch (self.row_index % 100) {
            0 => 'A',
            50 => 'B',
            else => '.',
        };
        const rendered = std.fmt.bufPrint(
            &self.row,
            "{d:0>12} C {d:0>2} {c}\n",
            .{ self.row_index + 1, model, altloc },
        ) catch unreachable;
        std.debug.assert(rendered.len == row_byte_count);
        self.row_offset = 0;
    }
};

test "generated reader streams a complete fixed-width CIF" {
    var generated: GeneratedReader = undefined;
    generated.init(2);

    var output: [header.len + 2 * row_byte_count]u8 = undefined;
    try generated.interface.readSliceAll(&output);
    try std.testing.expectEqualStrings(header, output[0..header.len]);
    try std.testing.expectEqualStrings("000000000001 C 01 A\n", output[header.len..][0..row_byte_count]);
    try std.testing.expectEqualStrings("000000000002 C 02 .\n", output[header.len + row_byte_count ..]);
    try std.testing.expectError(error.EndOfStream, generated.interface.peekByte());
    try std.testing.expectEqual(try byteCount(2), generated.bytes_emitted);
}

test "altloc expectation has fixed cardinality and exact row count" {
    try std.testing.expectEqual(0, expectedAltlocRows(0));
    try std.testing.expectEqual(1, expectedAltlocRows(1));
    try std.testing.expectEqual(2, expectedAltlocRows(100));
    try std.testing.expectEqual(20, expectedAltlocRows(1_000));
}
