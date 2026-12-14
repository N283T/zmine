//! Provisional command-line parsing and machine-readable inspect output.
//!
//! This surface is deliberately kept internal while the ingestion and schema
//! contracts are still evolving.

const std = @import("std");
const zmine = @import("zmine");
const batch = @import("batch.zig");
const fetch = @import("fetch.zig");
const sync = @import("sync.zig");
const profile = zmine.profile;

pub const Input = union(enum) {
    path: []const u8,
    manifest: []const u8,
};

pub const ConflictPolicy = enum {
    @"error",
    replace,
    sync,
};

pub const Request = struct {
    input: Input,
    jobs: usize = 1,
    progress: bool = false,
    profile_name: []const u8 = profile.default_name,
    on_conflict: ConflictPolicy = .@"error",
    /// Selection file naming the categories to load as tables.
    categories_path: ?[]const u8 = null,
    /// PostgreSQL schema to load into, created if missing; null for the
    /// connection's current schema.
    schema: ?[]const u8 = null,
    /// Directory of mmJSON plus files whose selected categories are added
    /// to each entry.
    plus_directory: ?[]const u8 = null,
    /// Directory of validation reports whose selected categories are added
    /// to each entry.
    validation_directory: ?[]const u8 = null,
};

pub const ProfileShow = struct {
    name: []const u8 = profile.default_name,
    categories_path: ?[]const u8 = null,
};

/// `import-sifts DIR`.
pub const ImportRequest = struct {
    path: []const u8,
    /// As `Request.schema`.
    schema: ?[]const u8 = null,
};

pub const SurveyRequest = struct {
    manifest: []const u8,
    jobs: usize = batch.default_jobs,
};

/// `sync DIR`.
pub const SyncRequest = struct {
    root: []const u8,
    jobs: usize = batch.default_jobs,
    profile_name: []const u8 = profile.default_name,
    categories_path: ?[]const u8 = null,
    schema: ?[]const u8 = null,
    plus_directory: ?[]const u8 = null,
    validation_directory: ?[]const u8 = null,
    dry_run: bool = false,
    json: bool = false,
    keep_removed: bool = false,
    allow_many_removals: bool = false,
    compare: sync.Compare = .{},
    reload_all: bool = false,
    /// `--fetch`: a site or rsync source, checked with `fetch.resolve`.
    fetch: ?[]const u8 = null,
    fetch_validation: ?[]const u8 = null,
    rsync: ?[]const u8 = null,
    /// `--rsync-arg`, in order.
    rsync_arg_storage: [max_rsync_args][]const u8 = undefined,
    rsync_arg_count: usize = 0,

    pub const max_rsync_args = 16;

    pub fn rsyncArgs(self: *const SyncRequest) []const []const u8 {
        return self.rsync_arg_storage[0..self.rsync_arg_count];
    }
};

/// `relocate --from OLD --to NEW`.
pub const RelocateRequest = struct {
    /// The folder the recorded paths start with, without a trailing slash.
    from: []const u8,
    /// The folder they are to start with instead.
    to: []const u8,
    schema: ?[]const u8 = null,
    dry_run: bool = false,
};

/// `serve`.
pub const ServeRequest = struct {
    address: std.Io.net.IpAddress,
    jobs: usize = 4,
    schema: ?[]const u8 = null,
    /// Rows a SQL console result shows.
    max_rows: u32 = 10_000,
    /// The chem schema the compound pages search.
    chem_schema: ?[]const u8 = null,
    /// The mirror folder a sync started from the page reads.
    allow_sync: ?[]const u8 = null,
    /// The role that sync connects as.
    sync_user: ?[]const u8 = null,
    /// What that sync fetches from first, as `sync --fetch`.
    sync_fetch: ?[]const u8 = null,
    /// The folder entry pictures are kept in.
    picture_cache: ?[]const u8 = null,
};

pub const max_serve_rows: u32 = 1_000_000;

/// `mcp`.
pub const McpRequest = struct {
    schema: ?[]const u8 = null,
    chem_schema: ?[]const u8 = null,
    /// The most rows `run_sql` may return.
    max_rows: u32 = 1000,
    /// The most bytes of one tool answer.
    max_output_bytes: usize = 100_000,
};

pub const max_mcp_rows: u32 = 100_000;
pub const min_mcp_output_bytes: usize = 1000;
pub const max_mcp_output_bytes: usize = 10_000_000;

pub const default_serve_address = "127.0.0.1:8080";

pub const Command = union(enum) {
    help,
    version,
    profile_show: ProfileShow,
    inspect: Request,
    load: Request,
    import_sifts: ImportRequest,
    survey: SurveyRequest,
    sync: SyncRequest,
    relocate: RelocateRequest,
    serve: ServeRequest,
    mcp: McpRequest,
};

pub const ArgumentFailure = struct {
    kind: enum {
        unknown_argument,
        unknown_command,
        missing_path,
        extra_argument,
        missing_option_value,
        duplicate_option,
        invalid_jobs,
        jobs_require_manifest,
        progress_requires_manifest,
        conflicting_input,
        invalid_profile_command,
        invalid_conflict_policy,
        on_conflict_requires_load,
        categories_require_load,
        schema_requires_load,
        plus_requires_load,
        validation_requires_load,
        survey_requires_manifest,
        invalid_listen_address,
        invalid_max_rows,
        invalid_max_output_bytes,
        sync_user_requires_allow_sync,
        sync_fetch_requires_allow_sync,
        invalid_fetch_source,
        invalid_compare,
        fetch_option_requires_fetch,
        too_many_rsync_args,
        compare_with_reload_all,
        relocate_requires_folders,
        invalid_relocate_folder,
    },
    value: ?[]const u8 = null,
};

pub const ParseResult = union(enum) {
    command: Command,
    failure: ArgumentFailure,
};

/// An absolute folder, its trailing slashes dropped; null when it is not
/// absolute or is the root itself.
fn relocateFolder(value: []const u8) ?[]const u8 {
    if (value.len == 0 or value[0] != '/') return null;
    const trimmed = std.mem.trimEnd(u8, value, "/");
    return if (trimmed.len == 0) null else trimmed;
}

fn parseRelocate(args: []const []const u8) ParseResult {
    var from: ?[]const u8 = null;
    var to: ?[]const u8 = null;
    var schema: ?[]const u8 = null;
    var dry_run = false;
    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const argument = args[index];
        if (std.mem.eql(u8, argument, "--dry-run")) {
            if (dry_run) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            dry_run = true;
            continue;
        }
        const slot: *?[]const u8 = if (std.mem.eql(u8, argument, "--from"))
            &from
        else if (std.mem.eql(u8, argument, "--to"))
            &to
        else if (std.mem.eql(u8, argument, "--schema"))
            &schema
        else if (std.mem.startsWith(u8, argument, "-"))
            return .{ .failure = .{ .kind = .unknown_argument, .value = argument } }
        else
            return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
        if (slot.* != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
        if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
        index += 1;
        slot.* = args[index];
    }
    const old = from orelse return .{ .failure = .{ .kind = .relocate_requires_folders } };
    const new = to orelse return .{ .failure = .{ .kind = .relocate_requires_folders } };
    return .{ .command = .{ .relocate = .{
        .from = relocateFolder(old) orelse return .{ .failure = .{ .kind = .invalid_relocate_folder, .value = old } },
        .to = relocateFolder(new) orelse return .{ .failure = .{ .kind = .invalid_relocate_folder, .value = new } },
        .schema = schema,
        .dry_run = dry_run,
    } } };
}

/// Parse arguments after argv[0]. No allocation or configuration discovery is
/// performed here, making the provisional grammar straightforward to test.
pub fn parse(args: []const []const u8) ParseResult {
    if (args.len == 0) return .{ .command = .help };

    const first = args[0];
    if (std.mem.eql(u8, first, "--help") or std.mem.eql(u8, first, "-h")) {
        if (args.len != 1) return .{ .failure = .{ .kind = .extra_argument, .value = args[1] } };
        return .{ .command = .help };
    }
    if (std.mem.eql(u8, first, "--version") or std.mem.eql(u8, first, "-V")) {
        if (args.len != 1) return .{ .failure = .{ .kind = .extra_argument, .value = args[1] } };
        return .{ .command = .version };
    }
    if (std.mem.eql(u8, first, "profile")) {
        if (args.len == 1 or !std.mem.eql(u8, args[1], "show")) {
            return .{ .failure = .{ .kind = .invalid_profile_command } };
        }
        var show: ProfileShow = .{};
        var name_seen = false;
        var index: usize = 2;
        while (index < args.len) : (index += 1) {
            const argument = args[index];
            if (std.mem.eql(u8, argument, "--categories")) {
                if (show.categories_path != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
                if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
                index += 1;
                show.categories_path = args[index];
            } else if (std.mem.startsWith(u8, argument, "-")) {
                return .{ .failure = .{ .kind = .unknown_argument, .value = argument } };
            } else if (name_seen) {
                return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
            } else {
                show.name = argument;
                name_seen = true;
            }
        }
        return .{ .command = .{ .profile_show = show } };
    }
    if (std.mem.eql(u8, first, "relocate")) return parseRelocate(args[1..]);
    if (std.mem.eql(u8, first, "import-sifts")) {
        var path: ?[]const u8 = null;
        var schema: ?[]const u8 = null;
        var index: usize = 1;
        while (index < args.len) : (index += 1) {
            const argument = args[index];
            if (std.mem.eql(u8, argument, "--schema")) {
                if (schema != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
                if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
                index += 1;
                schema = args[index];
            } else if (std.mem.startsWith(u8, argument, "-")) {
                return .{ .failure = .{ .kind = .unknown_argument, .value = argument } };
            } else if (path != null) {
                return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
            } else {
                path = argument;
            }
        }
        const request: ImportRequest = .{
            .path = path orelse return .{ .failure = .{ .kind = .missing_path } },
            .schema = schema,
        };
        return .{ .command = .{ .import_sifts = request } };
    }
    if (std.mem.eql(u8, first, "sync")) return parseSync(args[1..]);
    if (std.mem.eql(u8, first, "serve")) return parseServe(args[1..]);
    if (std.mem.eql(u8, first, "mcp")) return parseMcp(args[1..]);
    if (std.mem.startsWith(u8, first, "-")) {
        return .{ .failure = .{ .kind = .unknown_argument, .value = first } };
    }

    const command: enum { inspect, load, survey } = if (std.mem.eql(u8, first, "inspect"))
        .inspect
    else if (std.mem.eql(u8, first, "load"))
        .load
    else if (std.mem.eql(u8, first, "survey"))
        .survey
    else
        return .{ .failure = .{ .kind = .unknown_command, .value = first } };

    if (args.len == 1) return .{ .failure = .{
        .kind = if (command == .survey) .survey_requires_manifest else .missing_path,
    } };

    var path: ?[]const u8 = null;
    var manifest: ?[]const u8 = null;
    var jobs: ?usize = null;
    var progress = false;
    var progress_seen = false;
    var profile_name: ?[]const u8 = null;
    var on_conflict: ?ConflictPolicy = null;
    var categories_path: ?[]const u8 = null;
    var schema: ?[]const u8 = null;
    var plus_directory: ?[]const u8 = null;
    var validation_directory: ?[]const u8 = null;
    var index: usize = 1;
    while (index < args.len) {
        const option = args[index];
        if (!std.mem.startsWith(u8, option, "-")) {
            if (path != null) return .{ .failure = .{ .kind = .extra_argument, .value = option } };
            path = option;
            index += 1;
            continue;
        }
        // A survey reads a manifest with every category selected and writes
        // nothing, so the other options have no meaning for it.
        if (command == .survey and
            !std.mem.eql(u8, option, "--manifest") and
            !std.mem.eql(u8, option, "--jobs"))
        {
            return .{ .failure = .{ .kind = .unknown_argument, .value = option } };
        }
        if (std.mem.eql(u8, option, "--progress")) {
            if (progress_seen) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            progress = true;
            progress_seen = true;
            index += 1;
            continue;
        }
        if (!std.mem.eql(u8, option, "--manifest") and
            !std.mem.eql(u8, option, "--jobs") and
            !std.mem.eql(u8, option, "--profile") and
            !std.mem.eql(u8, option, "--categories") and
            !std.mem.eql(u8, option, "--schema") and
            !std.mem.eql(u8, option, "--plus") and
            !std.mem.eql(u8, option, "--validation") and
            !std.mem.eql(u8, option, "--on-conflict"))
        {
            return .{ .failure = .{ .kind = .unknown_argument, .value = option } };
        }
        if (index + 1 == args.len) {
            return .{ .failure = .{ .kind = .missing_option_value, .value = option } };
        }
        const value = args[index + 1];
        if (std.mem.eql(u8, option, "--manifest")) {
            if (manifest != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            manifest = value;
        } else if (std.mem.eql(u8, option, "--jobs")) {
            if (jobs != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            const parsed_jobs = std.fmt.parseInt(usize, value, 10) catch {
                return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            };
            if (parsed_jobs == 0 or parsed_jobs > batch.max_jobs) {
                return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            }
            jobs = parsed_jobs;
        } else if (std.mem.eql(u8, option, "--profile")) {
            if (profile_name != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            profile_name = value;
        } else if (std.mem.eql(u8, option, "--categories")) {
            if (categories_path != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            categories_path = value;
        } else if (std.mem.eql(u8, option, "--schema")) {
            if (schema != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            schema = value;
        } else if (std.mem.eql(u8, option, "--plus")) {
            if (plus_directory != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            plus_directory = value;
        } else if (std.mem.eql(u8, option, "--validation")) {
            if (validation_directory != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            validation_directory = value;
        } else {
            if (on_conflict != null) return .{ .failure = .{ .kind = .duplicate_option, .value = option } };
            on_conflict = if (std.mem.eql(u8, value, "error"))
                .@"error"
            else if (std.mem.eql(u8, value, "replace"))
                .replace
            else if (std.mem.eql(u8, value, "sync"))
                .sync
            else
                return .{ .failure = .{ .kind = .invalid_conflict_policy, .value = value } };
        }
        index += 2;
    }
    if (command == .survey) {
        if (path != null or manifest == null) return .{ .failure = .{ .kind = .survey_requires_manifest } };
        return .{ .command = .{ .survey = .{
            .manifest = manifest.?,
            .jobs = jobs orelse batch.default_jobs,
        } } };
    }
    if (manifest != null and path != null) return .{ .failure = .{ .kind = .conflicting_input } };
    if (jobs != null and manifest == null) {
        return .{ .failure = .{ .kind = .jobs_require_manifest, .value = "--jobs" } };
    }
    if (progress and manifest == null) {
        return .{ .failure = .{ .kind = .progress_requires_manifest, .value = "--progress" } };
    }
    if (command == .inspect and on_conflict != null) {
        return .{ .failure = .{ .kind = .on_conflict_requires_load } };
    }
    if (command == .inspect and categories_path != null) {
        return .{ .failure = .{ .kind = .categories_require_load } };
    }
    if (command == .inspect and schema != null) {
        return .{ .failure = .{ .kind = .schema_requires_load } };
    }
    if (command == .inspect and plus_directory != null) {
        return .{ .failure = .{ .kind = .plus_requires_load } };
    }
    if (command == .inspect and validation_directory != null) {
        return .{ .failure = .{ .kind = .validation_requires_load } };
    }
    if (manifest == null and path == null) return .{ .failure = .{ .kind = .missing_path } };
    const request: Request = .{
        .input = if (manifest) |manifest_path| .{ .manifest = manifest_path } else .{ .path = path.? },
        .jobs = if (manifest != null) jobs orelse batch.default_jobs else 1,
        .progress = progress,
        .profile_name = profile_name orelse profile.default_name,
        .on_conflict = on_conflict orelse .@"error",
        .categories_path = categories_path,
        .schema = schema,
        .plus_directory = plus_directory,
        .validation_directory = validation_directory,
    };
    return .{ .command = switch (command) {
        .inspect => .{ .inspect = request },
        .load => .{ .load = request },
        .survey => unreachable,
    } };
}

const InspectBlock = struct {
    name: []const u8,
    key: []const u8,
    extended_pdbid: ?[]const u8,
    atom_site_summary: ?zmine.summary.structure.Entry,
    chains: []const zmine.summary.structure.Chain,
    entities: []const zmine.summary.structure.Entity,
    assemblies: []const zmine.summary.structure.Assembly,
    elements: []const zmine.summary.structure.Element,
};

const InspectDocument = struct {
    schema_version: u8 = 8,
    source: []const u8,
    blocks: []const InspectBlock,
};

const BatchInspectDocument = struct {
    schema_version: u8 = 8,
    type: []const u8 = "inspect_result",
    ordinal: usize,
    source: []const u8,
    blocks: []const InspectBlock,
};

/// Serialize the summaries of every block as one compact JSON document. The
/// returned bytes do not include a trailing newline.
pub fn inspectJson(
    allocator: std.mem.Allocator,
    source: []const u8,
    results: *const zmine.ingest.Results,
) ![]u8 {
    const blocks = try makeInspectBlocks(allocator, results);
    defer allocator.free(blocks);

    return std.json.Stringify.valueAlloc(allocator, InspectDocument{
        .source = source,
        .blocks = blocks,
    }, .{});
}

/// Serialize one manifest item as a typed JSON Lines record. The ordinal makes
/// duplicate manifest paths independently observable.
pub fn inspectBatchJson(
    allocator: std.mem.Allocator,
    ordinal: usize,
    source: []const u8,
    results: *const zmine.ingest.Results,
) ![]u8 {
    const blocks = try makeInspectBlocks(allocator, results);
    defer allocator.free(blocks);

    return std.json.Stringify.valueAlloc(allocator, BatchInspectDocument{
        .ordinal = ordinal,
        .source = source,
        .blocks = blocks,
    }, .{});
}

fn makeInspectBlocks(
    allocator: std.mem.Allocator,
    results: *const zmine.ingest.Results,
) ![]InspectBlock {
    const blocks = try allocator.alloc(InspectBlock, results.blocks.len);
    for (results.blocks, blocks) |*result, *output| {
        output.* = if (result.summary) |*summary| .{
            .name = result.name,
            .key = result.key,
            .extended_pdbid = result.extended_pdbid,
            .atom_site_summary = summary.entry,
            .chains = summary.chains,
            .entities = summary.entities,
            .assemblies = summary.assemblies,
            .elements = summary.elements,
        } else .{
            .name = result.name,
            .key = result.key,
            .extended_pdbid = result.extended_pdbid,
            .atom_site_summary = null,
            .chains = &.{},
            .entities = &.{},
            .assemblies = &.{},
            .elements = &.{},
        };
    }
    return blocks;
}

fn parseSync(args: []const []const u8) ParseResult {
    var request: SyncRequest = .{ .root = undefined };
    var root: ?[]const u8 = null;
    var flags: struct { jobs: bool = false, profile: bool = false, compare: bool = false } = .{};
    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const argument = args[index];
        if (!std.mem.startsWith(u8, argument, "-")) {
            if (root != null) return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
            root = argument;
            continue;
        }
        const switches = [_]struct { name: []const u8, field: *bool }{
            .{ .name = "--dry-run", .field = &request.dry_run },
            .{ .name = "--json", .field = &request.json },
            .{ .name = "--keep-removed", .field = &request.keep_removed },
            .{ .name = "--allow-many-removals", .field = &request.allow_many_removals },
            .{ .name = "--reload-all", .field = &request.reload_all },
        };
        const matched = for (switches) |known| {
            if (std.mem.eql(u8, argument, known.name)) {
                if (known.field.*) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
                known.field.* = true;
                break true;
            }
        } else false;
        if (matched) continue;

        const valued = std.mem.eql(u8, argument, "--jobs") or std.mem.eql(u8, argument, "--profile") or
            std.mem.eql(u8, argument, "--categories") or std.mem.eql(u8, argument, "--schema") or
            std.mem.eql(u8, argument, "--plus") or std.mem.eql(u8, argument, "--validation") or
            std.mem.eql(u8, argument, "--compare") or std.mem.eql(u8, argument, "--fetch") or
            std.mem.eql(u8, argument, "--fetch-validation") or std.mem.eql(u8, argument, "--rsync") or
            std.mem.eql(u8, argument, "--rsync-arg");
        if (!valued) return .{ .failure = .{ .kind = .unknown_argument, .value = argument } };
        if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
        index += 1;
        const value = args[index];
        if (std.mem.eql(u8, argument, "--jobs")) {
            if (flags.jobs) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            flags.jobs = true;
            const jobs = std.fmt.parseInt(usize, value, 10) catch return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            if (jobs == 0 or jobs > batch.max_jobs) return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            request.jobs = jobs;
        } else if (std.mem.eql(u8, argument, "--profile")) {
            if (flags.profile) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            flags.profile = true;
            request.profile_name = value;
        } else if (std.mem.eql(u8, argument, "--compare")) {
            if (flags.compare) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            flags.compare = true;
            request.compare = sync.Compare.parse(value) orelse return .{ .failure = .{ .kind = .invalid_compare, .value = value } };
        } else if (std.mem.eql(u8, argument, "--rsync-arg")) {
            if (request.rsync_arg_count == SyncRequest.max_rsync_args) return .{ .failure = .{ .kind = .too_many_rsync_args } };
            request.rsync_arg_storage[request.rsync_arg_count] = value;
            request.rsync_arg_count += 1;
        } else {
            const field = if (std.mem.eql(u8, argument, "--categories"))
                &request.categories_path
            else if (std.mem.eql(u8, argument, "--schema"))
                &request.schema
            else if (std.mem.eql(u8, argument, "--plus"))
                &request.plus_directory
            else if (std.mem.eql(u8, argument, "--fetch"))
                &request.fetch
            else if (std.mem.eql(u8, argument, "--fetch-validation"))
                &request.fetch_validation
            else if (std.mem.eql(u8, argument, "--rsync"))
                &request.rsync
            else
                &request.validation_directory;
            if (field.* != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            field.* = value;
        }
    }
    request.root = root orelse return .{ .failure = .{ .kind = .missing_path } };
    if (request.fetch) |value| {
        if (fetch.resolve(value) == null) return .{ .failure = .{ .kind = .invalid_fetch_source, .value = value } };
    } else {
        const given: ?[]const u8 = if (request.fetch_validation != null)
            "--fetch-validation"
        else if (request.rsync != null)
            "--rsync"
        else if (request.rsync_arg_count != 0)
            "--rsync-arg"
        else
            null;
        if (given) |name| return .{ .failure = .{ .kind = .fetch_option_requires_fetch, .value = name } };
    }
    if (request.fetch_validation) |value| {
        if (!fetch.isRsyncSource(value)) return .{ .failure = .{ .kind = .invalid_fetch_source, .value = value } };
    }
    if (request.reload_all and flags.compare) return .{ .failure = .{ .kind = .compare_with_reload_all } };
    return .{ .command = .{ .sync = request } };
}

/// `ADDRESS:PORT`, with an IPv6 address in brackets: `127.0.0.1:8080`,
/// `0.0.0.0:80`, `[::1]:8080`. Port 0 asks for any free port.
pub fn parseListenAddress(text: []const u8) ?std.Io.net.IpAddress {
    const colon = std.mem.lastIndexOfScalar(u8, text, ':') orelse return null;
    const port = std.fmt.parseInt(u16, text[colon + 1 ..], 10) catch return null;
    var host = text[0..colon];
    if (host.len >= 2 and host[0] == '[' and host[host.len - 1] == ']') {
        host = host[1 .. host.len - 1];
        return std.Io.net.IpAddress.parseIp6(host, port) catch null;
    }
    return std.Io.net.IpAddress.parseIp4(host, port) catch null;
}

fn parseServe(args: []const []const u8) ParseResult {
    var request: ServeRequest = .{ .address = parseListenAddress(default_serve_address).? };
    var seen: struct { listen: bool = false, jobs: bool = false, max_rows: bool = false } = .{};
    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const argument = args[index];
        const valued = std.mem.eql(u8, argument, "--listen") or std.mem.eql(u8, argument, "--jobs") or
            std.mem.eql(u8, argument, "--schema") or std.mem.eql(u8, argument, "--max-rows") or
            std.mem.eql(u8, argument, "--chem-schema") or std.mem.eql(u8, argument, "--allow-sync") or
            std.mem.eql(u8, argument, "--sync-user") or std.mem.eql(u8, argument, "--picture-cache") or
            std.mem.eql(u8, argument, "--sync-fetch");
        if (!valued) {
            if (std.mem.startsWith(u8, argument, "-")) return .{ .failure = .{ .kind = .unknown_argument, .value = argument } };
            return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
        }
        if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
        index += 1;
        const value = args[index];
        if (std.mem.eql(u8, argument, "--listen")) {
            if (seen.listen) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            seen.listen = true;
            request.address = parseListenAddress(value) orelse
                return .{ .failure = .{ .kind = .invalid_listen_address, .value = value } };
        } else if (std.mem.eql(u8, argument, "--jobs")) {
            if (seen.jobs) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            seen.jobs = true;
            const jobs = std.fmt.parseInt(usize, value, 10) catch return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            if (jobs == 0 or jobs > batch.max_jobs) return .{ .failure = .{ .kind = .invalid_jobs, .value = value } };
            request.jobs = jobs;
        } else if (std.mem.eql(u8, argument, "--max-rows")) {
            if (seen.max_rows) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            seen.max_rows = true;
            const rows = std.fmt.parseInt(u32, value, 10) catch return .{ .failure = .{ .kind = .invalid_max_rows, .value = value } };
            if (rows == 0 or rows > max_serve_rows) return .{ .failure = .{ .kind = .invalid_max_rows, .value = value } };
            request.max_rows = rows;
        } else if (std.mem.eql(u8, argument, "--chem-schema") or std.mem.eql(u8, argument, "--allow-sync") or
            std.mem.eql(u8, argument, "--sync-user") or std.mem.eql(u8, argument, "--picture-cache") or
            std.mem.eql(u8, argument, "--sync-fetch"))
        {
            const field = if (std.mem.eql(u8, argument, "--chem-schema"))
                &request.chem_schema
            else if (std.mem.eql(u8, argument, "--sync-fetch"))
                &request.sync_fetch
            else if (std.mem.eql(u8, argument, "--allow-sync"))
                &request.allow_sync
            else if (std.mem.eql(u8, argument, "--picture-cache"))
                &request.picture_cache
            else
                &request.sync_user;
            if (field.* != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            field.* = value;
        } else {
            if (request.schema != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            request.schema = value;
        }
    }
    if (request.sync_user != null and request.allow_sync == null)
        return .{ .failure = .{ .kind = .sync_user_requires_allow_sync } };
    if (request.sync_fetch) |value| {
        if (request.allow_sync == null) return .{ .failure = .{ .kind = .sync_fetch_requires_allow_sync } };
        if (fetch.resolve(value) == null) return .{ .failure = .{ .kind = .invalid_fetch_source, .value = value } };
    }
    return .{ .command = .{ .serve = request } };
}

fn parseMcp(args: []const []const u8) ParseResult {
    var request: McpRequest = .{};
    var seen: struct { max_rows: bool = false, max_output_bytes: bool = false } = .{};
    var index: usize = 0;
    while (index < args.len) : (index += 1) {
        const argument = args[index];
        const valued = std.mem.eql(u8, argument, "--schema") or std.mem.eql(u8, argument, "--chem-schema") or
            std.mem.eql(u8, argument, "--max-rows") or std.mem.eql(u8, argument, "--max-output-bytes");
        if (!valued) {
            if (std.mem.startsWith(u8, argument, "-")) return .{ .failure = .{ .kind = .unknown_argument, .value = argument } };
            return .{ .failure = .{ .kind = .extra_argument, .value = argument } };
        }
        if (index + 1 == args.len) return .{ .failure = .{ .kind = .missing_option_value, .value = argument } };
        index += 1;
        const value = args[index];
        if (std.mem.eql(u8, argument, "--max-rows")) {
            if (seen.max_rows) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            seen.max_rows = true;
            const rows = std.fmt.parseInt(u32, value, 10) catch return .{ .failure = .{ .kind = .invalid_max_rows, .value = value } };
            if (rows == 0 or rows > max_mcp_rows) return .{ .failure = .{ .kind = .invalid_max_rows, .value = value } };
            request.max_rows = rows;
        } else if (std.mem.eql(u8, argument, "--max-output-bytes")) {
            if (seen.max_output_bytes) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            seen.max_output_bytes = true;
            const bytes = std.fmt.parseInt(usize, value, 10) catch return .{ .failure = .{ .kind = .invalid_max_output_bytes, .value = value } };
            if (bytes < min_mcp_output_bytes or bytes > max_mcp_output_bytes) return .{ .failure = .{ .kind = .invalid_max_output_bytes, .value = value } };
            request.max_output_bytes = bytes;
        } else {
            const field = if (std.mem.eql(u8, argument, "--schema")) &request.schema else &request.chem_schema;
            if (field.* != null) return .{ .failure = .{ .kind = .duplicate_option, .value = argument } };
            field.* = value;
        }
    }
    return .{ .command = .{ .mcp = request } };
}

test "argument parser accepts mcp" {
    const plain = parse(&.{"mcp"}).command.mcp;
    try std.testing.expectEqual(@as(?[]const u8, null), plain.schema);
    try std.testing.expectEqual(@as(u32, 1000), plain.max_rows);
    try std.testing.expectEqual(@as(usize, 100_000), plain.max_output_bytes);
    const full = parse(&.{ "mcp", "--schema", "pdb", "--chem-schema", "chem", "--max-rows", "50", "--max-output-bytes", "20000" }).command.mcp;
    try std.testing.expectEqualStrings("pdb", full.schema.?);
    try std.testing.expectEqualStrings("chem", full.chem_schema.?);
    try std.testing.expectEqual(@as(u32, 50), full.max_rows);
    try std.testing.expectEqual(@as(usize, 20000), full.max_output_bytes);
    try std.testing.expectEqual(.invalid_max_rows, parse(&.{ "mcp", "--max-rows", "100001" }).failure.kind);
    try std.testing.expectEqual(.invalid_max_output_bytes, parse(&.{ "mcp", "--max-output-bytes", "999" }).failure.kind);
    try std.testing.expectEqual(.duplicate_option, parse(&.{ "mcp", "--schema", "a", "--schema", "b" }).failure.kind);
    try std.testing.expectEqual(.unknown_argument, parse(&.{ "mcp", "--listen", "127.0.0.1:1" }).failure.kind);
    try std.testing.expectEqual(.extra_argument, parse(&.{ "mcp", "x" }).failure.kind);
}

test "argument parser accepts serve" {
    const plain = parse(&.{"serve"}).command.serve;
    try std.testing.expectEqual(@as(u16, 8080), plain.address.getPort());
    try std.testing.expectEqual(@as(usize, 4), plain.jobs);
    try std.testing.expectEqual(@as(?[]const u8, null), plain.schema);
    const full = parse(&.{ "serve", "--listen", "[::1]:0", "--jobs", "8", "--schema", "pdb" }).command.serve;
    try std.testing.expectEqual(@as(u16, 0), full.address.getPort());
    try std.testing.expect(full.address == .ip6);
    try std.testing.expectEqual(@as(usize, 8), full.jobs);
    try std.testing.expectEqualStrings("pdb", full.schema.?);
    try std.testing.expectEqual(.invalid_listen_address, parse(&.{ "serve", "--listen", "localhost:80" }).failure.kind);
    try std.testing.expectEqual(.invalid_listen_address, parse(&.{ "serve", "--listen", "1.2.3.4" }).failure.kind);
    try std.testing.expectEqual(.duplicate_option, parse(&.{ "serve", "--schema", "a", "--schema", "b" }).failure.kind);
    try std.testing.expectEqual(.extra_argument, parse(&.{ "serve", "dir" }).failure.kind);
    try std.testing.expectEqual(.invalid_jobs, parse(&.{ "serve", "--jobs", "0" }).failure.kind);
    try std.testing.expectEqual(@as(u32, 10_000), plain.max_rows);
    try std.testing.expectEqual(@as(?[]const u8, null), plain.chem_schema);
    try std.testing.expectEqualStrings("chem", parse(&.{ "serve", "--chem-schema", "chem" }).command.serve.chem_schema.?);
    const syncing = parse(&.{ "serve", "--allow-sync", "/mirror", "--sync-user", "writer" }).command.serve;
    try std.testing.expectEqualStrings("/mirror", syncing.allow_sync.?);
    try std.testing.expectEqualStrings("writer", syncing.sync_user.?);
    try std.testing.expectEqual(.sync_user_requires_allow_sync, parse(&.{ "serve", "--sync-user", "writer" }).failure.kind);
    try std.testing.expectEqualStrings("pdbj", parse(&.{ "serve", "--allow-sync", "/m", "--sync-fetch", "pdbj" }).command.serve.sync_fetch.?);
    try std.testing.expectEqual(.sync_fetch_requires_allow_sync, parse(&.{ "serve", "--sync-fetch", "pdbj" }).failure.kind);
    try std.testing.expectEqual(.invalid_fetch_source, parse(&.{ "serve", "--allow-sync", "/m", "--sync-fetch", "nowhere" }).failure.kind);
    try std.testing.expectEqual(@as(u32, 500), parse(&.{ "serve", "--max-rows", "500" }).command.serve.max_rows);
    try std.testing.expectEqualStrings("/cache", parse(&.{ "serve", "--picture-cache", "/cache" }).command.serve.picture_cache.?);
    try std.testing.expectEqual(.duplicate_option, parse(&.{ "serve", "--picture-cache", "a", "--picture-cache", "b" }).failure.kind);
    try std.testing.expectEqual(.invalid_max_rows, parse(&.{ "serve", "--max-rows", "0" }).failure.kind);
    try std.testing.expectEqual(.invalid_max_rows, parse(&.{ "serve", "--max-rows", "1000001" }).failure.kind);
}

test "sync fetches with rsync and compares as told" {
    const fetching = parse(&.{ "sync", "/m", "--fetch", "pdbj", "--rsync-arg", "--bwlimit=20m", "--rsync-arg", "-z", "--rsync", "/opt/rsync" }).command.sync;
    try std.testing.expectEqualStrings("pdbj", fetching.fetch.?);
    try std.testing.expectEqualStrings("/opt/rsync", fetching.rsync.?);
    try std.testing.expectEqual(2, fetching.rsyncArgs().len);
    try std.testing.expectEqualStrings("-z", fetching.rsyncArgs()[1]);
    const given = parse(&.{ "sync", "/m", "--fetch", "rsync://mirror.example/pdb/", "--fetch-validation", "mirror::v/" }).command.sync;
    try std.testing.expectEqualStrings("mirror::v/", given.fetch_validation.?);
    try std.testing.expectEqual(.invalid_fetch_source, parse(&.{ "sync", "/m", "--fetch", "nowhere" }).failure.kind);
    try std.testing.expectEqual(.invalid_fetch_source, parse(&.{ "sync", "/m", "--fetch", "pdbj", "--fetch-validation", "local" }).failure.kind);
    try std.testing.expectEqual(.fetch_option_requires_fetch, parse(&.{ "sync", "/m", "--rsync-arg", "-z" }).failure.kind);
    try std.testing.expectEqual(.fetch_option_requires_fetch, parse(&.{ "sync", "/m", "--fetch-validation", "h::v" }).failure.kind);
    const compared = parse(&.{ "sync", "/m", "--compare", "size,time" }).command.sync;
    try std.testing.expect(compared.compare.size and compared.compare.time and !compared.compare.path and !compared.compare.merged);
    try std.testing.expect(parse(&.{ "sync", "/m" }).command.sync.compare.merged);
    try std.testing.expectEqual(.invalid_compare, parse(&.{ "sync", "/m", "--compare", "checksum" }).failure.kind);
    try std.testing.expect(parse(&.{ "sync", "/m", "--reload-all" }).command.sync.reload_all);
    try std.testing.expectEqual(.compare_with_reload_all, parse(&.{ "sync", "/m", "--reload-all", "--compare", "size" }).failure.kind);
    var many: [2 + 2 * (SyncRequest.max_rsync_args + 1)][]const u8 = undefined;
    many[0] = "sync";
    many[1] = "/m";
    for (0..SyncRequest.max_rsync_args + 1) |i| {
        many[2 + 2 * i] = "--rsync-arg";
        many[3 + 2 * i] = "-z";
    }
    try std.testing.expectEqual(.too_many_rsync_args, parse(&many).failure.kind);
}

test "argument parser accepts sync" {
    const minimal = [_][]const u8{ "sync", "/mirror" };
    const plain = parse(&minimal).command.sync;
    try std.testing.expectEqualStrings("/mirror", plain.root);
    try std.testing.expectEqual(batch.default_jobs, plain.jobs);
    try std.testing.expect(!plain.dry_run and !plain.json and !plain.keep_removed and !plain.allow_many_removals);

    const full = [_][]const u8{
        "sync",      "--dry-run",       "/mirror",               "--jobs",       "8",       "--json", "--keep-removed",
        "--schema",  "pdb",             "--allow-many-removals", "--categories", "sel.txt", "--plus", "plus",
        "--profile", "core-summary-v6",
    };
    const request = parse(&full).command.sync;
    try std.testing.expectEqual(@as(usize, 8), request.jobs);
    try std.testing.expect(request.dry_run and request.json and request.keep_removed and request.allow_many_removals);
    try std.testing.expectEqualStrings("pdb", request.schema.?);
    try std.testing.expectEqualStrings("sel.txt", request.categories_path.?);
    try std.testing.expectEqualStrings("plus", request.plus_directory.?);

    const none = [_][]const u8{"sync"};
    try std.testing.expectEqual(.missing_path, parse(&none).failure.kind);
    const twice = [_][]const u8{ "sync", "a", "--dry-run", "--dry-run" };
    try std.testing.expectEqual(.duplicate_option, parse(&twice).failure.kind);
    const two_roots = [_][]const u8{ "sync", "a", "b" };
    try std.testing.expectEqual(.extra_argument, parse(&two_roots).failure.kind);
    const unknown = [_][]const u8{ "sync", "a", "--manifest", "m" };
    try std.testing.expectEqual(.unknown_argument, parse(&unknown).failure.kind);
    const zero_jobs = [_][]const u8{ "sync", "a", "--jobs", "0" };
    try std.testing.expectEqual(.invalid_jobs, parse(&zero_jobs).failure.kind);
}

test "argument parser accepts operational commands" {
    const inspect_args = [_][]const u8{ "inspect", "entry.cif.gz" };
    const inspect = parse(&inspect_args);
    try std.testing.expectEqualStrings("entry.cif.gz", inspect.command.inspect.input.path);
    try std.testing.expectEqual(@as(usize, 1), inspect.command.inspect.jobs);
    try std.testing.expectEqualStrings(profile.default_name, inspect.command.inspect.profile_name);

    const load_args = [_][]const u8{ "load", "entry.cif" };
    const load = parse(&load_args);
    try std.testing.expectEqualStrings("entry.cif", load.command.load.input.path);
    try std.testing.expectEqual(.@"error", load.command.load.on_conflict);
}

test "argument parser accepts profile show and explicit profiles" {
    const show_default = [_][]const u8{ "profile", "show" };
    try std.testing.expectEqualStrings(profile.default_name, parse(&show_default).command.profile_show.name);
    const show_named = [_][]const u8{ "profile", "show", "core-summary-v6" };
    try std.testing.expectEqualStrings("core-summary-v6", parse(&show_named).command.profile_show.name);

    const single = [_][]const u8{ "inspect", "--profile", "core-summary-v6", "entry.cif" };
    const single_request = parse(&single).command.inspect;
    try std.testing.expectEqualStrings("entry.cif", single_request.input.path);
    try std.testing.expectEqualStrings("core-summary-v6", single_request.profile_name);

    const manifest = [_][]const u8{
        "load", "--manifest", "entries.txt", "--profile", "core-summary-v6",
    };
    try std.testing.expectEqualStrings("core-summary-v6", parse(&manifest).command.load.profile_name);
}

test "argument parser accepts load conflict policy and rejects it for inspect" {
    const single = [_][]const u8{ "load", "entry.cif", "--on-conflict", "replace" };
    try std.testing.expectEqual(.replace, parse(&single).command.load.on_conflict);

    const manifest = [_][]const u8{
        "load", "--on-conflict", "error", "--manifest", "entries.txt",
    };
    try std.testing.expectEqual(.@"error", parse(&manifest).command.load.on_conflict);

    const inspect = [_][]const u8{ "inspect", "entry.cif", "--on-conflict", "error" };
    try std.testing.expectEqual(.on_conflict_requires_load, parse(&inspect).failure.kind);

    const invalid = [_][]const u8{ "load", "entry.cif", "--on-conflict", "merge" };
    try std.testing.expectEqual(.invalid_conflict_policy, parse(&invalid).failure.kind);
}

test "argument parser accepts manifest and bounded jobs in either order" {
    const args = [_][]const u8{ "inspect", "--progress", "--jobs", "7", "--manifest", "entries.txt" };
    const request = parse(&args).command.inspect;
    try std.testing.expectEqualStrings("entries.txt", request.input.manifest);
    try std.testing.expectEqual(@as(usize, 7), request.jobs);
    try std.testing.expect(request.progress);

    const defaults = [_][]const u8{ "load", "--manifest", "entries.txt" };
    try std.testing.expectEqual(batch.default_jobs, parse(&defaults).command.load.jobs);
}

test "argument parser accepts a category selection file for load and profile show" {
    const load_args = [_][]const u8{ "load", "entry.cif", "--categories", "selection.txt" };
    try std.testing.expectEqualStrings("selection.txt", parse(&load_args).command.load.categories_path.?);
    const batch_args = [_][]const u8{ "load", "--categories", "selection.txt", "--manifest", "entries.txt" };
    try std.testing.expectEqualStrings("selection.txt", parse(&batch_args).command.load.categories_path.?);
    const plain = [_][]const u8{ "load", "entry.cif" };
    try std.testing.expectEqual(null, parse(&plain).command.load.categories_path);

    const inspect_args = [_][]const u8{ "inspect", "entry.cif", "--categories", "selection.txt" };
    try std.testing.expectEqual(.categories_require_load, parse(&inspect_args).failure.kind);
    const twice = [_][]const u8{ "load", "entry.cif", "--categories", "a", "--categories", "b" };
    try std.testing.expectEqual(.duplicate_option, parse(&twice).failure.kind);

    const show_args = [_][]const u8{ "profile", "show", "--categories", "selection.txt", "core-summary-v6" };
    const show = parse(&show_args).command.profile_show;
    try std.testing.expectEqualStrings("core-summary-v6", show.name);
    try std.testing.expectEqualStrings("selection.txt", show.categories_path.?);
    const show_missing = [_][]const u8{ "profile", "show", "--categories" };
    try std.testing.expectEqual(.missing_option_value, parse(&show_missing).failure.kind);
    const show_unknown = [_][]const u8{ "profile", "show", "--jobs", "2" };
    try std.testing.expectEqual(.unknown_argument, parse(&show_unknown).failure.kind);
}

test "argument parser accepts a target schema for load only" {
    const single = [_][]const u8{ "load", "entry.cif", "--schema", "chem" };
    try std.testing.expectEqualStrings("chem", parse(&single).command.load.schema.?);
    const batch_args = [_][]const u8{ "load", "--schema", "pdb", "--manifest", "entries.txt" };
    try std.testing.expectEqualStrings("pdb", parse(&batch_args).command.load.schema.?);
    const plain = [_][]const u8{ "load", "entry.cif" };
    try std.testing.expectEqual(null, parse(&plain).command.load.schema);

    const inspect_args = [_][]const u8{ "inspect", "entry.cif", "--schema", "chem" };
    try std.testing.expectEqual(.schema_requires_load, parse(&inspect_args).failure.kind);

    const plus_args = [_][]const u8{ "load", "--manifest", "entries.txt", "--plus", "mmjson-plus" };
    try std.testing.expectEqualStrings("mmjson-plus", parse(&plus_args).command.load.plus_directory.?);
    const inspect_plus = [_][]const u8{ "inspect", "entry.cif", "--plus", "mmjson-plus" };
    try std.testing.expectEqual(.plus_requires_load, parse(&inspect_plus).failure.kind);
    const twice = [_][]const u8{ "load", "entry.cif", "--schema", "a", "--schema", "b" };
    try std.testing.expectEqual(.duplicate_option, parse(&twice).failure.kind);
    const missing = [_][]const u8{ "load", "entry.cif", "--schema" };
    try std.testing.expectEqual(.missing_option_value, parse(&missing).failure.kind);
}

test "argument parser accepts one SIFTS directory and a target schema" {
    const plain = [_][]const u8{ "import-sifts", "flatfiles/tsv" };
    try std.testing.expectEqual(null, parse(&plain).command.import_sifts.schema);
    const missing = [_][]const u8{"import-sifts"};
    try std.testing.expectEqual(.missing_path, parse(&missing).failure.kind);
    const extra = [_][]const u8{ "import-sifts", "a", "b" };
    try std.testing.expectEqual(.extra_argument, parse(&extra).failure.kind);
    const unknown = [_][]const u8{ "import-sifts", "a", "--jobs", "2" };
    try std.testing.expectEqual(.unknown_argument, parse(&unknown).failure.kind);

    const sifts_args = [_][]const u8{ "import-sifts", "flatfiles/tsv", "--schema", "sifts" };
    const sifts_request = parse(&sifts_args).command.import_sifts;
    try std.testing.expectEqualStrings("flatfiles/tsv", sifts_request.path);
    try std.testing.expectEqualStrings("sifts", sifts_request.schema.?);
    const sifts_missing = [_][]const u8{"import-sifts"};
    try std.testing.expectEqual(.missing_path, parse(&sifts_missing).failure.kind);
}

test "argument parser accepts a survey of a manifest only" {
    const args = [_][]const u8{ "survey", "--jobs", "8", "--manifest", "entries.txt" };
    const request = parse(&args).command.survey;
    try std.testing.expectEqualStrings("entries.txt", request.manifest);
    try std.testing.expectEqual(@as(usize, 8), request.jobs);

    const defaults = [_][]const u8{ "survey", "--manifest", "entries.txt" };
    try std.testing.expectEqual(batch.default_jobs, parse(&defaults).command.survey.jobs);

    for ([_][]const []const u8{
        &.{"survey"},
        &.{ "survey", "entry.cif" },
        &.{ "survey", "--jobs", "2" },
        &.{ "survey", "entry.cif", "--manifest", "entries.txt" },
    }) |rejected| {
        try std.testing.expectEqual(.survey_requires_manifest, parse(rejected).failure.kind);
    }
    for ([_][]const u8{ "--profile", "--progress", "--on-conflict" }) |option| {
        const rejected = [_][]const u8{ "survey", "--manifest", "entries.txt", option, "x" };
        const failure = parse(&rejected).failure;
        try std.testing.expectEqual(.unknown_argument, failure.kind);
        try std.testing.expectEqualStrings(option, failure.value.?);
    }
}

test "argument parser reports missing and extra paths" {
    const missing_args = [_][]const u8{"inspect"};
    try std.testing.expectEqual(.missing_path, parse(&missing_args).failure.kind);

    const extra_args = [_][]const u8{ "load", "one.cif", "two.cif" };
    const extra = parse(&extra_args).failure;
    try std.testing.expectEqual(.extra_argument, extra.kind);
    try std.testing.expectEqualStrings("two.cif", extra.value.?);

    const zero_jobs = [_][]const u8{ "inspect", "--manifest", "entries.txt", "--jobs", "0" };
    try std.testing.expectEqual(.invalid_jobs, parse(&zero_jobs).failure.kind);

    const jobs_only = [_][]const u8{ "inspect", "--jobs", "2" };
    try std.testing.expectEqual(.jobs_require_manifest, parse(&jobs_only).failure.kind);

    const progress_only = [_][]const u8{ "inspect", "entry.cif", "--progress" };
    try std.testing.expectEqual(.progress_requires_manifest, parse(&progress_only).failure.kind);

    const duplicate_progress = [_][]const u8{
        "inspect", "--manifest", "entries.txt", "--progress", "--progress",
    };
    try std.testing.expectEqual(.duplicate_option, parse(&duplicate_progress).failure.kind);

    const conflict = [_][]const u8{ "inspect", "one.cif", "--manifest", "entries.txt" };
    try std.testing.expectEqual(.conflicting_input, parse(&conflict).failure.kind);

    const bad_profile_command = [_][]const u8{ "profile", "list" };
    try std.testing.expectEqual(.invalid_profile_command, parse(&bad_profile_command).failure.kind);
}

test "inspect JSON is compact and deterministic" {
    var reader = std.Io.Reader.fixed(
        "data_demo\n_entry.id DEMO\nloop_\n" ++
            "_atom_site.id\n_atom_site.pdbx_PDB_model_num\n" ++
            "_atom_site.label_alt_id\n1 1 .\n2 2 A\n",
    );
    const outcome = try zmine.ingest.ingestReader(std.testing.allocator, &reader, "demo.cif");
    var results = switch (outcome) {
        .results => |value| value,
        else => return error.UnexpectedDiagnostic,
    };
    defer results.deinit();

    const json = try inspectJson(std.testing.allocator, "demo.cif", &results);
    defer std.testing.allocator.free(json);
    const repeated = try inspectJson(std.testing.allocator, "demo.cif", &results);
    defer std.testing.allocator.free(repeated);
    try std.testing.expectEqualStrings(json, repeated);
    try std.testing.expectEqualStrings(
        "{\"schema_version\":8,\"source\":\"demo.cif\"," ++
            "\"blocks\":[{\"name\":\"demo\",\"key\":\"demo\",\"extended_pdbid\":null,\"atom_site_summary\":{\"row_count\":2,\"model_count\":2," ++
            "\"altloc_id_count\":1,\"altloc_row_count\":1,\"anisotrop_row_count\":null}," ++
            "\"chains\":[],\"entities\":[],\"assemblies\":[],\"elements\":[]}]}",
        json,
    );
    try std.testing.expect(std.mem.indexOfScalar(u8, json, '\n') == null);
}

test "relocate takes two absolute folders" {
    const ok = parse(&.{ "relocate", "--from", "/a/pdb/", "--to", "/data/pdb", "--schema", "pdb", "--dry-run" }).command.relocate;
    try std.testing.expectEqualStrings("/a/pdb", ok.from);
    try std.testing.expectEqualStrings("/data/pdb", ok.to);
    try std.testing.expectEqualStrings("pdb", ok.schema.?);
    try std.testing.expect(ok.dry_run);
    try std.testing.expect(!parse(&.{ "relocate", "--from", "/a", "--to", "/b" }).command.relocate.dry_run);
    try std.testing.expectEqual(.relocate_requires_folders, parse(&.{ "relocate", "--from", "/a" }).failure.kind);
    try std.testing.expectEqual(.invalid_relocate_folder, parse(&.{ "relocate", "--from", "a", "--to", "/b" }).failure.kind);
    try std.testing.expectEqual(.invalid_relocate_folder, parse(&.{ "relocate", "--from", "/a", "--to", "//" }).failure.kind);
    try std.testing.expectEqual(.duplicate_option, parse(&.{ "relocate", "--from", "/a", "--from", "/b" }).failure.kind);
    try std.testing.expectEqual(.extra_argument, parse(&.{ "relocate", "/a" }).failure.kind);
    try std.testing.expectEqual(.missing_option_value, parse(&.{ "relocate", "--from" }).failure.kind);
}
