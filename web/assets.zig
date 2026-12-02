//! The browser front end of `zmine serve`, embedded in the executable. It is
//! plain HTML, CSS, and JavaScript with no build step (docs/GUI.md).

pub const File = struct {
    /// Request path.
    path: []const u8,
    content_type: []const u8,
    body: []const u8,
    /// Whether a browser may keep the file: true for files whose path names
    /// their version.
    immutable: bool = false,
};

/// The vendored Mol* (`vendor/molstar/README.md`).
pub const molstar_version = "5.13.1";

/// The vendored CodeMirror (`vendor/codemirror/README.md`).
pub const codemirror_version = "6.0.2";

/// Fonts and logos of the ZBioKit brand, served under a versioned path.
fn brand(comptime path: []const u8, comptime content_type: []const u8) File {
    return .{ .path = "/assets/v1/" ++ path, .content_type = content_type, .body = @embedFile(path), .immutable = true };
}

pub const files = [_]File{
    brand("fonts/ChakraPetch-600.ttf", "font/ttf"),
    brand("fonts/ChakraPetch-700.ttf", "font/ttf"),
    brand("fonts/InstrumentSans-400.ttf", "font/ttf"),
    brand("fonts/InstrumentSans-600.ttf", "font/ttf"),
    brand("fonts/JetBrainsMono-400.ttf", "font/ttf"),
    brand("fonts/JetBrainsMono-700.ttf", "font/ttf"),
    brand("fonts/OFL-chakrapetch.txt", "text/plain; charset=utf-8"),
    brand("fonts/OFL-instrumentsans.txt", "text/plain; charset=utf-8"),
    brand("fonts/OFL-jetbrainsmono.txt", "text/plain; charset=utf-8"),
    brand("brand/zmine-on-dark.svg", "image/svg+xml"),
    brand("brand/zmine-on-light.svg", "image/svg+xml"),
    brand("brand/zmine-icon-dark.svg", "image/svg+xml"),
    .{ .path = "/", .content_type = "text/html; charset=utf-8", .body = @embedFile("index.html") },
    .{ .path = "/app.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("app.js") },
    .{ .path = "/icons.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("icons.js") },
    .{ .path = "/settings.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("settings.js") },
    .{ .path = "/search.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("search.js") },
    .{ .path = "/tools.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("tools.js") },
    .{ .path = "/workbench.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("workbench.js") },
    .{ .path = "/library.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("library.js") },
    .{ .path = "/categories.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("categories.js") },
    .{ .path = "/entry.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("entry.js") },
    .{ .path = "/cifview.js", .content_type = "text/javascript; charset=utf-8", .body = @embedFile("cifview.js") },
    .{ .path = "/style.css", .content_type = "text/css; charset=utf-8", .body = @embedFile("style.css") },
    .{
        .path = "/vendor/molstar-" ++ molstar_version ++ "/molstar.js",
        .content_type = "text/javascript; charset=utf-8",
        .body = @embedFile("vendor/molstar/molstar.js"),
        .immutable = true,
    },
    .{
        .path = "/vendor/molstar-" ++ molstar_version ++ "/molstar.css",
        .content_type = "text/css; charset=utf-8",
        .body = @embedFile("vendor/molstar/molstar.css"),
        .immutable = true,
    },
    .{
        .path = "/vendor/codemirror-" ++ codemirror_version ++ "/codemirror.js",
        .content_type = "text/javascript; charset=utf-8",
        .body = @embedFile("vendor/codemirror/codemirror.js"),
        .immutable = true,
    },
    .{
        .path = "/vendor/codemirror-" ++ codemirror_version ++ "/LICENSES.txt",
        .content_type = "text/plain; charset=utf-8",
        .body = @embedFile("vendor/codemirror/LICENSES.txt"),
        .immutable = true,
    },
};
