//! The chain-level flat files of PDBe's SIFTS distribution.
//!
//! `sifts/flatfiles/tsv` on `ftp.ebi.ac.uk/pub/databases/msd/` holds one
//! gzip-compressed TSV file per mapping. Each file starts with a comment line
//! that dates the release, then a header line, then one row per line. Every
//! file becomes one table named after the file, as in PDBj's Mine `sifts`
//! schema; see `docs/SIFTS.md`.
//!
//! Rows are encoded in PostgreSQL's binary COPY tuple layout (see
//! `category/value.zig`) as they are read, so a file is never held in memory.

const std = @import("std");
const catalog = @import("catalog.zig");
const value = @import("category/value.zig");

pub const ColumnType = catalog.ColumnType;

pub const Column = struct {
    /// Column name of the file's header line.
    header: []const u8,
    /// Column name of the table.
    name: []const u8,
    column_type: ColumnType,
};

pub const Table = struct {
    /// Table name, and the file name without `.tsv.gz` or `.tsv`.
    name: []const u8,
    columns: []const Column,
    /// Columns given a B-tree index each.
    indexes: []const []const u8,
    /// Extra column definitions appended to `create table`.
    extra_columns: []const u8 = "",
};

fn text(header: []const u8, name: []const u8) Column {
    return .{ .header = header, .name = name, .column_type = .text };
}

fn integer(header: []const u8, name: []const u8) Column {
    return .{ .header = header, .name = name, .column_type = .integer };
}

fn float(header: []const u8, name: []const u8) Column {
    return .{ .header = header, .name = name, .column_type = .float };
}

const pdbid = text("PDB", "pdbid");
const chain = text("CHAIN", "chain");
const sp_primary = text("SP_PRIMARY", "sp_primary");
const by_pdbid: []const []const u8 = &.{"pdbid"};

/// A residue range on both sequences. `PDB_BEG` and `PDB_END` are author
/// residue numbers with any insertion code appended, so they stay text.
const residue_range = [_]Column{
    integer("RES_BEG", "res_beg"),
    integer("RES_END", "res_end"),
    text("PDB_BEG", "pdb_beg"),
    text("PDB_END", "pdb_end"),
    integer("SP_BEG", "sp_beg"),
    integer("SP_END", "sp_end"),
};

/// Every SIFTS flat file zmine knows, in table name order.
pub const tables = [_]Table{
    .{ .name = "pdb_chain_cath_uniprot", .columns = &.{ pdbid, chain, sp_primary, text("CATH_ID", "cath_id") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_ensembl", .columns = &.{
        pdbid,
        chain,
        sp_primary,
        text("GENE_ID", "gene_id"),
        text("TRANSCRIPT_ID", "transcript_id"),
        text("TRANSLATION_ID", "translation_id"),
        text("EXON_ID", "exon_id"),
    }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_enzyme", .columns = &.{ pdbid, chain, text("ACCESSION", "accession"), text("EC_NUMBER", "ec_number") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_go", .columns = &.{
        pdbid,
        chain,
        sp_primary,
        text("WITH_STRING", "with_string"),
        text("EVIDENCE", "evidence"),
        text("GO_ID", "go_id"),
    }, .indexes = by_pdbid },
    // The file names its Pfam accession column SP_PRIMARY.
    .{ .name = "pdb_chain_hmmer", .columns = &.{ pdbid, chain, sp_primary }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_interpro", .columns = &.{ pdbid, chain, text("INTERPRO_ID", "interpro_id") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_pfam", .columns = &.{ pdbid, chain, sp_primary, text("PFAM_ID", "pfam_id"), float("COVERAGE", "coverage") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_scop2_uniprot", .columns = &.{ pdbid, chain, sp_primary, integer("SF_DOMID", "sf_domid"), integer("FA_DOMID", "fa_domid") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_scop2b_sf_uniprot", .columns = &(.{ pdbid, chain, integer("SF_DOMID", "sf_domid"), sp_primary } ++ residue_range), .indexes = by_pdbid },
    .{ .name = "pdb_chain_scop_uniprot", .columns = &.{ pdbid, chain, sp_primary, integer("SUNID", "sunid"), text("SCOP_ID", "scop_id") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_taxonomy", .columns = &.{ pdbid, chain, integer("TAX_ID", "tax_id"), text("SCIENTIFIC_NAME", "scientific_name") }, .indexes = by_pdbid },
    .{ .name = "pdb_chain_uniprot", .columns = &(.{ pdbid, chain, sp_primary } ++ residue_range), .indexes = by_pdbid },
    .{ .name = "pdb_pfam_mapping", .columns = &.{
        pdbid,
        chain,
        integer("PDB_START", "pdb_start"),
        integer("PDB_END", "pdb_end"),
        text("PFAM_ACCESSION", "pfam_accession"),
        text("PFAM_NAME", "pfam_name"),
        integer("AUTH_PDBRES_START", "auth_pdbres_start"),
        text("AUTH_PDBRES_START_INS_CODE", "auth_pdbres_start_ins_code"),
        integer("AUTH_PDBRES_END", "auth_pdbres_end"),
        text("AUTH_PDBRES_END_INS_CODE", "auth_pdbres_end_ins_code"),
        text("UNIPROT_ACCESSION", "uniprot_accession"),
        integer("UNP_START", "unp_start"),
        integer("UNP_END", "unp_end"),
        integer("UNP_STR_START", "unp_str_start"),
        integer("UNP_STR_END", "unp_str_end"),
    }, .indexes = by_pdbid },
    .{ .name = "pdb_pubmed", .columns = &.{ pdbid, integer("ORDINAL", "ordinal"), integer("PUBMED_ID", "pubmed_id") }, .indexes = by_pdbid },
    // `PDB` lists entries separated by semicolons; `pdbids_arr` splits it,
    // as Mine did.
    .{
        .name = "uniprot_pdb",
        .columns = &.{ sp_primary, text("PDB", "pdbids") },
        .indexes = &.{"sp_primary"},
        .extra_columns = "pdbids_arr text[] generated always as (pg_catalog.string_to_array(pdbids, ';')) stored",
    },
    .{ .name = "uniprot_segments_observed", .columns = &(.{ pdbid, chain, sp_primary } ++ residue_range), .indexes = by_pdbid },
};

pub fn findTable(name: []const u8) ?*const Table {
    for (&tables) |*table| {
        if (std.mem.eql(u8, table.name, name)) return table;
    }
    return null;
}

/// `create table` and `create index` statements for one table.
pub fn createSqlAlloc(allocator: std.mem.Allocator, table: *const Table) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    const writer = &sql.writer;
    writer.print("create table {s} (", .{table.name}) catch return error.OutOfMemory;
    for (table.columns, 0..) |column, index| {
        if (index != 0) writer.writeAll(", ") catch return error.OutOfMemory;
        writer.print("{s} {s}", .{ column.name, sqlType(column.column_type) }) catch return error.OutOfMemory;
    }
    if (table.extra_columns.len != 0) writer.print(", {s}", .{table.extra_columns}) catch return error.OutOfMemory;
    writer.writeAll(");\n") catch return error.OutOfMemory;
    return sql.toOwnedSlice();
}

/// `create index` statements, run after the rows are copied.
pub fn indexSqlAlloc(allocator: std.mem.Allocator, table: *const Table) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    for (table.indexes) |column| {
        sql.writer.print("create index {s}_{s}_idx on {s} ({s});\n", .{ table.name, column, table.name, column }) catch return error.OutOfMemory;
    }
    return sql.toOwnedSlice();
}

pub fn copySqlAlloc(allocator: std.mem.Allocator, table: *const Table) ![]u8 {
    var sql: std.Io.Writer.Allocating = .init(allocator);
    defer sql.deinit();
    sql.writer.print("copy {s} (", .{table.name}) catch return error.OutOfMemory;
    for (table.columns, 0..) |column, index| {
        if (index != 0) sql.writer.writeAll(", ") catch return error.OutOfMemory;
        sql.writer.writeAll(column.name) catch return error.OutOfMemory;
    }
    sql.writer.writeAll(") from stdin binary") catch return error.OutOfMemory;
    return sql.toOwnedSlice();
}

fn sqlType(column_type: ColumnType) []const u8 {
    return switch (column_type) {
        .text => "text",
        .integer => "bigint",
        .float => "double precision",
        .date => "date",
        .boolean => "boolean",
    };
}

pub const Failure = struct {
    /// One-based line of the file.
    line: usize,
    reason: enum {
        /// The file does not start with a `#` comment line.
        missing_comment,
        /// The header line is not the table's columns in order.
        header_mismatch,
        /// A row has a different number of fields than the header.
        field_count,
        /// A line is longer than the reader's buffer.
        line_too_long,
        invalid_integer,
        integer_out_of_range,
        invalid_float,
        invalid_text,
    },
    /// Header name of the offending column, for value failures.
    column: ?[]const u8 = null,
};

/// Reads one flat file and encodes its rows as binary COPY tuples.
pub const Stream = struct {
    reader: *std.Io.Reader,
    table: *const Table,
    /// Lines consumed so far.
    line: usize = 0,
    rows: u64 = 0,
    failure: ?Failure = null,

    pub fn init(reader: *std.Io.Reader, table: *const Table) Stream {
        return .{ .reader = reader, .table = table };
    }

    /// Read the comment and header lines. Returns the comment without its
    /// leading `#` and spaces, copied into `allocator`. A failure is left in
    /// `failure` and `error.InvalidSifts` returned.
    pub fn readHeader(self: *Stream, allocator: std.mem.Allocator) ![]u8 {
        const comment = (try self.nextLine()) orelse return self.fail(.missing_comment, null);
        if (comment.len == 0 or comment[0] != '#') return self.fail(.missing_comment, null);
        const owned = try allocator.dupe(u8, std.mem.trim(u8, comment[1..], " \r"));
        errdefer allocator.free(owned);
        const header = (try self.nextLine()) orelse return self.fail(.header_mismatch, null);
        var names = std.mem.splitScalar(u8, header, '\t');
        for (self.table.columns) |column| {
            const name = names.next() orelse return self.fail(.header_mismatch, column.header);
            if (!std.mem.eql(u8, name, column.header)) return self.fail(.header_mismatch, column.header);
        }
        if (names.next() != null) return self.fail(.header_mismatch, null);
        return owned;
    }

    /// Append encoded rows to `out` until it holds at least `target_bytes`
    /// or the file ends. Returns the number of rows appended; zero means
    /// the end of the file.
    pub fn readRows(self: *Stream, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), target_bytes: usize) !usize {
        var appended: usize = 0;
        while (out.items.len < target_bytes) {
            const line = (try self.nextLine()) orelse break;
            try self.encodeRow(allocator, out, line);
            appended += 1;
        }
        self.rows += appended;
        return appended;
    }

    fn encodeRow(self: *Stream, allocator: std.mem.Allocator, out: *std.ArrayListUnmanaged(u8), line: []const u8) !void {
        const columns = self.table.columns;
        if (std.mem.count(u8, line, "\t") + 1 != columns.len) return self.fail(.field_count, null);
        var count: [2]u8 = undefined;
        std.mem.writeInt(i16, &count, @intCast(columns.len), .big);
        try out.appendSlice(allocator, &count);
        var fields = std.mem.splitScalar(u8, line, '\t');
        for (columns) |column| {
            const field = fields.next().?;
            if (isNull(field)) {
                try value.appendNull(allocator, out);
                continue;
            }
            if (try value.appendPresent(allocator, out, column.column_type, field)) |failure| {
                return self.fail(switch (failure) {
                    .invalid_integer => .invalid_integer,
                    .integer_out_of_range => .integer_out_of_range,
                    .invalid_float => .invalid_float,
                    .invalid_text => .invalid_text,
                    .invalid_date, .invalid_boolean => unreachable,
                }, column.header);
            }
        }
    }

    fn nextLine(self: *Stream) !?[]const u8 {
        const line = self.reader.takeDelimiter('\n') catch |err| switch (err) {
            error.StreamTooLong => return self.fail(.line_too_long, null),
            error.ReadFailed => return error.ReadFailed,
        };
        self.line += 1;
        const bytes = line orelse return null;
        return std.mem.trimEnd(u8, bytes, "\r");
    }

    fn fail(self: *Stream, reason: @FieldType(Failure, "reason"), column: ?[]const u8) error{InvalidSifts} {
        self.failure = .{ .line = self.line, .reason = reason, .column = column };
        return error.InvalidSifts;
    }
};

/// The files write a missing value as an empty field, `None`, or, for
/// insertion codes, a single space.
fn isNull(field: []const u8) bool {
    return std.mem.trim(u8, field, " ").len == 0 or std.mem.eql(u8, field, "None");
}

test "every table is unique and sorted by name" {
    for (tables, 0..) |table, index| {
        if (index != 0) try std.testing.expectEqual(std.math.Order.lt, std.mem.order(u8, tables[index - 1].name, table.name));
        try std.testing.expectEqual(&tables[index], findTable(table.name).?);
        for (table.indexes) |column| {
            var found = false;
            for (table.columns) |candidate| found = found or std.mem.eql(u8, candidate.name, column);
            try std.testing.expect(found);
        }
    }
    try std.testing.expectEqual(@as(usize, 16), tables.len);
    try std.testing.expectEqual(null, findTable("pdb_chain"));
}

test "a file streams into binary tuples with NULL for missing values" {
    const input =
        "# 2026/03/01 - 11:37 | PDB: 09.26 | UniProt: 2026.01\n" ++
        "PDB\tCHAIN\tSP_PRIMARY\tRES_BEG\tRES_END\tPDB_BEG\tPDB_END\tSP_BEG\tSP_END\n" ++
        "101m\tA\tP02185\t1\t154\t0\t153\t1\t154\n" ++
        "13sh\tB\tQ8WY64\t2\t78\t369\tNone\t369\t445\n";
    var reader: std.Io.Reader = .fixed(input);
    var stream = Stream.init(&reader, findTable("pdb_chain_uniprot").?);
    const comment = try stream.readHeader(std.testing.allocator);
    defer std.testing.allocator.free(comment);
    try std.testing.expectEqualStrings("2026/03/01 - 11:37 | PDB: 09.26 | UniProt: 2026.01", comment);

    var out: std.ArrayListUnmanaged(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try std.testing.expectEqual(@as(usize, 2), try stream.readRows(std.testing.allocator, &out, std.math.maxInt(usize)));
    try std.testing.expectEqual(@as(usize, 0), try stream.readRows(std.testing.allocator, &out, std.math.maxInt(usize)));
    try std.testing.expectEqual(@as(u64, 2), stream.rows);

    // First tuple: field count, then `101m` as text and RES_BEG as bigint.
    try std.testing.expectEqualSlices(u8, &.{ 0, 9, 0, 0, 0, 4, '1', '0', '1', 'm' }, out.items[0..10]);
    // Second tuple's PDB_END is NULL.
    try std.testing.expect(std.mem.indexOf(u8, out.items, &.{ 0, 0, 0, 3, '3', '6', '9', 0xff, 0xff, 0xff, 0xff }) != null);
}

test "malformed files report the line and column" {
    const Case = struct { input: []const u8, line: usize, reason: @FieldType(Failure, "reason"), column: ?[]const u8 };
    const header = "# c\nPDB\tORDINAL\tPUBMED_ID\n";
    const cases = [_]Case{
        .{ .input = "", .line = 1, .reason = .missing_comment, .column = null },
        .{ .input = "PDB\tORDINAL\tPUBMED_ID\n", .line = 1, .reason = .missing_comment, .column = null },
        .{ .input = "# c\nPDB\tORDINAL\n", .line = 2, .reason = .header_mismatch, .column = "PUBMED_ID" },
        .{ .input = "# c\nPDB\tORDINAL\tPUBMED_ID\tX\n", .line = 2, .reason = .header_mismatch, .column = null },
        .{ .input = header ++ "100d\t0\n", .line = 3, .reason = .field_count, .column = null },
        .{ .input = header ++ "100d\t0\t1\n100d\tx\t2\n", .line = 4, .reason = .invalid_integer, .column = "ORDINAL" },
    };
    for (cases) |case| {
        var reader: std.Io.Reader = .fixed(case.input);
        var stream = Stream.init(&reader, findTable("pdb_pubmed").?);
        var out: std.ArrayListUnmanaged(u8) = .empty;
        defer out.deinit(std.testing.allocator);
        const result = blk: {
            const comment = stream.readHeader(std.testing.allocator) catch |err| break :blk err;
            defer std.testing.allocator.free(comment);
            while (true) {
                out.clearRetainingCapacity();
                const rows = stream.readRows(std.testing.allocator, &out, 1) catch |err| break :blk err;
                if (rows == 0) break;
            }
            break :blk error.Unexpected;
        };
        try std.testing.expectEqual(error.InvalidSifts, result);
        const failure = stream.failure.?;
        try std.testing.expectEqual(case.line, failure.line);
        try std.testing.expectEqual(case.reason, failure.reason);
        if (case.column) |column| try std.testing.expectEqualStrings(column, failure.column.?) else try std.testing.expectEqual(null, failure.column);
    }
}

test "SQL for a table names its columns in file order" {
    const allocator = std.testing.allocator;
    const table = findTable("uniprot_pdb").?;
    const create = try createSqlAlloc(allocator, table);
    defer allocator.free(create);
    try std.testing.expectEqualStrings(
        "create table uniprot_pdb (sp_primary text, pdbids text, pdbids_arr text[] generated always as (pg_catalog.string_to_array(pdbids, ';')) stored);\n",
        create,
    );
    const index = try indexSqlAlloc(allocator, table);
    defer allocator.free(index);
    try std.testing.expectEqualStrings("create index uniprot_pdb_sp_primary_idx on uniprot_pdb (sp_primary);\n", index);
    const copy = try copySqlAlloc(allocator, findTable("pdb_pubmed").?);
    defer allocator.free(copy);
    try std.testing.expectEqualStrings("copy pdb_pubmed (pdbid, ordinal, pubmed_id) from stdin binary", copy);
}
