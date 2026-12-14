//! Pictures of entries for `zmine serve`, drawn by zdepict from the file
//! each entry was loaded from, as PNG with a transparent background.
//!
//! A picture is drawn when it is first asked for. With `--picture-cache`
//! it is kept on disk, one folder per entry, under a name that changes
//! with the source file and with how pictures are drawn, so that a sync
//! that replaces the file, or a new zdepict, draws it again.

const std = @import("std");
const zdepict = @import("zdepict");
const build_options = @import("build_options");

/// Changes whenever pictures would come out differently: the zdepict
/// commit pinned in `build.zig.zon`, or the version of the options below,
/// the number after the slash. Cached pictures under another name are
/// drawn again.
pub const renderer = "zdepict-" ++ build_options.zdepict_commit ++ "/1";

/// A source file larger than this, as stored, is not drawn: it is read
/// whole and decompressed into memory.
pub const max_source_bytes: u64 = 512 * 1024 * 1024;

pub const Size = enum {
    /// Search results and lists.
    thumb,
    /// The head of an entry page.
    large,

    pub fn dimensions(self: Size) [2]u32 {
        return switch (self) {
            .thumb => .{ 320, 240 },
            .large => .{ 960, 720 },
        };
    }
};

pub const Drawing = union(enum) {
    png: []u8,
    failure: []const u8,
};

/// Draw `raw`, the bytes of a structure file as stored (gzip and Zstandard
/// are read too), at `size`. The first biological assembly is drawn where
/// the file has one, else the deposited coordinates. The PNG is allocated
/// from `out`; the work is done in `gpa` and freed before returning.
pub fn draw(gpa: std.mem.Allocator, out: std.mem.Allocator, raw: []const u8, size: Size) !Drawing {
    return drawWith(gpa, out, raw, size, "1");
}

/// Draw `sdf`, one compound in 3D as an SDF, at `size`, as zdepict draws a
/// small molecule: balls and sticks, without hydrogens.
pub fn drawCompound(gpa: std.mem.Allocator, out: std.mem.Allocator, sdf: []const u8, size: Size) !Drawing {
    return drawWith(gpa, out, sdf, size, null);
}

fn drawWith(gpa: std.mem.Allocator, out: std.mem.Allocator, raw: []const u8, size: Size, assembly: ?[]const u8) !Drawing {
    const source = zdepict.input.decode(gpa, raw) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .failure = "the file cannot be decompressed" },
    };
    defer gpa.free(source);

    const wh = size.dimensions();
    var options: zdepict.Options = .{ .format = .png, .width = wh[0], .height = wh[1], .assembly = assembly };
    var loaded = zdepict.load(gpa, source, options) catch |err| switch (err) {
        error.AssemblyNotFound, error.BadAssembly => retry: {
            options.assembly = null;
            break :retry zdepict.load(gpa, source, options) catch |again| return failure(again);
        },
        else => return failure(err),
    };
    defer loaded.deinit();

    var png: std.Io.Writer.Allocating = .init(out);
    errdefer png.deinit();
    _ = zdepict.write(gpa, &loaded, &png.writer, options) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
    };
    return .{ .png = try png.toOwnedSlice() };
}

fn failure(err: zdepict.LoadError) error{OutOfMemory}!Drawing {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.NoCoordinates => .{ .failure = "the entry has no coordinates to draw" },
        else => .{ .failure = "the file cannot be read as a structure" },
    };
}

/// What names one picture: the source file as it is now and how it is
/// drawn. Also the picture's ETag.
pub fn key(source_path: []const u8, stat_size: u64, mtime_ns: i96, size: Size) u64 {
    var hasher = std.hash.Wyhash.init(0);
    hasher.update(renderer);
    hasher.update(&.{0});
    hasher.update(@tagName(size));
    hasher.update(&.{0});
    hasher.update(source_path);
    hasher.update(&.{0});
    hasher.update(std.mem.asBytes(&stat_size));
    const mtime: i128 = mtime_ns;
    hasher.update(std.mem.asBytes(&mtime));
    return hasher.final();
}

/// `{size}-{key}.png`, the name of a picture inside its entry's folder.
pub fn fileName(buffer: []u8, size: Size, picture_key: u64) []const u8 {
    return std.fmt.bufPrint(buffer, "{s}-{x:0>16}.png", .{ @tagName(size), picture_key }) catch unreachable;
}

/// The cached picture, or null when there is none.
pub fn readCached(io: std.Io, arena: std.mem.Allocator, cache: std.Io.Dir, pdbid: []const u8, name: []const u8) ?[]u8 {
    var entry_dir = cache.openDir(io, pdbid, .{}) catch return null;
    defer entry_dir.close(io);
    return entry_dir.readFileAlloc(io, name, arena, .limited(64 * 1024 * 1024)) catch null;
}

/// Keep `png` as `name` in the entry's folder, replacing the pictures of
/// the same size drawn from an older file or by an older renderer. A
/// failure only means the picture is drawn again next time.
pub fn writeCached(io: std.Io, cache: std.Io.Dir, pdbid: []const u8, size: Size, name: []const u8, png: []const u8) !void {
    try cache.createDirPath(io, pdbid);
    var entry_dir = try cache.openDir(io, pdbid, .{ .iterate = true });
    defer entry_dir.close(io);

    var stale: [8][std.Io.Dir.max_name_bytes]u8 = undefined;
    var stale_len: [8]usize = undefined;
    var stale_count: usize = 0;
    var iterator = entry_dir.iterate();
    while (try iterator.next(io)) |found| {
        if (stale_count == stale.len) break;
        if (std.mem.eql(u8, found.name, name)) continue;
        if (!std.mem.startsWith(u8, found.name, @tagName(size)) or found.name.len <= @tagName(size).len or
            found.name[@tagName(size).len] != '-') continue;
        @memcpy(stale[stale_count][0..found.name.len], found.name);
        stale_len[stale_count] = found.name.len;
        stale_count += 1;
    }
    for (stale[0..stale_count], stale_len[0..stale_count]) |*buffer, len| entry_dir.deleteFile(io, buffer[0..len]) catch {};

    // Written beside, then renamed, so that a reader never sees half of it.
    var temporary_buffer: [std.Io.Dir.max_name_bytes]u8 = undefined;
    var random: [8]u8 = undefined;
    io.random(&random);
    const temporary = try std.fmt.bufPrint(&temporary_buffer, ".{s}.{x}", .{ name, std.mem.readInt(u64, &random, .little) });
    try entry_dir.writeFile(io, .{ .sub_path = temporary, .data = png });
    entry_dir.rename(temporary, entry_dir, name, io) catch |err| {
        entry_dir.deleteFile(io, temporary) catch {};
        return err;
    };
}

const testing = std.testing;

fn fixture(io: std.Io, gpa: std.mem.Allocator, name: []const u8) ![]u8 {
    const path = try std.fs.path.join(gpa, &.{ "tests/fixtures/pdb", name });
    defer gpa.free(path);
    return std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(64 * 1024 * 1024));
}

test "an entry is drawn as a PNG of the asked size" {
    const gpa = testing.allocator;
    const raw = try fixture(testing.io, gpa, "1crn.cif.gz");
    defer gpa.free(raw);
    const drawing = try draw(gpa, gpa, raw, .thumb);
    const png = drawing.png;
    defer gpa.free(png);
    try testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png[0..8]);
    try testing.expectEqual(@as(u32, 320), std.mem.readInt(u32, png[16..20], .big));
    try testing.expectEqual(@as(u32, 240), std.mem.readInt(u32, png[20..24], .big));
}

test "the same file draws the same bytes" {
    const gpa = testing.allocator;
    const raw = try fixture(testing.io, gpa, "1ubq.cif.gz");
    defer gpa.free(raw);
    const first = (try draw(gpa, gpa, raw, .thumb)).png;
    defer gpa.free(first);
    const second = (try draw(gpa, gpa, raw, .thumb)).png;
    defer gpa.free(second);
    try testing.expectEqualSlices(u8, first, second);
}

test "a compound is drawn from an SDF" {
    const gpa = testing.allocator;
    const sdf =
        \\ethanol
        \\  zmine
        \\
        \\  3  2  0  0  0  0  0  0  0  0999 V2000
        \\   -0.9000    0.0000    0.0000 C   0  0  0  0  0  0  0  0  0  0  0  0
        \\    0.5000    0.0000    0.0000 C   0  0  0  0  0  0  0  0  0  0  0  0
        \\    1.1000    1.2000    0.0000 O   0  0  0  0  0  0  0  0  0  0  0  0
        \\  1  2  1  0
        \\  2  3  1  0
        \\M  END
        \\$$$$
        \\
    ;
    const drawing = try drawCompound(gpa, gpa, sdf, .thumb);
    const png = drawing.png;
    defer gpa.free(png);
    try testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n", png[0..8]);
}

test "what is not a structure is a failure, not an error" {
    const gpa = testing.allocator;
    const drawing = try draw(gpa, gpa, "data_x\n_entry.id X\n", .thumb);
    try testing.expect(drawing == .failure);
}

test "the key follows the file and the size" {
    const a = key("/m/1crn.cif.gz", 100, 5, .thumb);
    try testing.expectEqual(a, key("/m/1crn.cif.gz", 100, 5, .thumb));
    try testing.expect(a != key("/m/1crn.cif.gz", 101, 5, .thumb));
    try testing.expect(a != key("/m/1crn.cif.gz", 100, 6, .thumb));
    try testing.expect(a != key("/m/1crn.cif.gz", 100, 5, .large));
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("thumb-00000000000000ff.png", fileName(&buffer, .thumb, 0xff));
}

test "a new picture replaces the older ones of its size only" {
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try writeCached(io, tmp.dir, "1crn", .thumb, "thumb-1.png", "old");
    try writeCached(io, tmp.dir, "1crn", .large, "large-1.png", "big");
    try writeCached(io, tmp.dir, "1crn", .thumb, "thumb-2.png", "new");
    const arena_state = testing.allocator;
    const got = readCached(io, arena_state, tmp.dir, "1crn", "thumb-2.png").?;
    defer arena_state.free(got);
    try testing.expectEqualStrings("new", got);
    try testing.expectEqual(@as(?[]u8, null), readCached(io, arena_state, tmp.dir, "1crn", "thumb-1.png"));
    const kept = readCached(io, arena_state, tmp.dir, "1crn", "large-1.png").?;
    defer arena_state.free(kept);
    try testing.expectEqualStrings("big", kept);
}
