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
    decompressor: flate.Decompress,

    pub fn init(self: *GzipReader, input: *std.Io.Reader) void {
        self.decompressor = .init(input, .gzip, &self.window);
    }

    /// Returns the uncompressed byte stream. Reads are performed lazily and
    /// do not materialize the complete decompressed input.
    pub fn reader(self: *GzipReader) *std.Io.Reader {
        return &self.decompressor.reader;
    }

    /// `std.Io.Reader` reports decoder failures as `error.ReadFailed`. This
    /// accessor preserves the underlying flate/gzip reason for diagnostics.
    pub fn failure(self: *const GzipReader) ?flate.Decompress.Error {
        return self.decompressor.err;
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
    try std.testing.expectEqual(0, try output.discardRemaining());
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
