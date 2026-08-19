//! One-pass summaries derived from streamed PDBx/mmCIF categories.

pub const atom_site = @import("summary/atom_site.zig");

test {
    _ = atom_site;
}
