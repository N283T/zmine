//! Provisional PostgreSQL sink for the database-free M0 ingest results.
//!
//! The schema is deliberately small and independent of the legacy Mine
//! schema. Each block is imported in its own transaction. Record ordinals are
//! zero-based positions in the deterministic ingest-result slices.

const std = @import("std");
const pg = @import("pg");
const ingest = @import("ingest.zig");

pub const create_schema_sql =
    \\create table if not exists zmine_block (
    \\    block_name text primary key,
    \\    block_ordinal bigint not null check (block_ordinal >= 0),
    \\    atom_summary_present boolean not null,
    \\    atom_row_count bigint,
    \\    model_count_state text,
    \\    model_count bigint,
    \\    has_altloc boolean,
    \\    altloc_id_count bigint,
    \\    altloc_row_count bigint,
    \\    constraint zmine_block_atom_summary_check check (
    \\        (
    \\            not atom_summary_present
    \\            and atom_row_count is null
    \\            and model_count_state is null
    \\            and model_count is null
    \\            and has_altloc is null
    \\            and altloc_id_count is null
    \\            and altloc_row_count is null
    \\        )
    \\        or
    \\        (
    \\            atom_summary_present
    \\            and atom_row_count is not null
    \\            and atom_row_count >= 0
    \\            and model_count_state is not null
    \\            and (
    \\                (model_count_state = 'present' and model_count is not null and model_count >= 0)
    \\                or (model_count_state = 'unknown' and model_count is null)
    \\            )
    \\            and has_altloc is not null
    \\            and altloc_id_count is not null
    \\            and altloc_id_count >= 0
    \\            and altloc_row_count is not null
    \\            and altloc_row_count >= 0
    \\        )
    \\    )
    \\);
    \\create table if not exists zmine_entry (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null))
    \\);
    \\create table if not exists zmine_struct (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    entry_id_state text not null check (entry_id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    entry_id_value text,
    \\    title_state text not null check (title_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    title_value text,
    \\    pdbx_descriptor_state text not null check (pdbx_descriptor_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    pdbx_descriptor_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((entry_id_state = 'present') = (entry_id_value is not null)),
    \\    check ((title_state = 'present') = (title_value is not null)),
    \\    check ((pdbx_descriptor_state = 'present') = (pdbx_descriptor_value is not null))
    \\);
    \\create table if not exists zmine_entity (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    type_state text not null check (type_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    type_value text,
    \\    pdbx_description_state text not null check (pdbx_description_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    pdbx_description_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null)),
    \\    check ((type_state = 'present') = (type_value is not null)),
    \\    check ((pdbx_description_state = 'present') = (pdbx_description_value is not null))
    \\);
    \\create table if not exists zmine_struct_asym (
    \\    block_name text not null references zmine_block(block_name) on delete cascade,
    \\    ordinal bigint not null check (ordinal >= 0),
    \\    id_state text not null check (id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    id_value text,
    \\    entity_id_state text not null check (entity_id_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    entity_id_value text,
    \\    details_state text not null check (details_state in ('absent', 'present', 'not_applicable', 'unknown')),
    \\    details_value text,
    \\    primary key (block_name, ordinal),
    \\    check ((id_state = 'present') = (id_value is not null)),
    \\    check ((entity_id_state = 'present') = (entity_id_value is not null)),
    \\    check ((details_state = 'present') = (details_value is not null))
    \\);
;

pub const drop_schema_sql =
    \\drop table if exists zmine_struct_asym;
    \\drop table if exists zmine_entity;
    \\drop table if exists zmine_struct;
    \\drop table if exists zmine_entry;
    \\drop table if exists zmine_block;
;

const copy_block_sql =
    \\copy zmine_block (
    \\    block_name, block_ordinal, atom_summary_present, atom_row_count,
    \\    model_count_state, model_count, has_altloc, altloc_id_count,
    \\    altloc_row_count
    \\) from stdin binary
;

const copy_entry_sql =
    \\copy zmine_entry (
    \\    block_name, ordinal, id_state, id_value
    \\) from stdin binary
;

const copy_struct_sql =
    \\copy zmine_struct (
    \\    block_name, ordinal, entry_id_state, entry_id_value,
    \\    title_state, title_value, pdbx_descriptor_state,
    \\    pdbx_descriptor_value
    \\) from stdin binary
;

const copy_entity_sql =
    \\copy zmine_entity (
    \\    block_name, ordinal, id_state, id_value, type_state, type_value,
    \\    pdbx_description_state, pdbx_description_value
    \\) from stdin binary
;

const copy_struct_asym_sql =
    \\copy zmine_struct_asym (
    \\    block_name, ordinal, id_state, id_value, entity_id_state,
    \\    entity_id_value, details_state, details_value
    \\) from stdin binary
;

pub fn createSchema(conn: *pg.Conn) !void {
    _ = try conn.exec(create_schema_sql, .{});
}

pub fn dropSchema(conn: *pg.Conn) !void {
    _ = try conn.exec(drop_schema_sql, .{});
}

/// Import every result block in slice order. Each block has an independent
/// transaction, so a failure rolls back only the current block.
pub fn importResults(conn: *pg.Conn, results: *const ingest.Results) !void {
    for (results.blocks, 0..) |*block, block_ordinal| {
        try importBlock(conn, block, block_ordinal);
    }
}

/// Import one block using binary COPY for the block and each non-empty record
/// table. `block_ordinal` is the zero-based position assigned by the caller.
pub fn importBlock(
    conn: *pg.Conn,
    block: *const ingest.BlockResult,
    block_ordinal: usize,
) !void {
    try conn.begin();
    errdefer conn.rollback() catch {};

    try copyBlock(conn, block, block_ordinal);
    try copyEntries(conn, block);
    try copyStructs(conn, block);
    try copyEntities(conn, block);
    try copyStructAsym(conn, block);

    try conn.commit();
}

fn copyBlock(conn: *pg.Conn, block: *const ingest.BlockResult, block_ordinal: usize) !void {
    var atom_row_count: ?i64 = null;
    var model_count_state: ?[]const u8 = null;
    var model_count: ?i64 = null;
    var has_altloc: ?bool = null;
    var altloc_id_count: ?i64 = null;
    var altloc_row_count: ?i64 = null;

    if (block.atom_summary) |summary| {
        atom_row_count = try toI64(summary.row_count);
        switch (summary.model_count) {
            .unknown => model_count_state = "unknown",
            .present => |count| {
                model_count_state = "present";
                model_count = try toI64(count);
            },
        }
        has_altloc = summary.has_altloc;
        altloc_id_count = try toI64(summary.altloc_id_count);
        altloc_row_count = try toI64(summary.altloc_row_count);
    }

    var copy = try conn.copyIn(
        copy_block_sql,
        .{
            []const u8,
            i64,
            bool,
            ?i64,
            ?[]const u8,
            ?i64,
            ?bool,
            ?i64,
            ?i64,
        },
    );
    defer copy.deinit();
    try copy.writeRow(.{
        @as([]const u8, block.name),
        try toI64(block_ordinal),
        block.atom_summary != null,
        atom_row_count,
        model_count_state,
        model_count,
        has_altloc,
        altloc_id_count,
        altloc_row_count,
    });
    try expectCopied(1, try copy.finish());
}

fn copyEntries(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.entries.len == 0) return;
    var copy = try conn.copyIn(
        copy_entry_sql,
        .{ []const u8, i64, []const u8, ?[]const u8 },
    );
    defer copy.deinit();
    for (block.entries, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
        });
    }
    try expectCopied(block.entries.len, try copy.finish());
}

fn copyStructs(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.structs.len == 0) return;
    var copy = try conn.copyIn(
        copy_struct_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.structs, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.entry_id),
            fieldValue(&record.entry_id),
            fieldState(&record.title),
            fieldValue(&record.title),
            fieldState(&record.pdbx_descriptor),
            fieldValue(&record.pdbx_descriptor),
        });
    }
    try expectCopied(block.structs.len, try copy.finish());
}

fn copyEntities(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.entities.len == 0) return;
    var copy = try conn.copyIn(
        copy_entity_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.entities, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
            fieldState(&record.type),
            fieldValue(&record.type),
            fieldState(&record.pdbx_description),
            fieldValue(&record.pdbx_description),
        });
    }
    try expectCopied(block.entities.len, try copy.finish());
}

fn copyStructAsym(conn: *pg.Conn, block: *const ingest.BlockResult) !void {
    if (block.struct_asym.len == 0) return;
    var copy = try conn.copyIn(
        copy_struct_asym_sql,
        .{
            []const u8,
            i64,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
            []const u8,
            ?[]const u8,
        },
    );
    defer copy.deinit();
    for (block.struct_asym, 0..) |*record, ordinal| {
        try copy.writeRow(.{
            @as([]const u8, block.name),
            try toI64(ordinal),
            fieldState(&record.id),
            fieldValue(&record.id),
            fieldState(&record.entity_id),
            fieldValue(&record.entity_id),
            fieldState(&record.details),
            fieldValue(&record.details),
        });
    }
    try expectCopied(block.struct_asym.len, try copy.finish());
}

fn fieldState(field: *const ingest.Field) []const u8 {
    return switch (field.*) {
        .absent => "absent",
        .present => "present",
        .not_applicable => "not_applicable",
        .unknown => "unknown",
    };
}

fn fieldValue(field: *const ingest.Field) ?[]const u8 {
    return switch (field.*) {
        .present => |value| value,
        .absent, .not_applicable, .unknown => null,
    };
}

fn toI64(value: anytype) !i64 {
    return std.math.cast(i64, value) orelse error.ValueOutOfRange;
}

fn expectCopied(expected: usize, actual: i64) !void {
    if (actual != try toI64(expected)) return error.UnexpectedCopyRowCount;
}

test "PostgreSQL sink compiles without opening a connection" {
    var execute = false;
    std.mem.doNotOptimizeAway(&execute);
    if (execute) {
        var conn: pg.Conn = undefined;
        const results: *const ingest.Results = undefined;
        const block: *const ingest.BlockResult = undefined;
        try createSchema(&conn);
        try importResults(&conn, results);
        try importBlock(&conn, block, 0);
        try dropSchema(&conn);
    }
}
