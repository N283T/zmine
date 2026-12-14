//! `zmine sync DIR`: make an entry schema match the entry files under a
//! local mirror directory.
//!
//! The directory is walked for entry files of the current archive
//! (`1abc.cif.gz`) and of the wwPDB beta archive (`pdb_00001abc.cif.gz`).
//! Each file is compared with the file its entry was last loaded from
//! (`zmine_block_source`): an entry with no stored block is added, one whose
//! file path, size, or modification time differs is loaded again, one whose
//! file is unchanged is left alone, and one loaded from under DIR whose file
//! is gone is removed. Entries loaded from elsewhere are left alone. The
//! output is written for people first; `--json` writes one JSON document.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const batch = @import("batch.zig");
const input = @import("input.zig");
const cancel = @import("cancel.zig");
const fetch = @import("fetch.zig");
const pdb_id = zmine.pdb_id;
const Selection = zmine.category.Selection;

/// An entry file found under the root.
pub const Candidate = struct {
    key: []const u8,
    /// Absolute.
    path: []const u8,
    size: u64,
    modified_us: i64,
    /// Named with the extended PDB ID, as in the beta archive.
    extended_name: bool,
    /// The files a load would merge into the entry (its validation report,
    /// its plus file), ordered by role and path.
    extras: []const zmine.postgres.StoredExtra = &.{},
};

/// The entry ID a file name gives, if the name is that of an entry file:
/// an ID in either form followed by `.cif` or `.cif.gz`, in any letter case.
/// Returns the stem; borrowed from `name`.
pub fn entryStem(name: []const u8) ?[]const u8 {
    const stem = if (std.ascii.endsWithIgnoreCase(name, ".cif.gz"))
        name[0 .. name.len - ".cif.gz".len]
    else if (std.ascii.endsWithIgnoreCase(name, ".cif"))
        name[0 .. name.len - ".cif".len]
    else
        return null;
    if (pdb_id.isLegacy(stem) or pdb_id.isExtended(stem)) return stem;
    return null;
}

pub const Scan = struct {
    arena: std.heap.ArenaAllocator,
    /// One file per entry key, ordered by key.
    candidates: []Candidate,
    /// Files skipped because another file of the same entry was chosen.
    duplicates: []Candidate,

    pub fn deinit(self: *Scan) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

/// Walk `root`, an absolute normalized directory path. Symbolic links are
/// not followed.
pub fn scan(gpa: std.mem.Allocator, io: std.Io, root: []const u8) !Scan {
    var arena = std.heap.ArenaAllocator.init(gpa);
    errdefer arena.deinit();
    const allocator = arena.allocator();

    var dir = try std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true });
    defer dir.close(io);
    var walker = try dir.walk(gpa);
    defer walker.deinit();

    var found: std.ArrayListUnmanaged(Candidate) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.kind != .file) continue;
        const stem = entryStem(entry.basename) orelse continue;
        const stat = try entry.dir.statFile(io, entry.basename, .{});
        const ids = try pdb_id.fromName(allocator, stem);
        try found.append(allocator, .{
            .key = ids.key,
            .path = try std.fs.path.join(allocator, &.{ root, entry.path }),
            .size = stat.size,
            .modified_us = std.math.cast(i64, @divFloor(stat.mtime.nanoseconds, std.time.ns_per_us)) orelse
                return error.ValueOutOfRange,
            .extended_name = pdb_id.isExtended(stem),
        });
    }
    const chosen = try chooseCandidates(allocator, found.items);
    return .{ .arena = arena, .candidates = chosen.candidates, .duplicates = chosen.duplicates };
}

fn candidateOrder(_: void, a: Candidate, b: Candidate) bool {
    return switch (std.mem.order(u8, a.key, b.key)) {
        .lt => true,
        .gt => false,
        // Within one entry the beta-archive file comes first, then the
        // smallest path.
        .eq => if (a.extended_name != b.extended_name)
            a.extended_name
        else
            std.mem.lessThan(u8, a.path, b.path),
    };
}

const Chosen = struct {
    candidates: []Candidate,
    duplicates: []Candidate,
};

/// Keep the first file of each entry in `candidateOrder`. `found` is
/// reordered.
fn chooseCandidates(allocator: std.mem.Allocator, found: []Candidate) !Chosen {
    std.mem.sort(Candidate, found, {}, candidateOrder);
    var chosen: std.ArrayListUnmanaged(Candidate) = .empty;
    var duplicates: std.ArrayListUnmanaged(Candidate) = .empty;
    for (found) |candidate| {
        if (chosen.items.len != 0 and std.mem.eql(u8, chosen.items[chosen.items.len - 1].key, candidate.key)) {
            try duplicates.append(allocator, candidate);
        } else {
            try chosen.append(allocator, candidate);
        }
    }
    return .{
        .candidates = try chosen.toOwnedSlice(allocator),
        .duplicates = try duplicates.toOwnedSlice(allocator),
    };
}

pub const Change = enum { add, update, unchanged };

/// What tells a stored entry from its file (`--compare`). An entry whose
/// file differs in none of the compared properties is unchanged.
pub const Compare = struct {
    /// The file is at the path the entry was loaded from.
    path: bool = true,
    size: bool = true,
    /// The modification time, to the microsecond.
    time: bool = true,
    /// The files merged into the entry (validation report, plus file),
    /// compared by the same properties.
    merged: bool = true,

    pub const names = [_][]const u8{ "path", "size", "time", "merged" };

    /// A comma-separated list of `names`; null for anything else or an
    /// empty list.
    pub fn parse(text: []const u8) ?Compare {
        var result: Compare = .{ .path = false, .size = false, .time = false, .merged = false };
        var any = false;
        var parts = std.mem.splitScalar(u8, text, ',');
        while (parts.next()) |raw| {
            const part = std.mem.trim(u8, raw, " ");
            inline for (names) |name| {
                if (std.mem.eql(u8, part, name)) {
                    @field(result, name) = true;
                    any = true;
                    break;
                }
            } else return null;
        }
        return if (any) result else null;
    }

    /// The list `parse` reads, as the record keeps it.
    pub fn list(self: Compare, buffer: []u8) []const u8 {
        var writer: std.Io.Writer = .fixed(buffer);
        var first = true;
        inline for (names) |name| {
            if (@field(self, name)) {
                if (!first) writer.writeByte(',') catch unreachable;
                writer.writeAll(name) catch unreachable;
                first = false;
            }
        }
        return writer.buffered();
    }

    fn same(self: Compare, known: zmine.postgres.StoredSource, candidate: Candidate) bool {
        if (self.path and !(known.path != null and std.mem.eql(u8, known.path.?, candidate.path))) return false;
        if (self.size and !(known.size != null and known.size.? == @as(i64, @intCast(candidate.size)))) return false;
        if (self.time and !(known.modified_us != null and known.modified_us.? == candidate.modified_us)) return false;
        if (self.merged and !self.sameExtras(known.extras, candidate.extras)) return false;
        return true;
    }

    fn sameExtras(self: Compare, a: []const zmine.postgres.StoredExtra, b: []const zmine.postgres.StoredExtra) bool {
        if (a.len != b.len) return false;
        for (a, b) |left, right| {
            if (!std.mem.eql(u8, left.role, right.role)) return false;
            if (self.path and !std.mem.eql(u8, left.path, right.path)) return false;
            if (self.size and left.size != right.size) return false;
            if (self.time and left.modified_us != right.modified_us) return false;
        }
        return true;
    }
};

pub const Plan = struct {
    /// Parallel to `Scan.candidates`.
    changes: []Change,
    /// Stored blocks loaded from under the root whose file is gone.
    removals: []const zmine.postgres.StoredSource,
    add_count: usize = 0,
    update_count: usize = 0,
    unchanged_count: usize = 0,
    /// Stored blocks loaded from under the root, removed or not.
    under_root: usize = 0,
};

/// Whether `path` is inside the directory `root`.
pub fn isUnder(root: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, root)) return false;
    if (root.len != 0 and root[root.len - 1] == '/') return path.len > root.len;
    return path.len > root.len and path[root.len] == '/';
}

/// Compare the scan with the stored blocks; both are ordered by key.
/// With `reload_all` every entry that is found is loaded again, whatever
/// `compare` says.
pub fn plan(
    allocator: std.mem.Allocator,
    root: []const u8,
    candidates: []const Candidate,
    stored: []const zmine.postgres.StoredSource,
    compare: Compare,
    reload_all: bool,
) !Plan {
    const changes = try allocator.alloc(Change, candidates.len);
    var removals: std.ArrayListUnmanaged(zmine.postgres.StoredSource) = .empty;
    var result: Plan = .{ .changes = changes, .removals = &.{} };
    var s: usize = 0;
    for (candidates, changes) |candidate, *change| {
        while (s < stored.len and std.mem.lessThan(u8, stored[s].key, candidate.key)) : (s += 1) {
            try noteStoredOnly(allocator, root, stored[s], &removals, &result);
        }
        if (s < stored.len and std.mem.eql(u8, stored[s].key, candidate.key)) {
            const known = stored[s];
            if (known.path) |path| {
                if (isUnder(root, path)) result.under_root += 1;
            }
            change.* = if (!reload_all and compare.same(known, candidate)) .unchanged else .update;
            s += 1;
        } else {
            change.* = .add;
        }
        switch (change.*) {
            .add => result.add_count += 1,
            .update => result.update_count += 1,
            .unchanged => result.unchanged_count += 1,
        }
    }
    while (s < stored.len) : (s += 1) try noteStoredOnly(allocator, root, stored[s], &removals, &result);
    result.removals = try removals.toOwnedSlice(allocator);
    return result;
}

/// The files a load of `candidate` would merge into its entry, found the
/// way `input.zig` finds them.
fn expectedExtras(
    arena: std.mem.Allocator,
    io: std.Io,
    candidate: Candidate,
    plus_directory: ?[]const u8,
    validation_directory: ?[]const u8,
    want_validation: bool,
) ![]const zmine.postgres.StoredExtra {
    var extras: std.ArrayListUnmanaged(zmine.postgres.StoredExtra) = .empty;
    if (plus_directory) |directory| {
        const path = try arena.print("{s}/{s}-plus.json.gz", .{ directory, candidate.key });
        if (try statExtra(arena, io, path, "plus")) |extra| try extras.append(arena, extra);
    }
    if (want_validation) {
        const ids = try pdb_id.fromName(arena, candidate.key);
        if (try input.validationPathAlloc(arena, io, candidate.path, ids.key, ids.extended, validation_directory)) |path| {
            if (try statExtra(arena, io, path, "validation")) |extra| try extras.append(arena, extra);
        }
    }
    std.mem.sort(zmine.postgres.StoredExtra, extras.items, {}, zmine.postgres.StoredExtra.lessThan);
    return extras.items;
}

fn statExtra(arena: std.mem.Allocator, io: std.Io, path: []const u8, role: []const u8) !?zmine.postgres.StoredExtra {
    const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound, error.NotDir => return null,
        else => return err,
    };
    if (stat.kind != .file) return null;
    return .{
        .role = role,
        .path = try input.absolutePath(arena, io, path),
        .size = std.math.cast(i64, stat.size) orelse return error.ValueOutOfRange,
        .modified_us = try zmine.postgres.microseconds(stat.mtime.nanoseconds),
    };
}

fn noteStoredOnly(
    allocator: std.mem.Allocator,
    root: []const u8,
    known: zmine.postgres.StoredSource,
    removals: *std.ArrayListUnmanaged(zmine.postgres.StoredSource),
    result: *Plan,
) !void {
    const path = known.path orelse return;
    if (!isUnder(root, path)) return;
    result.under_root += 1;
    try removals.append(allocator, known);
}

/// More removals than this need `--allow-many-removals`: a sync against an
/// empty or wrong directory must not empty the database.
pub fn removalLimit(under_root: usize) usize {
    return @max(100, under_root / 20);
}

pub const Request = struct {
    root: []const u8,
    profile_name: []const u8,
    jobs: usize,
    dry_run: bool,
    json: bool,
    keep_removed: bool,
    allow_many_removals: bool,
    plus_directory: ?[]const u8,
    validation_directory: ?[]const u8,
    compare: Compare = .{},
    reload_all: bool = false,
    /// Bring the folder up to date with rsync first.
    fetch: ?Fetch = null,
};

pub const Fetch = struct {
    source: fetch.Source,
    /// The reports' source, in place of the site's.
    validation_source: ?[]const u8 = null,
    rsync: []const u8 = "rsync",
    rsync_args: []const []const u8 = &.{},
    /// The environment rsync runs in; null for this process's.
    environ: ?*const std.process.Environ.Map = null,
};

const Fetched = struct {
    source: []const u8,
    entries: fetch.Stats,
    validation: ?fetch.Stats,
};

pub const Exit = struct {
    pub const success: u8 = 0;
    pub const internal: u8 = 1;
    pub const usage_error: u8 = 2;
    pub const input_error: u8 = 3;
    pub const data_error: u8 = 4;
    pub const database_error: u8 = 5;
};

const Failure = struct {
    key: []const u8,
    path: []const u8,
    reason: []const u8,
    exit_code: u8,
};

/// Output for people, or JSON.
const Report = struct {
    io: std.Io,
    json: bool,

    fn say(self: Report, comptime format: []const u8, args: anytype) !void {
        if (self.json) return;
        var buffer: [4096]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, format, args) catch return error.OutputTooLong;
        try std.Io.File.stdout().writeStreamingAll(self.io, text);
    }

    fn progress(self: Report, comptime format: []const u8, args: anytype) !void {
        var buffer: [512]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, format, args) catch return;
        try std.Io.File.stderr().writeStreamingAll(self.io, text);
    }
};

/// `1234567` as `1,234,567`.
const Count = struct {
    value: usize,

    pub fn format(self: Count, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        var digits: [32]u8 = undefined;
        const text = std.fmt.bufPrint(&digits, "{d}", .{self.value}) catch unreachable;
        for (text, 0..) |digit, index| {
            if (index != 0 and (text.len - index) % 3 == 0) try writer.writeByte(',');
            try writer.writeByte(digit);
        }
    }
};

fn count(value: usize) Count {
    return .{ .value = value };
}

const Duration = struct {
    ns: i96,

    pub fn format(self: Duration, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const seconds: u64 = @intCast(@max(0, @divFloor(self.ns, std.time.ns_per_s)));
        if (seconds < 60) return writer.print("{d} s", .{seconds});
        if (seconds < 3600) return writer.print("{d} min {d} s", .{ seconds / 60, seconds % 60 });
        return writer.print("{d} h {d} min", .{ seconds / 3600, seconds / 60 % 60 });
    }
};

/// Run a sync on an open connection whose target schema has been created
/// with `selection` and the entry layout.
pub fn run(
    gpa: std.mem.Allocator,
    io: std.Io,
    conn: *pg.Conn,
    request: Request,
    selection: *const Selection,
) !u8 {
    const report: Report = .{ .io = io, .json = request.json };
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const started = std.Io.Timestamp.now(io, .awake);

    const root = try input.absolutePath(arena, io, request.root);

    // One sync of a schema at a time, whoever starts it: the server's sync
    // job or the command line. The lock is the session's and ends with it.
    if (!request.dry_run and !try zmine.postgres.tryLockSync(conn)) {
        try report.say("Another sync of this schema is running. Nothing was changed; try again when it has finished.\n", .{});
        if (request.json) try writeJsonError(gpa, io, root, "sync_running", null);
        return Exit.usage_error;
    }

    // Ctrl-C, or the operations page's Stop, from here on stops at the next
    // safe point; rsync, in the same process group, stops by itself.
    var guard = cancel.Guard.install();
    defer guard.deinit();

    var fetched: ?Fetched = null;
    if (request.fetch) |given| {
        fetched = (try fetchMirror(gpa, io, arena, report, request, given, root, selection)) orelse {
            if (cancel.poll()) |requested| {
                try report.say("\nStopped ({s}) while fetching. The database was not changed.\n", .{requested.signal_name});
                if (request.json) try writeJsonError(gpa, io, root, "cancelled", requested.signal_name);
                return requested.exit_code;
            }
            if (request.json) try writeJsonError(gpa, io, root, "fetch_failed", null);
            return Exit.input_error;
        };
        if (request.dry_run) try report.say("\nThis was a dry run, so nothing was fetched: what follows compares the folder as it is now.\n", .{});
    }

    try report.say("{s}Looking for entry files in {s} ...\n", .{ if (fetched != null) "\n" else "", root });
    var found = scan(gpa, io, root) catch |err| {
        try report.say("Could not read the folder {s} ({s}).\n", .{ root, @errorName(err) });
        if (request.json) try writeJsonError(gpa, io, root, "cannot_read_folder", @errorName(err));
        return Exit.input_error;
    };
    defer found.deinit();
    if (cancel.poll()) |requested| {
        try report.say("Stopped ({s}) before changing anything.\n", .{requested.signal_name});
        if (request.json) try writeJsonError(gpa, io, root, "cancelled", requested.signal_name);
        return requested.exit_code;
    }
    if (found.candidates.len == 0) {
        try report.say(
            "No entry files (such as 1abc.cif.gz or pdb_00001abc.cif.gz) were found in {s}.\n" ++
                "Nothing was changed. Check that the folder is the mirror you meant.\n",
            .{root},
        );
        if (request.json) try writeJsonError(gpa, io, root, "no_entry_files", null);
        return Exit.input_error;
    }

    const want_validation = selection.hasValidation();
    if (want_validation or request.plus_directory != null) {
        for (found.candidates) |*candidate| {
            candidate.extras = try expectedExtras(arena, io, candidate.*, request.plus_directory, request.validation_directory, want_validation);
        }
    }
    const stored = try zmine.postgres.storedSourcesAlloc(arena, conn);
    const the_plan = try plan(arena, root, found.candidates, stored, request.compare, request.reload_all);
    const removal_count = if (request.keep_removed) 0 else the_plan.removals.len;

    try report.say("Found {f} entry files", .{count(found.candidates.len)});
    if (found.duplicates.len != 0) {
        try report.say(" ({f} more were skipped because another file of the same entry was used)", .{count(found.duplicates.len)});
    }
    try report.say(".\n\nCompared with the database:\n", .{});
    try report.say("  new entries to add:      {f}\n", .{count(the_plan.add_count)});
    try report.say("  changed entries to load: {f}\n", .{count(the_plan.update_count)});
    if (request.keep_removed) {
        try report.say("  entries whose file is gone: {f} (kept, --keep-removed)\n", .{count(the_plan.removals.len)});
    } else {
        try report.say("  entries to remove:       {f}\n", .{count(removal_count)});
    }
    try report.say("  unchanged:               {f}\n", .{count(the_plan.unchanged_count)});
    var compare_buffer: [64]u8 = undefined;
    const compare_text = request.compare.list(&compare_buffer);
    if (request.reload_all) {
        try report.say("  (--reload-all: every entry found is loaded again)\n", .{});
    } else if (!std.mem.eql(u8, compare_text, "path,size,time,merged")) {
        try report.say("  (compared by {s})\n", .{compare_text});
    }

    if (removal_count > removalLimit(the_plan.under_root) and !request.allow_many_removals) {
        try report.say(
            "\n{f} entries would be removed, more than expected. Nothing was changed.\n" ++
                "If the folder is right and these entries were really withdrawn, run again with --allow-many-removals.\n",
            .{count(removal_count)},
        );
        if (request.json) try writeJsonError(gpa, io, root, "too_many_removals", null);
        return Exit.usage_error;
    }

    if (request.dry_run) {
        try listSome(report, "Would add", found.candidates, the_plan.changes, .add);
        try listSome(report, "Would load again", found.candidates, the_plan.changes, .update);
        if (removal_count != 0) {
            try report.say("Would remove:", .{});
            for (the_plan.removals[0..@min(10, removal_count)]) |known| try report.say(" {s}", .{known.key});
            if (removal_count > 10) try report.say(" ...", .{});
            try report.say("\n", .{});
        }
        try report.say("\nThis was a dry run (--dry-run); nothing was changed.\n", .{});
        if (request.json) try writeJson(gpa, io, .{
            .root = root,
            .dry_run = true,
            .sync_id = null,
            .files = found.candidates.len,
            .duplicates = found.duplicates.len,
            .new = the_plan.add_count,
            .changed = the_plan.update_count,
            .gone = the_plan.removals.len,
            .unchanged = the_plan.unchanged_count,
            .added = 0,
            .updated = 0,
            .removed = 0,
            .failures = &[_]JsonFailure{},
            .cancelled = false,
            .compare = compare_text,
            .reload_all = request.reload_all,
            .fetch = jsonFetch(fetched),
        });
        return Exit.success;
    }

    if (cancel.poll()) |requested| {
        try report.say("\nStopped ({s}) before changing anything.\n", .{requested.signal_name});
        if (request.json) try writeJsonError(gpa, io, root, "cancelled", requested.signal_name);
        return requested.exit_code;
    }

    const sync_id = try zmine.postgres.beginSync(conn, root, found.candidates.len, the_plan.unchanged_count, .{
        .compare = if (request.reload_all) "all" else compare_text,
        .fetch_source = if (fetched) |value| value.source else null,
        .fetched_files = if (fetched) |value| value.entries.files + if (value.validation) |v| v.files else 0 else null,
        .fetched_bytes = if (fetched) |value| value.entries.bytes + if (value.validation) |v| v.bytes else 0 else null,
        .fetch_deleted = if (fetched) |value| value.entries.deleted + if (value.validation) |v| v.deleted else 0 else null,
    });
    var counts: zmine.postgres.SyncCounts = .{};
    var failures: std.ArrayListUnmanaged(Failure) = .empty;
    var cancelled: ?cancel.Request = null;

    if (removal_count != 0) {
        try report.say("\nRemoving {f} entries ...\n", .{count(removal_count)});
        const keys = try arena.alloc([]const u8, removal_count);
        const paths = try arena.alloc([]const u8, removal_count);
        for (the_plan.removals, keys, paths) |known, *key, *path| {
            key.* = known.key;
            path.* = known.path.?;
        }
        counts.removed = zmine.postgres.removeSyncedBlocks(conn, sync_id, selection, keys, paths) catch |err| {
            try report.say("Could not remove them: {s}\n", .{databaseReason(arena, conn, err)});
            try zmine.postgres.finishSync(conn, sync_id, counts, false);
            if (request.json) try writeJsonError(gpa, io, root, "remove_failed", databaseReason(arena, conn, err));
            return Exit.database_error;
        };
    }

    // The files to load, in key order.
    var entries: std.ArrayListUnmanaged(batch.Entry) = .empty;
    var keys: std.ArrayListUnmanaged([]const u8) = .empty;
    for (found.candidates, the_plan.changes) |candidate, change| {
        if (change == .unchanged) continue;
        try entries.append(arena, .{
            .ordinal = entries.items.len,
            .line = 0,
            .path = @constCast(candidate.path),
        });
        try keys.append(arena, candidate.key);
    }

    if (entries.items.len != 0) {
        try report.say("\nLoading {f} files ...\n", .{count(entries.items.len)});
        const pipeline = try batch.Pipeline.init(gpa, io, entries.items, request.jobs, .{
            .ingest = .{ .categories = selection, .layout = .entry },
            .plus_directory = request.plus_directory,
            .validation_directory = request.validation_directory,
        });
        defer pipeline.deinit();

        var last_progress = started;
        var block_ordinal: usize = 0;
        for (entries.items, keys.items, 0..) |entry, key, done| {
            if (cancel.poll()) |requested| {
                cancelled = requested;
                pipeline.stop();
                break;
            }
            const item = pipeline.take().?;
            defer pipeline.release();
            if (try loadOne(arena, conn, item, entry.path, key, request.profile_name, selection, sync_id, &block_ordinal)) |failure| {
                try failures.append(arena, failure);
                zmine.postgres.recordSyncFailure(conn, sync_id, key, entry.path, failure.reason) catch {};
            }
            const now = std.Io.Timestamp.now(io, .awake);
            if (!request.json and now.nanoseconds - last_progress.nanoseconds >= 5 * std.time.ns_per_s) {
                last_progress = now;
                try report.progress("  {f} / {f} files\n", .{ count(done + 1), count(entries.items.len) });
            }
        }
    }

    // Count from the log, which is what the database committed.
    var logged = try conn.query(
        \\select count(*) filter (where action = 'added'), count(*) filter (where action = 'updated')
        \\from zmine_sync_change where sync_id = $1
    , .{sync_id});
    {
        defer logged.deinit();
        const row = (try logged.next()) orelse return error.MissingSyncCounts;
        counts.added = @intCast(try row.get(i64, 0));
        counts.updated = @intCast(try row.get(i64, 1));
        while (try logged.next()) |_| {}
    }
    counts.failed = failures.items.len;
    try zmine.postgres.finishSync(conn, sync_id, counts, cancelled != null);

    const elapsed: Duration = .{ .ns = std.Io.Timestamp.now(io, .awake).nanoseconds - started.nanoseconds };
    if (cancelled) |requested| {
        try report.say("\nStopped ({s}) after {f}. What was done so far is kept.\n", .{ requested.signal_name, elapsed });
    } else {
        try report.say("\nFinished in {f}.\n", .{elapsed});
    }
    try report.say("  added:     {f}\n  updated:   {f}\n  removed:   {f}\n  unchanged: {f}\n  failed:    {f}\n", .{
        count(counts.added),
        count(counts.updated),
        count(counts.removed),
        count(the_plan.unchanged_count),
        count(counts.failed),
    });
    if (failures.items.len != 0) {
        try report.say("\nThese files could not be loaded; their entries were left as they were:\n", .{});
        for (failures.items[0..@min(20, failures.items.len)]) |failure| {
            try report.say("  {s}: {s}\n", .{ failure.path, failure.reason });
        }
        if (failures.items.len > 20) try report.say("  ... and {f} more\n", .{count(failures.items.len - 20)});
    }
    try report.say(
        "\nThis sync is recorded as sync {d}. To see what changed:\n" ++
            "  select * from zmine_sync_change where sync_id = {d};\n",
        .{ sync_id, sync_id },
    );

    if (request.json) {
        const json_failures = try arena.alloc(JsonFailure, failures.items.len);
        for (failures.items, json_failures) |failure, *out| out.* = .{ .pdbid = failure.key, .path = failure.path, .reason = failure.reason };
        try writeJson(gpa, io, .{
            .root = root,
            .dry_run = false,
            .sync_id = sync_id,
            .files = found.candidates.len,
            .duplicates = found.duplicates.len,
            .new = the_plan.add_count,
            .changed = the_plan.update_count,
            .gone = the_plan.removals.len,
            .unchanged = the_plan.unchanged_count,
            .added = counts.added,
            .updated = counts.updated,
            .removed = counts.removed,
            .failures = json_failures,
            .cancelled = cancelled != null,
            .compare = compare_text,
            .reload_all = request.reload_all,
            .fetch = jsonFetch(fetched),
        });
    }
    if (cancelled) |requested| return requested.exit_code;
    var worst: u8 = Exit.success;
    for (failures.items) |failure| worst = moreSevere(worst, failure.exit_code);
    return worst;
}

fn moreSevere(a: u8, b: u8) u8 {
    const rank = struct {
        fn of(code: u8) u8 {
            return switch (code) {
                Exit.internal => 4,
                Exit.database_error => 3,
                Exit.data_error => 2,
                Exit.input_error => 1,
                else => 0,
            };
        }
    };
    return if (rank.of(b) > rank.of(a)) b else a;
}

fn listSome(report: Report, label: []const u8, candidates: []const Candidate, changes: []const Change, wanted: Change) !void {
    var shown: usize = 0;
    var total: usize = 0;
    for (candidates, changes) |candidate, change| {
        if (change != wanted) continue;
        total += 1;
        if (shown == 10) continue;
        if (shown == 0) try report.say("\n{s}:", .{label});
        try report.say(" {s}", .{candidate.key});
        shown += 1;
    }
    if (total > shown) try report.say(" ...", .{});
    if (total != 0) try report.say("\n", .{});
}

/// Import one pipeline result; a failure is returned, not raised, so that
/// the sync goes on with the next file.
fn loadOne(
    arena: std.mem.Allocator,
    conn: *pg.Conn,
    item: *input.Result,
    path: []const u8,
    key: []const u8,
    profile_name: []const u8,
    selection: *const Selection,
    sync_id: i64,
    block_ordinal: *usize,
) !?Failure {
    switch (item.*) {
        .failure => |failure| {
            const reason = switch (failure.stage) {
                .open => "the file could not be opened",
                .read => "the file could not be read",
                .decompress => "the file is not a complete gzip file",
                .plus => "its plus file could not be added",
                .validation => "its validation report could not be added",
                .memory => "zmine ran out of memory",
            };
            return .{
                .key = key,
                .path = path,
                .reason = try arena.print("{s} ({s})", .{ reason, @errorName(failure.reason) }),
                .exit_code = if (failure.stage == .memory) Exit.internal else Exit.input_error,
            };
        },
        .outcome => |*outcome| switch (outcome.*) {
            .parser_diagnostic => |diagnostic| return .{
                .key = key,
                .path = path,
                .reason = try arena.print("the file is not valid mmCIF at line {d}: {s}", .{
                    diagnostic.location.line,
                    diagnostic.message,
                }),
                .exit_code = Exit.data_error,
            },
            .summary_diagnostic => |diagnostic| return .{
                .key = key,
                .path = path,
                .reason = try arena.print("the file has a value zmine cannot read: {s}", .{diagnostic.message}),
                .exit_code = Exit.data_error,
            },
            .results => |*results| {
                _ = zmine.postgres.importResults(conn, results, .{
                    .provenance = .{
                        .source = path,
                        .profile_name = profile_name,
                        .tool = "zmine",
                        .tool_version = @import("build_options").version,
                    },
                    .on_conflict = .replace,
                    .first_block_ordinal = block_ordinal.*,
                    .categories = selection,
                    .sync_id = sync_id,
                }) catch |err| {
                    if (err == error.OutOfMemory) return err;
                    return .{
                        .key = key,
                        .path = path,
                        .reason = try arena.print("the database refused it: {s}", .{databaseReason(arena, conn, err)}),
                        .exit_code = Exit.database_error,
                    };
                };
                block_ordinal.* += results.blocks.len;
                return null;
            },
        },
    }
}

fn databaseReason(arena: std.mem.Allocator, conn: *const pg.Conn, err: anyerror) []const u8 {
    if (err == error.PG) {
        if (conn.err) |report| return arena.print("{s}", .{report.message}) catch report.message;
    }
    return @errorName(err);
}

const JsonFailure = struct {
    pdbid: []const u8,
    path: []const u8,
    reason: []const u8,
};

const JsonResult = struct {
    root: []const u8,
    dry_run: bool,
    sync_id: ?i64,
    files: usize,
    duplicates: usize,
    new: usize,
    changed: usize,
    gone: usize,
    unchanged: usize,
    added: usize,
    updated: usize,
    removed: usize,
    failures: []const JsonFailure,
    cancelled: bool,
    compare: []const u8,
    reload_all: bool,
    fetch: ?JsonFetch,
};

const JsonFetch = struct {
    source: []const u8,
    entries: fetch.Stats,
    validation: ?fetch.Stats,
};

fn jsonFetch(fetched: ?Fetched) ?JsonFetch {
    const value = fetched orelse return null;
    return .{ .source = value.source, .entries = value.entries, .validation = value.validation };
}

/// Bring the folder, and the validation reports' folder where the schema
/// has them, up to date with rsync. Null when it failed or was stopped,
/// which has been said; the database is not touched then.
fn fetchMirror(
    gpa: std.mem.Allocator,
    io: std.Io,
    arena: std.mem.Allocator,
    report: Report,
    request: Request,
    given: Fetch,
    root: []const u8,
    selection: *const Selection,
) !?Fetched {
    const entries = (try fetchOne(gpa, io, report, given, given.source.entries, root, .all, request.dry_run, "entry files")) orelse return null;
    var validation: ?fetch.Stats = null;
    if (request.validation_directory) |folder| {
        if (!selection.hasValidation()) {
            // Nothing of the reports is loaded: nothing to fetch.
        } else if (given.validation_source orelse given.source.validation) |source| {
            const absolute = try input.absolutePath(arena, io, folder);
            validation = (try fetchOne(gpa, io, report, given, source, absolute, .validation_cif, request.dry_run, "validation reports")) orelse return null;
        } else {
            try report.say("The validation reports are not fetched: {s} is not a site zmine knows; give --fetch-validation SOURCE for them.\n", .{given.source.label});
        }
    }
    return .{ .source = given.source.label, .entries = entries, .validation = validation };
}

fn fetchOne(
    gpa: std.mem.Allocator,
    io: std.Io,
    report: Report,
    given: Fetch,
    source: []const u8,
    destination: []const u8,
    filter: fetch.Filter,
    dry_run: bool,
    what: []const u8,
) !?fetch.Stats {
    try report.say("Fetching {s} from {s}\n  into {s} ...\n", .{ what, source, destination });
    const started = std.Io.Timestamp.now(io, .awake);
    if (!dry_run) std.Io.Dir.cwd().createDirPath(io, destination) catch |err| {
        try report.say("Could not create the folder {s} ({s}). Nothing was changed.\n", .{ destination, @errorName(err) });
        return null;
    };
    const outcome = try fetch.run(gpa, io, .{
        .rsync = given.rsync,
        .source = source,
        .destination = destination,
        .filter = filter,
        .dry_run = dry_run,
        .extra = given.rsync_args,
    }, given.environ);
    const elapsed: Duration = .{ .ns = std.Io.Timestamp.now(io, .awake).nanoseconds - started.nanoseconds };
    switch (outcome) {
        .done => |stats| {
            const would = if (dry_run) "would be " else "";
            try report.say("  {f} new and {f} changed files {s}fetched ({f}), {f} {s}deleted, in {f}.\n", .{
                count(stats.created),
                count(stats.files -| stats.created),
                would,
                Bytes{ .value = stats.bytes },
                count(stats.deleted),
                would,
                elapsed,
            });
            return stats;
        },
        .not_found => try report.say("rsync could not be started ({s}). Install rsync, or give its path with --rsync. The database was not changed.\n", .{given.rsync}),
        .failed => |code| try report.say("rsync stopped with code {d} ({s}). What it fetched is kept; the database was not changed. Run the sync again to carry on.\n", .{ code, fetch.describe(code) }),
        .interrupted => {},
    }
    return null;
}

/// A size in bytes, as `19.8 GB`.
const Bytes = struct {
    value: u64,

    pub fn format(self: Bytes, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const units = [_][]const u8{ "bytes", "kB", "MB", "GB", "TB" };
        var size: f64 = @floatFromInt(self.value);
        var unit: usize = 0;
        while (size >= 1000 and unit + 1 < units.len) : (unit += 1) size /= 1000;
        if (unit == 0) return writer.print("{d} bytes", .{self.value});
        return writer.print("{d:.1} {s}", .{ size, units[unit] });
    }
};

fn writeJson(gpa: std.mem.Allocator, io: std.Io, result: JsonResult) !void {
    const Document = struct {
        schema_version: u8 = 1,
        type: []const u8 = "sync_result",
        result: JsonResult,
    };
    const text = try std.json.Stringify.valueAlloc(gpa, Document{ .result = result }, .{});
    defer gpa.free(text);
    try std.Io.File.stdout().writeStreamingAll(io, text);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

fn writeJsonError(gpa: std.mem.Allocator, io: std.Io, root: []const u8, code: []const u8, detail: ?[]const u8) !void {
    const Document = struct {
        schema_version: u8 = 1,
        type: []const u8 = "sync_error",
        root: []const u8,
        code: []const u8,
        detail: ?[]const u8,
    };
    const text = try std.json.Stringify.valueAlloc(gpa, Document{ .root = root, .code = code, .detail = detail }, .{});
    defer gpa.free(text);
    try std.Io.File.stdout().writeStreamingAll(io, text);
    try std.Io.File.stdout().writeStreamingAll(io, "\n");
}

test "entry file names in both archive layouts" {
    try std.testing.expectEqualStrings("1abc", entryStem("1abc.cif.gz").?);
    try std.testing.expectEqualStrings("1ABC", entryStem("1ABC.cif").?);
    try std.testing.expectEqualStrings("pdb_00001abc", entryStem("pdb_00001abc.cif.gz").?);
    try std.testing.expect(entryStem("pdb_00001abc-assembly1.cif.gz") == null);
    try std.testing.expect(entryStem("pdb_00001abc_validation.cif.gz") == null);
    try std.testing.expect(entryStem("pdb_00001abc_xyz-enrich.cif.gz") == null);
    try std.testing.expect(entryStem("1abc.pdb.gz") == null);
    try std.testing.expect(entryStem(".1abc.cif.gz.Xy12") == null);
    try std.testing.expect(entryStem("abcd.cif.gz") == null);
}

test "one file per entry, the beta-archive file first" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var found = [_]Candidate{
        .{ .key = "1abc", .path = "/m/old/ab/1abc.cif.gz", .size = 1, .modified_us = 1, .extended_name = false },
        .{ .key = "2xyz", .path = "/m/old/xy/2xyz.cif.gz", .size = 1, .modified_us = 1, .extended_name = false },
        .{ .key = "1abc", .path = "/m/new/ab/pdb_00001abc/structures/pdb_00001abc.cif.gz", .size = 1, .modified_us = 1, .extended_name = true },
        .{ .key = "2xyz", .path = "/m/a/2xyz.cif", .size = 1, .modified_us = 1, .extended_name = false },
    };
    const result = try chooseCandidates(arena.allocator(), &found);
    try std.testing.expectEqual(2, result.candidates.len);
    try std.testing.expect(result.candidates[0].extended_name);
    try std.testing.expectEqualStrings("/m/a/2xyz.cif", result.candidates[1].path);
    try std.testing.expectEqual(2, result.duplicates.len);
}

test "paths under a root" {
    try std.testing.expect(isUnder("/m", "/m/a.cif"));
    try std.testing.expect(!isUnder("/m", "/m"));
    try std.testing.expect(!isUnder("/m", "/mm/a.cif"));
    try std.testing.expect(isUnder("/", "/a.cif"));
}

test "the plan adds, reloads, keeps, and removes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const candidates = [_]Candidate{
        .{ .key = "1aaa", .path = "/m/1aaa.cif.gz", .size = 10, .modified_us = 5, .extended_name = false },
        .{ .key = "1bbb", .path = "/m/1bbb.cif.gz", .size = 10, .modified_us = 5, .extended_name = false },
        .{ .key = "1ccc", .path = "/m/1ccc.cif.gz", .size = 10, .modified_us = 5, .extended_name = false },
        .{ .key = "1ddd", .path = "/m/x/pdb_00001ddd.cif.gz", .size = 10, .modified_us = 5, .extended_name = true },
    };
    const stored = [_]zmine.postgres.StoredSource{
        // 1aaa is new; 1a00 is gone from the root; 1bbb changed size.
        .{ .key = "1a00", .path = "/m/1a00.cif.gz", .size = 1, .modified_us = 1 },
        .{ .key = "1bbb", .path = "/m/1bbb.cif.gz", .size = 11, .modified_us = 5 },
        .{ .key = "1ccc", .path = "/m/1ccc.cif.gz", .size = 10, .modified_us = 5 },
        // Loaded from the current archive file, now found as a beta file.
        .{ .key = "1ddd", .path = "/m/1ddd.cif.gz", .size = 10, .modified_us = 5 },
        // Loaded from elsewhere: left alone.
        .{ .key = "9zzz", .path = "/other/9zzz.cif.gz", .size = 1, .modified_us = 1 },
        .{ .key = "9zzy", .path = null, .size = null, .modified_us = null },
    };
    const result = try plan(arena.allocator(), "/m", &candidates, &stored, .{}, false);
    try std.testing.expectEqualSlices(Change, &.{ .add, .update, .unchanged, .update }, result.changes);
    try std.testing.expectEqual(1, result.removals.len);
    try std.testing.expectEqualStrings("1a00", result.removals[0].key);
    try std.testing.expectEqual(1, result.add_count);
    try std.testing.expectEqual(2, result.update_count);
    try std.testing.expectEqual(1, result.unchanged_count);
    try std.testing.expectEqual(4, result.under_root);
}

test "what is compared decides what is reloaded" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const candidates = [_]Candidate{
        // Moved, same size and time.
        .{ .key = "1aaa", .path = "/n/1aaa.cif.gz", .size = 10, .modified_us = 5, .extended_name = false },
        // Same path and size, a new time (copied without times).
        .{ .key = "1bbb", .path = "/n/1bbb.cif.gz", .size = 10, .modified_us = 9, .extended_name = false },
    };
    const stored = [_]zmine.postgres.StoredSource{
        .{ .key = "1aaa", .path = "/m/1aaa.cif.gz", .size = 10, .modified_us = 5 },
        .{ .key = "1bbb", .path = "/n/1bbb.cif.gz", .size = 10, .modified_us = 5 },
    };
    const all = try plan(arena.allocator(), "/n", &candidates, &stored, .{}, false);
    try std.testing.expectEqualSlices(Change, &.{ .update, .update }, all.changes);
    const by_stat = try plan(arena.allocator(), "/n", &candidates, &stored, Compare.parse("size,time").?, false);
    try std.testing.expectEqualSlices(Change, &.{ .unchanged, .update }, by_stat.changes);
    const by_size = try plan(arena.allocator(), "/n", &candidates, &stored, Compare.parse("path, size").?, false);
    try std.testing.expectEqualSlices(Change, &.{ .update, .unchanged }, by_size.changes);
    const forced = try plan(arena.allocator(), "/n", &candidates, &stored, Compare.parse("size").?, true);
    try std.testing.expectEqualSlices(Change, &.{ .update, .update }, forced.changes);
}

test "the compared properties read and write as a list" {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings("path,size,time,merged", (Compare{}).list(&buffer));
    try std.testing.expectEqualStrings("size,time", Compare.parse("time,size").?.list(&buffer));
    try std.testing.expectEqual(@as(?Compare, null), Compare.parse(""));
    try std.testing.expectEqual(@as(?Compare, null), Compare.parse("size,mtime"));
}

test "sizes print in decimal units" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("19.8 GB", try std.fmt.bufPrint(&buffer, "{f}", .{Bytes{ .value = 19_805_086_709 }}));
    try std.testing.expectEqualStrings("512 bytes", try std.fmt.bufPrint(&buffer, "{f}", .{Bytes{ .value = 512 }}));
}

test {
    _ = fetch;
}

test "the removal guard allows a twentieth of the entries, and at least 100" {
    try std.testing.expectEqual(100, removalLimit(0));
    try std.testing.expectEqual(100, removalLimit(2000));
    try std.testing.expectEqual(12_500, removalLimit(250_000));
}

test "counts print with thousands separators" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("0", try std.fmt.bufPrint(&buffer, "{f}", .{count(0)}));
    try std.testing.expectEqualStrings("999", try std.fmt.bufPrint(&buffer, "{f}", .{count(999)}));
    try std.testing.expectEqualStrings("1,000", try std.fmt.bufPrint(&buffer, "{f}", .{count(1000)}));
    try std.testing.expectEqualStrings("250,123", try std.fmt.bufPrint(&buffer, "{f}", .{count(250123)}));
}
