const std = @import("std");

const flate = std.compress.flate;

/// Provisional streaming adapter for a gzip-compressed input reader.
///
/// `GzipReader` owns the bounded DEFLATE history/output window, but not the
/// compressed input reader. Both values must remain at stable addresses for
/// the lifetime of the adapter, so initialize this value in its final storage
/// rather than returning it by value.
pub const GzipReader = struct {
    window: [flate.max_window_len]u8,
    stream_buf: [4096]u8,
    decompressor: flate.Decompress,
    input: *std.Io.Reader,
    crc: std.hash.Crc32,
    bytes_read: u32,
    interface: std.Io.Reader,

    pub fn init(self: *GzipReader, input: *std.Io.Reader) void {
        self.input = input;
        self.decompressor = .init(input, .gzip, &self.window);
        self.crc = std.hash.Crc32.init();
        self.bytes_read = 0;
        self.interface = .{
            .vtable = &.{ .stream = streamImpl },
            .buffer = &self.stream_buf,
            .seek = 0,
            .end = 0,
        };
    }

    /// Returns the uncompressed byte stream. Reads are performed lazily and
    /// do not materialize the complete decompressed input.
    pub fn reader(self: *GzipReader) *std.Io.Reader {
        return &self.interface;
    }

    /// `std.Io.Reader` reports decoder failures as `error.ReadFailed`. This
    /// accessor preserves the underlying flate/gzip reason for diagnostics.
    pub fn failure(self: *const GzipReader) ?flate.Decompress.Error {
        return self.decompressor.err;
    }

    fn streamImpl(r: *std.Io.Reader, w: *std.Io.Writer, limit: std.Io.Limit) std.Io.Reader.StreamError!usize {
        const self: *GzipReader = @alignCast(@fieldParentPtr("interface", r));
        const dest = limit.slice(try w.writableSliceGreedy(1));
        if (dest.len == 0) return 0;
        const n = self.decompressor.reader.readSliceShort(dest) catch return error.ReadFailed;
        if (n == 0) return error.EndOfStream;
        self.crc.update(dest[0..n]);
        self.bytes_read +%= @truncate(n);
        w.advance(n);
        return n;
    }

    /// Validate the member footer (CRC32 + ISIZE) and require physical end of
    /// compressed input. Concatenated members are not yet supported; rejecting
    /// them (and arbitrary trailing bytes) prevents a successful partial
    /// ingestion.
    pub fn finish(self: *GzipReader) !void {
        _ = try self.reader().discardRemaining();
        const meta = self.decompressor.container_metadata.gzip;
        if (self.crc.final() != meta.crc) return error.WrongGzipChecksum;
        if (self.bytes_read != meta.count) return error.WrongGzipSize;
        _ = self.input.takeByte() catch |err| switch (err) {
            error.EndOfStream => return,
            error.ReadFailed => return error.ReadFailed,
        };
        return error.TrailingCompressedData;
    }
};

const cif_text = "data_demo\n_entry.id DEMO\n";

// `gzip.compress(cif_text, mtime=0)`; fixed bytes keep this unit test free of
// a compressor dependency and exercise the reader in small incremental reads.
const cif_text_gzip = [_]u8{
    0x1f, 0x8b, 0x08, 0x00, 0x00, 0x00, 0x00, 0x00, 0x02, 0x03,
    0x4b, 0x49, 0x2c, 0x49, 0x8c, 0x4f, 0x49, 0xcd, 0xcd, 0xe7,
    0x8a, 0x4f, 0xcd, 0x2b, 0x29, 0xaa, 0xd4, 0xcb, 0x4c, 0x51,
    0x70, 0x71, 0xf5, 0xf5, 0xe7, 0x02, 0x00, 0xf9, 0x80, 0xc4,
    0x3f, 0x19, 0x00, 0x00, 0x00,
};

test "gzip reader streams decompressed bytes" {
    var input: std.Io.Reader = .fixed(&cif_text_gzip);
    var gzip: GzipReader = undefined;
    gzip.init(&input);

    var actual: [cif_text.len]u8 = undefined;
    const output = gzip.reader();
    try output.readSliceAll(&actual);
    try std.testing.expectEqualStrings(cif_text, &actual);

    // Reading to the logical end also consumes and validates gzip framing.
    try gzip.finish();
    try std.testing.expectEqual(null, gzip.failure());
}

test "gzip reader exposes a corrupt header" {
    var corrupt = cif_text_gzip;
    corrupt[0] = 0;

    var input: std.Io.Reader = .fixed(&corrupt);
    var gzip: GzipReader = undefined;
    gzip.init(&input);

    try std.testing.expectError(error.ReadFailed, gzip.reader().discardRemaining());
    try std.testing.expectEqual(error.BadGzipHeader, gzip.failure().?);
}

test "gzip reader exposes truncated input" {
    // The DEFLATE body is present, but the gzip footer is incomplete.
    var input: std.Io.Reader = .fixed(cif_text_gzip[0 .. cif_text_gzip.len - 4]);
    var gzip: GzipReader = undefined;
    gzip.init(&input);

    try std.testing.expectError(error.ReadFailed, gzip.reader().discardRemaining());
    try std.testing.expectEqual(error.EndOfStream, gzip.failure().?);
}

test "gzip reader rejects bytes after one complete member" {
    const with_trailing = cif_text_gzip ++ [_]u8{0xaa};
    var input: std.Io.Reader = .fixed(&with_trailing);
    var gzip: GzipReader = undefined;
    gzip.init(&input);

    try std.testing.expectError(error.TrailingCompressedData, gzip.finish());
    try std.testing.expectEqual(null, gzip.failure());
}

test "gzip reader rejects concatenated members instead of dropping the second" {
    const concatenated = cif_text_gzip ++ cif_text_gzip;
    var input: std.Io.Reader = .fixed(&concatenated);
    var gzip: GzipReader = undefined;
    gzip.init(&input);

    try std.testing.expectError(error.TrailingCompressedData, gzip.finish());
    try std.testing.expectEqual(null, gzip.failure());
}

test "gzip reader rejects corrupted CRC32 and ISIZE trailers" {
    var bad_crc = cif_text_gzip;
    bad_crc[bad_crc.len - 8] ^= 0xff;
    var input_crc: std.Io.Reader = .fixed(&bad_crc);
    var gz_crc: GzipReader = undefined;
    gz_crc.init(&input_crc);
    try std.testing.expectError(error.WrongGzipChecksum, gz_crc.finish());

    var bad_size = cif_text_gzip;
    bad_size[bad_size.len - 4] ^= 0xff;
    var input_size: std.Io.Reader = .fixed(&bad_size);
    var gz_size: GzipReader = undefined;
    gz_size.init(&input_size);
    try std.testing.expectError(error.WrongGzipSize, gz_size.finish());
}
