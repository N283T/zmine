//! `zmine serve`: a read-only HTTP/JSON API over one entry schema and the
//! browser front end that uses it (docs/GUI.md).
//!
//! Each of a fixed number of worker threads owns one PostgreSQL connection
//! and serves one HTTP request at a time: it accepts a connection, answers
//! one request, and closes it. Every connection's transactions are read
//! only and bounded by a statement timeout; the database role is what keeps
//! a client from writing (docs/GUI.md#connections-and-roles).
//!
//! Every response body that holds data is built by PostgreSQL as JSON text,
//! so that column types known only at run time need no handling here.

const std = @import("std");
const pg = @import("pg");
const zmine = @import("zmine");
const web = @import("web");
const build_options = @import("build_options");
const search = @import("serve/search.zig");
const entry_page = @import("serve/entry.zig");
const sql_console = @import("serve/sql.zig");
const compound = @import("serve/compound.zig");
const depict = @import("serve/depict.zig");
const picture = @import("serve/picture.zig");
const structure = @import("serve/structure.zig");
const ops = @import("serve/ops.zig");
const job = @import("serve/job.zig");
const catalog = zmine.catalog;
const Selection = zmine.category.Selection;

pub const default_port: u16 = 8080;
pub const default_workers: usize = 4;
pub const max_workers: usize = 32;
const statement_timeout = "30s";
const max_body_bytes = 64 * 1024;
const default_category_rows = 1000;
const max_category_rows = 100_000;

pub const Options = struct {
    address: std.Io.net.IpAddress,
    schema: ?[]const u8,
    workers: usize,
    connect: pg.Conn.Opts,
    auth: pg.Conn.AuthOpts,
    /// Rows a SQL console result shows; a CSV download has no cap.
    max_rows: u32 = default_max_rows,
    /// The chem schema the compound pages search, if any.
    chem_schema: ?[]const u8 = null,
    /// With a mirror folder, the operations page can start a sync of it.
    sync: ?SyncOptions = null,
    /// A folder to keep entry pictures in; without one each is drawn
    /// whenever it is asked for.
    picture_cache: ?[]const u8 = null,
};

pub const SyncOptions = struct {
    /// The mirror folder, absolute.
    root: []const u8,
    /// The role the sync connects as; null for the server's own.
    user: ?[]const u8,
    /// The site or rsync source the sync fetches from first; null to sync
    /// the folder as it is.
    fetch: ?[]const u8 = null,
    /// The server's environment, which the sync inherits.
    environ: *const std.process.Environ.Map,
};

pub const default_max_rows: u32 = 10_000;

/// What every worker shares, fixed at start.
const State = struct {
    io: std.Io,
    gpa: std.mem.Allocator,
    options: Options,
    selection: Selection,
    /// `/api/info`.
    info_json: []const u8,
    /// `/api/attributes`.
    attributes_json: []const u8,
    /// `/api/dictionary`.
    dictionary_json: []const u8,
    /// `/api/dictionary/{category}`, for every category of the catalog.
    dictionary_categories: std.StringHashMapUnmanaged([]const u8),
    /// Facets counted, kept until the data change.
    facets: FacetCache = .{},
    /// The entry detail query; `$1` is the requested ID.
    entry_sql: []const u8,
    /// Present with `--chem-schema`.
    chem: ?Chem,
    /// Present with `--allow-sync`.
    job: ?*job.Job,
    /// Null in `zmine mcp`, which answers without HTTP.
    server: ?*std.Io.net.Server,
    /// Present with `--picture-cache`.
    picture_cache: ?std.Io.Dir,
    /// Pictures drawn at once, each holding a whole file in memory.
    picture_slots: std.Io.Semaphore,
};

const Chem = struct {
    schemas: compound.Schemas,
    /// The compound detail query; `$1` is the compound ID in upper case.
    detail_sql: []const u8,
    /// `select canonical_smiles` of a compound; `$1` as above.
    smiles_sql: []const u8,
    /// The atoms and bonds of a compound's first definition, for structure
    /// files; null unless `chem_comp_atom` and `chem_comp_bond` are loaded.
    structure_sql: ?[]const u8,
    /// Every loaded category of a compound's definition blocks; `$1` as above.
    definition_sql: []const u8,
};

pub const StartError = error{
    NotZmineSchema,
    UnsupportedSchemaVersion,
    NotEntryLayout,
    InvalidSchemaMetadata,
    NotChemSchema,
};

/// Serve until the process is stopped. Errors before listening are
/// returned; the caller reports them. `ready` receives the address once the
/// server listens, with the port resolved when 0 was asked for.
pub fn run(gpa: std.mem.Allocator, io: std.Io, options: Options, ready: *std.Io.Writer) !void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var conn = try openConnection(gpa, options);
    var conn_owned = true;
    defer if (conn_owned) conn.deinit();
    const prepared = try prepare(gpa, io, arena, options, &conn);
    var sync_job: ?job.Job = if (options.sync) |sync_options|
        .{ .io = io, .gpa = gpa, .config = try syncConfig(arena, io, sync_options, options.schema, prepared.metadata.categories) }
    else
        null;
    if (options.sync != null and !isLoopback(options.address)) std.debug.print(
        "zmine serve: warning: --allow-sync on a non-loopback address lets anyone who reaches {f} start a sync\n",
        .{options.address},
    );

    const picture_cache: ?std.Io.Dir = if (options.picture_cache) |path| blk: {
        try std.Io.Dir.cwd().createDirPath(io, path);
        break :blk try std.Io.Dir.cwd().openDir(io, path, .{});
    } else null;
    defer if (picture_cache) |dir| dir.close(io);

    var server = try options.address.listen(io, .{ .reuse_address = true });
    defer server.deinit(io);

    var state = prepared.state;
    state.job = if (sync_job) |*value| value else null;
    state.server = &server;
    state.picture_cache = picture_cache;

    try ready.print("{f}\n", .{server.socket.address});
    try ready.flush();

    const threads = try gpa.alloc(std.Thread, options.workers - 1);
    defer gpa.free(threads);
    var spawned: usize = 0;
    defer for (threads[0..spawned]) |thread| thread.join();
    for (threads) |*thread| {
        thread.* = try std.Thread.spawn(.{}, workerMain, .{ &state, @as(?pg.Conn, null) });
        spawned += 1;
    }
    // Count the facets of every entry, the search page's first view, so
    // that its first visitor does not wait for them.
    if (std.Thread.spawn(.{}, warmFacets, .{&state})) |thread| thread.detach() else |err| logError("warm facets", err);
    // This thread is a worker too, with the connection that checked the schema.
    conn_owned = false;
    workerMain(&state, conn);
}

/// The server's routes without HTTP, for `zmine mcp` (docs/MCP.md): one
/// connection, set up as the server's are, answering one call at a time.
pub const Local = struct {
    arena_state: std.heap.ArenaAllocator,
    state: State,
    conn: ?pg.Conn,

    /// Connect and check the schemas as `run` does. `options.address`,
    /// `workers`, `sync`, and `picture_cache` are not used.
    pub fn open(gpa: std.mem.Allocator, io: std.Io, options: Options) !*Local {
        const self = try gpa.create(Local);
        errdefer gpa.destroy(self);
        self.arena_state = .init(gpa);
        errdefer self.arena_state.deinit();
        var conn = try openConnection(gpa, options);
        errdefer conn.deinit();
        const prepared = try prepare(gpa, io, self.arena_state.allocator(), options, &conn);
        self.state = prepared.state;
        self.conn = conn;
        return self;
    }

    pub fn deinit(self: *Local) void {
        const gpa = self.state.gpa;
        if (self.conn) |*open_conn| open_conn.deinit();
        self.state.facets.clear(gpa);
        self.state.facets.entries.deinit(gpa);
        gpa.free(self.state.facets.generation);
        self.arena_state.deinit();
        gpa.destroy(self);
    }

    pub fn selection(self: *const Local) *const Selection {
        return &self.state.selection;
    }

    /// The response of `GET` or `POST` to an `/api/` target, as the server
    /// would send it. Picture, file, and console targets are not routed.
    pub fn call(self: *Local, arena: std.mem.Allocator, method: std.http.Method, target: []const u8, body: []const u8) Response {
        return route(&self.state, arena, &self.conn, method, target, body) catch |err| blk: {
            logError(target, err);
            if (err != error.PG) self.dropConnection();
            break :blk errorResponse(arena, .internal_server_error, "internal", "the request failed", @errorName(err));
        };
    }

    /// One read-only statement, as the SQL console runs it, with at most
    /// `max_rows` rows.
    pub fn sql(self: *Local, arena: std.mem.Allocator, text: []const u8, max_rows: u32) Response {
        return consoleJson(&self.state, arena, &self.conn, text, max_rows) catch |err| blk: {
            logError("sql", err);
            self.dropConnection();
            break :blk errorResponse(arena, .internal_server_error, "internal", "the statement failed", @errorName(err));
        };
    }

    /// Whether the role may insert into `zmine_block`: a sign that it is
    /// not the read-only role the guarantees rest on.
    pub fn canWrite(self: *Local) !bool {
        if (self.conn == null) self.conn = try openConnection(self.state.gpa, self.state.options);
        const found = try self.conn.?.row("select has_table_privilege('zmine_block', 'INSERT')", .{});
        var row = found orelse return false;
        defer row.deinit() catch {};
        return try row.get(bool, 0);
    }

    fn dropConnection(self: *Local) void {
        if (self.conn) |*open_conn| {
            open_conn.deinit();
            self.conn = null;
        }
    }
};

const Prepared = struct {
    metadata: Metadata,
    /// Without the HTTP server, the sync job, and the picture cache.
    state: State,
};

/// Check the schemas on `conn` and build what every request reads.
fn prepare(gpa: std.mem.Allocator, io: std.Io, arena: std.mem.Allocator, options: Options, conn: *pg.Conn) !Prepared {
    const metadata = try readMetadata(arena, conn);
    const chem: ?Chem = if (options.chem_schema) |name| try readChem(arena, conn, name, &metadata.selection) else null;
    var info: std.Io.Writer.Allocating = .init(arena);
    {
        var stringify: std.json.Stringify = .{ .writer = &info.writer };
        try stringify.beginObject();
        try stringify.objectField("zmine_version");
        try stringify.write(build_options.version);
        try stringify.objectField("schema");
        try stringify.write(options.schema);
        try stringify.objectField("schema_version");
        try stringify.write(metadata.version);
        try stringify.objectField("layout");
        try stringify.write("entry");
        try stringify.objectField("categories");
        try stringify.beginArray();
        const names = try metadata.selection.namesAlloc(arena);
        for (names) |name| try stringify.write(name);
        try stringify.endArray();
        try stringify.objectField("chem_schema");
        try stringify.write(options.chem_schema);
        try stringify.objectField("structure_search");
        try stringify.write(if (chem) |value| value.schemas.extension != null else false);
        try stringify.objectField("structure_files");
        try stringify.write(if (chem) |value| value.structure_sql != null else false);
        try stringify.objectField("sync_allowed");
        try stringify.write(options.sync != null);
        try stringify.objectField("viewer");
        try stringify.write(web.zdepict_viewer_path);
        try stringify.endObject();
    }
    var attributes: std.Io.Writer.Allocating = .init(arena);
    try search.writeAttributes(&attributes.writer, &metadata.selection);

    return .{ .metadata = metadata, .state = .{
        .io = io,
        .gpa = gpa,
        .options = options,
        .selection = metadata.selection,
        .info_json = info.written(),
        .attributes_json = attributes.written(),
        .dictionary_json = try dictionaryJsonAlloc(arena, &metadata.selection),
        .dictionary_categories = try dictionaryCategoriesAlloc(arena),
        .entry_sql = try entrySqlAlloc(arena, &metadata.selection),
        .chem = chem,
        .job = null,
        .server = null,
        .picture_cache = null,
        .picture_slots = .{ .permits = @max(1, options.workers / 2) },
    } };
}

fn openConnection(gpa: std.mem.Allocator, options: Options) !pg.Conn {
    var conn = try pg.Conn.openAndAuth(gpa, options.connect, options.auth);
    errdefer conn.deinit();
    if (options.schema) |name| {
        var statement: []u8 = undefined;
        {
            var result = try conn.query("select pg_catalog.format('set search_path to %I', $1::text)", .{name});
            defer result.deinit();
            const row = (try result.next()) orelse return error.NotZmineSchema;
            statement = try gpa.dupe(u8, try row.get([]const u8, 0));
            try result.drain();
        }
        defer gpa.free(statement);
        _ = try conn.exec(statement, .{});
    }
    _ = try conn.exec("set default_transaction_read_only = on", .{});
    _ = try conn.exec("set statement_timeout = '" ++ statement_timeout ++ "'", .{});
    return conn;
}

const Metadata = struct {
    version: i64,
    selection: Selection,
    /// The stored selection text.
    categories: []const u8,
    entries: i64,
};

fn readMetadata(arena: std.mem.Allocator, conn: *pg.Conn) !Metadata {
    const exists = try conn.row("select to_regclass('zmine_schema_metadata') is not null", .{});
    if (exists) |found| {
        var row = found;
        defer row.deinit() catch {};
        if (!try row.get(bool, 0)) return error.NotZmineSchema;
    } else return error.NotZmineSchema;

    var result = try conn.query(
        "select schema_version, layout, categories from zmine_schema_metadata where schema_key = 'zmine'",
        .{},
    );
    defer result.deinit();
    const row = (try result.next()) orelse return error.InvalidSchemaMetadata;
    const version = try row.get(i64, 0);
    const layout = try arena.dupe(u8, try row.get([]const u8, 1));
    const categories = try arena.dupe(u8, try row.get([]const u8, 2));
    try result.drain();
    if (version != zmine.postgres.schema_version) return error.UnsupportedSchemaVersion;
    if (!std.mem.eql(u8, layout, "entry")) return error.NotEntryLayout;

    var selection: Selection = .none;
    if (categories.len != 0) {
        var names = std.mem.splitScalar(u8, categories, ',');
        while (names.next()) |name| selection.add(name) catch return error.InvalidSchemaMetadata;
    }

    var count = (try conn.row("select count(*) from zmine_block", .{})).?;
    defer count.deinit() catch {};
    return .{ .version = version, .selection = selection, .categories = categories, .entries = try count.get(i64, 0) };
}

fn isLoopback(address: std.Io.net.IpAddress) bool {
    return switch (address) {
        .ip4 => |ip4| ip4.bytes[0] == 127,
        .ip6 => |ip6| std.mem.eql(u8, &ip6.bytes, &(@as([15]u8, @splat(0)) ++ [_]u8{1})),
    };
}

/// The sync job's files, in a folder of its own under the temporary
/// directory: the selection file and the log.
fn syncConfig(
    arena: std.mem.Allocator,
    io: std.Io,
    sync_options: SyncOptions,
    schema: ?[]const u8,
    categories: []const u8,
) !job.Config {
    const tmp = sync_options.environ.get("TMPDIR") orelse "/tmp";
    const folder = try std.fmt.allocPrint(arena, "{s}/zmine-serve-{d}", .{
        std.mem.trimEnd(u8, tmp, "/"),
        std.Io.Timestamp.now(io, .real).nanoseconds,
    });
    try std.Io.Dir.createDirAbsolute(io, folder, .default_dir);
    const categories_path = try std.fmt.allocPrint(arena, "{s}/categories.txt", .{folder});
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = categories_path, .data = try job.selectionText(arena, categories) });
    const environ = try arena.create(std.process.Environ.Map);
    environ.* = try sync_options.environ.clone(arena);
    if (sync_options.user) |user| try environ.put("PGUSER", user);
    return .{
        .exe_path = try std.process.executablePathAlloc(io, arena),
        .root = sync_options.root,
        .fetch = sync_options.fetch,
        .schema = schema,
        .categories_path = categories_path,
        .log_path = try std.fmt.allocPrint(arena, "{s}/sync.log", .{folder}),
        .environ = environ,
    };
}

/// Check that `name` is a zmine chem schema of this version with the
/// compound view, and find the zchem extension.
fn readChem(arena: std.mem.Allocator, conn: *pg.Conn, name: []const u8, entry: *const Selection) !Chem {
    var result = try conn.query(
        \\select pg_catalog.format('%I', $1::text),
        \\    to_regclass(pg_catalog.format('%I.zmine_schema_metadata', $1::text)) is not null,
        \\    to_regclass(pg_catalog.format('%I.zmine_compound', $1::text)) is not null,
        \\    to_regclass(pg_catalog.format('%I.zmine_chem_mol', $1::text)) is not null,
        \\    (select pg_catalog.format('%I', n.nspname) from pg_catalog.pg_extension e
        \\        join pg_catalog.pg_namespace n on n.oid = e.extnamespace where e.extname = 'zchem')
    , .{name});
    defer result.deinit();
    const row = (try result.next()) orelse return error.NotChemSchema;
    const quoted = try arena.dupe(u8, try row.get([]const u8, 0));
    const has_metadata = try row.get(bool, 1);
    const has_compound = try row.get(bool, 2);
    const has_molecules = try row.get(bool, 3);
    const extension_name = try row.get(?[]const u8, 4);
    const extension: ?[]const u8 = if (extension_name) |text| try arena.dupe(u8, text) else null;
    try result.drain();
    if (!has_metadata) return error.NotChemSchema;

    const metadata_sql = try std.fmt.allocPrint(arena, "select schema_version, layout, categories from {s}.zmine_schema_metadata where schema_key = 'zmine'", .{quoted});
    var metadata = try conn.query(metadata_sql, .{});
    defer metadata.deinit();
    const meta = (try metadata.next()) orelse return error.InvalidSchemaMetadata;
    const version = try meta.get(i64, 0);
    const layout_is_chem = std.mem.eql(u8, try meta.get([]const u8, 1), "chem");
    const chem_categories = try arena.dupe(u8, try meta.get([]const u8, 2));
    const has_descriptors = listsCategory(chem_categories, "pdbx_chem_comp_descriptor");
    const has_structures = listsCategory(chem_categories, "chem_comp_atom") and listsCategory(chem_categories, "chem_comp_bond");
    try metadata.drain();
    if (version != zmine.postgres.schema_version) return error.UnsupportedSchemaVersion;
    if (!layout_is_chem or !has_compound) return error.NotChemSchema;

    const schemas: compound.Schemas = .{
        .chem = quoted,
        .extension = if (has_molecules) extension else null,
        .entry_chem_comp = entry.contains(catalog.findCategoryIndex("chem_comp").?),
        .entry_pdbx_molecule = entry.contains(catalog.findCategoryIndex("pdbx_molecule").?),
    };
    return .{
        .schemas = schemas,
        .detail_sql = try compound.detailSqlAlloc(arena, schemas, has_descriptors),
        .smiles_sql = try std.fmt.allocPrint(arena, "select canonical_smiles from {s}.zmine_compound where compound_id = $1::text", .{quoted}),
        .structure_sql = if (has_structures) try structure.sqlAlloc(arena, quoted) else null,
        .definition_sql = try compound.definitionSqlAlloc(arena, quoted, chem_categories),
    };
}

/// Whether a comma-separated list of category names has `name`.
fn listsCategory(list: []const u8, name: []const u8) bool {
    var names = std.mem.splitScalar(u8, list, ',');
    while (names.next()) |listed| {
        if (std.mem.eql(u8, std.mem.trim(u8, listed, " "), name)) return true;
    }
    return false;
}

/// What the dictionary says about the selected categories: descriptions,
/// units, and values of their items, their groups, and their links to
/// parent and child categories by stored column names. `others` describes
/// the linked categories this schema did not load, and `groups` every
/// category group.
fn dictionaryJsonAlloc(arena: std.mem.Allocator, selection: *const Selection) ![]const u8 {
    const tables = zmine.dictionary_tables;
    const document = try tables.parseDocument(arena);
    const Link = struct { category: []const u8, columns: []const []const u8, parent_columns: []const []const u8 };
    var parents: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(Link)) = .empty;
    var children: std.StringArrayHashMapUnmanaged(std.ArrayListUnmanaged(Link)) = .empty;
    var others: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (catalog.categories, 0..) |*category, index| {
        const text = document.categories.map.get(category.name) orelse continue;
        for (text.links) |link| {
            const parent_index = catalog.findCategoryIndex(link.parent) orelse continue;
            const parent = &catalog.categories[parent_index];
            const child_selected = selection.contains(index);
            const parent_selected = selection.contains(parent_index);
            if (!child_selected and !parent_selected) continue;
            const columns = try arena.alloc([]const u8, link.columns.len);
            for (link.columns, columns) |column, *stored| stored.* = tables.storedColumn(category, column) orelse column;
            const parent_columns = try arena.alloc([]const u8, link.parent_columns.len);
            for (link.parent_columns, parent_columns) |column, *stored| stored.* = tables.storedColumn(parent, column) orelse column;
            if (child_selected) {
                const list = try parents.getOrPutValue(arena, category.name, .empty);
                try list.value_ptr.append(arena, .{ .category = parent.name, .columns = columns, .parent_columns = parent_columns });
                if (!parent_selected) try others.put(arena, parent.name, {});
            }
            if (parent_selected) {
                const list = try children.getOrPutValue(arena, parent.name, .empty);
                try list.value_ptr.append(arena, .{ .category = category.name, .columns = columns, .parent_columns = parent_columns });
                if (!child_selected) try others.put(arena, category.name, {});
            }
        }
    }

    var out: std.Io.Writer.Allocating = .init(arena);
    var stringify: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .emit_null_optional_fields = false } };
    try stringify.beginObject();
    try stringify.objectField("groups");
    try stringify.write(document.groups);
    try stringify.objectField("categories");
    try stringify.beginObject();
    var iterator = selection.included.iterator(.{});
    while (iterator.next()) |index| {
        const name = catalog.categories[index].name;
        const text = document.categories.map.get(name) orelse continue;
        try stringify.objectField(name);
        try stringify.beginObject();
        try stringify.objectField("description");
        try stringify.write(text.description);
        try stringify.objectField("groups");
        try stringify.write(text.groups);
        try stringify.objectField("items");
        try stringify.write(text.items);
        try stringify.objectField("parents");
        try stringify.write(if (parents.get(name)) |list| list.items else &[_]Link{});
        try stringify.objectField("children");
        try stringify.write(if (children.get(name)) |list| list.items else &[_]Link{});
        try stringify.endObject();
    }
    try stringify.endObject();
    try stringify.objectField("others");
    try stringify.beginObject();
    for (others.keys()) |name| {
        const text = document.categories.map.get(name) orelse continue;
        try stringify.objectField(name);
        try stringify.write(.{ .description = text.description, .groups = text.groups });
    }
    try stringify.endObject();
    try stringify.endObject();
    return out.written();
}

/// What the dictionary says about each category of the catalog, loaded or
/// not, as one JSON document per category: its description, its groups, and
/// its items by stored column name. The file window asks for the categories
/// of a file that `/api/dictionary` leaves out.
fn dictionaryCategoriesAlloc(arena: std.mem.Allocator) !std.StringHashMapUnmanaged([]const u8) {
    const document = try zmine.dictionary_tables.parseDocument(arena);
    var map: std.StringHashMapUnmanaged([]const u8) = .empty;
    try map.ensureTotalCapacity(arena, @intCast(document.categories.map.count()));
    var iterator = document.categories.map.iterator();
    while (iterator.next()) |entry| {
        var out: std.Io.Writer.Allocating = .init(arena);
        var stringify: std.json.Stringify = .{ .writer = &out.writer, .options = .{ .emit_null_optional_fields = false } };
        try stringify.write(.{
            .category = entry.key_ptr.*,
            .description = entry.value_ptr.description,
            .groups = entry.value_ptr.groups,
            .items = entry.value_ptr.items,
        });
        map.putAssumeCapacity(entry.key_ptr.*, out.written());
    }
    return map;
}

/// The entry detail document: block, source, the overview columns, the
/// summaries, the current run's warning count, and the selected categories
/// with rows for the entry.
fn entrySqlAlloc(arena: std.mem.Allocator, selection: *const Selection) ![]const u8 {
    var sql: std.Io.Writer.Allocating = .init(arena);
    const writer = &sql.writer;
    try writer.writeAll(
        \\select json_build_object(
        \\    'pdbid', b.pdbid,
        \\    'block_name', b.block_name,
        \\    'extended_pdbid', b.extended_pdbid,
        \\    'source', (select to_jsonb(s) - 'pdbid' - 'extended_pdbid' - 'block_name' from zmine_block_source s where s.pdbid = b.pdbid),
        \\    'overview', (select row_to_json(o) from (select b.pdbid
    );
    try search.writeResultColumns(writer, selection);
    try writer.writeAll(
        \\
        \\    ) o)
    );
    try entry_page.writeGroups(writer, selection);
    try writer.writeAll(
        \\,
        \\    'atom_site', (select to_jsonb(x) - 'pdbid' from zmine_atom_site_summary x where x.pdbid = b.pdbid),
        \\    'elements', (select coalesce(json_agg(json_build_object('type_symbol', x.type_symbol, 'atom_count', x.atom_count) order by x.type_symbol), '[]'::json)
        \\        from zmine_atom_site_element x where x.pdbid = b.pdbid),
        \\    'entity_summary', (select coalesce(json_agg(to_jsonb(x) - 'pdbid' order by length(x.entity_id), x.entity_id), '[]'::json)
        \\        from zmine_entity_summary x where x.pdbid = b.pdbid),
        \\    'chains', (select coalesce(json_agg(to_jsonb(x) - 'pdbid' order by length(x.label_asym_id), x.label_asym_id), '[]'::json)
        \\        from zmine_chain_summary x where x.pdbid = b.pdbid),
        \\    'assembly_summary', (select coalesce(json_agg(
        \\            to_jsonb(x) - 'pdbid' || jsonb_build_object('entities', (
        \\                select coalesce(jsonb_agg(jsonb_build_object('entity_id', e.entity_id, 'copy_count', e.copy_count)
        \\                    order by length(e.entity_id), e.entity_id), '[]'::jsonb)
        \\                from zmine_assembly_entity e where e.pdbid = x.pdbid and e.assembly_id = x.assembly_id))
        \\            order by length(x.assembly_id), x.assembly_id), '[]'::json)
        \\        from zmine_assembly_summary x where x.pdbid = b.pdbid),
        \\    'warning_count', (select count(*) from zmine_import_warning w where w.run_id = b.current_run_id and w.pdbid = b.pdbid),
        \\    'categories', (select coalesce(json_agg(json_build_object('name', c.name, 'rows', c.n) order by c.name), '[]'::json) from (
    );
    var iterator = selection.included.iterator(.{});
    var first = true;
    while (iterator.next()) |index| {
        const name = catalog.categories[index].name;
        try writer.print("\n        {s}select '{s}' as name, (select count(*) from \"{s}\" x where x.pdbid = b.pdbid) as n", .{
            if (first) "" else "union all ",
            name,
            name,
        });
        first = false;
    }
    if (first) try writer.writeAll("\n        select null::text as name, 0::bigint as n");
    try writer.writeAll(
        \\
        \\    ) c where c.n > 0)
        \\)::text
        \\from zmine_block b
        \\where b.pdbid = zmine_pdbid($1::text)
    );
    return sql.written();
}

/// The rows of one category for one entry, ordered by the category key,
/// with the key columns first.
fn categorySqlAlloc(arena: std.mem.Allocator, category: *const catalog.Category, limit: usize) ![]const u8 {
    const order = try arena.alloc(usize, category.items.len);
    var count: usize = 0;
    for (category.keys) |column| {
        order[count] = category.findColumn(column).?;
        count += 1;
    }
    for (category.items, 0..) |_, index| {
        if (std.mem.indexOfScalar(usize, order[0..count], index) == null) {
            order[count] = index;
            count += 1;
        }
    }

    var sql: std.Io.Writer.Allocating = .init(arena);
    const writer = &sql.writer;
    try writer.print("with r as (select * from \"{s}\" x where x.pdbid = zmine_pdbid($1::text))\n", .{category.name});
    // The names are JSON literals rather than `json_build_array` arguments,
    // which PostgreSQL limits to 100: `refine` alone has more columns.
    // Stored column names are lower-case letters, digits, and underscores.
    try writer.print("select json_build_object('category', '{s}', 'total', (select count(*) from r), 'keys', '[", .{category.name});
    for (category.keys, 0..) |column, index| {
        try writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ",", category.items[category.findColumn(column).?].storedColumn() });
    }
    try writer.writeAll("]'::json, 'columns', '[");
    for (order, 0..) |item, index| {
        try writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ",", category.items[item].storedColumn() });
    }
    try writer.writeAll("]'::json, 'rows', coalesce((select json_agg(t) from (select ");
    for (order, 0..) |item, index| {
        try writer.print("{s}r.\"{s}\"", .{ if (index == 0) "" else ", ", category.items[item].storedColumn() });
    }
    try writer.writeAll(" from r order by ");
    if (category.keys.len == 0) try writer.writeAll("1");
    for (category.keys, 0..) |column, index| {
        const item = &category.items[category.findColumn(column).?];
        // Text keys such as entity ids sort as numbers do when they are.
        try writer.print("{s}length(r.\"{s}\"::text), r.\"{s}\"", .{ if (index == 0) "" else ", ", item.storedColumn(), item.storedColumn() });
    }
    try writer.print(" limit {d}) t), '[]'::json))::text\n", .{limit});
    // No row for an entry that is not loaded.
    try writer.writeAll("where exists (select 1 from zmine_block b where b.pdbid = zmine_pdbid($1::text))");
    return sql.written();
}

fn warmFacets(state: *State) void {
    var arena_state = std.heap.ArenaAllocator.init(state.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var conn: ?pg.Conn = null;
    defer if (conn) |*open| open.deinit();
    const built = search.build(arena, "{\"facets\": true}", &state.selection) catch |err| return logError("warm facets", err);
    const request = switch (built) {
        .request => |request| request,
        .refusal => return,
    };
    _ = cachedFacets(state, arena, &conn, request.facets_sql.?, request.facets_key, &.{}) catch |err| logError("warm facets", err);
}

fn workerMain(state: *State, initial: ?pg.Conn) void {
    var conn: ?pg.Conn = initial;
    defer if (conn) |*open| open.deinit();
    while (true) {
        const stream = state.server.?.accept(state.io) catch |err| switch (err) {
            error.ConnectionAborted => continue,
            error.SocketNotListening => return,
            else => {
                logError("accept", err);
                continue;
            },
        };
        defer stream.close(state.io);
        handleConnection(state, stream, &conn) catch |err| logError("request", err);
    }
}

fn logError(what: []const u8, err: anyerror) void {
    std.debug.print("zmine serve: {s} failed: {s}\n", .{ what, @errorName(err) });
}

/// Facet counts by the condition they count, kept while the data are as
/// they were: a load or a sync changes the generation, which empties it.
/// Counting facets over many hits takes seconds on the full archive, and a
/// page, a sort, or another view of the same search counts the same ones.
const FacetCache = struct {
    mutex: std.Io.Mutex = .init,
    generation: []u8 = &.{},
    entries: std.StringHashMapUnmanaged([]u8) = .empty,
    bytes: usize = 0,

    /// What the cache may hold before it starts again.
    const max_bytes = 64 * 1024 * 1024;

    fn clear(self: *FacetCache, gpa: std.mem.Allocator) void {
        var iterator = self.entries.iterator();
        while (iterator.next()) |entry| {
            gpa.free(entry.key_ptr.*);
            gpa.free(entry.value_ptr.*);
        }
        self.entries.clearRetainingCapacity();
        self.bytes = 0;
    }

    /// The facets kept for `key` under `generation`, copied into `arena`.
    fn get(self: *FacetCache, io: std.Io, gpa: std.mem.Allocator, arena: std.mem.Allocator, generation: []const u8, key: []const u8) !?[]const u8 {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!std.mem.eql(u8, self.generation, generation)) {
            self.clear(gpa);
            gpa.free(self.generation);
            self.generation = try gpa.dupe(u8, generation);
            return null;
        }
        const found = self.entries.get(key) orelse return null;
        return try arena.dupe(u8, found);
    }

    fn put(self: *FacetCache, io: std.Io, gpa: std.mem.Allocator, generation: []const u8, key: []const u8, value: []const u8) !void {
        self.mutex.lockUncancelable(io);
        defer self.mutex.unlock(io);
        if (!std.mem.eql(u8, self.generation, generation)) return;
        if (self.entries.contains(key)) return;
        if (self.bytes + key.len + value.len > max_bytes) self.clear(gpa);
        const owned_key = try gpa.dupe(u8, key);
        errdefer gpa.free(owned_key);
        const owned_value = try gpa.dupe(u8, value);
        errdefer gpa.free(owned_value);
        try self.entries.put(gpa, owned_key, owned_value);
        self.bytes += key.len + value.len;
    }
};

/// Changes whenever the entries do: a load or a sync records a run.
const generation_sql =
    \\select (select coalesce(max(run_id), 0) from zmine_import_run)::text || '/' ||
    \\    (select count(*) from zmine_sync_run)::text
;

pub const Response = struct {
    status: std.http.Status = .ok,
    content_type: []const u8 = "application/json",
    body: []const u8,
    /// A versioned file a browser may keep.
    immutable: bool = false,
    /// A `Content-Disposition`, for a file to save.
    disposition: ?[]const u8 = null,
};

fn handleConnection(state: *State, stream: std.Io.net.Stream, conn: *?pg.Conn) !void {
    var read_buffer: [16 * 1024]u8 = undefined;
    var write_buffer: [16 * 1024]u8 = undefined;
    var reader = stream.reader(state.io, &read_buffer);
    var writer = stream.writer(state.io, &write_buffer);
    var server = std.http.Server.init(&reader.interface, &writer.interface);
    var request = server.receiveHead() catch |err| switch (err) {
        error.HttpConnectionClosing => return,
        else => return err,
    };

    var arena_state = std.heap.ArenaAllocator.init(state.gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const method = request.head.method;
    const target = try arena.dupe(u8, request.head.target);
    var body: []const u8 = "";
    if (method == .POST) {
        if (request.head.content_length orelse 0 > max_body_bytes) {
            return respond(&request, errorResponse(arena, .payload_too_large, "too_large", "the request body is larger than 64 KiB", null));
        }
        if (request.head.expect != null) {
            return respond(&request, errorResponse(arena, .expectation_failed, "expectation", "Expect is not supported", null));
        }
        var body_buffer: [4096]u8 = undefined;
        const body_reader = request.readerExpectNone(&body_buffer);
        body = body_reader.allocRemaining(arena, .limited(max_body_bytes)) catch
            return respond(&request, errorResponse(arena, .bad_request, "bad_body", "the request body could not be read", null));
    }

    if (entryFileId(target)) |id| {
        if (method != .GET) return respond(&request, methodNotAllowed(arena));
        return sendEntryFile(state, arena, conn, &request, id) catch |err| {
            logError(target, err);
            return err;
        };
    }
    if (entryPictureId(target)) |id| {
        if (method != .GET) return respond(&request, methodNotAllowed(arena));
        return sendEntryPicture(state, arena, conn, &request, id, target) catch |err| {
            logError(target, err);
            return err;
        };
    }
    if (std.mem.eql(u8, target, "/api/sql")) {
        if (method != .POST) return respond(&request, methodNotAllowed(arena));
        return runSql(state, arena, conn, &request, body) catch |err| {
            logError(target, err);
            if (conn.*) |*open| {
                open.deinit();
                conn.* = null;
            }
            return err;
        };
    }

    const response = route(state, arena, conn, method, target, body) catch |err| blk: {
        logError(target, err);
        // A connection that failed outside a query may be unusable.
        if (err != error.PG) if (conn.*) |*open| {
            open.deinit();
            conn.* = null;
        };
        break :blk errorResponse(arena, .internal_server_error, "internal", "the request failed", @errorName(err));
    };
    try respond(&request, response);
}

/// The ID of `/api/entries/{id}/file`.
fn acceptsGzip(request: *std.http.Server.Request) bool {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "accept-encoding") and std.mem.indexOf(u8, header.value, "gzip") != null) return true;
    }
    return false;
}

fn entryFileId(target: []const u8) ?[]const u8 {
    const prefix = "/api/entries/";
    const suffix = "/file";
    if (!std.mem.startsWith(u8, target, prefix) or !std.mem.endsWith(u8, target, suffix)) return null;
    if (target.len <= prefix.len + suffix.len) return null;
    const id = target[prefix.len .. target.len - suffix.len];
    return if (isIdentifier(id)) id else null;
}

/// Stream the file an entry was loaded from, as `zmine_block_source`
/// records it; no other path can be read. A gzip file is sent as it is,
/// with `Content-Encoding: gzip`, to a client that accepts gzip, as browsers
/// do, which decompresses it; to one that does not, such as a viewer
/// opening the URL, it is sent decompressed.
fn sendEntryFile(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, request: *std.http.Server.Request, id: []const u8) !void {
    const path = querySmiles(state, arena, conn_slot, "select source_path from zmine_block_source where pdbid = zmine_pdbid($1::text)", id) catch |err|
        return respond(request, queryFailure(arena, conn_slot, err, false));
    const source = path orelse
        return respond(request, errorResponse(arena, .not_found, "not_found", "the entry is not loaded, or its source file is not recorded", id));
    const file = std.Io.Dir.openFileAbsolute(state.io, source, .{}) catch
        return respond(request, errorResponse(arena, .not_found, "file_gone", "the file the entry was loaded from cannot be opened", source));
    defer file.close(state.io);
    const size = (try file.stat(state.io)).size;
    var magic: [2]u8 = .{ 0, 0 };
    _ = file.readPositionalAll(state.io, &magic, 0) catch 0;
    const gzip = magic[0] == 0x1f and magic[1] == 0x8b;
    const basename = std.fs.path.basename(source);
    const disposition = try std.fmt.allocPrint(arena, "inline; filename=\"{s}\"", .{
        if (gzip and std.ascii.endsWithIgnoreCase(basename, ".gz")) basename[0 .. basename.len - 3] else basename,
    });
    var headers: [4]std.http.Header = undefined;
    var count: usize = 0;
    headers[count] = .{ .name = "content-type", .value = "text/plain; charset=utf-8" };
    count += 1;
    headers[count] = .{ .name = "content-disposition", .value = disposition };
    count += 1;
    headers[count] = .{ .name = "cache-control", .value = "no-store" };
    count += 1;
    const send_gzip = gzip and acceptsGzip(request);
    if (send_gzip) {
        headers[count] = .{ .name = "content-encoding", .value = "gzip" };
        count += 1;
    }
    var buffer: [64 * 1024]u8 = undefined;
    var body = try request.respondStreaming(&buffer, .{
        .content_length = if (gzip and !send_gzip) null else size,
        .respond_options = .{ .keep_alive = false, .extra_headers = headers[0..count] },
    });
    var read_buffer: [64 * 1024]u8 = undefined;
    var reader = file.reader(state.io, &read_buffer);
    if (gzip and !send_gzip) {
        const inflater = try arena.create(zmine.compression.GzipReader);
        inflater.init(&reader.interface);
        _ = inflater.reader().streamRemaining(&body.writer) catch |err| {
            // The status line is out; a broken file can only cut the body short.
            logError("gunzip", err);
            return;
        };
    } else {
        _ = try reader.interface.streamRemaining(&body.writer);
    }
    try body.end();
}

/// The ID of `/api/entries/{id}/picture`, with or without a query.
fn entryPictureId(target: []const u8) ?[]const u8 {
    const path = target[0 .. std.mem.indexOfScalar(u8, target, '?') orelse target.len];
    const prefix = "/api/entries/";
    const suffix = "/picture";
    if (!std.mem.startsWith(u8, path, prefix) or !std.mem.endsWith(u8, path, suffix)) return null;
    if (path.len <= prefix.len + suffix.len) return null;
    const id = path[prefix.len .. path.len - suffix.len];
    return if (isIdentifier(id)) id else null;
}

/// A PNG of the entry, drawn by zdepict from the file it was loaded from
/// (`serve/picture.zig`); `size` is `thumb` (the default) or `large`. The
/// ETag names the file as it is and the renderer, so that a browser asks
/// again after a sync but downloads only what changed.
fn sendEntryPicture(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, request: *std.http.Server.Request, id: []const u8, target: []const u8) !void {
    const query = if (std.mem.indexOfScalar(u8, target, '?')) |at| target[at + 1 ..] else "";
    const size: picture.Size = if (try queryParam(arena, query, "size")) |text|
        std.meta.stringToEnum(picture.Size, text) orelse
            return respond(request, errorResponse(arena, .bad_request, "bad_size", "size is thumb or large", text))
    else
        .thumb;

    const row = queryRow2(state, arena, conn_slot, "select source_path, pdbid from zmine_block_source where pdbid = zmine_pdbid($1::text)", id) catch |err|
        return respond(request, queryFailure(arena, conn_slot, err, false));
    const found = row orelse
        return respond(request, errorResponse(arena, .not_found, "not_found", "the entry is not loaded, or its source file is not recorded", id));
    const source = found[0];
    // The stored ID, so that every spelling of one entry shares its pictures.
    const pdbid = found[1];
    if (!isIdentifier(pdbid)) return respond(request, errorResponse(arena, .not_found, "not_found", "the entry ID cannot name a picture", pdbid));

    const stat = std.Io.Dir.cwd().statFile(state.io, source, .{}) catch
        return respond(request, errorResponse(arena, .not_found, "file_gone", "the file the entry was loaded from cannot be opened", source));
    if (stat.size > picture.max_source_bytes)
        return respond(request, errorResponse(arena, .unprocessable_entity, "too_large", "the file is too large to draw here", source));
    const picture_key = picture.key(source, stat.size, stat.mtime.nanoseconds, size);
    const etag = try std.fmt.allocPrint(arena, "\"{x:0>16}\"", .{picture_key});
    if (ifNoneMatch(request, etag)) return sendPng(request, etag, null);

    var name_buffer: [64]u8 = undefined;
    const name = picture.fileName(&name_buffer, size, picture_key);
    if (state.picture_cache) |cache| {
        if (picture.readCached(state.io, arena, cache, pdbid, name)) |png| return sendPng(request, etag, png);
    }

    state.picture_slots.waitUncancelable(state.io);
    const drawing = blk: {
        defer state.picture_slots.post(state.io);
        const raw = std.Io.Dir.cwd().readFileAlloc(state.io, source, state.gpa, .limited(picture.max_source_bytes + 1)) catch
            return respond(request, errorResponse(arena, .not_found, "file_gone", "the file the entry was loaded from cannot be read", source));
        defer state.gpa.free(raw);
        break :blk try picture.draw(state.gpa, arena, raw, size);
    };
    const png = switch (drawing) {
        .failure => |message| return respond(request, errorResponse(arena, .unprocessable_entity, "cannot_draw", message, pdbid)),
        .png => |bytes| bytes,
    };
    if (state.picture_cache) |cache| picture.writeCached(state.io, cache, pdbid, size, name, png) catch |err| logError("picture cache", err);
    return sendPng(request, etag, png);
}

/// A PNG of a compound in 3D, drawn by zdepict from its ideal coordinates
/// (else its model coordinates) as the SDF download writes them. A small
/// molecule draws in milliseconds, so it is not cached.
fn compoundPicture(state: *State, arena: std.mem.Allocator, json: []const u8, id: []const u8) !Response {
    var sdf = try structure.write(arena, json, .{ .format = .sdf, .coordinates = .ideal, .hydrogens = false });
    if (sdf == .missing) sdf = try structure.write(arena, json, .{ .format = .sdf, .coordinates = .model, .hydrogens = false });
    const file = switch (sdf) {
        .file => |file| file,
        .missing => |message| return errorResponse(arena, .not_found, "no_structure", message, id),
    };
    state.picture_slots.waitUncancelable(state.io);
    defer state.picture_slots.post(state.io);
    return switch (try picture.drawCompound(state.gpa, arena, file.body, .large)) {
        .png => |png| .{ .content_type = "image/png", .body = png },
        .failure => |message| errorResponse(arena, .unprocessable_entity, "cannot_draw", message, id),
    };
}

fn ifNoneMatch(request: *std.http.Server.Request, etag: []const u8) bool {
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (!std.ascii.eqlIgnoreCase(header.name, "if-none-match")) continue;
        var tags = std.mem.splitScalar(u8, header.value, ',');
        while (tags.next()) |tag| {
            const trimmed = std.mem.trim(u8, tag, " \t");
            if (std.mem.eql(u8, trimmed, etag) or std.mem.eql(u8, trimmed, "*")) return true;
        }
    }
    return false;
}

/// A picture, or with no bytes `304 Not Modified`. `no-cache` lets the
/// browser keep it but has it ask, with the ETag, before each use.
fn sendPng(request: *std.http.Server.Request, etag: []const u8, png: ?[]const u8) !void {
    try request.respond(png orelse "", .{
        .status = if (png == null) .not_modified else .ok,
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "image/png" },
            .{ .name = "cache-control", .value = "no-cache" },
            .{ .name = "etag", .value = etag },
            .{ .name = "x-content-type-options", .value = "nosniff" },
        },
    });
}

/// Run one statement of the SQL console in a read-only transaction that is
/// always rolled back, so that not even a `set` outlives the request, and
/// answer with its result as JSON (at most `max_rows` rows) or CSV.
fn runSql(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, request: *std.http.Server.Request, body: []const u8) !void {
    const parsed = try sql_console.parse(arena, body);
    const query = switch (parsed) {
        .refusal => |message| return respond(request, errorResponse(arena, .bad_request, "bad_request", message, null)),
        .request => |value| value,
    };
    if (query.format != .csv) return respond(request, try consoleJson(state, arena, conn_slot, query.sql, state.options.max_rows));
    if (conn_slot.* == null) conn_slot.* = openConnection(state.gpa, state.options) catch |err| {
        logError("connect", err);
        return respond(request, errorResponse(arena, .service_unavailable, "database", "the database could not be reached", @errorName(err)));
    };
    const conn = &conn_slot.*.?;

    _ = try conn.exec("begin transaction read only", .{});
    // `rollback`, unlike `exec`, also ends a transaction a failed statement
    // left aborted.
    defer conn.rollback() catch |err| {
        logError("rollback", err);
        if (conn_slot.*) |*open| {
            open.deinit();
            conn_slot.* = null;
        }
    };

    var result = conn.queryTextOpts(query.sql, &.{}, .{
        .text_results = true,
        .column_names = true,
        .max_rows = 0,
    }) catch |err| switch (err) {
        error.PG => return respond(request, sqlErrorResponse(arena, conn)),
        error.WrongNumberOfParameters => return respond(request, errorResponse(arena, .bad_request, "sql_error", "parameters such as $1 cannot be used in the console", null)),
        else => return err,
    };
    defer result.deinit();

    var buffer: [16 * 1024]u8 = undefined;
    var out = try request.respondStreaming(&buffer, .{ .respond_options = .{
        .keep_alive = false,
        .extra_headers = &.{
            .{ .name = "content-type", .value = "text/csv; charset=utf-8" },
            .{ .name = "content-disposition", .value = "attachment; filename=\"zmine.csv\"" },
            .{ .name = "cache-control", .value = "no-store" },
        },
    } });
    for (result.column_names, 0..) |name, index| {
        if (index != 0) try out.writer.writeByte(',');
        try sql_console.writeCsvField(&out.writer, name);
    }
    try out.writer.writeAll("\r\n");
    // An error after the header was sent can only cut the stream short.
    while (result.next() catch |err| {
        logError("csv", err);
        return;
    }) |row| {
        for (row.values, 0..) |value, index| {
            if (index != 0) try out.writer.writeByte(',');
            try sql_console.writeCsvField(&out.writer, if (value.is_null) null else value.data);
        }
        try out.writer.writeAll("\r\n");
    }
    try out.end();
}

/// Run one console statement in a read-only transaction that is always
/// rolled back, and answer its first `max_rows` rows as JSON
/// (docs/GUI.md#sql-console). `zmine mcp` runs its statements here too.
fn consoleJson(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, sql: []const u8, max_rows: u32) !Response {
    if (conn_slot.* == null) conn_slot.* = openConnection(state.gpa, state.options) catch |err| {
        logError("connect", err);
        return errorResponse(arena, .service_unavailable, "database", "the database could not be reached", @errorName(err));
    };
    const conn = &conn_slot.*.?;
    const started = std.Io.Timestamp.now(state.io, .awake);

    _ = try conn.exec("begin transaction read only", .{});
    // `rollback`, unlike `exec`, also ends a transaction a failed statement
    // left aborted.
    defer conn.rollback() catch |err| {
        logError("rollback", err);
        if (conn_slot.*) |*open| {
            open.deinit();
            conn_slot.* = null;
        }
    };

    var result = conn.queryTextOpts(sql, &.{}, .{
        .text_results = true,
        .column_names = true,
        // One row more than shown tells that the result was cut.
        .max_rows = max_rows + 1,
    }) catch |err| switch (err) {
        error.PG => return sqlErrorResponse(arena, conn),
        error.WrongNumberOfParameters => return errorResponse(arena, .bad_request, "sql_error", "parameters such as $1 cannot be used in the console", null),
        else => return err,
    };
    var result_open = true;
    defer if (result_open) result.deinit();

    const kinds = try arena.alloc(sql_console.JsonKind, result.number_of_columns);
    for (kinds, result._oids) |*kind, oid| kind.* = sql_console.jsonKind(oid);
    var rows: std.Io.Writer.Allocating = .init(arena);
    var rows_json: std.json.Stringify = .{ .writer = &rows.writer };
    try rows_json.beginArray();
    var count: usize = 0;
    var truncated = false;
    while (true) {
        const next = result.next() catch |err| switch (err) {
            error.PG => return sqlErrorResponse(arena, conn),
            else => return err,
        };
        const row = next orelse break;
        if (count == max_rows) {
            truncated = true;
            continue;
        }
        count += 1;
        try rows_json.beginArray();
        for (row.values, kinds) |value, kind| {
            try sql_console.writeJsonValue(&rows_json, kind, if (value.is_null) null else value.data);
        }
        try rows_json.endArray();
    }
    try rows_json.endArray();
    if (result.suspended) truncated = true;
    const columns = try arena.alloc([]const u8, result.number_of_columns);
    for (columns, result.column_names) |*name, column| name.* = try arena.dupe(u8, column);
    const oids = try arena.dupe(i32, result._oids);
    result.deinit();
    result_open = false;

    // Type names, read while the transaction is still open.
    const types = try typeNames(arena, conn, oids);
    const elapsed_ns = std.Io.Timestamp.now(state.io, .awake).nanoseconds - started.nanoseconds;

    var out: std.Io.Writer.Allocating = .init(arena);
    var json: std.json.Stringify = .{ .writer = &out.writer };
    try json.beginObject();
    try json.objectField("columns");
    try json.beginArray();
    for (columns, types) |name, type_name| {
        try json.beginObject();
        try json.objectField("name");
        try json.write(name);
        try json.objectField("type");
        try json.write(type_name);
        try json.endObject();
    }
    try json.endArray();
    try json.objectField("rows");
    try json.beginWriteRaw();
    try out.writer.writeAll(rows.written());
    json.endWriteRaw();
    try json.objectField("row_count");
    try json.write(count);
    try json.objectField("truncated");
    try json.write(truncated);
    try json.objectField("max_rows");
    try json.write(max_rows);
    try json.objectField("elapsed_ms");
    try json.write(@divTrunc(elapsed_ns, std.time.ns_per_ms));
    try json.endObject();
    return .{ .body = out.written() };
}

fn typeNames(arena: std.mem.Allocator, conn: *pg.Conn, oids: []const i32) ![]const []const u8 {
    const names = try arena.alloc([]const u8, oids.len);
    if (oids.len == 0) return names;
    var list: std.Io.Writer.Allocating = .init(arena);
    try list.writer.writeByte('{');
    for (oids, 0..) |oid, index| try list.writer.print("{s}{d}", .{ if (index == 0) "" else ",", oid });
    try list.writer.writeByte('}');
    var result = conn.queryText(
        "select coalesce(format_type(o, null), 'unknown') from unnest($1::text::oid[]) with ordinality as u(o, i) order by i",
        &.{list.written()},
    ) catch |err| switch (err) {
        // An aborted or ended transaction: the names are not essential.
        error.PG => {
            for (names) |*name| name.* = "unknown";
            return names;
        },
        else => return err,
    };
    defer result.deinit();
    for (names) |*name| {
        const row = (try result.next()) orelse return error.UnexpectedDBMessage;
        name.* = try arena.dupe(u8, try row.get([]const u8, 0));
    }
    try result.drain();
    return names;
}

/// The error PostgreSQL gave for a console statement, with its position.
fn sqlErrorResponse(arena: std.mem.Allocator, conn: *pg.Conn) Response {
    const pg_err = conn.err orelse return errorResponse(arena, .bad_request, "sql_error", "the statement failed", null);
    if (std.mem.eql(u8, pg_err.code, "57014"))
        return errorResponse(arena, .service_unavailable, "timeout", "the statement took longer than " ++ statement_timeout, null);
    var out: std.Io.Writer.Allocating = .init(arena);
    var json: std.json.Stringify = .{ .writer = &out.writer };
    const written: anyerror!void = blk: {
        json.beginObject() catch |err| break :blk err;
        json.objectField("error") catch |err| break :blk err;
        json.beginObject() catch |err| break :blk err;
        json.objectField("code") catch |err| break :blk err;
        json.write("sql_error") catch |err| break :blk err;
        json.objectField("message") catch |err| break :blk err;
        json.write(pg_err.message) catch |err| break :blk err;
        json.objectField("sqlstate") catch |err| break :blk err;
        json.write(pg_err.code) catch |err| break :blk err;
        if (pg_err.position) |position| {
            json.objectField("position") catch |err| break :blk err;
            json.write(std.fmt.parseInt(u32, position, 10) catch 0) catch |err| break :blk err;
        }
        if (pg_err.hint) |hint| {
            json.objectField("hint") catch |err| break :blk err;
            json.write(hint) catch |err| break :blk err;
        }
        json.endObject() catch |err| break :blk err;
        json.endObject() catch |err| break :blk err;
    };
    written catch return errorResponse(arena, .internal_server_error, "internal", "out of memory", null);
    return .{ .status = .bad_request, .body = out.written() };
}

fn respond(request: *std.http.Server.Request, response: Response) !void {
    const headers = [_]std.http.Header{
        .{ .name = "content-type", .value = response.content_type },
        .{ .name = "cache-control", .value = if (response.immutable) "public, max-age=31536000, immutable" else "no-store" },
        .{ .name = "x-content-type-options", .value = "nosniff" },
        .{ .name = "content-disposition", .value = response.disposition orelse "" },
    };
    try request.respond(response.body, .{
        .status = response.status,
        .keep_alive = false,
        .extra_headers = if (response.disposition != null) &headers else headers[0..3],
    });
}

fn errorResponse(
    arena: std.mem.Allocator,
    status: std.http.Status,
    code: []const u8,
    message: []const u8,
    subject: ?[]const u8,
) Response {
    var out: std.Io.Writer.Allocating = .init(arena);
    var stringify: std.json.Stringify = .{ .writer = &out.writer };
    writeError(&stringify, code, message, subject) catch return .{
        .status = .internal_server_error,
        .body = "{\"error\":{\"code\":\"internal\",\"message\":\"out of memory\"}}",
    };
    return .{ .status = status, .body = out.written() };
}

fn writeError(stringify: *std.json.Stringify, code: []const u8, message: []const u8, subject: ?[]const u8) !void {
    try stringify.beginObject();
    try stringify.objectField("error");
    try stringify.beginObject();
    try stringify.objectField("code");
    try stringify.write(code);
    try stringify.objectField("message");
    try stringify.write(message);
    if (subject) |value| {
        try stringify.objectField("subject");
        try stringify.write(value);
    }
    try stringify.endObject();
    try stringify.endObject();
}

fn route(
    state: *State,
    arena: std.mem.Allocator,
    conn: *?pg.Conn,
    method: std.http.Method,
    target: []const u8,
    body: []const u8,
) !Response {
    const question = std.mem.indexOfScalar(u8, target, '?');
    const path = target[0 .. question orelse target.len];
    const query = if (question) |at| target[at + 1 ..] else "";

    if (!std.mem.startsWith(u8, path, "/api/")) {
        if (method != .GET and method != .HEAD) return methodNotAllowed(arena);
        for (web.files) |file| {
            if (std.mem.eql(u8, file.path, path)) return .{ .content_type = file.content_type, .body = file.body, .immutable = file.immutable };
        }
        return errorResponse(arena, .not_found, "not_found", "no such page", path);
    }

    var segments: [6][]const u8 = undefined;
    var count: usize = 0;
    var iterator = std.mem.splitScalar(u8, path["/api/".len..], '/');
    while (iterator.next()) |segment| {
        if (count == segments.len) return errorResponse(arena, .not_found, "not_found", "no such endpoint", path);
        segments[count] = segment;
        count += 1;
    }
    const parts = segments[0..count];

    if (parts.len == 1 and std.mem.eql(u8, parts[0], "info")) {
        if (method != .GET) return methodNotAllowed(arena);
        // The entry count follows loads and syncs while the server runs.
        const counted = queryJsonOrError(state, arena, conn, "select count(*)::text from zmine_block", &.{}) catch |err|
            return queryFailure(arena, conn, err, false);
        const entries = if (counted) |value| value.body else "0";
        const fixed = state.info_json;
        return .{ .body = try std.mem.concat(arena, u8, &.{ fixed[0 .. fixed.len - 1], ",\"entries\":", entries, "}" }) };
    }
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "dictionary")) {
        if (method != .GET) return methodNotAllowed(arena);
        return .{ .body = state.dictionary_json };
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "dictionary")) {
        if (method != .GET) return methodNotAllowed(arena);
        const described = state.dictionary_categories.get(parts[1]) orelse
            return errorResponse(arena, .not_found, "not_found", "no such category", parts[1]);
        return .{ .body = described };
    }
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "attributes")) {
        if (method != .GET) return methodNotAllowed(arena);
        return .{ .body = state.attributes_json };
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "entries") and std.mem.eql(u8, parts[1], "search")) {
        if (method != .POST) return methodNotAllowed(arena);
        const built = try search.build(arena, body, &state.selection);
        switch (built) {
            .refusal => |refusal| return errorResponse(arena, .bad_request, "bad_query", refusal.message, refusal.subject),
            .request => |request| {
                const params = try arena.alloc(?[]const u8, request.params.len);
                for (request.params, params) |value, *slot| slot.* = value;
                const page = queryJson(state, arena, conn, request.sql, params) orelse unreachable;
                const facets_sql = request.facets_sql orelse return page;
                if (page.status != .ok) return page;
                const facets = cachedFacets(state, arena, conn, facets_sql, request.facets_key, params) catch |err|
                    return queryFailure(arena, conn, err, false);
                // The page object with the facets as its last member.
                return .{ .body = try std.fmt.allocPrint(arena, "{s},\"facets\":{s}}}", .{ page.body[0 .. page.body.len - 1], facets }) };
            },
        }
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "entries") and std.mem.eql(u8, parts[1], "aggregate")) {
        if (method != .POST) return methodNotAllowed(arena);
        const built = try search.buildFor(arena, body, &state.selection, .aggregate);
        switch (built) {
            .refusal => |refusal| return errorResponse(arena, .bad_request, "bad_query", refusal.message, refusal.subject),
            .request => |request| {
                const params = try arena.alloc(?[]const u8, request.params.len);
                for (request.params, params) |value, *slot| slot.* = value;
                return queryJson(state, arena, conn, request.sql, params) orelse unreachable;
            },
        }
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "entries") and std.mem.eql(u8, parts[1], "sql")) {
        if (method != .POST) return methodNotAllowed(arena);
        const built = try search.buildFor(arena, body, &state.selection, .sql_text);
        const request = switch (built) {
            .refusal => |refusal| return errorResponse(arena, .bad_request, "bad_query", refusal.message, refusal.subject),
            .request => |request| request,
        };
        var out: std.Io.Writer.Allocating = .init(arena);
        var stringify: std.json.Stringify = .{ .writer = &out.writer };
        try stringify.write(.{ .sql = request.sql });
        return .{ .body = out.written() };
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "entries") and std.mem.eql(u8, parts[1], "export")) {
        if (method != .POST) return methodNotAllowed(arena);
        const built = try search.buildFor(arena, body, &state.selection, .export_rows);
        const request = switch (built) {
            .refusal => |refusal| return errorResponse(arena, .bad_request, "bad_query", refusal.message, refusal.subject),
            .request => |request| request,
        };
        const params = try arena.alloc(?[]const u8, request.params.len);
        for (request.params, params) |value, *slot| slot.* = value;
        const answer = queryJson(state, arena, conn, request.sql, params) orelse unreachable;
        if (answer.status != .ok) return answer;
        const parsed = try std.json.parseFromSliceLeaky(std.json.Value, arena, answer.body, .{});
        var out: std.Io.Writer.Allocating = .init(arena);
        try search.writeExport(arena, &out.writer, parsed, request.columns, request.format);
        return .{
            .body = out.written(),
            .content_type = if (request.format == .csv) "text/csv; charset=utf-8" else "text/tab-separated-values; charset=utf-8",
            .disposition = if (request.format == .csv) "attachment; filename=\"zmine-entries.csv\"" else "attachment; filename=\"zmine-entries.tsv\"",
        };
    }
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "sync")) return syncRoute(state, arena, conn, method);
    if (parts.len >= 1 and (std.mem.eql(u8, parts[0], "runs") or std.mem.eql(u8, parts[0], "syncs"))) {
        if (method != .GET) return methodNotAllowed(arena);
        const runs = std.mem.eql(u8, parts[0], "runs");
        if (parts.len == 1) {
            const offset = queryInteger(query, "offset") orelse 0;
            const limit = @min(queryInteger(query, "limit") orelse ops.default_limit, ops.max_limit);
            const offset_text = try std.fmt.allocPrint(arena, "{d}", .{offset});
            const limit_text = try std.fmt.allocPrint(arena, "{d}", .{limit});
            return queryJson(state, arena, conn, if (runs) ops.runs_sql else ops.syncs_sql, &.{ offset_text, limit_text }).?;
        }
        if (parts.len == 2) {
            const id = std.fmt.parseInt(u63, parts[1], 10) catch
                return errorResponse(arena, .not_found, "not_found", "no such run", parts[1]);
            const id_text = try std.fmt.allocPrint(arena, "{d}", .{id});
            return queryJson(state, arena, conn, if (runs) ops.run_sql else ops.sync_sql, &.{id_text}) orelse
                errorResponse(arena, .not_found, "not_found", if (runs) "no such run" else "no such sync", parts[1]);
        }
    }
    if (parts.len == 2 and std.mem.eql(u8, parts[0], "sql") and std.mem.eql(u8, parts[1], "catalog")) {
        if (method != .GET) return methodNotAllowed(arena);
        return queryJson(state, arena, conn, ops.sql_catalog_sql, &.{}).?;
    }
    if (parts.len == 1 and (std.mem.eql(u8, parts[0], "warnings") or std.mem.eql(u8, parts[0], "schema"))) {
        if (method != .GET) return methodNotAllowed(arena);
        return queryJson(state, arena, conn, if (std.mem.eql(u8, parts[0], "warnings")) ops.warnings_sql else ops.schema_sql, &.{}).?;
    }
    if (parts.len == 1 and std.mem.eql(u8, parts[0], "depict.svg")) {
        if (method != .GET) return methodNotAllowed(arena);
        const smiles = (try queryParam(arena, query, "smiles")) orelse
            return errorResponse(arena, .bad_request, "bad_request", "smiles is missing", null);
        return drawResponse(arena, smiles, try highlightParam(arena, query));
    }
    if (parts.len >= 2 and std.mem.eql(u8, parts[0], "compounds")) {
        const chem = state.chem orelse
            return errorResponse(arena, .not_found, "no_chem_schema", "the server was started without --chem-schema", null);
        if (parts.len == 2 and std.mem.eql(u8, parts[1], "search")) {
            if (method != .POST) return methodNotAllowed(arena);
            switch (try compound.build(arena, body, chem.schemas)) {
                .refusal => |message| return errorResponse(arena, .bad_request, "bad_query", message, null),
                .request => |request| return compoundQuery(state, arena, conn, request.sql, request.params),
            }
        }
        if (method != .GET) return methodNotAllowed(arena);
        if (!isIdentifier(parts[1])) return errorResponse(arena, .not_found, "not_found", "no such compound", parts[1]);
        const id = try std.ascii.allocUpperString(arena, parts[1]);
        if (parts.len == 2) {
            return queryJson(state, arena, conn, chem.detail_sql, &.{id}) orelse
                errorResponse(arena, .not_found, "not_found", "no such compound", id);
        }
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "structure")) {
            const sql = chem.structure_sql orelse
                return errorResponse(arena, .not_found, "not_loaded", "the chem schema does not load chem_comp_atom and chem_comp_bond", null);
            const request = (try structureRequest(arena, query)) orelse
                return errorResponse(arena, .bad_request, "bad_request", "format must be sdf, mol, mol2, pdb, or xyz; coordinates ideal, model, or 2d; hydrogens true or false", null);
            const json = (try querySmiles(state, arena, conn, sql, id)) orelse
                return errorResponse(arena, .not_found, "not_found", "no such compound", id);
            return switch (try structure.write(arena, json, request)) {
                .file => |file| .{
                    .content_type = request.format.contentType(),
                    .body = file.body,
                    .disposition = try std.fmt.allocPrint(arena, "attachment; filename=\"{s}\"", .{file.name}),
                },
                .missing => |message| errorResponse(arena, .not_found, "no_structure", message, id),
            };
        }
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "definition")) {
            return queryJson(state, arena, conn, chem.definition_sql, &.{id}) orelse
                errorResponse(arena, .not_found, "not_found", "no such compound", id);
        }
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "picture")) {
            const sql = chem.structure_sql orelse
                return errorResponse(arena, .not_found, "not_loaded", "the chem schema does not load chem_comp_atom and chem_comp_bond", null);
            const json = (try querySmiles(state, arena, conn, sql, id)) orelse
                return errorResponse(arena, .not_found, "not_found", "no such compound", id);
            return compoundPicture(state, arena, json, id);
        }
        if (parts.len == 3 and std.mem.eql(u8, parts[2], "image.svg")) {
            const smiles = (try querySmiles(state, arena, conn, chem.smiles_sql, id)) orelse
                return errorResponse(arena, .not_found, "not_found", "the compound has no SMILES to draw", id);
            return drawResponse(arena, smiles, try highlightParam(arena, query));
        }
    }
    if (parts.len >= 2 and std.mem.eql(u8, parts[0], "entries")) {
        if (method != .GET) return methodNotAllowed(arena);
        const id = parts[1];
        if (!isIdentifier(id)) return errorResponse(arena, .not_found, "not_found", "no such entry", id);
        if (parts.len == 2) {
            return queryJson(state, arena, conn, state.entry_sql, &.{id}) orelse
                errorResponse(arena, .not_found, "not_found", "no such entry", id);
        }
        if (parts.len == 4 and std.mem.eql(u8, parts[2], "categories")) {
            const name = parts[3];
            const index = catalog.findCategoryIndex(name) orelse
                return errorResponse(arena, .not_found, "not_found", "no such category", name);
            if (!state.selection.contains(index))
                return errorResponse(arena, .not_found, "not_loaded", "the category is not loaded in this schema", name);
            const limit = queryInteger(query, "limit") orelse default_category_rows;
            if (limit > max_category_rows)
                return errorResponse(arena, .bad_request, "bad_limit", "limit must be at most 100000", null);
            const sql = try categorySqlAlloc(arena, &catalog.categories[index], limit);
            return queryJson(state, arena, conn, sql, &.{id}) orelse
                errorResponse(arena, .not_found, "not_found", "no such entry", id);
        }
    }
    return errorResponse(arena, .not_found, "not_found", "no such endpoint", path);
}

/// `GET /api/sync` reports the job and the sync the database records as
/// running; `POST` starts a sync and `DELETE` cancels it.
fn syncRoute(state: *State, arena: std.mem.Allocator, conn: *?pg.Conn, method: std.http.Method) !Response {
    switch (method) {
        .GET => {},
        .POST => {
            const sync_job = state.job orelse
                return errorResponse(arena, .forbidden, "sync_disabled", "the server was started without --allow-sync", null);
            return switch (try sync_job.start()) {
                .started => .{ .status = .accepted, .body = "{\"started\":true}" },
                .busy => errorResponse(arena, .conflict, "sync_running", "a sync this server started is still running", null),
            };
        },
        .DELETE => {
            const sync_job = state.job orelse
                return errorResponse(arena, .forbidden, "sync_disabled", "the server was started without --allow-sync", null);
            if (!sync_job.cancel()) return errorResponse(arena, .conflict, "not_running", "no sync is running", null);
            return .{ .body = "{\"cancel_requested\":true}" };
        },
        else => return methodNotAllowed(arena),
    }
    // What the database says: whether any session holds the sync lock, and
    // the latest sync with what it has logged so far.
    const database = queryJson(state, arena, conn,
        \\select json_build_object(
        \\    'lock_held', exists (select 1 from pg_locks l where l.locktype = 'advisory' and l.objsubid = 2
        \\        and l.classid = (hashtext('zmine sync')::bigint & 4294967295)::oid
        \\        and l.objid = (hashtext(current_schema())::bigint & 4294967295)::oid),
        \\    'latest', (select to_jsonb(s) || jsonb_build_object(
        \\            'logged', (select count(*) from zmine_sync_change c where c.sync_id = s.sync_id))
        \\        from zmine_sync_run s order by s.sync_id desc limit 1)
        \\)::text
    , &.{}).?;
    if (database.status != .ok) return database;
    var out: std.Io.Writer.Allocating = .init(arena);
    var json: std.json.Stringify = .{ .writer = &out.writer };
    try json.beginObject();
    try json.objectField("allowed");
    try json.write(state.job != null);
    try json.objectField("database");
    try json.beginWriteRaw();
    try out.writer.writeAll(database.body);
    json.endWriteRaw();
    if (state.job) |sync_job| {
        try json.objectField("job");
        try json.beginObject();
        try sync_job.writeStatus(arena, &json);
        try json.endObject();
    }
    try json.endObject();
    return .{ .body = out.written() };
}

/// A compound search: a database error about a value is the query's
/// fault, such as a SMILES the extension cannot read.
fn compoundQuery(state: *State, arena: std.mem.Allocator, conn: *?pg.Conn, sql: []const u8, params: []const ?[]const u8) Response {
    const response = queryJsonOrError(state, arena, conn, sql, params) catch |err| return queryFailure(arena, conn, err, true);
    // The search SQL always returns its one row.
    return response.?;
}

/// The SMILES of a compound, or null when it has none or does not exist.
/// The first row's two text columns, both not null; null when no row.
fn queryRow2(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, sql: []const u8, id: []const u8) !?[2][]const u8 {
    if (conn_slot.* == null) conn_slot.* = try openConnection(state.gpa, state.options);
    const conn = &conn_slot.*.?;
    var result = try conn.queryText(sql, &.{id});
    defer result.deinit();
    const row = (try result.next()) orelse return null;
    const owned: [2][]const u8 = .{ try arena.dupe(u8, try row.get([]const u8, 0)), try arena.dupe(u8, try row.get([]const u8, 1)) };
    try result.drain();
    return owned;
}

fn querySmiles(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, sql: []const u8, id: []const u8) !?[]const u8 {
    if (conn_slot.* == null) conn_slot.* = try openConnection(state.gpa, state.options);
    const conn = &conn_slot.*.?;
    var result = try conn.queryText(sql, &.{id});
    defer result.deinit();
    const row = (try result.next()) orelse return null;
    const smiles = try row.get(?[]const u8, 0);
    const owned = if (smiles) |text| try arena.dupe(u8, text) else null;
    try result.drain();
    return owned;
}

/// `format`, `coordinates`, and `hydrogens` of a structure file; null when
/// one is not a value it can take.
fn structureRequest(arena: std.mem.Allocator, query: []const u8) !?structure.Request {
    var request: structure.Request = .{};
    if (try queryParam(arena, query, "format")) |text| request.format = std.meta.stringToEnum(structure.Format, text) orelse return null;
    if (try queryParam(arena, query, "coordinates")) |text| request.coordinates = std.meta.stringToEnum(structure.Coordinates, text) orelse return null;
    if (try queryParam(arena, query, "hydrogens")) |text| {
        request.hydrogens = if (std.mem.eql(u8, text, "true")) true else if (std.mem.eql(u8, text, "false")) false else return null;
    }
    return request;
}

fn highlightParam(arena: std.mem.Allocator, query: []const u8) !?depict.Highlight {
    const pattern = (try queryParam(arena, query, "highlight")) orelse return null;
    if (pattern.len == 0) return null;
    const kind = (try queryParam(arena, query, "kind")) orelse "smiles";
    return .{ .pattern = pattern, .kind = if (std.mem.eql(u8, kind, "smarts")) .smarts else .smiles };
}

fn drawResponse(arena: std.mem.Allocator, smiles: []const u8, highlight: ?depict.Highlight) !Response {
    return switch (try depict.draw(arena, smiles, highlight)) {
        .svg => |svg| .{ .content_type = "image/svg+xml", .body = svg },
        .failure => |failure| errorResponse(arena, .bad_request, "bad_smiles", failure.message, null),
    };
}

/// The value of `key` in a query string, percent-decoded. `+` stays a plus
/// sign, as it is in a SMILES; clients encode a space as `%20`.
fn queryParam(arena: std.mem.Allocator, query: []const u8, key: []const u8) !?[]const u8 {
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..equals], key)) continue;
        const encoded = pair[equals + 1 ..];
        const out = try arena.alloc(u8, encoded.len);
        var length: usize = 0;
        var index: usize = 0;
        while (index < encoded.len) : (index += 1) {
            if (encoded[index] == '%' and index + 2 < encoded.len + 0 and index + 2 <= encoded.len - 1) {
                if (std.fmt.parseInt(u8, encoded[index + 1 .. index + 3], 16)) |byte| {
                    out[length] = byte;
                    length += 1;
                    index += 2;
                    continue;
                } else |_| {}
            }
            out[length] = encoded[index];
            length += 1;
        }
        return out[0..length];
    }
    return null;
}

fn methodNotAllowed(arena: std.mem.Allocator) Response {
    return errorResponse(arena, .method_not_allowed, "method", "method not allowed", null);
}

/// Letters, digits, and underscores: every PDB ID and category name.
fn isIdentifier(text: []const u8) bool {
    if (text.len == 0 or text.len > 64) return false;
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

fn queryInteger(query: []const u8, key: []const u8) ?usize {
    var pairs = std.mem.splitScalar(u8, query, '&');
    while (pairs.next()) |pair| {
        const equals = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
        if (!std.mem.eql(u8, pair[0..equals], key)) continue;
        return std.fmt.parseInt(usize, pair[equals + 1 ..], 10) catch null;
    }
    return null;
}

/// Run SQL returning at most one row of one text column of JSON. Null when
/// there is no row. A failed query is a response with the server's message.
/// The facets of a search, counted or kept from an earlier count of the
/// same condition while the data are unchanged.
fn cachedFacets(state: *State, arena: std.mem.Allocator, conn_slot: *?pg.Conn, sql: []const u8, key: []const u8, params: []const ?[]const u8) ![]const u8 {
    const generation = (try queryJsonOrError(state, arena, conn_slot, generation_sql, &.{})).?.body;
    if (try state.facets.get(state.io, state.gpa, arena, generation, key)) |kept| return kept;
    const counted = (try queryJsonOrError(state, arena, conn_slot, sql, params)).?.body;
    state.facets.put(state.io, state.gpa, generation, key, counted) catch {};
    return counted;
}

fn queryJson(
    state: *State,
    arena: std.mem.Allocator,
    conn_slot: *?pg.Conn,
    sql: []const u8,
    params: []const ?[]const u8,
) ?Response {
    return queryJsonOrError(state, arena, conn_slot, sql, params) catch |err| queryFailure(arena, conn_slot, err, false);
}

/// The response to a failed query. With `input_errors`, an error the server
/// gives for a value, such as a SMILES the extension cannot read, is the
/// client's: 400 with PostgreSQL's message. Errors of class 42 (a missing
/// table, a missing privilege) stay the server's.
fn queryFailure(arena: std.mem.Allocator, conn_slot: *?pg.Conn, err: anyerror, input_errors: bool) Response {
    if (err == error.PG) {
        const pg_err: ?pg.Error = if (conn_slot.*) |*open| open.err else null;
        const detail: []const u8 = if (pg_err) |e| arena.dupe(u8, e.message) catch "" else "";
        const code: []const u8 = if (pg_err) |e| e.code else "";
        // 57014: canceled by the statement timeout.
        if (std.mem.eql(u8, code, "57014"))
            return errorResponse(arena, .service_unavailable, "timeout", "the query took longer than " ++ statement_timeout, null);
        if (input_errors and code.len == 5 and !std.mem.startsWith(u8, code, "42"))
            return errorResponse(arena, .bad_request, "bad_query", detail, null);
        return errorResponse(arena, .internal_server_error, "database", "the database refused the query", detail);
    }
    logError("query", err);
    if (conn_slot.*) |*open| {
        open.deinit();
        conn_slot.* = null;
    }
    return errorResponse(arena, .service_unavailable, "database", "the database could not be reached", @errorName(err));
}

fn queryJsonOrError(
    state: *State,
    arena: std.mem.Allocator,
    conn_slot: *?pg.Conn,
    sql: []const u8,
    params: []const ?[]const u8,
) !?Response {
    if (conn_slot.* == null) conn_slot.* = try openConnection(state.gpa, state.options);
    const conn = &conn_slot.*.?;
    var result = try conn.queryText(sql, params);
    defer result.deinit();
    const row = (try result.next()) orelse return null;
    const text = compactJson(try arena.dupe(u8, try row.get([]const u8, 0)));
    try result.drain();
    return .{ .body = text };
}

/// Remove the whitespace outside strings that `json_build_object` puts
/// around its separators, in place.
fn compactJson(text: []u8) []u8 {
    var out: usize = 0;
    var in_string = false;
    var escaped = false;
    for (text) |byte| {
        if (in_string) {
            if (escaped) {
                escaped = false;
            } else if (byte == '\\') {
                escaped = true;
            } else if (byte == '"') {
                in_string = false;
            }
        } else if (byte == '"') {
            in_string = true;
        } else if (byte == ' ' or byte == '\n' or byte == '\t' or byte == '\r') {
            continue;
        }
        text[out] = byte;
        out += 1;
    }
    return text[0..out];
}

test "category SQL orders by the key and quotes every column" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const category = &catalog.categories[catalog.findCategoryIndex("entity").?];
    const sql = try categorySqlAlloc(arena.allocator(), category, 10);
    try std.testing.expect(std.mem.indexOf(u8, sql, "from \"entity\" x where x.pdbid = zmine_pdbid($1::text)") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "order by length(r.\"id\"::text), r.\"id\" limit 10") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "'keys', '[\"id\"]'::json, 'columns', '[\"id\",\"details\",") != null);
}

test "entry SQL counts the rows of every selected category" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var selection: Selection = .none;
    try selection.add("entity");
    try selection.add("exptl");
    const sql = try entrySqlAlloc(arena.allocator(), &selection);
    try std.testing.expect(std.mem.indexOf(u8, sql, "select 'entity' as name, (select count(*) from \"entity\" x") != null);
    try std.testing.expect(std.mem.indexOf(u8, sql, "union all select 'exptl' as name") != null);
    const none: Selection = .none;
    const empty = try entrySqlAlloc(arena.allocator(), &none);
    try std.testing.expect(std.mem.indexOf(u8, empty, "select null::text as name") != null);
}

test "JSON is compacted outside strings only" {
    var text = "{\"a\" : [1, 2], \"b c\" : \"x \\\" y\"}".*;
    try std.testing.expectEqualStrings("{\"a\":[1,2],\"b c\":\"x \\\" y\"}", compactJson(&text));
}

test "query parameters are percent-decoded and keep plus signs" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("[NH4+]C#N", (try queryParam(a, "x=1&smiles=%5BNH4+%5DC%23N", "smiles")).?);
    try std.testing.expectEqualStrings("%zz%4", (try queryParam(a, "smiles=%zz%4", "smiles")).?);
    try std.testing.expectEqual(@as(?[]const u8, null), try queryParam(a, "other=1", "smiles"));
}

test "entry file paths" {
    try std.testing.expectEqualStrings("1crn", entryFileId("/api/entries/1crn/file").?);
    try std.testing.expectEqual(@as(?[]const u8, null), entryFileId("/api/entries//file"));
    try std.testing.expectEqual(@as(?[]const u8, null), entryFileId("/api/entries/../x/file"));
    try std.testing.expectEqual(@as(?[]const u8, null), entryFileId("/api/entries/1crn"));
}

test "identifiers and query integers" {
    try std.testing.expect(isIdentifier("1crn"));
    try std.testing.expect(isIdentifier("pdb_00001crn"));
    try std.testing.expect(!isIdentifier("1crn;drop"));
    try std.testing.expect(!isIdentifier(""));
    try std.testing.expectEqual(@as(?usize, 50), queryInteger("a=1&limit=50", "limit"));
    try std.testing.expectEqual(@as(?usize, null), queryInteger("limit=x", "limit"));
    try std.testing.expectEqual(@as(?usize, null), queryInteger("", "limit"));
}

test {
    _ = search;
    _ = entry_page;
    _ = sql_console;
    _ = compound;
    _ = depict;
    _ = picture;
    _ = structure;
    _ = ops;
    _ = job;
}

test "loopback addresses" {
    try std.testing.expect(isLoopback(try std.Io.net.IpAddress.parse("127.0.0.1", 80)));
    try std.testing.expect(isLoopback(try std.Io.net.IpAddress.parse("::1", 80)));
    try std.testing.expect(!isLoopback(try std.Io.net.IpAddress.parse("0.0.0.0", 80)));
}
