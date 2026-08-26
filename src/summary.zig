//! One-pass summaries derived from streamed PDBx/mmCIF categories.

pub const atom_site = @import("summary/atom_site.zig");
pub const metadata = @import("summary/metadata.zig");

test {
    _ = atom_site;
    _ = metadata;
}
