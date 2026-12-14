//! The sync job of `zmine serve` (docs/GUI.md): `zmine sync` run as a child
//! process of the same executable, one at a time, its output kept in a log
//! file the operations page shows.

const std = @import("std");

pub const Config = struct {
    /// This executable.
    exe_path: []const u8,
    /// The mirror folder, absolute; the only one a sync may read.
    root: []const u8,
    /// What a sync fetches from first, as `sync --fetch`.
    fetch: ?[]const u8 = null,
    /// The entry schema, or null for the connection's current schema.
    schema: ?[]const u8,
    /// A selection file naming exactly the schema's categories, which a
    /// sync must load with.
    categories_path: []const u8,
    /// Where the child's output goes; overwritten by each sync.
    log_path: []const u8,
    /// The child's environment: the server's, with `PGUSER` replaced when
    /// a writing role was given.
    environ: *const std.process.Environ.Map,
};

pub const State = enum { idle, running, finished };

const max_output_bytes = 64 * 1024;

pub const Job = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    config: Config,
    mutex: std.Io.Mutex = .init,
    state: State = .idle,
    pid: ?std.posix.pid_t = null,
    /// Milliseconds since the epoch.
    started_ms: ?i64 = null,
    finished_ms: ?i64 = null,
    term: ?std.process.Child.Term = null,
    failure: ?[]const u8 = null,
    cancel_requested: bool = false,
    thread: ?std.Thread = null,

    pub const StartResult = enum { started, busy };

    /// Start a sync unless one this server started is running.
    pub fn start(self: *Job) !StartResult {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.state == .running) return .busy;
        if (self.thread) |thread| {
            thread.join();
            self.thread = null;
        }
        self.state = .running;
        self.pid = null;
        self.started_ms = nowMs(self.io);
        self.finished_ms = null;
        self.term = null;
        self.failure = null;
        self.cancel_requested = false;
        self.thread = std.Thread.spawn(.{}, threadMain, .{self}) catch |err| {
            self.state = .idle;
            return err;
        };
        return .started;
    }

    /// Ask a running sync to stop at the next input, as Ctrl-C does. False
    /// when none is running.
    pub fn cancel(self: *Job) bool {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        if (self.state != .running) return false;
        self.cancel_requested = true;
        if (self.pid) |pid| interrupt(pid);
        return true;
    }

    fn threadMain(self: *Job) void {
        const term = self.runChild() catch |err| {
            self.mutex.lockUncancelable(self.io);
            defer self.mutex.unlock(self.io);
            self.failure = @errorName(err);
            self.state = .finished;
            self.finished_ms = nowMs(self.io);
            return;
        };
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.term = term;
        self.pid = null;
        self.state = .finished;
        self.finished_ms = nowMs(self.io);
    }

    fn runChild(self: *Job) !std.process.Child.Term {
        const io = self.io;
        const log = try std.Io.Dir.createFileAbsolute(io, self.config.log_path, .{});
        defer log.close(io);
        var argv: std.ArrayListUnmanaged([]const u8) = .empty;
        defer argv.deinit(self.gpa);
        try argv.appendSlice(self.gpa, &.{ self.config.exe_path, "sync", self.config.root, "--categories", self.config.categories_path });
        if (self.config.schema) |schema| try argv.appendSlice(self.gpa, &.{ "--schema", schema });
        if (self.config.fetch) |source| try argv.appendSlice(self.gpa, &.{ "--fetch", source });
        var child = try std.process.spawn(io, .{
            .argv = argv.items,
            .environ_map = self.config.environ,
            .stdin = .ignore,
            .stdout = .{ .file = log },
            .stderr = .{ .file = log },
            // Its own process group, so that a stop reaches the rsync it
            // runs as well.
            .pgid = 0,
        });
        {
            self.mutex.lockUncancelable(io);
            defer self.mutex.unlock(io);
            self.pid = child.id;
            // A cancel that came before the child existed.
            if (self.cancel_requested) interrupt(child.id.?);
        }
        return child.wait(io);
    }

    /// The job as JSON members of an object being written.
    pub fn writeStatus(self: *Job, arena: std.mem.Allocator, json: *std.json.Stringify) !void {
        self.mutex.lockUncancelable(self.io);
        const state = self.state;
        const started_ms = self.started_ms;
        const finished_ms = self.finished_ms;
        const term = self.term;
        const failure = self.failure;
        const cancel_requested = self.cancel_requested;
        self.mutex.unlock(self.io);

        try json.objectField("state");
        try json.write(@tagName(state));
        try json.objectField("root");
        try json.write(self.config.root);
        try json.objectField("fetch");
        try json.write(self.config.fetch);
        try json.objectField("started_at_ms");
        try json.write(started_ms);
        try json.objectField("finished_at_ms");
        try json.write(finished_ms);
        try json.objectField("cancel_requested");
        try json.write(cancel_requested);
        try json.objectField("exit_code");
        try json.write(if (term) |value| switch (value) {
            .exited => |code| @as(?u8, code),
            else => null,
        } else null);
        try json.objectField("signal");
        try json.write(if (term) |value| switch (value) {
            .signal => |signal| @as(?[]const u8, @tagName(signal)),
            else => null,
        } else null);
        try json.objectField("failure");
        try json.write(failure);
        try json.objectField("output");
        try json.write(if (state == .idle) null else try self.outputTail(arena));
    }

    /// The last 64 KiB of the log, from a line start.
    fn outputTail(self: *Job, arena: std.mem.Allocator) !?[]const u8 {
        const text = std.Io.Dir.cwd().readFileAlloc(self.io, self.config.log_path, arena, .unlimited) catch return null;
        if (text.len <= max_output_bytes) return text;
        const tail = text[text.len - max_output_bytes ..];
        const newline = std.mem.indexOfScalar(u8, tail, '\n') orelse return tail;
        return tail[newline + 1 ..];
    }
};

/// SIGINT to the sync and the processes it started.
fn interrupt(pid: std.posix.pid_t) void {
    std.posix.kill(-pid, .INT) catch std.posix.kill(pid, .INT) catch {};
}

fn nowMs(io: std.Io) i64 {
    return @intCast(@divTrunc(std.Io.Timestamp.now(io, .real).nanoseconds, std.time.ns_per_ms));
}

/// A selection file that selects exactly `categories`, the comma-separated
/// list `zmine_schema_metadata` stores.
pub fn selectionText(arena: std.mem.Allocator, categories: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(arena);
    try out.writer.writeAll("# Written by zmine serve: the categories of the schema.\n-*\n");
    if (categories.len != 0) {
        var names = std.mem.splitScalar(u8, categories, ',');
        while (names.next()) |name| try out.writer.print("+{s}\n", .{name});
    }
    return out.written();
}

test "the selection file lists the schema's categories" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const text = try selectionText(arena.allocator(), "entity,exptl");
    try std.testing.expect(std.mem.endsWith(u8, text, "-*\n+entity\n+exptl\n"));
}
