//! Provisional deterministic operational CLI for zmine.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const build_options = @import("build_options");
const batch = @import("batch.zig");
const cancel = @import("cancel.zig");
const cli = @import("cli.zig");
const input = @import("input.zig");
const survey = @import("survey.zig");
const serve = @import("serve.zig");
const mcp = @import("mcp.zig");
const sync = @import("sync.zig");
const fetch = @import("fetch.zig");
const profile = zmine.profile;
const Selection = zmine.category.Selection;

const usage =
    \\zmine - Zig-native PDBx/mmCIF ingestion
    \\
    \\usage:
    \\  zmine [--help | --version]
    \\  zmine inspect PATH [--profile NAME]
    \\  zmine load PATH [--profile NAME] [--categories FILE] [--schema NAME]
    \\      [--plus DIR] [--validation DIR] [--on-conflict error|replace|sync]
    \\  zmine inspect --manifest FILE [--jobs N] [--progress] [--profile NAME]
    \\  zmine load --manifest FILE [--jobs N] [--progress] [--profile NAME]
    \\      [--categories FILE] [--schema NAME] [--plus DIR] [--validation DIR]
    \\      [--on-conflict error|replace|sync]
    \\  zmine import-sifts DIR [--schema NAME]
    \\  zmine profile show [NAME] [--categories FILE]
    \\  zmine survey --manifest FILE [--jobs N]
    \\  zmine sync DIR [--dry-run] [--json] [--jobs N] [--schema NAME]
    \\      [--categories FILE] [--plus DIR] [--validation DIR] [--keep-removed]
    \\      [--allow-many-removals] [--compare LIST | --reload-all]
    \\      [--fetch SOURCE [--fetch-validation SOURCE] [--rsync PATH] [--rsync-arg ARG]...]
    \\  zmine relocate --from DIR --to DIR [--schema NAME] [--dry-run]
    \\  zmine serve [--listen ADDRESS:PORT] [--jobs N] [--schema NAME] [--max-rows N]
    \\      [--chem-schema NAME] [--allow-sync DIR [--sync-user ROLE] [--sync-fetch SOURCE]]
    \\      [--picture-cache DIR]
    \\  zmine mcp [--schema NAME] [--chem-schema NAME] [--max-rows N] [--max-output-bytes N]
    \\
    \\commands:
    \\  inspect PATH     Parse PATH and write one compact JSON document
    \\  load PATH        Create the provisional schema and load PATH using PG* variables
    \\  --manifest FILE  Process one path per line; relative paths use FILE's directory
    \\  --jobs N         Bound concurrent parsing (manifest only; default 4, maximum 32)
    \\  --progress       Emit a deterministic progress JSON row after each manifest input
    \\  --profile NAME   Resolve NAME before inspect/load (default core-summary-v6;
    \\                   chem-v1 for the chemistry reference data)
    \\  --schema NAME    Load into PostgreSQL schema NAME, created if missing
    \\                   (default: the connection's current schema)
    \\  --on-conflict P  Load duplicate policy: error (default), replace, or sync
    \\                   (chem only: write changed blocks, delete vanished ones)
    \\  --categories F   Load the mmCIF categories selected in F as tables; one
    \\                   +NAME or -NAME per line, +* and -* for all
    \\  --validation DIR Add the selected pdbx_vrpt_* categories of each entry's
    \\                   validation report under DIR (a report next to a beta-archive
    \\                   entry file is found without it)
    \\  --plus DIR       Add the selected categories of DIR/ID-plus.json.gz, a
    \\                   PDBj mmJSON plus file, to each entry
    \\  import-sifts     Replace the SIFTS tables with the flat files in DIR, a
    \\                   copy of PDBe's sifts/flatfiles/tsv
    \\  profile show     Print one fully resolved profile as compact JSON
    \\  survey           Total the categories, items, and unstorable values of a manifest
    \\  sync DIR         Make the database match the entry files under DIR, a local
    \\                   mirror of the current or the beta archive: add new entries,
    \\                   load changed files again, and remove entries whose file is
    \\                   gone. --dry-run only reports what would change;
    \\                   --compare picks what tells a changed file (default
    \\                   path,size,time,merged); --fetch first brings DIR up to
    \\                   date with rsync from pdbj, rcsb, pdbe, or an rsync source
    \\  relocate         Rewrite the recorded entry file paths under --from to start
    \\                   with --to instead, after the mirror moved or a database dump
    \\                   was restored on another machine; --dry-run only counts them
    \\  serve            Serve the browser front end and its JSON API over one entry
    \\                   schema, read only, on --listen (default 127.0.0.1:8080);
    \\                   --jobs requests at a time, each with its own connection;
    \\                   --max-rows caps a SQL console result (default 10000);
    \\                   --chem-schema adds compound search over a chem schema;
    \\                   --allow-sync lets the operations page sync DIR, as ROLE,
    \\                   fetching it first from --sync-fetch SOURCE;
    \\                   --picture-cache keeps entry pictures in DIR
    \\  mcp              Answer Model Context Protocol requests on stdin and stdout:
    \\                   the read-only tools of serve and its SQL console, for an
    \\                   AI client such as Claude Code; --max-rows caps a SQL
    \\                   answer (default 1000), --max-output-bytes any answer
    \\                   (default 100000)
    \\
    \\input:
    \\  Plain CIF and gzip-compressed CIF are supported. Gzip is detected by
    \\  a case-insensitive .gz suffix or by the gzip magic bytes.
    \\
    \\database environment:
    \\  PGHOST PGPORT PGUSER PGDATABASE PGPASSWORD
    \\
    \\exit codes:
    \\  0 success; 1 internal failure; 2 usage; 3 input/decompression;
    \\  4 parse/typed diagnostic; 5 database failure; 130 SIGINT; 143 SIGTERM
    \\
    \\options:
    \\  -h, --help       Show this help
    \\  -V, --version    Show the version
    \\
;

const Exit = struct {
    const success: u8 = 0;
    const internal: u8 = 1;
    const usage_error: u8 = 2;
    const input_error: u8 = 3;
    const data_error: u8 = 4;
    const database_error: u8 = 5;
};

fn writeFile(io: std.Io, file: std.Io.File, bytes: []const u8) !void {
    // stdout/stderr may be redirected to a regular file. A fresh positional
    // File.writer starts at offset zero, so multiple calls would overwrite
    // earlier output rather than append. The streaming operation follows the
    // descriptor's shared position for regular files, pipes, and terminals.
    try file.writeStreamingAll(io, bytes);
}

fn writeStdout(io: std.Io, bytes: []const u8) !void {
    try writeFile(io, std.Io.File.stdout(), bytes);
}

fn writeStderr(io: std.Io, bytes: []const u8) !void {
    try writeFile(io, std.Io.File.stderr(), bytes);
}

pub fn main(init: std.process.Init) !u8 {
    var argv: std.ArrayListUnmanaged([]const u8) = .empty;
    defer argv.deinit(init.gpa);
    var iterator = std.process.Args.Iterator.init(init.minimal.args);
    _ = iterator.next();
    while (iterator.next()) |argument| try argv.append(init.gpa, argument);

    const parsed = cli.parse(argv.items);
    const command = switch (parsed) {
        .command => |command| command,
        .failure => |failure| {
            try writeArgumentFailure(init.io, failure);
            return Exit.usage_error;
        },
    };

    return switch (command) {
        .help => blk: {
            try writeStdout(init.io, usage);
            break :blk Exit.success;
        },
        .version => blk: {
            try writeStdout(init.io, "zmine " ++ build_options.version ++ "\n");
            break :blk Exit.success;
        },
        .profile_show => |show| runProfileShow(init, show),
        .inspect => |request| runInspect(init, request),
        .load => |request| runLoad(init, request),
        .import_sifts => |request| runImportSifts(init, request),
        .survey => |request| runSurvey(init, request.manifest, request.jobs),
        .sync => |request| runSync(init, request),
        .relocate => |request| runRelocate(init, request),
        .serve => |request| runServe(init, request),
        .mcp => |request| runMcp(init, request),
    };
}

/// Serve the API and the front end until stopped (docs/GUI.md). The first
/// line on stdout is the address listened on, once the server accepts
/// connections.
fn runServe(init: std.process.Init, request: cli.ServeRequest) !u8 {
    const what = request.schema orelse "the current schema";
    const connection = connectionOptions(init, what) catch |err| {
        try writeDatabaseFailure(init.io, what, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var auth = connection.auth;
    auth.application_name = "zmine serve";
    var stdout_buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &stdout_buffer);
    var sync_root: ?[]const u8 = null;
    defer if (sync_root) |root| init.gpa.free(root);
    if (request.allow_sync) |folder| {
        sync_root = input.absolutePath(init.gpa, init.io, folder) catch |err| {
            var buffer: [512]u8 = undefined;
            try writeStderr(init.io, try std.fmt.bufPrint(&buffer, "error: cannot use --allow-sync {s} ({s})\n", .{ folder, @errorName(err) }));
            return Exit.usage_error;
        };
    }
    serve.run(init.gpa, init.io, .{
        .address = request.address,
        .schema = request.schema,
        .workers = request.jobs,
        .connect = connection.connect,
        .auth = auth,
        .max_rows = request.max_rows,
        .chem_schema = request.chem_schema,
        .sync = if (sync_root) |root| .{ .root = root, .user = request.sync_user, .fetch = request.sync_fetch, .environ = init.environ_map } else null,
        .picture_cache = request.picture_cache,
    }, &stdout.interface) catch |err| {
        if (err == error.NotChemSchema) {
            var buffer: [512]u8 = undefined;
            try writeStderr(init.io, try std.fmt.bufPrint(&buffer, "error: {s} is not a zmine chem schema with the compound view (chem_comp and pdbx_reference_molecule loaded)\n", .{request.chem_schema.?}));
            return Exit.database_error;
        }
        const message: ?[]const u8 = switch (err) {
            error.NotZmineSchema => "is not a zmine schema",
            error.UnsupportedSchemaVersion => "has a schema version this zmine does not serve; rebuild it",
            error.NotEntryLayout => "is a chem layout; serve needs an entry schema",
            error.InvalidSchemaMetadata => "has invalid zmine metadata",
            error.AddressInUse => "cannot be served: the listen address is in use",
            else => null,
        };
        if (message) |text| {
            var buffer: [512]u8 = undefined;
            try writeStderr(init.io, try std.fmt.bufPrint(&buffer, "error: {s} {s}\n", .{ what, text }));
            return if (err == error.AddressInUse) Exit.usage_error else Exit.database_error;
        }
        try writeDatabaseFailure(init.io, what, err, null);
        return Exit.database_error;
    };
    return Exit.success;
}

/// Answer MCP messages on stdin until it ends (docs/MCP.md). Nothing but
/// protocol messages goes to stdout; failures go to stderr.
fn runMcp(init: std.process.Init, request: cli.McpRequest) !u8 {
    const what = request.schema orelse "the current schema";
    const connection = connectionOptions(init, what) catch |err| {
        try writeDatabaseFailure(init.io, what, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var auth = connection.auth;
    auth.application_name = "zmine mcp";
    const local = serve.Local.open(init.gpa, init.io, .{
        .address = undefined,
        .schema = request.schema,
        .workers = 1,
        .connect = connection.connect,
        .auth = auth,
        .chem_schema = request.chem_schema,
    }) catch |err| {
        var buffer: [512]u8 = undefined;
        const message: ?[]const u8 = switch (err) {
            error.NotZmineSchema => "is not a zmine schema",
            error.UnsupportedSchemaVersion => "has a schema version this zmine does not serve; rebuild it",
            error.NotEntryLayout => "is a chem layout; mcp needs an entry schema",
            error.InvalidSchemaMetadata => "has invalid zmine metadata",
            error.NotChemSchema => {
                try writeStderr(init.io, try std.fmt.bufPrint(&buffer, "error: {s} is not a zmine chem schema with the compound view (chem_comp and pdbx_reference_molecule loaded)\n", .{request.chem_schema.?}));
                return Exit.database_error;
            },
            else => null,
        };
        if (message) |text| {
            try writeStderr(init.io, try std.fmt.bufPrint(&buffer, "error: {s} {s}\n", .{ what, text }));
        } else try writeDatabaseFailure(init.io, what, err, null);
        return Exit.database_error;
    };
    defer local.deinit();
    if (local.canWrite() catch false) try writeStderr(
        init.io,
        "zmine mcp: warning: the database role may write to the schema; use a role that may only read (docs/MCP.md)\n",
    );

    var server: mcp.Server = .{
        .backend = .local(local),
        .limits = .{ .max_rows = request.max_rows, .max_output_bytes = request.max_output_bytes },
    };
    const input_buffer = try init.gpa.alloc(u8, mcp.max_message_bytes);
    defer init.gpa.free(input_buffer);
    var stdin = std.Io.File.stdin().readerStreaming(init.io, input_buffer);
    var output_buffer: [16 * 1024]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &output_buffer);
    mcp.serveStream(init.gpa, &server, &stdin.interface, &stdout.interface) catch |err| switch (err) {
        // The client went away.
        error.ReadFailed, error.WriteFailed => return Exit.success,
        else => return err,
    };
    return Exit.success;
}

/// Connect, create the schema like `load` does, and hand over to `sync.zig`.
fn runSync(init: std.process.Init, request: cli.SyncRequest) !u8 {
    if (!try ensureProfile(init, request.profile_name)) return Exit.usage_error;
    const layout = (profile.resolve(request.profile_name) catch unreachable).layout;
    if (layout != .entry) {
        try writeStderr(init.io, "error: sync loads PDB entries; use a profile with the entry layout\n");
        return Exit.usage_error;
    }
    const selection = switch (try readSelection(init, request.categories_path, layout)) {
        .selection => |value| value,
        .exit_code => |code| return code,
    };
    const connection = connectionOptions(init, request.root) catch |err| {
        try writeDatabaseFailure(init.io, request.root, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, request.root, err, null);
        return Exit.database_error;
    };
    defer conn.deinit();
    if (request.schema) |name| zmine.postgres.useSchema(&conn, name) catch |err| {
        try writeDatabaseFailure(init.io, request.root, err, &conn);
        return Exit.database_error;
    };
    zmine.postgres.createSchema(&conn, layout, &selection) catch |err| {
        try writeDatabaseFailure(init.io, request.root, err, &conn);
        return Exit.database_error;
    };
    return sync.run(init.gpa, init.io, &conn, .{
        .root = request.root,
        .profile_name = request.profile_name,
        .jobs = request.jobs,
        .dry_run = request.dry_run,
        .json = request.json,
        .keep_removed = request.keep_removed,
        .allow_many_removals = request.allow_many_removals,
        .plus_directory = request.plus_directory,
        .validation_directory = request.validation_directory,
        .compare = request.compare,
        .reload_all = request.reload_all,
        .fetch = if (request.fetch) |value| .{
            .source = fetch.resolve(value).?,
            .validation_source = request.fetch_validation,
            .rsync = request.rsync orelse "rsync",
            .rsync_args = request.rsyncArgs(),
            .environ = init.environ_map,
        } else null,
    }, &selection) catch |err| {
        try writeDatabaseFailure(init.io, request.root, err, &conn);
        return if (err == error.PG) Exit.database_error else Exit.internal;
    };
}

fn runInspect(init: std.process.Init, request: cli.Request) !u8 {
    if (!try ensureProfile(init, request.profile_name)) return Exit.usage_error;
    return switch (request.input) {
        .path => |path| runInspectPath(init, path),
        .manifest => |manifest| runInspectBatch(
            init,
            manifest,
            request.jobs,
            request.progress,
            request.profile_name,
        ),
    };
}

fn runInspectPath(init: std.process.Init, path: []const u8) !u8 {
    var results = switch (try tryResults(init, path, .{})) {
        .results => |value| value,
        .exit_code => |code| return code,
    };
    defer results.deinit();

    const json = cli.inspectJson(init.gpa, path, &results) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
    return Exit.success;
}

fn runLoad(init: std.process.Init, request: cli.Request) !u8 {
    if (!try ensureProfile(init, request.profile_name)) return Exit.usage_error;
    const layout = (profile.resolve(request.profile_name) catch unreachable).layout;
    const selection = switch (try readSelection(init, request.categories_path, layout)) {
        .selection => |value| value,
        .exit_code => |code| return code,
    };
    return switch (request.input) {
        .path => |path| runLoadPath(init, path, request.profile_name, request.on_conflict, &selection, request.schema, .{ .plus = request.plus_directory, .validation = request.validation_directory }),
        .manifest => |manifest| runLoadBatch(
            init,
            manifest,
            request.jobs,
            request.progress,
            request.profile_name,
            request.on_conflict,
            &selection,
            request.schema,
            .{ .plus = request.plus_directory, .validation = request.validation_directory },
        ),
    };
}

const SelectionOrExit = union(enum) {
    selection: Selection,
    exit_code: u8,
};

/// The category selection of a selection file, or the default selection of
/// the layout when no file is named: the default set for entries, every
/// category for the chemistry reference data. A file that cannot be read is
/// an input error and a directive that cannot be applied a usage error.
fn readSelection(init: std.process.Init, path: ?[]const u8, layout: profile.Layout) !SelectionOrExit {
    const file_path = path orelse return .{ .selection = switch (layout) {
        .entry => Selection.default,
        .chem => Selection.everything(),
    } };
    const text = std.Io.Dir.cwd().readFileAlloc(
        init.io,
        file_path,
        init.gpa,
        .limited(max_selection_bytes),
    ) catch |err| {
        if (err == error.OutOfMemory) {
            try writeInternalFailure(init.io, err);
            return .{ .exit_code = Exit.internal };
        }
        const message = try init.gpa.print(
            "error: categories: {s}: read failed ({s})\n",
            .{ file_path, @errorName(err) },
        );
        defer init.gpa.free(message);
        try writeStderr(init.io, message);
        return .{ .exit_code = Exit.input_error };
    };
    defer init.gpa.free(text);

    switch (Selection.parse(text)) {
        .selection => |selection| return .{ .selection = selection },
        .failure => |failure| {
            const reason = switch (failure.reason) {
                .missing_sign => "a directive must start with + or -",
                .missing_name => "a directive must name a category or *",
                .unknown_category => "the category is not in the mmCIF dictionary",
                .summarized_only => "the category is summarized and cannot be loaded as rows",
            };
            const message = try init.gpa.print(
                "error: categories: {s}:{d}: {s}: {s}\n",
                .{ file_path, failure.line, reason, failure.text },
            );
            defer init.gpa.free(message);
            try writeStderr(init.io, message);
            return .{ .exit_code = Exit.usage_error };
        },
    }
}

const max_selection_bytes = 1024 * 1024;
/// A SIFTS flat file found in the import directory.
const SiftsFile = struct {
    table: *const zmine.sifts.Table,
    path: []u8,
    gzip: bool,
};

fn runImportSifts(init: std.process.Init, request: cli.ImportRequest) !u8 {
    const directory = request.path;
    var files: std.ArrayListUnmanaged(SiftsFile) = .empty;
    defer {
        for (files.items) |file| init.gpa.free(file.path);
        files.deinit(init.gpa);
    }
    var missing: std.ArrayListUnmanaged([]const u8) = .empty;
    defer missing.deinit(init.gpa);
    for (&zmine.sifts.tables) |*table| {
        const found = for ([_]bool{ true, false }) |gzip| {
            const path = try init.gpa.print("{s}/{s}{s}", .{ directory, table.name, if (gzip) ".tsv.gz" else ".tsv" });
            std.Io.Dir.cwd().access(init.io, path, .{}) catch |err| {
                init.gpa.free(path);
                if (err == error.FileNotFound) continue;
                const message = try init.gpa.print("error: sifts: {s}/{s}: access failed ({s})\n", .{ directory, table.name, @errorName(err) });
                defer init.gpa.free(message);
                try writeStderr(init.io, message);
                return Exit.input_error;
            };
            try files.append(init.gpa, .{ .table = table, .path = path, .gzip = gzip });
            break true;
        } else false;
        if (!found) try missing.append(init.gpa, table.name);
    }
    if (files.items.len == 0) {
        const message = try init.gpa.print("error: sifts: {s}: no SIFTS flat file found\n", .{directory});
        defer init.gpa.free(message);
        try writeStderr(init.io, message);
        return Exit.input_error;
    }

    const connection = connectionOptions(init, directory) catch |err| {
        try writeDatabaseFailure(init.io, directory, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, directory, err, null);
        return Exit.database_error;
    };
    defer conn.deinit();
    if (request.schema) |name| zmine.postgres.useSchema(&conn, name) catch |err| {
        try writeDatabaseFailure(init.io, directory, err, &conn);
        return Exit.database_error;
    };
    zmine.postgres.beginSiftsImport(&conn) catch |err| {
        try writeDatabaseFailure(init.io, directory, err, &conn);
        return Exit.database_error;
    };

    var rows = try init.gpa.alloc(u64, files.items.len);
    defer init.gpa.free(rows);
    for (files.items, 0..) |file, index| {
        const outcome = importSiftsFile(init, &conn, file) catch |err| {
            try writeDatabaseFailure(init.io, file.path, err, &conn);
            conn.rollback() catch {};
            return Exit.database_error;
        };
        switch (outcome) {
            .rows => |count| rows[index] = count,
            .exit_code => |code| {
                conn.rollback() catch {};
                return code;
            },
        }
    }
    zmine.postgres.commitSiftsImport(&conn) catch |err| {
        try writeDatabaseFailure(init.io, directory, err, &conn);
        return Exit.database_error;
    };

    var json: std.Io.Writer.Allocating = .init(init.gpa);
    defer json.deinit();
    const writer = &json.writer;
    try writer.print("{{\"source\":{f},\"tables\":[", .{std.json.fmt(directory, .{})});
    for (files.items, rows, 0..) |file, count, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.print("{{\"table\":\"{s}\",\"source\":{f},\"rows\":{d}}}", .{ file.table.name, std.json.fmt(file.path, .{}), count });
    }
    try writer.writeAll("],\"missing\":[");
    for (missing.items, 0..) |name, index| {
        if (index != 0) try writer.writeByte(',');
        try writer.print("\"{s}\"", .{name});
    }
    try writer.writeAll("]}\n");
    try writeStdout(init.io, json.written());
    return Exit.success;
}

/// Rewrite the recorded source paths of the entries (and of the files merged
/// into them) that lie under `from` to lie under `to`, in one statement.
/// Past sync records keep the paths they had. Prints one JSON object.
fn runRelocate(init: std.process.Init, request: cli.RelocateRequest) !u8 {
    const label = request.from;
    const connection = connectionOptions(init, label) catch |err| {
        try writeDatabaseFailure(init.io, label, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, label, err, null);
        return Exit.database_error;
    };
    defer conn.deinit();
    const counts = relocatePaths(&conn, request) catch |err| switch (err) {
        error.NotZmineSchema => {
            try writeStderr(init.io, "error: relocate: the schema holds no zmine entries (no zmine_import_run table)\n");
            return Exit.database_error;
        },
        error.SyncRunning => {
            try writeStderr(init.io, "error: relocate: a sync of this schema is running; try again when it has finished\n");
            return Exit.database_error;
        },
        else => {
            try writeDatabaseFailure(init.io, label, err, &conn);
            return Exit.database_error;
        },
    };
    std.Io.Dir.cwd().access(init.io, request.to, .{}) catch {
        const message = try init.gpa.print("warning: relocate: {s} does not exist here (yet)\n", .{request.to});
        defer init.gpa.free(message);
        try writeStderr(init.io, message);
    };
    const out = try init.gpa.print("{{\"from\":{f},\"to\":{f},\"dry_run\":{},\"runs\":{d},\"merged_files\":{d}}}\n", .{
        std.json.fmt(request.from, .{}), std.json.fmt(request.to, .{}), request.dry_run, counts.runs, counts.files,
    });
    defer init.gpa.free(out);
    try writeStdout(init.io, out);
    return Exit.success;
}

const RelocateCounts = struct { runs: i64, files: i64 };

fn relocatePaths(conn: *pg.Conn, request: cli.RelocateRequest) !RelocateCounts {
    if (request.schema) |name| {
        var set = (try conn.row("select set_config('search_path', pg_catalog.format('%I', $1::text), false)", .{name})) orelse return error.UnexpectedDBMessage;
        set.deinit() catch {};
    }
    {
        var found = (try conn.row("select to_regclass('zmine_import_run') is not null", .{})) orelse return error.UnexpectedDBMessage;
        defer found.deinit() catch {};
        if (!try found.get(bool, 0)) return error.NotZmineSchema;
    }
    // Held for the session, as a sync holds it, so neither runs during the
    // other; the connection's end releases it.
    if (!try zmine.postgres.tryLockSync(conn)) return error.SyncRunning;
    var row = (try conn.row(if (request.dry_run) relocate_count_sql else relocate_sql, .{ request.from, request.to })) orelse return error.UnexpectedDBMessage;
    defer row.deinit() catch {};
    return .{ .runs = try row.get(i64, 0), .files = try row.get(i64, 1) };
}

// A path is under the folder `$1` when it is `$1` or starts with `$1/`;
// it then becomes `$2` followed by the rest.
const relocate_sql =
    \\with runs as (
    \\    update zmine_import_run set source_path = $2::text || substr(source_path, length($1::text) + 1)
    \\    where source_path = $1::text or starts_with(source_path, $1::text || '/')
    \\    returning 1
    \\), files as (
    \\    update zmine_import_run_file set path = $2::text || substr(path, length($1::text) + 1)
    \\    where path = $1::text or starts_with(path, $1::text || '/')
    \\    returning 1
    \\)
    \\select (select count(*) from runs), (select count(*) from files), $2::text
;
const relocate_count_sql =
    \\select
    \\    (select count(*) from zmine_import_run where source_path = $1::text or starts_with(source_path, $1::text || '/')),
    \\    (select count(*) from zmine_import_run_file where path = $1::text or starts_with(path, $1::text || '/')),
    \\    $2::text
;

const SiftsOutcome = union(enum) {
    rows: u64,
    /// An input or data failure, already written to stderr.
    exit_code: u8,
};

/// Load one flat file. Database failures are returned as errors.
fn importSiftsFile(init: std.process.Init, conn: *pg.Conn, file: SiftsFile) !SiftsOutcome {
    const handle = std.Io.Dir.cwd().openFile(init.io, file.path, .{}) catch |err| {
        return reportSifts(init, file.path, "open failed", err);
    };
    defer handle.close(init.io);
    var buffer: [64 * 1024]u8 = undefined;
    var file_reader = handle.reader(init.io, &buffer);
    var gzip: zmine.compression.GzipReader = undefined;
    const reader = if (file.gzip) blk: {
        gzip.init(&file_reader.interface);
        break :blk gzip.reader();
    } else &file_reader.interface;

    var stream = zmine.sifts.Stream.init(reader, file.table);
    const rows = zmine.postgres.importSiftsTable(conn, file.path, &stream) catch |err| switch (err) {
        error.InvalidSifts => {
            const failure = stream.failure.?;
            const message = try init.gpa.print("error: sifts: {s}:{d}: {s}{s}{s}\n", .{
                file.path,
                failure.line,
                @tagName(failure.reason),
                if (failure.column != null) " " else "",
                failure.column orelse "",
            });
            defer init.gpa.free(message);
            try writeStderr(init.io, message);
            return .{ .exit_code = Exit.data_error };
        },
        error.ReadFailed => {
            const reason: anyerror = if (file.gzip) gzip.failure() orelse err else file_reader.err orelse err;
            return reportSifts(init, file.path, "read failed", reason);
        },
        else => return err,
    };
    if (file.gzip) gzip.finish() catch |err| {
        return reportSifts(init, file.path, "decompression failed", gzip.failure() orelse err);
    };
    return .{ .rows = rows };
}

fn reportSifts(init: std.process.Init, path: []const u8, what: []const u8, reason: anyerror) !SiftsOutcome {
    const message = try init.gpa.print("error: sifts: {s}: {s} ({s})\n", .{ path, what, @errorName(reason) });
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
    return .{ .exit_code = Exit.input_error };
}

fn runProfileShow(init: std.process.Init, show: cli.ProfileShow) !u8 {
    const resolved = profile.resolve(show.name) catch {
        try writeUnknownProfile(init.io, show.name);
        return Exit.usage_error;
    };
    const selection = switch (try readSelection(init, show.categories_path, resolved.layout)) {
        .selection => |value| value,
        .exit_code => |code| return code,
    };
    const json = profile.canonicalJsonAlloc(init.gpa, show.name, &selection) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
    return Exit.success;
}

fn ensureProfile(init: std.process.Init, name: []const u8) !bool {
    _ = profile.resolve(name) catch {
        try writeUnknownProfile(init.io, name);
        return false;
    };
    return true;
}

/// Directories of files whose categories are added to each entry.
const Supplements = struct {
    plus: ?[]const u8,
    validation: ?[]const u8,
};

fn runLoadPath(
    init: std.process.Init,
    path: []const u8,
    profile_name: []const u8,
    conflict_policy: cli.ConflictPolicy,
    selection: *const Selection,
    schema: ?[]const u8,
    supplements: Supplements,
) !u8 {
    const layout = (profile.resolve(profile_name) catch unreachable).layout;
    var results = switch (try tryResults(init, path, .{
        .ingest = .{ .categories = selection, .layout = layout },
        .plus_directory = supplements.plus,
        .validation_directory = supplements.validation,
    })) {
        .results => |value| value,
        .exit_code => |code| return code,
    };
    defer results.deinit();

    const connection = connectionOptions(init, path) catch |err| {
        try writeDatabaseFailure(init.io, path, err, null);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);

    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, path, err, null);
        return Exit.database_error;
    };
    defer conn.deinit();

    if (schema) |name| zmine.postgres.useSchema(&conn, name) catch |err| {
        try writeDatabaseFailure(init.io, path, err, &conn);
        return Exit.database_error;
    };
    zmine.postgres.createSchema(&conn, layout, selection) catch |err| {
        try writeDatabaseFailure(init.io, path, err, &conn);
        return Exit.database_error;
    };
    const receipt = zmine.postgres.importResults(&conn, &results, .{
        .provenance = .{
            .source = path,
            .profile_name = profile_name,
            .tool = "zmine",
            .tool_version = build_options.version,
        },
        .on_conflict = postgresPolicy(conflict_policy),
        .categories = selection,
    }) catch |err| {
        try writeDatabaseFailure(init.io, path, err, &conn);
        return Exit.database_error;
    };

    // A chem load ends by bringing the search table up to date.
    var molecules_json: [48]u8 = undefined;
    var molecules_field: []const u8 = "";
    if (layout == .chem) {
        const molecules = zmine.postgres.refreshMolecules(&conn) catch |err| {
            try writeDatabaseFailure(init.io, path, err, &conn);
            return Exit.database_error;
        };
        molecules_field = std.fmt.bufPrint(&molecules_json, ",\"molecules\":{?d}", .{molecules}) catch unreachable;
    }

    const message = init.gpa.print(
        "{{\"run_id\":{d},\"source\":{f},\"profile\":{f},\"on_conflict\":{f},\"blocks_loaded\":{d},\"blocks_unchanged\":{d},\"blocks_deleted\":{d},\"warnings\":{d}{s}}}\n",
        .{
            receipt.run_id,
            std.json.fmt(path, .{}),
            std.json.fmt(profile_name, .{}),
            std.json.fmt(conflictPolicyName(conflict_policy), .{}),
            receipt.blocks_loaded,
            receipt.blocks_unchanged,
            receipt.blocks_deleted,
            receipt.warnings,
            molecules_field,
        },
    ) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(message);
    try writeStdout(init.io, message);
    return Exit.success;
}

fn runInspectBatch(
    init: std.process.Init,
    manifest_path: []const u8,
    jobs: usize,
    emit_progress: bool,
    profile_name: []const u8,
) !u8 {
    var cancellation = cancel.Guard.install();
    defer cancellation.deinit();
    var manifest = batch.readManifest(init.gpa, init.io, manifest_path) catch |err| {
        try writeManifestFailure(init.io, manifest_path, err);
        var summary = initBatchSummary("inspect", manifest_path, profile_name, null, jobs, 0);
        summary.manifest_failed = true;
        if (err == error.OutOfMemory) summary.internal_failed = 1;
        try writeBatchSummary(init, summary);
        return if (err == error.OutOfMemory) Exit.internal else Exit.input_error;
    };
    defer manifest.deinit();

    var summary = initBatchSummary("inspect", manifest_path, profile_name, null, jobs, manifest.entries.len);
    const pipeline = batch.Pipeline.init(init.gpa, init.io, manifest.entries, jobs, .{}) catch |err| {
        try writeInternalFailure(init.io, err);
        summary.internal_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return batchExitCode(summary);
    };
    defer pipeline.deinit();

    var cancel_exit: ?u8 = null;
    for (manifest.entries) |entry| {
        if (observeCancellation(&summary)) |exit_code| {
            cancel_exit = exit_code;
            pipeline.stop();
            break;
        }
        const item = pipeline.take().?;
        defer pipeline.release();
        // Waiting for this result may have taken a while; do not start
        // consuming it if cancellation arrived in the meantime.
        if (observeCancellation(&summary)) |exit_code| {
            cancel_exit = exit_code;
            pipeline.stop();
            break;
        }
        switch (item.*) {
            .failure => |failure| {
                try writeBatchInputFailure(init, manifest_path, entry, failure);
                if (failure.stage == .memory)
                    summary.internal_failed += 1
                else
                    summary.input_failed += 1;
            },
            .outcome => |*outcome| switch (outcome.*) {
                .results => |*results| {
                    const json = cli.inspectBatchJson(init.gpa, entry.ordinal, entry.path, results) catch |err| {
                        try writeBatchInternalFailure(init, manifest_path, entry, err);
                        summary.internal_failed += 1;
                        try finishBatchEntry(init, &summary, emit_progress);
                        continue;
                    };
                    defer init.gpa.free(json);
                    try writeStdout(init.io, json);
                    try writeStdout(init.io, "\n");
                    summary.succeeded += 1;
                    summary.blocks_processed += results.blocks.len;
                },
                .parser_diagnostic => |diagnostic| {
                    try writeBatchParserDiagnostic(init, manifest_path, entry, diagnostic);
                    summary.data_failed += 1;
                },
                .summary_diagnostic => |diagnostic| {
                    try writeBatchTypedDiagnostic(init, manifest_path, entry, diagnostic);
                    summary.data_failed += 1;
                },
            },
        }
        try finishBatchEntry(init, &summary, emit_progress);
    }

    if (cancel_exit == null) cancel_exit = observeCancellation(&summary);
    try writeBatchSummary(init, summary);
    return cancel_exit orelse batchExitCode(summary);
}

/// Inputs that one load transaction may hold. The pipeline bounds what is
/// parsed ahead, so a batch is also never more than it holds.
const max_batch_inputs = 64;

fn loadImportOptions(
    entry: batch.Entry,
    manifest_path: []const u8,
    profile_name: []const u8,
    conflict_policy: cli.ConflictPolicy,
    first_block_ordinal: usize,
    selection: *const Selection,
) zmine.postgres.ImportOptions {
    return .{
        .provenance = .{
            .source = entry.path,
            .manifest_source = manifest_path,
            .profile_name = profile_name,
            .tool = "zmine",
            .tool_version = build_options.version,
        },
        .on_conflict = postgresPolicy(conflict_policy),
        .input_ordinal = entry.ordinal,
        .first_block_ordinal = first_block_ordinal,
        .categories = selection,
    };
}

fn runLoadBatch(
    init: std.process.Init,
    manifest_path: []const u8,
    jobs: usize,
    emit_progress: bool,
    profile_name: []const u8,
    conflict_policy: cli.ConflictPolicy,
    selection: *const Selection,
    schema: ?[]const u8,
    supplements: Supplements,
) !u8 {
    const layout = (profile.resolve(profile_name) catch unreachable).layout;
    var cancellation = cancel.Guard.install();
    defer cancellation.deinit();
    const conflict_name = conflictPolicyName(conflict_policy);
    var manifest = batch.readManifest(init.gpa, init.io, manifest_path) catch |err| {
        try writeManifestFailure(init.io, manifest_path, err);
        var summary = initBatchSummary("load", manifest_path, profile_name, conflict_name, jobs, 0);
        summary.manifest_failed = true;
        if (err == error.OutOfMemory) summary.internal_failed = 1;
        try writeBatchSummary(init, summary);
        return if (err == error.OutOfMemory) Exit.internal else Exit.input_error;
    };
    defer manifest.deinit();
    var summary = initBatchSummary(
        "load",
        manifest_path,
        profile_name,
        conflict_name,
        jobs,
        manifest.entries.len,
    );
    var cancel_exit: ?u8 = observeCancellation(&summary);
    if (cancel_exit) |exit_code| {
        try writeBatchSummary(init, summary);
        return exit_code;
    }

    const connection = connectionOptions(init, manifest_path) catch |err| {
        try writeDatabaseFailure(init.io, manifest_path, err, null);
        summary.database_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return Exit.database_error;
    };
    defer if (connection.allocated_host) |host| init.gpa.free(host);
    var conn = pg.Conn.openAndAuth(init.gpa, connection.connect, connection.auth) catch |err| {
        try writeDatabaseFailure(init.io, manifest_path, err, null);
        summary.database_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return Exit.database_error;
    };
    defer conn.deinit();
    cancel_exit = observeCancellation(&summary);
    if (cancel_exit) |exit_code| {
        try writeBatchSummary(init, summary);
        return exit_code;
    }
    if (schema) |name| zmine.postgres.useSchema(&conn, name) catch |err| {
        try writeDatabaseFailure(init.io, manifest_path, err, &conn);
        summary.database_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return Exit.database_error;
    };
    zmine.postgres.createSchema(&conn, layout, selection) catch |err| {
        try writeDatabaseFailure(init.io, manifest_path, err, &conn);
        summary.database_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return Exit.database_error;
    };

    const pipeline = batch.Pipeline.init(init.gpa, init.io, manifest.entries, jobs, .{
        .ingest = .{ .categories = selection, .layout = layout },
        .plus_directory = supplements.plus,
        .validation_directory = supplements.validation,
    }) catch |err| {
        try writeInternalFailure(init.io, err);
        summary.internal_failed = manifest.entries.len;
        summary.completed = summary.total;
        try writeBatchSummary(init, summary);
        return batchExitCode(summary);
    };
    defer pipeline.deinit();

    var block_ordinal: usize = 0;
    var next_entry: usize = 0;
    var group: [max_batch_inputs]*input.Result = undefined;
    var group_ordinals: [max_batch_inputs]?usize = undefined;
    var batch_inputs: [max_batch_inputs]zmine.postgres.BatchInput = undefined;
    var receipts: [max_batch_inputs]zmine.postgres.ImportReceipt = undefined;
    while (next_entry < manifest.entries.len) {
        if (observeCancellation(&summary)) |exit_code| {
            cancel_exit = exit_code;
            pipeline.stop();
            break;
        }
        group[0] = pipeline.take().?;
        var count: usize = 1;
        defer for (0..count) |_| pipeline.release();
        // Waiting for this result may have taken a while; do not open a
        // transaction for it if cancellation arrived in the meantime.
        if (observeCancellation(&summary)) |exit_code| {
            cancel_exit = exit_code;
            pipeline.stop();
            break;
        }
        // The input whose turn it is is written now, never held back for
        // more; the inputs after it that are already parsed share its
        // transaction. A group is reported as a whole, so cancellation is
        // observed between groups.
        if (conflict_policy != .sync) {
            while (count < max_batch_inputs and next_entry + count < manifest.entries.len) : (count += 1) {
                group[count] = pipeline.peek(count) orelse break;
            }
        }
        const entries = manifest.entries[next_entry..][0..count];
        next_entry += count;

        var batch_len: usize = 0;
        for (group[0..count], entries, group_ordinals[0..count]) |item, entry, *ordinal| {
            ordinal.* = null;
            const results = switch (item.*) {
                .outcome => |*outcome| switch (outcome.*) {
                    .results => |*results| results,
                    else => continue,
                },
                .failure => continue,
            };
            const next_block_ordinal = std.math.add(usize, block_ordinal, results.blocks.len) catch continue;
            ordinal.* = block_ordinal;
            batch_inputs[batch_len] = .{
                .results = results,
                .options = loadImportOptions(entry, manifest_path, profile_name, conflict_policy, block_ordinal, selection),
            };
            batch_len += 1;
            block_ordinal = next_block_ordinal;
        }
        // A failed batch has left nothing behind; its inputs are then
        // written one by one, which reports each failure as it would be
        // reported without batching.
        const batched = batch_len >= 2 and if (zmine.postgres.importBatch(
            &conn,
            batch_inputs[0..batch_len],
            receipts[0..batch_len],
        )) true else |_| false;

        var batch_index: usize = 0;
        for (group[0..count], entries, group_ordinals[0..count]) |item, entry, ordinal| {
            switch (item.*) {
                .failure => |failure| {
                    try writeBatchInputFailure(init, manifest_path, entry, failure);
                    if (failure.stage == .memory)
                        summary.internal_failed += 1
                    else
                        summary.input_failed += 1;
                },
                .outcome => |*outcome| switch (outcome.*) {
                    .results => |*results| {
                        if (ordinal == null) {
                            try writeBatchInternalFailure(
                                init,
                                manifest_path,
                                entry,
                                error.ValueOutOfRange,
                            );
                            summary.internal_failed += 1;
                            try finishBatchEntry(init, &summary, emit_progress);
                            continue;
                        }
                        const position = batch_index;
                        batch_index += 1;
                        const receipt = if (batched) receipts[position] else zmine.postgres.importResults(
                            &conn,
                            results,
                            batch_inputs[position].options,
                        ) catch |err| {
                            try writeBatchDatabaseFailure(init, manifest_path, entry, err, &conn);
                            for (results.blocks) |*block_result| {
                                try writeBatchBlockResult(
                                    init,
                                    entry,
                                    block_result.name,
                                    "failed",
                                    null,
                                    profile_name,
                                    conflict_name,
                                );
                            }
                            summary.database_failed += 1;
                            try writeBatchLoadResult(
                                init,
                                entry,
                                null,
                                .{ .run_id = 0, .blocks_loaded = 0, .warnings = 0 },
                                results.blocks.len,
                                profile_name,
                                conflict_name,
                            );
                            try finishBatchEntry(init, &summary, emit_progress);
                            continue;
                        };
                        for (results.blocks) |*block_result| {
                            try writeBatchBlockResult(
                                init,
                                entry,
                                block_result.name,
                                if (conflict_policy == .sync) "synced" else "loaded",
                                receipt.run_id,
                                profile_name,
                                conflict_name,
                            );
                        }
                        summary.blocks_processed += results.blocks.len;
                        summary.succeeded += 1;
                        try writeBatchLoadResult(
                            init,
                            entry,
                            receipt.run_id,
                            receipt,
                            0,
                            profile_name,
                            conflict_name,
                        );
                    },
                    .parser_diagnostic => |diagnostic| {
                        try writeBatchParserDiagnostic(init, manifest_path, entry, diagnostic);
                        summary.data_failed += 1;
                    },
                    .summary_diagnostic => |diagnostic| {
                        try writeBatchTypedDiagnostic(init, manifest_path, entry, diagnostic);
                        summary.data_failed += 1;
                    },
                },
            }
            try finishBatchEntry(init, &summary, emit_progress);
        }
    }

    if (cancel_exit == null) cancel_exit = observeCancellation(&summary);
    // A chem load ends by bringing the search table up to date with
    // whatever was committed, also after a failure or a cancellation.
    if (layout == .chem) {
        if (zmine.postgres.refreshMolecules(&conn)) |molecules| {
            const json = try init.gpa.print(
                "{{\"schema_version\":1,\"type\":\"chem_molecules\",\"molecules\":{?d}}}\n",
                .{molecules},
            );
            defer init.gpa.free(json);
            try writeStdout(init.io, json);
        } else |err| {
            try writeDatabaseFailure(init.io, manifest_path, err, &conn);
            try writeBatchSummary(init, summary);
            return cancel_exit orelse Exit.database_error;
        }
    }
    try writeBatchSummary(init, summary);
    return cancel_exit orelse batchExitCode(summary);
}

/// Parse every manifest input with all categories selected and write one
/// JSON document totalling what was found. Nothing is written to a database.
fn runSurvey(init: std.process.Init, manifest_path: []const u8, jobs: usize) !u8 {
    var cancellation = cancel.Guard.install();
    defer cancellation.deinit();
    var manifest = batch.readManifest(init.gpa, init.io, manifest_path) catch |err| {
        try writeManifestFailure(init.io, manifest_path, err);
        return if (err == error.OutOfMemory) Exit.internal else Exit.input_error;
    };
    defer manifest.deinit();

    var totals = survey.Survey.init(init.gpa) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer totals.deinit();

    const selection = zmine.category.Selection.everything();
    const pipeline = batch.Pipeline.init(
        init.gpa,
        init.io,
        manifest.entries,
        jobs,
        .{ .ingest = .{ .categories = &selection } },
    ) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer pipeline.deinit();

    var counts: survey.InputCounts = .{ .total = manifest.entries.len };
    var cancel_exit: ?u8 = null;
    for (manifest.entries) |entry| {
        if (cancel.poll()) |request| {
            cancel_exit = request.exit_code;
            pipeline.stop();
            break;
        }
        const item = pipeline.take().?;
        defer pipeline.release();
        switch (item.*) {
            .failure => |failure| {
                try writeBatchInputFailure(init, manifest_path, entry, failure);
                if (failure.stage == .memory)
                    counts.internal_failed += 1
                else
                    counts.input_failed += 1;
            },
            .outcome => |*outcome| switch (outcome.*) {
                .results => |*results| if (totals.add(entry.path, results)) {
                    counts.succeeded += 1;
                } else |err| {
                    try writeBatchInternalFailure(init, manifest_path, entry, err);
                    counts.internal_failed += 1;
                },
                .parser_diagnostic => |diagnostic| {
                    try writeBatchParserDiagnostic(init, manifest_path, entry, diagnostic);
                    counts.data_failed += 1;
                },
                .summary_diagnostic => |diagnostic| {
                    try writeBatchTypedDiagnostic(init, manifest_path, entry, diagnostic);
                    counts.data_failed += 1;
                },
            },
        }
        counts.completed += 1;
    }
    counts.cancelled = cancel_exit != null;

    const json = totals.jsonAlloc(init.gpa, counts) catch |err| {
        try writeInternalFailure(init.io, err);
        return Exit.internal;
    };
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");

    if (cancel_exit) |exit_code| return exit_code;
    if (counts.internal_failed != 0) return Exit.internal;
    if (counts.data_failed != 0) return Exit.data_error;
    if (counts.input_failed != 0) return Exit.input_error;
    return Exit.success;
}

fn initBatchSummary(
    command: []const u8,
    manifest: []const u8,
    profile_name: []const u8,
    on_conflict: ?[]const u8,
    jobs: usize,
    total: usize,
) batch.Summary {
    return .{
        .command = command,
        .manifest = manifest,
        .profile = profile_name,
        .on_conflict = on_conflict,
        .jobs = jobs,
        .total = total,
        .completed = 0,
        .manifest_failed = false,
        .cancelled = false,
        .cancel_signal = null,
        .succeeded = 0,
        .input_failed = 0,
        .data_failed = 0,
        .database_failed = 0,
        .internal_failed = 0,
        .blocks_processed = 0,
    };
}

fn observeCancellation(summary: *batch.Summary) ?u8 {
    const request = cancel.poll() orelse return null;
    summary.cancelled = true;
    summary.cancel_signal = request.signal_name;
    return request.exit_code;
}

fn finishBatchEntry(
    init: std.process.Init,
    summary: *batch.Summary,
    emit_progress: bool,
) !void {
    summary.completed += 1;
    if (!emit_progress) return;
    const json = try batch.progressJson(init.gpa, summary.*);
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
}

fn batchExitCode(summary: batch.Summary) u8 {
    if (summary.internal_failed != 0) return Exit.internal;
    if (summary.database_failed != 0) return Exit.database_error;
    if (summary.data_failed != 0) return Exit.data_error;
    if (summary.input_failed != 0) return Exit.input_error;
    return Exit.success;
}

fn writeBatchSummary(init: std.process.Init, summary: batch.Summary) !void {
    const json = try batch.summaryJson(init.gpa, summary);
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
}

const LoadResult = struct {
    schema_version: u8 = 1,
    type: []const u8 = "load_result",
    ordinal: usize,
    source: []const u8,
    run_id: ?i64,
    profile: []const u8,
    on_conflict: []const u8,
    blocks_loaded: usize,
    blocks_failed: usize,
    /// Warnings stored for the run; zero when nothing was loaded.
    warnings: usize,
    /// Blocks `--on-conflict sync` found equal and left alone.
    blocks_unchanged: usize = 0,
    /// Blocks of the source that `--on-conflict sync` deleted.
    blocks_deleted: usize = 0,
};

fn writeBatchLoadResult(
    init: std.process.Init,
    entry: batch.Entry,
    run_id: ?i64,
    receipt: zmine.postgres.ImportReceipt,
    failed: usize,
    profile_name: []const u8,
    on_conflict: []const u8,
) !void {
    const json = try std.json.Stringify.valueAlloc(init.gpa, LoadResult{
        .ordinal = entry.ordinal,
        .source = entry.path,
        .run_id = run_id,
        .profile = profile_name,
        .on_conflict = on_conflict,
        .blocks_loaded = receipt.blocks_loaded,
        .blocks_unchanged = receipt.blocks_unchanged,
        .blocks_deleted = receipt.blocks_deleted,
        .blocks_failed = failed,
        .warnings = receipt.warnings,
    }, .{});
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
}

const BlockLoadResult = struct {
    schema_version: u8 = 1,
    type: []const u8 = "load_block_result",
    ordinal: usize,
    source: []const u8,
    block: []const u8,
    status: []const u8,
    run_id: ?i64,
    profile: []const u8,
    on_conflict: []const u8,
};

fn writeBatchBlockResult(
    init: std.process.Init,
    entry: batch.Entry,
    block_name: []const u8,
    status: []const u8,
    run_id: ?i64,
    profile_name: []const u8,
    on_conflict: []const u8,
) !void {
    const json = try std.json.Stringify.valueAlloc(init.gpa, BlockLoadResult{
        .ordinal = entry.ordinal,
        .source = entry.path,
        .block = block_name,
        .status = status,
        .run_id = run_id,
        .profile = profile_name,
        .on_conflict = on_conflict,
    }, .{});
    defer init.gpa.free(json);
    try writeStdout(init.io, json);
    try writeStdout(init.io, "\n");
}

fn postgresPolicy(policy: cli.ConflictPolicy) zmine.postgres.ConflictPolicy {
    return switch (policy) {
        .@"error" => .@"error",
        .replace => .replace,
        .sync => .sync,
    };
}

fn conflictPolicyName(policy: cli.ConflictPolicy) []const u8 {
    return switch (policy) {
        .@"error" => "error",
        .replace => "replace",
        .sync => "sync",
    };
}

const ResultsOrExit = union(enum) {
    results: zmine.ingest.Results,
    exit_code: u8,
};

fn tryResults(init: std.process.Init, path: []const u8, options: input.Options) !ResultsOrExit {
    const input_result = input.ingestPath(init.gpa, init.io, path, options);
    switch (input_result) {
        .failure => |failure| {
            switch (failure.stage) {
                .memory => {
                    try writeInternalFailure(init.io, failure.reason);
                    return .{ .exit_code = Exit.internal };
                },
                .open, .read, .decompress, .plus, .validation => {
                    const stage = switch (failure.stage) {
                        .open => "open",
                        .read => "read",
                        .decompress => "decompress",
                        .plus => "plus",
                        .validation => "validation",
                        .memory => unreachable,
                    };
                    const message = try init.gpa.print(
                        "error: input: {s}: {s} failed ({s})\n",
                        .{ path, stage, @errorName(failure.reason) },
                    );
                    defer init.gpa.free(message);
                    try writeStderr(init.io, message);
                    return .{ .exit_code = Exit.input_error };
                },
            }
        },
        .outcome => |outcome| switch (outcome) {
            .results => |results| return .{ .results = results },
            .parser_diagnostic => |diagnostic| {
                const message = try init.gpa.print(
                    "error: parse: {s}:{d}:{d}: {s}: {s}\n",
                    .{
                        diagnostic.source,
                        diagnostic.location.line,
                        diagnostic.location.column,
                        @tagName(diagnostic.code),
                        diagnostic.message,
                    },
                );
                defer init.gpa.free(message);
                try writeStderr(init.io, message);
                return .{ .exit_code = Exit.data_error };
            },
            .summary_diagnostic => |diagnostic| {
                const message = if (diagnostic.location) |location|
                    try init.gpa.print(
                        "error: typed: {s}:{d}:{d}: {s}: {s}\n",
                        .{ diagnostic.source, location.line, location.column, @tagName(diagnostic.code), diagnostic.message },
                    )
                else
                    try init.gpa.print(
                        "error: typed: {s}: {s}: {s}\n",
                        .{ diagnostic.source, @tagName(diagnostic.code), diagnostic.message },
                    );
                defer init.gpa.free(message);
                try writeStderr(init.io, message);
                return .{ .exit_code = Exit.data_error };
            },
        },
    }
}

const ConnectionOptions = struct {
    connect: pg.Conn.Opts,
    auth: pg.Conn.AuthOpts,
    allocated_host: ?[]u8,
};

fn connectionOptions(init: std.process.Init, path: []const u8) !ConnectionOptions {
    _ = path;
    const env = init.environ_map;
    const host = env.get("PGHOST") orelse return error.MissingPgHost;
    const port_text = env.get("PGPORT") orelse "5432";
    const username = env.get("PGUSER") orelse return error.MissingPgUser;
    const database = env.get("PGDATABASE") orelse return error.MissingPgDatabase;
    const port = std.fmt.parseInt(u16, port_text, 10) catch return error.InvalidPgPort;

    var allocated_host: ?[]u8 = null;
    errdefer if (allocated_host) |value| init.gpa.free(value);
    const connect_host: []const u8 = if (std.fs.path.isAbsolute(host)) blk: {
        const socket = try init.gpa.print("{s}/.s.PGSQL.{d}", .{ host, port });
        allocated_host = socket;
        break :blk socket;
    } else host;

    return .{
        .connect = .{ .host = connect_host, .port = port, .io = init.io },
        .auth = .{
            .username = username,
            .database = database,
            .password = env.get("PGPASSWORD"),
            .application_name = "zmine",
        },
        .allocated_host = allocated_host,
    };
}

fn writeArgumentFailure(io: std.Io, failure: cli.ArgumentFailure) !void {
    var buffer: [512]u8 = undefined;
    const message = switch (failure.kind) {
        .unknown_argument => try std.fmt.bufPrint(&buffer, "error: unknown argument '{s}'\n", .{failure.value.?}),
        .unknown_command => try std.fmt.bufPrint(&buffer, "error: unknown command '{s}'\n", .{failure.value.?}),
        .missing_path => "error: command requires exactly one PATH\n",
        .extra_argument => try std.fmt.bufPrint(&buffer, "error: unexpected argument '{s}'\n", .{failure.value.?}),
        .missing_option_value => try std.fmt.bufPrint(&buffer, "error: option '{s}' requires a value\n", .{failure.value.?}),
        .duplicate_option => try std.fmt.bufPrint(&buffer, "error: option '{s}' was specified more than once\n", .{failure.value.?}),
        .invalid_jobs => try std.fmt.bufPrint(&buffer, "error: invalid --jobs value '{s}' (expected 1..32)\n", .{failure.value.?}),
        .jobs_require_manifest => "error: --jobs requires --manifest FILE\n",
        .progress_requires_manifest => "error: --progress requires --manifest FILE\n",
        .conflicting_input => "error: PATH and --manifest cannot be used together\n",
        .invalid_profile_command => "error: expected 'profile show [NAME]'\n",
        .invalid_conflict_policy => try std.fmt.bufPrint(
            &buffer,
            "error: invalid --on-conflict value '{s}' (expected error or replace)\n",
            .{failure.value.?},
        ),
        .on_conflict_requires_load => "error: --on-conflict is only valid with load\n",
        .categories_require_load => "error: --categories is only valid with load and profile show\n",
        .schema_requires_load => "error: --schema is only valid with load\n",
        .plus_requires_load => "error: --plus is only valid with load\n",
        .validation_requires_load => "error: --validation is only valid with load\n",
        .survey_requires_manifest => "error: survey requires --manifest FILE and takes no path\n",
        .invalid_listen_address => try std.fmt.bufPrint(
            &buffer,
            "error: invalid --listen value '{s}' (expected ADDRESS:PORT, such as 127.0.0.1:8080 or [::1]:8080)\n",
            .{failure.value.?},
        ),
        .sync_user_requires_allow_sync => "error: --sync-user requires --allow-sync DIR\n",
        .sync_fetch_requires_allow_sync => "error: --sync-fetch requires --allow-sync DIR\n",
        .invalid_fetch_source => try std.fmt.bufPrint(
            &buffer,
            "error: '{s}' is not a site (pdbj, rcsb, pdbe) an rsync source (rsync://HOST/MODULE/PATH or HOST::MODULE/PATH), or an absolute folder\n",
            .{failure.value.?},
        ),
        .invalid_compare => try std.fmt.bufPrint(
            &buffer,
            "error: invalid --compare value '{s}' (expected a comma-separated list of path, size, time, merged)\n",
            .{failure.value.?},
        ),
        .fetch_option_requires_fetch => try std.fmt.bufPrint(&buffer, "error: {s} requires --fetch SOURCE\n", .{failure.value.?}),
        .too_many_rsync_args => "error: --rsync-arg may be given at most 16 times\n",
        .compare_with_reload_all => "error: --reload-all loads every entry again; it cannot be used with --compare\n",
        .relocate_requires_folders => "error: relocate requires --from DIR and --to DIR\n",
        .invalid_relocate_folder => try std.fmt.bufPrint(&buffer, "error: '{s}' is not an absolute folder other than /\n", .{failure.value.?}),
        .invalid_max_rows => try std.fmt.bufPrint(
            &buffer,
            "error: invalid --max-rows value '{s}' (expected 1..1000000, or 1..100000 for mcp)\n",
            .{failure.value.?},
        ),
        .invalid_max_output_bytes => try std.fmt.bufPrint(
            &buffer,
            "error: invalid --max-output-bytes value '{s}' (expected 1000..10000000)\n",
            .{failure.value.?},
        ),
    };
    try writeStderr(io, message);
}

fn writeUnknownProfile(io: std.Io, name: []const u8) !void {
    var buffer: [512]u8 = undefined;
    const message = try std.fmt.bufPrint(&buffer, "error: unknown profile '{s}'\n", .{name});
    try writeStderr(io, message);
}

fn writeManifestFailure(io: std.Io, manifest: []const u8, err: anyerror) !void {
    var buffer: [1024]u8 = undefined;
    const message = try std.fmt.bufPrint(
        &buffer,
        "error: manifest: {s}: operation failed ({s})\n",
        .{ manifest, @errorName(err) },
    );
    try writeStderr(io, message);
}

fn writeBatchInputFailure(
    init: std.process.Init,
    manifest: []const u8,
    entry: batch.Entry,
    failure: input.Failure,
) !void {
    const stage = switch (failure.stage) {
        .open => "open",
        .read => "read",
        .decompress => "decompress",
        .plus => "plus",
        .validation => "validation",
        .memory => "internal",
    };
    const message = try init.gpa.print(
        "error: batch[{d}]: {s}:{d}: {s}: {s} failed ({s})\n",
        .{ entry.ordinal, manifest, entry.line, entry.path, stage, @errorName(failure.reason) },
    );
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
}

fn writeBatchParserDiagnostic(
    init: std.process.Init,
    manifest: []const u8,
    entry: batch.Entry,
    diagnostic: zmine.cif.parser.Diagnostic,
) !void {
    const message = try init.gpa.print(
        "error: batch[{d}]: {s}:{d}: parse: {s}:{d}:{d}: {s}: {s}\n",
        .{
            entry.ordinal,
            manifest,
            entry.line,
            diagnostic.source,
            diagnostic.location.line,
            diagnostic.location.column,
            @tagName(diagnostic.code),
            diagnostic.message,
        },
    );
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
}

fn writeBatchTypedDiagnostic(
    init: std.process.Init,
    manifest: []const u8,
    entry: batch.Entry,
    diagnostic: zmine.ingest.SummaryDiagnostic,
) !void {
    const message = if (diagnostic.location) |location|
        try init.gpa.print(
            "error: batch[{d}]: {s}:{d}: typed: {s}:{d}:{d}: {s}: {s}\n",
            .{
                entry.ordinal,
                manifest,
                entry.line,
                diagnostic.source,
                location.line,
                location.column,
                @tagName(diagnostic.code),
                diagnostic.message,
            },
        )
    else
        try init.gpa.print(
            "error: batch[{d}]: {s}:{d}: typed: {s}: {s}: {s}\n",
            .{ entry.ordinal, manifest, entry.line, diagnostic.source, @tagName(diagnostic.code), diagnostic.message },
        );
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
}

fn writeBatchDatabaseFailure(
    init: std.process.Init,
    manifest: []const u8,
    entry: batch.Entry,
    err: anyerror,
    conn: ?*const pg.Conn,
) !void {
    var detail: [server_detail_bytes]u8 = undefined;
    const message = try init.gpa.print(
        "error: batch[{d}]: {s}:{d}: database: {s}: operation failed ({s}){s}\n",
        .{ entry.ordinal, manifest, entry.line, entry.path, @errorName(err), serverDetail(conn, err, &detail) },
    );
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
}

const server_detail_bytes = 1024;

/// What PostgreSQL itself reported for a failed statement, as
/// `: SQLSTATE message: detail`, cut to the buffer; empty when the failure
/// did not come from the server.
fn serverDetail(conn: ?*const pg.Conn, err: anyerror, buffer: []u8) []const u8 {
    if (err != error.PG) return "";
    const report = (conn orelse return "").err orelse return "";
    var writer: std.Io.Writer = .fixed(buffer);
    writer.print(": {s} {s}", .{ report.code, report.message }) catch {};
    if (report.detail) |detail| writer.print(": {s}", .{detail}) catch {};
    return writer.buffered();
}

fn writeBatchInternalFailure(
    init: std.process.Init,
    manifest: []const u8,
    entry: batch.Entry,
    err: anyerror,
) !void {
    const message = try init.gpa.print(
        "error: batch[{d}]: {s}:{d}: {s}: internal failure ({s})\n",
        .{ entry.ordinal, manifest, entry.line, entry.path, @errorName(err) },
    );
    defer init.gpa.free(message);
    try writeStderr(init.io, message);
}

fn writeDatabaseFailure(io: std.Io, path: []const u8, err: anyerror, conn: ?*const pg.Conn) !void {
    var detail: [server_detail_bytes]u8 = undefined;
    var buffer: [2 * server_detail_bytes]u8 = undefined;
    const message = std.fmt.bufPrint(
        &buffer,
        "error: database: {s}: operation failed ({s}){s}\n",
        .{ path, @errorName(err), serverDetail(conn, err, &detail) },
    ) catch try std.fmt.bufPrint(
        &buffer,
        "error: database: {s}: operation failed ({s})\n",
        .{ path[0..@min(path.len, server_detail_bytes)], @errorName(err) },
    );
    try writeStderr(io, message);
}

fn writeInternalFailure(io: std.Io, err: anyerror) !void {
    var buffer: [256]u8 = undefined;
    const message = try std.fmt.bufPrint(&buffer, "error: internal failure ({s})\n", .{@errorName(err)});
    try writeStderr(io, message);
}

test "usage identifies commands and exit codes" {
    try std.testing.expect(std.mem.startsWith(u8, usage, "zmine "));
    try std.testing.expect(std.mem.indexOf(u8, usage, "zmine inspect PATH") != null);
    try std.testing.expect(std.mem.indexOf(u8, usage, "--manifest FILE") != null);
    try std.testing.expect(std.mem.indexOf(u8, usage, "profile show [NAME]") != null);
    try std.testing.expect(std.mem.indexOf(u8, usage, "5 database failure") != null);
}

test {
    _ = cli;
    _ = input;
    _ = batch;
    _ = sync;
    _ = serve;
    _ = mcp;
    _ = profile;
    _ = survey;
}
