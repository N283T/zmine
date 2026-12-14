//! Bringing a mirror up to date before `zmine sync` (docs/SYNC.md#fetching):
//! `rsync` run as a child process from one of the wwPDB sites' rsync
//! services, or from any rsync source given, into the sync's folder.
//!
//! zmine does not download by itself: rsync already does it well, resumes,
//! and keeps the modification times the sync compares. zmine knows where
//! the sites keep the files, runs rsync with the options a mirror needs, and
//! reads its `--stats` for the record.

const std = @import("std");

/// A wwPDB partner's rsync service for the current archive's layout
/// (`divided/mmCIF/{hash}/{id}.cif.gz`), checked with `rsync --list-only` on
/// 2026-12-14. The hosts and module names are the sites' to change; any
/// other source can be given in full.
pub const Site = struct {
    name: []const u8,
    /// Entry files (`structures/divided/mmCIF/`).
    entries: []const u8,
    /// wwPDB validation reports, one folder per entry.
    validation: []const u8,
};

pub const sites = [_]Site{
    .{
        .name = "pdbj",
        .entries = "rsync://data.pdbj.org/ftp_data/structures/divided/mmCIF/",
        .validation = "rsync://data.pdbj.org/ftp/validation_reports/",
    },
    .{
        .name = "rcsb",
        .entries = "rsync://rsync.rcsb.org:33444/ftp_data/structures/divided/mmCIF/",
        .validation = "rsync://rsync.rcsb.org:33444/ftp/validation_reports/",
    },
    .{
        .name = "pdbe",
        .entries = "rsync://rsync.ebi.ac.uk/pub/databases/pdb/data/structures/divided/mmCIF/",
        .validation = "rsync://rsync.ebi.ac.uk/pub/databases/pdb/validation_reports/",
    },
};

/// Where a sync fetches from: a site by name, an rsync source given in full
/// (`rsync://host[:port]/module/path/` or `host::module/path/`), or an
/// absolute local folder, such as a mirror on a shared drive.
pub const Source = struct {
    /// The name or the source as given, for the record.
    label: []const u8,
    entries: []const u8,
    /// Null for a source given in full, unless one is given for the
    /// reports too.
    validation: ?[]const u8,
};

/// The source `text` names, or null when it is neither a site nor an
/// rsync source.
pub fn resolve(text: []const u8) ?Source {
    for (sites) |site| {
        if (std.ascii.eqlIgnoreCase(text, site.name)) return .{ .label = site.name, .entries = site.entries, .validation = site.validation };
    }
    if (isRsyncSource(text)) return .{ .label = text, .entries = text, .validation = null };
    return null;
}

pub fn isRsyncSource(text: []const u8) bool {
    if (std.mem.startsWith(u8, text, "/")) return true;
    if (std.mem.startsWith(u8, text, "rsync://")) return text.len > "rsync://".len;
    const at = std.mem.indexOf(u8, text, "::") orelse return false;
    return at > 0 and std.mem.indexOfAny(u8, text[0..at], "/ ") == null;
}

/// Which files of a source are mirrored.
pub const Filter = enum {
    /// Everything: the entry folders hold entry files only.
    all,
    /// The PDBx/mmCIF validation reports only, of the many files each
    /// entry's folder has (PDF, XML, images): what `--validation` reads.
    validation_cif,
};

pub const Options = struct {
    /// The rsync program.
    rsync: []const u8 = "rsync",
    source: []const u8,
    /// The local folder, absolute.
    destination: []const u8,
    filter: Filter = .all,
    dry_run: bool = false,
    /// Appended after zmine's own options, so that they can add to them
    /// (`--bwlimit=20m`, `-z`, `--checksum`).
    extra: []const []const u8 = &.{},
};

/// The command line, without the program.
pub fn arguments(arena: std.mem.Allocator, options: Options) ![]const []const u8 {
    var list: std.ArrayListUnmanaged([]const u8) = .empty;
    // -r -l -p -t as `-a` without owners, groups and devices, which a
    // mirror does not need; -t keeps the times the sync compares.
    try list.appendSlice(arena, &.{ "-rlpt", "--delete", "--stats", "--no-motd" });
    if (options.dry_run) try list.append(arena, "--dry-run");
    switch (options.filter) {
        .all => {},
        .validation_cif => try list.appendSlice(arena, &.{
            "--prune-empty-dirs",
            "--include=*/",
            "--include=*_validation.cif.gz",
            "--exclude=*",
        }),
    }
    try list.appendSlice(arena, options.extra);
    const source = if (std.mem.endsWith(u8, options.source, "/")) options.source else try std.mem.concat(arena, u8, &.{ options.source, "/" });
    const destination = if (std.mem.endsWith(u8, options.destination, "/")) options.destination else try std.mem.concat(arena, u8, &.{ options.destination, "/" });
    try list.appendSlice(arena, &.{ source, destination });
    return list.toOwnedSlice(arena);
}

/// What rsync's `--stats` says it did (or, with `--dry-run`, would do).
pub const Stats = struct {
    /// Regular files sent: new and changed.
    files: u64 = 0,
    /// Of those, new.
    created: u64 = 0,
    deleted: u64 = 0,
    /// The size of the files sent, before rsync's own delta and compression.
    bytes: u64 = 0,
};

pub fn parseStats(text: []const u8) Stats {
    var stats: Stats = .{};
    // macOS's own rsync, openrsync, writes `Number of files transferred:`
    // and no created or deleted counts; rsync 3 writes both lines.
    var any_files: ?u64 = null;
    var regular = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (std.mem.startsWith(u8, line, "Number of files transferred:")) {
            any_files = firstNumber(line);
        } else if (std.mem.startsWith(u8, line, "Number of regular files transferred:")) {
            stats.files = firstNumber(line);
            regular = true;
        } else if (std.mem.startsWith(u8, line, "Number of created files:")) {
            stats.created = regularOrFirst(line);
        } else if (std.mem.startsWith(u8, line, "Number of deleted files:")) {
            stats.deleted = regularOrFirst(line);
        } else if (std.mem.startsWith(u8, line, "Total transferred file size:")) {
            stats.bytes = firstNumber(line);
        }
    }
    if (!regular) if (any_files) |count| {
        stats.files = count;
    };
    return stats;
}

/// `Number of created files: 14,239 (reg: 14,052, dir: 187)` gives 14,052.
fn regularOrFirst(line: []const u8) u64 {
    if (std.mem.indexOf(u8, line, "reg: ")) |at| return firstNumber(line[at..]);
    return firstNumber(line);
}

/// The first number in `line`, its thousands separators dropped.
fn firstNumber(line: []const u8) u64 {
    var value: u64 = 0;
    var seen = false;
    for (line) |c| {
        if (std.ascii.isDigit(c)) {
            value = value *| 10 +| (c - '0');
            seen = true;
        } else if (c == ',' and seen) {
            continue;
        } else if (seen) break;
    }
    return value;
}

pub const Outcome = union(enum) {
    done: Stats,
    /// rsync could not be started: not installed, or not at the path given.
    not_found,
    /// rsync stopped with this code; what it changed so far stays.
    failed: u8,
    /// Stopped by a signal, as Ctrl-C or the operations page's Stop do.
    interrupted,
};

/// Exit codes after which the mirror is as good as rsync could make it:
/// 0, and 24, files that vanished on the server while it was being read,
/// which happens while the archive is updated and is fetched next time.
pub fn isUsable(code: u8) bool {
    return code == 0 or code == 24;
}

/// The words rsync's man page gives its exit codes, for a report.
pub fn describe(code: u8) []const u8 {
    return switch (code) {
        1 => "syntax or usage error",
        2 => "protocol incompatibility",
        3 => "errors selecting input/output files",
        5 => "error starting the client-server protocol",
        10 => "error in socket I/O (the host could not be reached)",
        11 => "error in file I/O",
        12 => "error in the rsync protocol data stream",
        20 => "it received SIGUSR1 or SIGINT",
        23 => "some files could not be transferred",
        24 => "some files vanished on the server before they were transferred",
        30 => "timeout in data send or receive",
        35 => "timeout waiting for the daemon connection",
        else => "see rsync's manual",
    };
}

/// Run rsync with `options`. Its output, which with zmine's options alone
/// is the `--stats` summary, is passed on to this process's standard error
/// (so that `--info=progress2` or `-v` among the extra options show there)
/// and its end kept and read for the figures; its errors go to standard
/// error directly.
pub fn run(gpa: std.mem.Allocator, io: std.Io, options: Options, environ: ?*const std.process.Environ.Map) !Outcome {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const rest = try arguments(arena, options);
    const argv = try arena.alloc([]const u8, rest.len + 1);
    argv[0] = options.rsync;
    @memcpy(argv[1..], rest);

    var child = std.process.spawn(io, .{
        .argv = argv,
        .environ_map = environ,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .inherit,
    }) catch |err| switch (err) {
        error.FileNotFound, error.AccessDenied => return .not_found,
        else => |e| return e,
    };
    var tail: [64 * 1024]u8 = undefined;
    var kept: usize = 0;
    var buffer: [16 * 1024]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(io, &buffer);
    while (true) {
        const chunk = reader.interface.peekGreedy(1) catch |err| switch (err) {
            error.EndOfStream => break,
            error.ReadFailed => break,
        };
        // Keep the last `tail.len` bytes.
        if (chunk.len >= tail.len) {
            @memcpy(&tail, chunk[chunk.len - tail.len ..]);
            kept = tail.len;
        } else {
            const room = tail.len - kept;
            if (chunk.len > room) {
                const drop = chunk.len - room;
                std.mem.copyForwards(u8, tail[0 .. kept - drop], tail[drop..kept]);
                kept -= drop;
            }
            @memcpy(tail[kept..][0..chunk.len], chunk);
            kept += chunk.len;
        }
        std.Io.File.stderr().writeStreamingAll(io, chunk) catch {};
        reader.interface.toss(chunk.len);
    }
    const term = try child.wait(io);
    return switch (term) {
        .exited => |code| if (isUsable(code)) .{ .done = parseStats(tail[0..kept]) } else if (code == 20) .interrupted else .{ .failed = code },
        .signal => .interrupted,
        else => .{ .failed = 255 },
    };
}

const testing = std.testing;

test "a site is named, or a source given in full" {
    try testing.expectEqualStrings("rsync://data.pdbj.org/ftp_data/structures/divided/mmCIF/", resolve("pdbj").?.entries);
    try testing.expectEqualStrings("rcsb", resolve("RCSB").?.label);
    try testing.expect(resolve("pdbe").?.validation != null);
    const given = resolve("rsync://mirror.example/pdb/mmCIF/").?;
    try testing.expectEqualStrings("rsync://mirror.example/pdb/mmCIF/", given.entries);
    try testing.expectEqual(@as(?[]const u8, null), given.validation);
    try testing.expect(resolve("host::module/path") != null);
    try testing.expectEqual(@as(?Source, null), resolve("pdbx"));
    try testing.expectEqualStrings("/shared/mmCIF", resolve("/shared/mmCIF").?.entries);
    try testing.expectEqual(@as(?Source, null), resolve("relative/folder"));
    try testing.expectEqual(@as(?Source, null), resolve("::module"));
    try testing.expectEqual(@as(?Source, null), resolve("rsync://"));
}

test "rsync is asked to mirror, keep times, and report" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const plain = try arguments(arena.allocator(), .{ .source = "rsync://h/m", .destination = "/data/pdb" });
    try testing.expectEqualStrings("-rlpt", plain[0]);
    try testing.expectEqualStrings("--delete", plain[1]);
    try testing.expectEqualStrings("rsync://h/m/", plain[plain.len - 2]);
    try testing.expectEqualStrings("/data/pdb/", plain[plain.len - 1]);
    const reports = try arguments(arena.allocator(), .{
        .source = "rsync://h/v/",
        .destination = "/data/v/",
        .filter = .validation_cif,
        .dry_run = true,
        .extra = &.{"--bwlimit=20m"},
    });
    var saw: struct { dry: bool = false, include: bool = false, extra_after_filter: bool = false } = .{};
    for (reports, 0..) |argument, index| {
        if (std.mem.eql(u8, argument, "--dry-run")) saw.dry = true;
        if (std.mem.eql(u8, argument, "--include=*_validation.cif.gz")) saw.include = true;
        if (std.mem.eql(u8, argument, "--bwlimit=20m")) saw.extra_after_filter = std.mem.eql(u8, reports[index - 1], "--exclude=*");
    }
    try testing.expect(saw.dry and saw.include and saw.extra_after_filter);
}

test "the figures come from rsync's summary" {
    const summary =
        \\Number of files: 265,347 (reg: 264,050, dir: 1,297)
        \\Number of created files: 14,239 (reg: 14,052, dir: 187)
        \\Number of deleted files: 61 (reg: 61)
        \\Number of regular files transferred: 34,316
        \\Total file size: 94,062,635,033 bytes
        \\Total transferred file size: 19,805,086,709 bytes
        \\Literal data: 0 bytes
    ;
    const stats = parseStats(summary);
    try testing.expectEqual(@as(u64, 34_316), stats.files);
    try testing.expectEqual(@as(u64, 14_052), stats.created);
    try testing.expectEqual(@as(u64, 61), stats.deleted);
    try testing.expectEqual(@as(u64, 19_805_086_709), stats.bytes);
    try testing.expectEqual(@as(u64, 0), parseStats("Number of deleted files: 0").deleted);
    // openrsync, macOS's rsync: files and bytes, no created or deleted.
    const open = parseStats(
        \\Number of files: 5
        \\Number of files transferred: 2
        \\Total file size: 44495 B
        \\Total transferred file size: 44495 B
    );
    try testing.expectEqual(Stats{ .files = 2, .created = 0, .deleted = 0, .bytes = 44495 }, open);
}

test "a missing rsync is said, not raised" {
    const outcome = try run(testing.allocator, testing.io, .{ .rsync = "/nonexistent/rsync", .source = "rsync://h/m/", .destination = "/tmp/x" }, null);
    try testing.expect(outcome == .not_found);
}

test "rsync's codes that leave a usable mirror" {
    try testing.expect(isUsable(0) and isUsable(24));
    try testing.expect(!isUsable(23) and !isUsable(10));
}
