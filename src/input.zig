//! Plain/gzip file adapter shared by the provisional CLI commands.

const std = @import("std");
const zmine = @import("zmine");

pub const Failure = struct {
    /// `plus` is any failure of the entry's plus file: reading it, a
    /// malformed document, or a category the entry already has.
    /// `validation` is the same for its validation report.
    stage: enum { open, read, decompress, memory, plus, validation },
    reason: anyerror,
};

pub const Options = struct {
    ingest: zmine.ingest.Options = .{},
    /// Directory of mmJSON plus files, `KEY-plus.json.gz`, whose selected
    /// categories are added to the block of the same key. A block without
    /// such a file is left as it is.
    plus_directory: ?[]const u8 = null,
    /// Directory of validation reports in the archive's layout, searched as
    /// `validationPathAlloc` describes. A report next to a beta-archive
    /// entry file is found without it.
    validation_directory: ?[]const u8 = null,
};

/// Largest plus file read, decompressed.
const max_plus_bytes = 256 * 1024 * 1024;

pub const Result = union(enum) {
    outcome: zmine.ingest.Outcome,
    failure: Failure,
};

/// Gzip is selected when the path ends in `.gz` (case-insensitive) or the
/// stream begins with the gzip magic bytes. A successful gzip parse consumes
/// the logical end of stream so framing/truncation failures are not ignored.
pub fn ingestPath(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    options: Options,
) Result {
    var result = ingestEntry(allocator, io, path, options.ingest);
    const selection = options.ingest.categories orelse return result;
    const wants_validation = selection.hasValidation();
    if (options.plus_directory == null and !wants_validation) return result;
    switch (result) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| {
                var extras: std.ArrayListUnmanaged(zmine.ingest.ExtraFile) = .empty;
                for (results.blocks) |*block| {
                    var stage: @FieldType(Failure, "stage") = .plus;
                    addSupplements(allocator, io, path, options, selection, wants_validation, block, &extras, &stage) catch |err| {
                        for (extras.items) |extra| allocator.free(extra.path);
                        extras.deinit(allocator);
                        results.deinit();
                        return .{ .failure = .{
                            .stage = if (err == error.OutOfMemory) .memory else stage,
                            .reason = err,
                        } };
                    };
                }
                results.extra_files = extras.toOwnedSlice(allocator) catch |err| {
                    for (extras.items) |extra| allocator.free(extra.path);
                    extras.deinit(allocator);
                    results.deinit();
                    return .{ .failure = .{ .stage = .memory, .reason = err } };
                };
            },
            else => {},
        },
        .failure => {},
    }
    return result;
}

fn addSupplements(
    allocator: std.mem.Allocator,
    io: std.Io,
    entry_path: []const u8,
    options: Options,
    selection: *const zmine.category.Selection,
    wants_validation: bool,
    block: *zmine.ingest.BlockResult,
    extras: *std.ArrayListUnmanaged(zmine.ingest.ExtraFile),
    stage: *@FieldType(Failure, "stage"),
) !void {
    if (options.plus_directory) |directory| {
        stage.* = .plus;
        try addPlus(allocator, io, directory, selection, block, extras);
    }
    if (wants_validation) {
        stage.* = .validation;
        try addValidation(allocator, io, entry_path, options.validation_directory, selection, block, extras);
    }
}

/// Stat an opened supplementary file and record it.
fn recordExtra(
    allocator: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    path: []const u8,
    role: zmine.ingest.ExtraFile.Role,
    extras: *std.ArrayListUnmanaged(zmine.ingest.ExtraFile),
) !void {
    const stat = try file.stat(io);
    const absolute = try absolutePath(allocator, io, path);
    errdefer allocator.free(absolute);
    try extras.append(allocator, .{ .role = role, .path = absolute, .size = stat.size, .modified_ns = stat.mtime.nanoseconds });
}

/// The two characters of a PDB ID before its last one, which name the
/// archive's subdirectory of the entry (`cr` for `1crn` and `pdb_00001crn`).
pub fn hashOf(id: []const u8) ?[]const u8 {
    if (id.len < 4) return null;
    return id[id.len - 3 .. id.len - 1];
}

/// The validation report of an entry, if one exists where the archives put
/// it, else null. Looked for, in this order:
///
/// 1. next to a beta-archive entry file, which is in a `structures`
///    directory: `../validation_reports/EXT_validation.cif.gz`;
/// 2. in `directory`, laid out as the current archive's validation reports,
///    `HASH/KEY/KEY_validation.cif.gz`;
/// 3. in `directory`, laid out as the beta archive's entries,
///    `HASH/EXT/validation_reports/EXT_validation.cif.gz`.
///
/// KEY is the entry key and EXT the extended PDB ID.
pub fn validationPathAlloc(
    allocator: std.mem.Allocator,
    io: std.Io,
    entry_path: []const u8,
    key: []const u8,
    extended: ?[]const u8,
    directory: ?[]const u8,
) !?[]u8 {
    var candidates: [3]?[]u8 = .{ null, null, null };
    defer for (candidates) |candidate| if (candidate) |path| allocator.free(path);
    if (extended) |ext| {
        if (std.fs.path.dirname(entry_path)) |parent| {
            if (std.mem.eql(u8, std.fs.path.basename(parent), "structures")) {
                const entry_dir = std.fs.path.dirname(parent) orelse ".";
                candidates[0] = try allocator.print("{s}/validation_reports/{s}_validation.cif.gz", .{ entry_dir, ext });
            }
        }
    }
    if (directory) |dir| {
        if (hashOf(key)) |hash| {
            candidates[1] = try allocator.print("{s}/{s}/{s}/{s}_validation.cif.gz", .{ dir, hash, key, key });
        }
        if (extended) |ext| {
            if (hashOf(ext)) |hash| {
                candidates[2] = try allocator.print("{s}/{s}/{s}/validation_reports/{s}_validation.cif.gz", .{ dir, hash, ext, ext });
            }
        }
    }
    for (&candidates) |*candidate| {
        const path = candidate.* orelse continue;
        const stat = std.Io.Dir.cwd().statFile(io, path, .{}) catch |err| switch (err) {
            error.FileNotFound, error.NotDir => continue,
            else => return err,
        };
        if (stat.kind != .file) continue;
        candidate.* = null;
        return path;
    }
    return null;
}

/// Merge the validation-report categories of one block's report, if it has
/// one. Only the selected `pdbx_vrpt_*` categories are taken; the report's
/// copies of `entry`, `entity`, and `struct_asym` are not.
fn addValidation(
    allocator: std.mem.Allocator,
    io: std.Io,
    entry_path: []const u8,
    directory: ?[]const u8,
    selection: *const zmine.category.Selection,
    block: *zmine.ingest.BlockResult,
    extras: *std.ArrayListUnmanaged(zmine.ingest.ExtraFile),
) !void {
    const path = (try validationPathAlloc(allocator, io, entry_path, block.key, block.extended_pdbid, directory)) orelse return;
    defer allocator.free(path);
    const only = selection.validationOnly();
    const file = try std.Io.Dir.cwd().openFile(io, path, .{});
    defer file.close(io);
    try recordExtra(allocator, io, file, path, .validation, extras);
    var report = switch (ingestOpened(allocator, io, file, path, .{ .categories = &only, .layout = .entry })) {
        .failure => |failure| return failure.reason,
        .outcome => |outcome| switch (outcome) {
            .results => |results| results,
            .parser_diagnostic => return error.ValidationInvalidCif,
            .summary_diagnostic => |diagnostic| {
                // The report has no `atom_site`; a summary diagnostic can only
                // come from the categories it shares with the entry.
                _ = diagnostic;
                return error.ValidationInvalidCif;
            },
        },
    };
    defer report.deinit();
    if (report.blocks.len != 1) return error.ValidationNotOneBlock;
    const report_block = &report.blocks[0];
    if (!reportBlockMatches(report_block.key, block.key)) return error.ValidationBlockMismatch;
    block.categories.merge(&report_block.categories) catch |err| return switch (err) {
        error.CategoryOverlap => error.ValidationCategoryOverlap,
        else => err,
    };
    report_block.categories = zmine.category.rows.BlockRows.empty(allocator);
}

/// Whether a validation report's block may be merged into the entry block
/// KEY. The report was found by KEY, so its own block name only confirms it.
/// Some reports the wwPDB published in 2026 name their block with the
/// template placeholder `data_BlockName` and carry no other ID; those are
/// taken as the entry's. Any other name must be the entry's key.
fn reportBlockMatches(report_key: []const u8, key: []const u8) bool {
    return std.mem.eql(u8, report_key, key) or std.ascii.eqlIgnoreCase(report_key, "BlockName");
}

/// Merge the plus file of one block, if it has one.
fn addPlus(
    allocator: std.mem.Allocator,
    io: std.Io,
    directory: []const u8,
    selection: *const zmine.category.Selection,
    block: *zmine.ingest.BlockResult,
    extras: *std.ArrayListUnmanaged(zmine.ingest.ExtraFile),
) !void {
    const path = try allocator.print("{s}/{s}-plus.json.gz", .{ directory, block.key });
    defer allocator.free(path);
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer file.close(io);
    try recordExtra(allocator, io, file, path, .plus, extras);
    var buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    var gzip: zmine.compression.GzipReader = undefined;
    gzip.init(&file_reader.interface);
    const text = gzip.reader().allocRemaining(allocator, .limited(max_plus_bytes)) catch |err| switch (err) {
        error.ReadFailed => return gzip.failure() orelse err,
        else => return err,
    };
    defer allocator.free(text);
    gzip.finish() catch |err| return gzip.failure() orelse err;

    var rows = switch (try zmine.mmjson.collect(allocator, text, block.key, selection)) {
        .rows => |rows| rows,
        .failure => |failure| return switch (failure) {
            .invalid_json => error.PlusInvalidJson,
            .not_one_block => error.PlusNotOneBlock,
            .block_mismatch => error.PlusBlockMismatch,
            .invalid_category => error.PlusInvalidCategory,
            .invalid_value => error.PlusInvalidValue,
        },
    };
    errdefer rows.deinit();
    block.categories.merge(&rows) catch |err| return switch (err) {
        error.CategoryOverlap => error.PlusCategoryOverlap,
        else => err,
    };
}

fn ingestEntry(
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    options: zmine.ingest.Options,
) Result {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch |err| {
        return .{ .failure = .{ .stage = .open, .reason = err } };
    };
    defer file.close(io);
    const stat = file.stat(io) catch |err| {
        return .{ .failure = .{ .stage = .open, .reason = err } };
    };
    const absolute = absolutePath(allocator, io, path) catch |err| {
        return .{ .failure = .{ .stage = if (err == error.OutOfMemory) .memory else .open, .reason = err } };
    };
    var result = ingestOpened(allocator, io, file, path, options);
    switch (result) {
        .outcome => |*outcome| switch (outcome.*) {
            .results => |*results| {
                results.file = .{ .path = absolute, .size = stat.size, .modified_ns = stat.mtime.nanoseconds };
                return result;
            },
            else => {},
        },
        .failure => {},
    }
    allocator.free(absolute);
    return result;
}

/// `path` made absolute against the working directory and lexically
/// normalized, without resolving symbolic links, so that a path found by
/// walking a directory tree and the same path given on the command line
/// agree.
pub fn absolutePath(allocator: std.mem.Allocator, io: std.Io, path: []const u8) ![]u8 {
    if (std.fs.path.isAbsolute(path)) return std.fs.path.resolve(allocator, &.{path});
    const cwd = try std.Io.Dir.cwd().realPathFileAlloc(io, ".", allocator);
    defer allocator.free(cwd);
    return std.fs.path.resolve(allocator, &.{ cwd, path });
}

fn ingestOpened(
    allocator: std.mem.Allocator,
    io: std.Io,
    file: std.Io.File,
    path: []const u8,
    options: zmine.ingest.Options,
) Result {
    var buffer: [64 * 1024]u8 = undefined;
    var file_reader = file.reader(io, &buffer);
    const suffix_gzip = std.ascii.endsWithIgnoreCase(path, ".gz");
    const magic_gzip = if (suffix_gzip) false else detectGzipMagic(&file_reader.interface) catch |err| {
        return .{ .failure = .{ .stage = .read, .reason = err } };
    };

    if (suffix_gzip or magic_gzip) {
        var gzip: zmine.compression.GzipReader = undefined;
        gzip.init(&file_reader.interface);
        const outcome = zmine.ingest.ingestReaderWithOptions(allocator, gzip.reader(), path, options) catch |err| {
            return ingestError(err, gzip.failure());
        };
        switch (outcome) {
            .results => |results_value| {
                var results = results_value;
                gzip.finish() catch |err| {
                    results.deinit();
                    return .{ .failure = .{
                        .stage = .decompress,
                        .reason = gzip.failure() orelse err,
                    } };
                };
                return .{ .outcome = .{ .results = results } };
            },
            else => return .{ .outcome = outcome },
        }
    }

    const outcome = zmine.ingest.ingestReaderWithOptions(allocator, &file_reader.interface, path, options) catch |err| {
        return ingestError(err, null);
    };
    return .{ .outcome = outcome };
}

fn detectGzipMagic(reader: *std.Io.Reader) !bool {
    const bytes = reader.peek(2) catch |err| switch (err) {
        error.EndOfStream => return false,
        error.ReadFailed => return error.ReadFailed,
    };
    return bytes[0] == 0x1f and bytes[1] == 0x8b;
}

fn ingestError(err: zmine.ingest.Error, gzip_reason: ?anyerror) Result {
    return switch (err) {
        error.OutOfMemory => .{ .failure = .{ .stage = .memory, .reason = err } },
        error.ReadFailed => if (gzip_reason) |reason|
            .{ .failure = .{ .stage = .decompress, .reason = reason } }
        else
            .{ .failure = .{ .stage = .read, .reason = err } },
    };
}

test "the archive hash of both ID forms" {
    try std.testing.expectEqualStrings("cr", hashOf("1crn").?);
    try std.testing.expectEqualStrings("cr", hashOf("pdb_00001crn").?);
    try std.testing.expect(hashOf("abc") == null);
}

test "a validation report is found next to a beta entry or in a report tree" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = std.testing.io;
    try tmp.dir.createDirPath(io, "entries/cr/pdb_00001crn/structures");
    try tmp.dir.createDirPath(io, "entries/cr/pdb_00001crn/validation_reports");
    try tmp.dir.createDirPath(io, "reports/ub/1ubq");
    try tmp.dir.writeFile(io, .{ .sub_path = "entries/cr/pdb_00001crn/validation_reports/pdb_00001crn_validation.cif.gz", .data = "" });
    try tmp.dir.writeFile(io, .{ .sub_path = "reports/ub/1ubq/1ubq_validation.cif.gz", .data = "" });
    const base = try std.testing.allocator.print(".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer std.testing.allocator.free(base);
    const allocator = std.testing.allocator;

    const entry = try allocator.print("{s}/entries/cr/pdb_00001crn/structures/pdb_00001crn.cif.gz", .{base});
    defer allocator.free(entry);
    const beta = (try validationPathAlloc(allocator, io, entry, "1crn", "pdb_00001crn", null)).?;
    defer allocator.free(beta);
    try std.testing.expect(std.mem.endsWith(u8, beta, "/entries/cr/pdb_00001crn/validation_reports/pdb_00001crn_validation.cif.gz"));

    const reports = try allocator.print("{s}/reports", .{base});
    defer allocator.free(reports);
    const tree = (try validationPathAlloc(allocator, io, "elsewhere/1ubq.cif.gz", "1ubq", "pdb_00001ubq", reports)).?;
    defer allocator.free(tree);
    try std.testing.expect(std.mem.endsWith(u8, tree, "/reports/ub/1ubq/1ubq_validation.cif.gz"));

    // The beta-archive tree given as the directory.
    const entries = try allocator.print("{s}/entries", .{base});
    defer allocator.free(entries);
    const as_tree = (try validationPathAlloc(allocator, io, "elsewhere/1crn.cif.gz", "1crn", "pdb_00001crn", entries)).?;
    defer allocator.free(as_tree);
    try std.testing.expectEqualStrings(beta, as_tree);

    try std.testing.expect((try validationPathAlloc(allocator, io, "elsewhere/4hhb.cif.gz", "4hhb", "pdb_00004hhb", reports)) == null);
    try std.testing.expect((try validationPathAlloc(allocator, io, "x/y.cif", "notanid", null, null)) == null);
}

test "a report block must be the entry's or the placeholder" {
    try std.testing.expect(reportBlockMatches("1abc", "1abc"));
    try std.testing.expect(reportBlockMatches("blockname", "1abc"));
    try std.testing.expect(reportBlockMatches("BlockName", "1abc"));
    try std.testing.expect(!reportBlockMatches("2abc", "1abc"));
    try std.testing.expect(!reportBlockMatches("block", "1abc"));
}

test "gzip detection preserves bytes" {
    var reader = std.Io.Reader.fixed(&.{ 0x1f, 0x8b, 0x08 });
    try std.testing.expect(try detectGzipMagic(&reader));
    try std.testing.expectEqual(@as(u8, 0x1f), try reader.takeByte());
}

test "short input is not gzip" {
    var reader = std.Io.Reader.fixed("x");
    try std.testing.expect(!try detectGzipMagic(&reader));
    try std.testing.expectEqual(@as(u8, 'x'), try reader.takeByte());
}
