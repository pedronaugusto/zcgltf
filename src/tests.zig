//! The test entry: every file with tests, named here so that each runs.

test {
    _ = @import("zcgltf.zig");
    _ = @import("document.zig");
    _ = @import("failure.zig");
    _ = @import("extensions.zig");
    _ = @import("span.zig");
    _ = @import("access.zig");
    _ = @import("claims.zig");
    _ = @import("indices.zig");
    _ = @import("index_bounds.zig");
    _ = @import("memory.zig");
    _ = @import("file.zig");
    _ = @import("writer.zig");
    _ = @import("testing/abi.zig");
    _ = @import("testing/decoded.zig");
    _ = @import("testing/documents.zig");
    _ = @import("testing/extensions.zig");
    _ = @import("testing/faults.zig");
    _ = @import("testing/fuzz.zig");
    _ = @import("testing/layout.zig");
    _ = @import("testing/notices.zig");
    _ = @import("testing/patches.zig");
    _ = @import("testing/roundtrip.zig");
    _ = @import("testing/write.zig");
}
