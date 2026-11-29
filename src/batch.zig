//! Provisional manifest-driven batch parsing support for the CLI.
//!
//! `Pipeline` parses manifest entries on up to `jobs` worker threads and hands
//! the results to one consumer in manifest order. Workers may run ahead of the
//! consumer by a bounded number of entries and a bounded number of retained
//! category-row bytes, which together are the backpressure boundary for the
//! serialized database sink.

const std = @import("std");
const zmine = @import("zmine");
const input = @import("input.zig");

pub const default_jobs: usize = 4;
pub const max_jobs: usize = 32;
pub const max_manifest_bytes: usize = 16 * 1024 * 1024;
pub const max_manifest_entries: usize = 100_000;
pub const max_expanded_path_bytes: usize = 64 * 1024 * 1024;

pub const Entry = struct {
    ordinal: usize,
    line: usize,
    path: []u8,
};

pub const Manifest = struct {
    allocator: std.mem.Allocator,
    source: []u8,
    entries: []Entry,

    pub fn deinit(self: *Manifest) void {
        for (self.entries) |entry| self.allocator.free(entry.path);
        self.allocator.free(self.entries);
        self.allocator.free(self.source);
        self.* = undefined;
    }
};

/// Read an explicit one-path-per-line manifest. Relative entry paths are
/// resolved against the manifest's directory, not the process working
/// directory. Duplicate paths remain distinct ordinal entries.
pub fn readManifest(
    allocator: std.mem.Allocator,
    io: std.Io,
    manifest_path: []const u8,
) !Manifest {
    const text = try std.Io.Dir.cwd().readFileAlloc(
        io,
        manifest_path,
        allocator,
        .limited(max_manifest_bytes),
    );
    defer allocator.free(text);
    return parseManifestText(allocator, manifest_path, text);
}

pub fn parseManifestText(
    allocator: std.mem.Allocator,
    manifest_path: []const u8,
    text: []const u8,
) !Manifest {
    const source = try allocator.dupe(u8, manifest_path);
    errdefer allocator.free(source);
    var entries: std.ArrayListUnmanaged(Entry) = .empty;
    errdefer {
        for (entries.items) |entry| allocator.free(entry.path);
        entries.deinit(allocator);
    }

    const base = std.fs.path.dirname(manifest_path) orelse ".";
    var expanded_path_bytes: usize = 0;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var line_number: usize = 0;
    while (lines.next()) |raw_line| {
        line_number += 1;
        const line = std.mem.trim(u8, raw_line, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        if (std.mem.indexOfScalar(u8, line, 0) != null) return error.InvalidManifestPath;
        if (entries.items.len == max_manifest_entries) return error.TooManyManifestEntries;

        const path = if (std.fs.path.isAbsolute(line))
            try allocator.dupe(u8, line)
        else
            try std.fs.path.join(allocator, &.{ base, line });
        errdefer allocator.free(path);
        expanded_path_bytes = std.math.add(usize, expanded_path_bytes, path.len) catch
            return error.ManifestPathsTooLarge;
        if (expanded_path_bytes > max_expanded_path_bytes) return error.ManifestPathsTooLarge;
        try entries.append(allocator, .{
            .ordinal = entries.items.len,
            .line = line_number,
            .path = path,
        });
    }

    if (entries.items.len == 0) return error.EmptyManifest;

    return .{
        .allocator = allocator,
        .source = source,
        .entries = try entries.toOwnedSlice(allocator),
    };
}

/// Results that may exist at once, complete or in flight, per parse job.
/// Workers stop claiming entries once they are this far ahead of the consumer,
/// so one slow entry does not idle the other workers until it is this many
/// entries behind.
pub const lookahead_per_job: usize = 16;

/// Category-row bytes that completed, unreleased results may hold before
/// workers stop claiming entries. Entry sizes are heavy-tailed: an average
/// entry holds well under 1 MiB of rows and the largest over 100 MiB, so a
/// count alone lets a run of large entries retain gigabytes. The bound is
/// soft. A result is counted once it is parsed, so the parses in flight and
/// the result that crosses the budget come on top of it.
pub const retained_byte_budget: usize = 256 * 1024 * 1024;

/// Bytes a result keeps alive that grow with the size of its input.
fn retainedBytes(result: *const input.Result) usize {
    const results = switch (result.*) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| results,
            .parser_diagnostic, .summary_diagnostic => return 0,
        },
        .failure => return 0,
    };
    var total: usize = 0;
    for (results.blocks) |*block| total += block.categories.byteCount();
    return total;
}

fn deinitResult(result: *input.Result) void {
    switch (result.*) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| results.deinit(),
            .parser_diagnostic, .summary_diagnostic => {},
        },
        .failure => {},
    }
}

/// Ordered, bounded parse pipeline over a manifest.
///
/// `take` returns results strictly in manifest order regardless of worker
/// completion order, and `release` frees the taken result. At most
/// `capacity` results exist between the consumer position and the furthest
/// claimed entry, and no entry is claimed while the completed ones among
/// them hold `byte_budget` bytes or more. One thread consumes; `take` and
/// `release` are not thread-safe against each other.
pub const Pipeline = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    entries: []const Entry,
    /// Passed to every parse. What it borrows must outlive the pipeline.
    options: input.Options,
    /// Ring of result slots; entry `i` uses slot `i % slots.len`.
    slots: []Slot,
    threads: []std.Thread,
    spawned: usize = 0,

    mutex: std.Io.Mutex = .init,
    /// Signalled when a worker completes a result.
    ready: std.Io.Condition = .init,
    /// Signalled when the consumer releases a slot or the pipeline stops.
    space: std.Io.Condition = .init,
    /// Next entry a worker will claim. Guarded by `mutex`.
    next_claim: usize = 0,
    /// Entries released by the consumer. Guarded by `mutex`.
    released: usize = 0,
    /// Bytes held by completed, unreleased results. Guarded by `mutex`.
    retained_bytes: usize = 0,
    byte_budget: usize,
    stopping: bool = false,

    const Slot = struct {
        done: bool = false,
        result: input.Result = undefined,
        /// What the result added to `retained_bytes`.
        bytes: usize = 0,
    };

    /// Start up to `jobs` workers. If no thread can be created the pipeline
    /// still works: `take` then parses on the calling thread.
    pub fn init(
        allocator: std.mem.Allocator,
        io: std.Io,
        entries: []const Entry,
        jobs: usize,
        options: input.Options,
    ) !*Pipeline {
        return initWithWorkers(allocator, io, entries, jobs, jobs, options, retained_byte_budget);
    }

    fn initWithWorkers(
        allocator: std.mem.Allocator,
        io: std.Io,
        entries: []const Entry,
        jobs: usize,
        workers: usize,
        options: input.Options,
        byte_budget: usize,
    ) !*Pipeline {
        std.debug.assert(jobs != 0);
        const capacity = @max(1, @min(entries.len, jobs * lookahead_per_job));
        const self = try allocator.create(Pipeline);
        errdefer allocator.destroy(self);
        const slots = try allocator.alloc(Slot, capacity);
        errdefer allocator.free(slots);
        @memset(slots, .{});
        const threads = try allocator.alloc(std.Thread, @min(workers, entries.len));
        errdefer allocator.free(threads);

        self.* = .{
            .allocator = allocator,
            .io = io,
            .entries = entries,
            .options = options,
            .slots = slots,
            .threads = threads,
            .byte_budget = byte_budget,
        };
        for (threads) |*thread| {
            thread.* = std.Thread.spawn(.{}, workerMain, .{self}) catch break;
            self.spawned += 1;
        }
        return self;
    }

    /// Start no further entries. Parses already in flight run to completion.
    pub fn stop(self: *Pipeline) void {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.stopping = true;
        self.space.broadcast(self.io);
    }

    /// Stop, wait for in-flight parses, and free every result that was not
    /// released.
    pub fn deinit(self: *Pipeline) void {
        self.stop();
        for (self.threads[0..self.spawned]) |thread| thread.join();

        // Every claimed entry is complete once the workers have exited.
        for (self.released..self.next_claim) |index| {
            deinitResult(&self.slots[index % self.slots.len].result);
        }
        const allocator = self.allocator;
        allocator.free(self.threads);
        allocator.free(self.slots);
        allocator.destroy(self);
    }

    /// Block until the next manifest-order result is complete. The pointer is
    /// valid until `release`. Returns null after the last entry.
    pub fn take(self: *Pipeline) ?*input.Result {
        const index = self.released;
        if (index == self.entries.len) return null;
        const slot = &self.slots[index % self.slots.len];

        if (self.spawned == 0) {
            if (!slot.done) {
                slot.result = input.ingestPath(self.allocator, self.io, self.entries[index].path, self.options);
                slot.done = true;
                self.next_claim = index + 1;
            }
            return &slot.result;
        }

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        while (!slot.done) self.ready.waitUncancelable(self.io, &self.mutex);
        return &slot.result;
    }

    /// The result `offset` entries after the one `take` returned, if it is
    /// complete. Never waits, so it cannot hold back the workers: null means
    /// not parsed yet, or beyond the manifest or the ring. Each result stays
    /// valid until `release` has been called for it and every result before
    /// it. Without worker threads nothing is parsed ahead, so it is null.
    pub fn peek(self: *Pipeline, offset: usize) ?*input.Result {
        const index = self.released + offset;
        if (offset == 0 or offset >= self.slots.len or index >= self.entries.len) return null;
        if (self.spawned == 0) return null;
        const slot = &self.slots[index % self.slots.len];
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        return if (slot.done) &slot.result else null;
    }

    /// Free the oldest result that was taken or peeked and let workers reuse
    /// its slot.
    pub fn release(self: *Pipeline) void {
        const slot = &self.slots[self.released % self.slots.len];
        std.debug.assert(slot.done);
        deinitResult(&slot.result);

        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        slot.done = false;
        self.retained_bytes -= slot.bytes;
        slot.bytes = 0;
        self.released += 1;
        self.space.broadcast(self.io);
    }

    fn workerMain(self: *Pipeline) void {
        while (true) {
            self.mutex.lockUncancelable(self.io);
            // The entry the consumer waits for is always claimed already when
            // either bound holds, so waiting here cannot starve it: both
            // bounds need a claimed, unreleased entry.
            while (!self.stopping and
                self.next_claim < self.entries.len and
                (self.next_claim - self.released >= self.slots.len or
                    self.retained_bytes >= self.byte_budget))
            {
                self.space.waitUncancelable(self.io, &self.mutex);
            }
            if (self.stopping or self.next_claim == self.entries.len) {
                self.mutex.unlock(self.io);
                return;
            }
            const index = self.next_claim;
            self.next_claim += 1;
            self.mutex.unlock(self.io);

            // The slot is free: its previous entry is more than a ring behind
            // the consumer and was released before this index became claimable.
            const result = input.ingestPath(self.allocator, self.io, self.entries[index].path, self.options);
            const bytes = retainedBytes(&result);

            self.mutex.lockUncancelable(self.io);
            const slot = &self.slots[index % self.slots.len];
            slot.result = result;
            slot.bytes = bytes;
            self.retained_bytes += bytes;
            slot.done = true;
            self.ready.broadcast(self.io);
            self.mutex.unlock(self.io);
        }
    }
};

pub const Summary = struct {
    schema_version: u8 = 1,
    type: []const u8 = "batch_summary",
    command: []const u8,
    manifest: []const u8,
    profile: []const u8,
    on_conflict: ?[]const u8,
    jobs: usize,
    total: usize,
    completed: usize,
    manifest_failed: bool,
    cancelled: bool,
    cancel_signal: ?[]const u8,
    succeeded: usize,
    input_failed: usize,
    data_failed: usize,
    database_failed: usize,
    internal_failed: usize,
    blocks_processed: usize,
};

pub const Progress = struct {
    schema_version: u8 = 1,
    type: []const u8 = "progress",
    command: []const u8,
    manifest: []const u8,
    completed: usize,
    total: usize,
    succeeded: usize,
    input_failed: usize,
    data_failed: usize,
    database_failed: usize,
    internal_failed: usize,
    blocks_processed: usize,
};

pub fn summaryJson(allocator: std.mem.Allocator, summary: Summary) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, summary, .{});
}

pub fn progressJson(allocator: std.mem.Allocator, summary: Summary) ![]u8 {
    return std.json.Stringify.valueAlloc(allocator, Progress{
        .command = summary.command,
        .manifest = summary.manifest,
        .completed = summary.completed,
        .total = summary.total,
        .succeeded = summary.succeeded,
        .input_failed = summary.input_failed,
        .data_failed = summary.data_failed,
        .database_failed = summary.database_failed,
        .internal_failed = summary.internal_failed,
        .blocks_processed = summary.blocks_processed,
    }, .{});
}

test "manifest parsing resolves relative paths and preserves duplicates" {
    var manifest = try parseManifestText(
        std.testing.allocator,
        "lists/corpus.txt",
        "  # comment\n\n ../a.cif \r\n/absolute/b.cif\n../a.cif\n",
    );
    defer manifest.deinit();

    try std.testing.expectEqual(3, manifest.entries.len);
    try std.testing.expectEqualStrings("lists/../a.cif", manifest.entries[0].path);
    try std.testing.expectEqualStrings("/absolute/b.cif", manifest.entries[1].path);
    try std.testing.expectEqualStrings("lists/../a.cif", manifest.entries[2].path);
    try std.testing.expectEqual(@as(usize, 3), manifest.entries[0].line);
    try std.testing.expectEqual(@as(usize, 0), manifest.entries[0].ordinal);
    try std.testing.expectEqual(@as(usize, 2), manifest.entries[2].ordinal);
}

test "empty manifest is rejected" {
    try std.testing.expectError(
        error.EmptyManifest,
        parseManifestText(std.testing.allocator, "empty.txt", " # comments only\n\n"),
    );
}

test "batch summary JSON is deterministic" {
    const json = try summaryJson(std.testing.allocator, .{
        .command = "inspect",
        .manifest = "corpus.txt",
        .profile = "core-summary-v6",
        .on_conflict = null,
        .jobs = 2,
        .total = 3,
        .completed = 3,
        .manifest_failed = false,
        .cancelled = false,
        .cancel_signal = null,
        .succeeded = 2,
        .input_failed = 1,
        .data_failed = 0,
        .database_failed = 0,
        .internal_failed = 0,
        .blocks_processed = 2,
    });
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":1,\"type\":\"batch_summary\",\"command\":\"inspect\",\"manifest\":\"corpus.txt\",\"profile\":\"core-summary-v6\",\"on_conflict\":null,\"jobs\":2,\"total\":3,\"completed\":3,\"manifest_failed\":false,\"cancelled\":false,\"cancel_signal\":null,\"succeeded\":2,\"input_failed\":1,\"data_failed\":0,\"database_failed\":0,\"internal_failed\":0,\"blocks_processed\":2}",
        json,
    );
}

test "progress JSON is a deterministic summary snapshot" {
    const json = try progressJson(std.testing.allocator, .{
        .command = "load",
        .manifest = "corpus.txt",
        .profile = "core-summary-v6",
        .on_conflict = "replace",
        .jobs = 4,
        .total = 9,
        .completed = 2,
        .manifest_failed = false,
        .cancelled = false,
        .cancel_signal = null,
        .succeeded = 1,
        .input_failed = 0,
        .data_failed = 0,
        .database_failed = 1,
        .internal_failed = 0,
        .blocks_processed = 1,
    });
    defer std.testing.allocator.free(json);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":1,\"type\":\"progress\",\"command\":\"load\",\"manifest\":\"corpus.txt\",\"completed\":2,\"total\":9,\"succeeded\":1,\"input_failed\":0,\"data_failed\":0,\"database_failed\":1,\"internal_failed\":0,\"blocks_processed\":1}",
        json,
    );
}

const test_paths = [_][]const u8{
    "tests/fixtures/synthetic/valid/scalars.cif",
    "tests/fixtures/synthetic/valid/atom_summary.cif",
    "tests/fixtures/synthetic/valid/does-not-exist.cif",
};
const test_block_names = [_]?[]const u8{ "scalars", "atom_summary", null };

fn testEntries(allocator: std.mem.Allocator, count: usize) ![]Entry {
    const entries = try allocator.alloc(Entry, count);
    for (entries, 0..) |*entry, index| entry.* = .{
        .ordinal = index,
        .line = index + 1,
        .path = @constCast(test_paths[index % test_paths.len]),
    };
    return entries;
}

fn expectTestResult(index: usize, result: *const input.Result) !void {
    if (test_block_names[index % test_block_names.len]) |name| {
        const results = switch (result.*) {
            .outcome => |outcome| switch (outcome) {
                .results => |results| results,
                else => return error.UnexpectedDiagnostic,
            },
            .failure => return error.UnexpectedInputFailure,
        };
        try std.testing.expectEqualStrings(name, results.blocks[0].name);
    } else {
        try std.testing.expect(result.* == .failure);
        try std.testing.expect(result.failure.stage == .open);
    }
}

test "pipeline returns every result in manifest order beyond its lookahead" {
    // More entries than slots, so workers must wait for the consumer.
    const jobs = 3;
    const entries = try testEntries(std.testing.allocator, jobs * lookahead_per_job * 3 + 1);
    defer std.testing.allocator.free(entries);

    // Zero workers exercises the same contract on the calling thread, which
    // is what the pipeline falls back to when no thread can be created.
    for ([_]usize{ jobs, 1, 0 }) |workers| {
        const pipeline = try Pipeline.initWithWorkers(
            std.testing.allocator,
            std.testing.io,
            entries,
            jobs,
            workers,
            .{},
            retained_byte_budget,
        );
        defer pipeline.deinit();
        try std.testing.expectEqual(jobs * lookahead_per_job, pipeline.slots.len);

        var index: usize = 0;
        while (pipeline.take()) |result| : (index += 1) {
            defer pipeline.release();
            try expectTestResult(index, result);
        }
        try std.testing.expectEqual(entries.len, index);
        try std.testing.expectEqual(null, pipeline.take());
    }
}

test "pipeline releases unconsumed results when stopped early" {
    const entries = try testEntries(std.testing.allocator, 200);
    defer std.testing.allocator.free(entries);

    for ([_]usize{ 4, 0 }) |workers| {
        const pipeline = try Pipeline.initWithWorkers(
            std.testing.allocator,
            std.testing.io,
            entries,
            4,
            workers,
            .{},
            retained_byte_budget,
        );
        // One result is released, one is taken but never released, and the
        // rest are parsed ahead or never started. The testing allocator fails
        // the test if deinit leaks any of them.
        defer pipeline.deinit();
        try expectTestResult(0, pipeline.take().?);
        pipeline.release();
        try expectTestResult(1, pipeline.take().?);
    }
}

test "pipeline over fewer entries than jobs" {
    const entries = try testEntries(std.testing.allocator, 2);
    defer std.testing.allocator.free(entries);
    const pipeline = try Pipeline.init(std.testing.allocator, std.testing.io, entries, 8, .{});
    defer pipeline.deinit();
    try std.testing.expectEqual(@as(usize, 2), pipeline.slots.len);

    var index: usize = 0;
    while (pipeline.take()) |result| : (index += 1) {
        defer pipeline.release();
        try expectTestResult(index, result);
    }
    try std.testing.expectEqual(@as(usize, 2), index);
}

test "pipeline stops claiming entries while retained rows exceed the byte budget" {
    // Every entry yields category rows, so with a one-byte budget a worker
    // may only claim while no completed result is waiting for the consumer.
    const workers = 4;
    const entries = try std.testing.allocator.alloc(Entry, 60);
    defer std.testing.allocator.free(entries);
    for (entries, 0..) |*entry, index| entry.* = .{
        .ordinal = index,
        .line = index + 1,
        .path = @constCast(test_paths[0]),
    };
    const selection = zmine.category.Selection.everything();

    const pipeline = try Pipeline.initWithWorkers(
        std.testing.allocator,
        std.testing.io,
        entries,
        workers,
        workers,
        .{ .ingest = .{ .categories = &selection } },
        1,
    );
    defer pipeline.deinit();
    try std.testing.expectEqual(@as(usize, 60), pipeline.slots.len);

    var index: usize = 0;
    while (pipeline.take()) |result| : (index += 1) {
        try std.testing.expect(retainedBytes(result) != 0);
        {
            pipeline.mutex.lockUncancelable(pipeline.io);
            defer pipeline.mutex.unlock(pipeline.io);
            try std.testing.expect(pipeline.retained_bytes != 0);
            // The count bound alone would allow all 60 at once.
            try std.testing.expect(pipeline.next_claim - pipeline.released <= workers);
        }
        pipeline.release();
    }
    try std.testing.expectEqual(entries.len, index);
    try std.testing.expectEqual(@as(usize, 0), pipeline.retained_bytes);
}

test "a result that failed to parse retains nothing" {
    var failed: input.Result = .{ .failure = .{ .stage = .open, .reason = error.FileNotFound } };
    try std.testing.expectEqual(@as(usize, 0), retainedBytes(&failed));
}
