//! Provisional command-line parsing and machine-readable inspect output.
//!
//! This surface is deliberately kept internal while the ingestion and schema
//! contracts are still evolving.

const std = @import("std");
const zmine = @import("zmine");
const batch = @import("batch.zig");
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
};

pub const ProfileShow = struct {
    name: []const u8 = profile.default_name,
    categories_path: ?[]const u8 = null,
};

/// `import-smiles FILE` and `import-sifts DIR`.
pub const ImportRequest = struct {
    path: []const u8,
    /// As `Request.schema`.
    schema: ?[]const u8 = null,
};

pub const SurveyRequest = struct {
    manifest: []const u8,
    jobs: usize = batch.default_jobs,
};

pub const Command = union(enum) {
    help,
    version,
    profile_show: ProfileShow,
    inspect: Request,
    load: Request,
    import_smiles: ImportRequest,
    import_sifts: ImportRequest,
    survey: SurveyRequest,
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
        survey_requires_manifest,
    },
    value: ?[]const u8 = null,
};

pub const ParseResult = union(enum) {
    command: Command,
    failure: ArgumentFailure,
};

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
    const import_command: ?enum { smiles, sifts } = if (std.mem.eql(u8, first, "import-smiles"))
        .smiles
    else if (std.mem.eql(u8, first, "import-sifts"))
        .sifts
    else
        null;
    if (import_command) |kind| {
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
        return .{ .command = switch (kind) {
            .smiles => .{ .import_smiles = request },
            .sifts => .{ .import_sifts = request },
        } };
    }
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
    };
    return .{ .command = switch (command) {
        .inspect => .{ .inspect = request },
        .load => .{ .load = request },
        .survey => unreachable,
    } };
}

const ModelCount = struct {
    state: []const u8,
    value: ?usize,
};

const AtomSummary = struct {
    row_count: u64,
    model_count: ModelCount,
    has_altloc: bool,
    altloc_id_count: usize,
    altloc_row_count: u64,
    occupancy: OccupancyEnvelope,
    b_iso_or_equiv: BFactorEnvelope,
    cartn_bounds: CoordinateBounds,
    pdb_ins_code_state: []const u8,
    has_pdb_ins_code: bool,
    pdb_ins_code_row_count: u64,
    pdb_ins_code_unreported_row_count: u64,
    group_pdb: GroupPdbSummary,
    element: ElementSummary,
    label_asym_id_count: ModelCount,
    auth_asym_id_count: ModelCount,
};

const OccupancyEnvelope = struct {
    state: []const u8,
    value_count: u64,
    minimum: ?f64,
    maximum: ?f64,
    out_of_range_row_count: u64,
};

const BFactorEnvelope = struct {
    state: []const u8,
    value_count: u64,
    minimum: ?f64,
    maximum: ?f64,
    mean: ?f64,
    negative_row_count: u64,
};

const Point = struct { x: f64, y: f64, z: f64 };

const CoordinateBounds = struct {
    state: []const u8,
    point_count: u64,
    missing_row_count: u64,
    minimum: ?Point,
    maximum: ?Point,
};

const GroupPdbSummary = struct {
    atom_row_count: u64,
    hetatm_row_count: u64,
    unknown_row_count: u64,
};

const ElementSummary = struct {
    hydrogen_row_count: u64,
    deuterium_row_count: u64,
    heavy_atom_row_count: u64,
    unknown_type_symbol_row_count: u64,
};

const MetadataSummary = struct {
    struct_conn: zmine.summary.metadata.StructConnSummary,
    unobserved_residues: zmine.summary.metadata.UnobservedSummary,
    unobserved_atoms: zmine.summary.metadata.UnobservedSummary,
    entity: zmine.summary.metadata.EntityTypeSummary,
    struct_asym: zmine.summary.metadata.StructAsymTypeSummary,
    entity_poly: zmine.summary.metadata.EntityPolySummary,
    entity_poly_seq: zmine.summary.metadata.CategoryCount,
    assembly: zmine.summary.metadata.AssemblySummary,
    secondary_structure: zmine.summary.metadata.SecondaryStructureSummary,
    nonpoly: zmine.summary.metadata.NonpolySummary,
};

const InspectBlock = struct {
    name: []const u8,
    atom_site_summary: ?AtomSummary,
    metadata_summary: MetadataSummary,
};

const InspectDocument = struct {
    schema_version: u8 = 6,
    source: []const u8,
    blocks: []const InspectBlock,
};

const BatchInspectDocument = struct {
    schema_version: u8 = 6,
    type: []const u8 = "inspect_result",
    ordinal: usize,
    source: []const u8,
    blocks: []const InspectBlock,
};

/// Serialize the current selected-record counts and atom summaries as one
/// compact JSON document. The returned bytes do not include a trailing newline.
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
        const summary: ?AtomSummary = if (result.atom_summary) |atom| .{
            .row_count = atom.row_count,
            .model_count = switch (atom.model_count) {
                .present => |count| .{ .state = "present", .value = count },
                .unknown => .{ .state = "unknown", .value = null },
            },
            .has_altloc = atom.has_altloc,
            .altloc_id_count = atom.altloc_id_count,
            .altloc_row_count = atom.altloc_row_count,
            .occupancy = .{
                .state = numericStateName(atom.occupancy.state),
                .value_count = atom.occupancy.value_count,
                .minimum = atom.occupancy.minimum,
                .maximum = atom.occupancy.maximum,
                .out_of_range_row_count = atom.occupancy.out_of_range_row_count,
            },
            .b_iso_or_equiv = .{
                .state = numericStateName(atom.b_iso_or_equiv.state),
                .value_count = atom.b_iso_or_equiv.value_count,
                .minimum = atom.b_iso_or_equiv.minimum,
                .maximum = atom.b_iso_or_equiv.maximum,
                .mean = atom.b_iso_or_equiv.mean,
                .negative_row_count = atom.b_iso_or_equiv.negative_row_count,
            },
            .cartn_bounds = .{
                .state = numericStateName(atom.cartn_bounds.state),
                .point_count = atom.cartn_bounds.point_count,
                .missing_row_count = atom.cartn_bounds.missing_row_count,
                .minimum = if (atom.cartn_bounds.minimum) |point| .{
                    .x = point.x,
                    .y = point.y,
                    .z = point.z,
                } else null,
                .maximum = if (atom.cartn_bounds.maximum) |point| .{
                    .x = point.x,
                    .y = point.y,
                    .z = point.z,
                } else null,
            },
            .pdb_ins_code_state = insertionCodeStateName(atom.insertion_code.state),
            .has_pdb_ins_code = atom.insertion_code.has_pdb_ins_code,
            .pdb_ins_code_row_count = atom.insertion_code.pdb_ins_code_row_count,
            .pdb_ins_code_unreported_row_count = atom.insertion_code.unreported_row_count,
            .group_pdb = .{
                .atom_row_count = atom.group_pdb.atom_row_count,
                .hetatm_row_count = atom.group_pdb.hetatm_row_count,
                .unknown_row_count = atom.group_pdb.unknown_row_count,
            },
            .element = .{
                .hydrogen_row_count = atom.element.hydrogen_row_count,
                .deuterium_row_count = atom.element.deuterium_row_count,
                .heavy_atom_row_count = atom.element.heavy_atom_row_count,
                .unknown_type_symbol_row_count = atom.element.unknown_type_symbol_row_count,
            },
            .label_asym_id_count = modelCount(atom.label_asym_id_count),
            .auth_asym_id_count = modelCount(atom.auth_asym_id_count),
        } else null;
        output.* = .{
            .name = result.name,
            .atom_site_summary = summary,
            .metadata_summary = .{
                .struct_conn = result.metadata_summary.struct_conn,
                .unobserved_residues = result.metadata_summary.unobserved_residues,
                .unobserved_atoms = result.metadata_summary.unobserved_atoms,
                .entity = result.metadata_summary.entity,
                .struct_asym = result.metadata_summary.struct_asym,
                .entity_poly = result.metadata_summary.entity_poly,
                .entity_poly_seq = result.metadata_summary.entity_poly_seq,
                .assembly = result.metadata_summary.assembly,
                .secondary_structure = result.metadata_summary.secondary_structure,
                .nonpoly = result.metadata_summary.nonpoly,
            },
        };
    }
    return blocks;
}

fn numericStateName(state: zmine.summary.atom_site.NumericState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .present => "present",
    };
}

fn modelCount(count: zmine.summary.atom_site.ModelCount) ModelCount {
    return switch (count) {
        .present => |value| .{ .state = "present", .value = value },
        .unknown => .{ .state = "unknown", .value = null },
    };
}

fn insertionCodeStateName(state: zmine.summary.atom_site.InsertionCodeState) []const u8 {
    return switch (state) {
        .unknown => "unknown",
        .none => "none",
        .present => "present",
    };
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
    const show_named = [_][]const u8{ "profile", "show", "core-summary-v5" };
    try std.testing.expectEqualStrings("core-summary-v5", parse(&show_named).command.profile_show.name);

    const single = [_][]const u8{ "inspect", "--profile", "core-summary-v5", "entry.cif" };
    const single_request = parse(&single).command.inspect;
    try std.testing.expectEqualStrings("entry.cif", single_request.input.path);
    try std.testing.expectEqualStrings("core-summary-v5", single_request.profile_name);

    const manifest = [_][]const u8{
        "load", "--manifest", "entries.txt", "--profile", "core-summary-v5",
    };
    try std.testing.expectEqualStrings("core-summary-v5", parse(&manifest).command.load.profile_name);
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

    const show_args = [_][]const u8{ "profile", "show", "--categories", "selection.txt", "core-summary-v5" };
    const show = parse(&show_args).command.profile_show;
    try std.testing.expectEqualStrings("core-summary-v5", show.name);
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

test "argument parser accepts one SMILES file or SIFTS directory and a target schema" {
    const args = [_][]const u8{ "import-smiles", "smiles.jsonl", "--schema", "chem" };
    const request = parse(&args).command.import_smiles;
    try std.testing.expectEqualStrings("smiles.jsonl", request.path);
    try std.testing.expectEqualStrings("chem", request.schema.?);
    const plain = [_][]const u8{ "import-smiles", "smiles.jsonl" };
    try std.testing.expectEqual(null, parse(&plain).command.import_smiles.schema);
    const missing = [_][]const u8{"import-smiles"};
    try std.testing.expectEqual(.missing_path, parse(&missing).failure.kind);
    const extra = [_][]const u8{ "import-smiles", "a", "b" };
    try std.testing.expectEqual(.extra_argument, parse(&extra).failure.kind);
    const unknown = [_][]const u8{ "import-smiles", "a", "--jobs", "2" };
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
    try std.testing.expect(std.mem.startsWith(
        u8,
        json,
        "{\"schema_version\":6,\"source\":\"demo.cif\"," ++
            "\"blocks\":[{\"name\":\"demo\",\"atom_site_summary\":{",
    ));
    try std.testing.expect(std.mem.indexOf(u8, json, "\"metadata_summary\":{") != null);
    try std.testing.expect(std.mem.indexOf(
        u8,
        json,
        "\"struct_conn\":{\"state\":\"not_reported\"",
    ) != null);
    try std.testing.expect(std.mem.indexOfScalar(u8, json, '\n') == null);
}
