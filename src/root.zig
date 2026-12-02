//! Zig-native streaming ingestion library for PDBx/mmCIF data.
//!
//! Public parser and pipeline surfaces will be added after their correctness
//! contracts are defined.

const std = @import("std");

pub const catalog = @import("catalog.zig");
pub const chem = @import("chem.zig");
pub const category = @import("category.zig");
pub const cif = @import("cif.zig");
pub const compression = @import("compression.zig");
pub const dictionary_tables = @import("dictionary_tables.zig");
pub const ingest = @import("ingest.zig");
pub const mmjson = @import("mmjson.zig");
pub const pdb_id = @import("pdb_id.zig");
pub const postgres = @import("postgres.zig");
pub const profile = @import("profile.zig");
pub const sifts = @import("sifts.zig");
pub const summary = @import("summary.zig");

test "library scaffold builds" {
    try std.testing.expect(true);
    _ = cif;
    _ = compression;
    _ = ingest;
    _ = mmjson;
    _ = pdb_id;
    _ = postgres;
    _ = catalog;
    _ = category;
    _ = profile;
    _ = sifts;
    _ = chem;
    _ = summary;
    _ = dictionary_tables;
}

test {
    _ = @import("real_fixture_test.zig");
}
