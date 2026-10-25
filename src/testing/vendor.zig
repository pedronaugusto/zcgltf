//! `libs/cgltf` is upstream cgltf unmodified. The development build pins
//! upstream at the vendored commit as the dev dependency `cgltf`, whose
//! package hash fixes its bytes, and names each vendored file and its
//! upstream twin to this file; the comparison is byte for byte, with no
//! exclusion list, so "unmodified" means identical.
const std = @import("std");

test "every vendored file is byte-identical to upstream at the pinned commit" {
    inline for (.{ "cgltf.h", "cgltf_write.h", "LICENSE" }) |name| {
        const vendored = @embedFile("vendored/" ++ name);
        const upstream = @embedFile("upstream/" ++ name);
        if (!std.mem.eql(u8, vendored, upstream)) {
            std.log.err("libs/cgltf/{s} differs from upstream at the pinned commit", .{name});
            return error.VendoredFileModified;
        }
    }
}

test "the vendor record names the commit build.zig.zon pins" {
    const manifest = @embedFile("build.zig.zon");
    const record = @embedFile("vendor record");
    const marker = "github.com/jkuhlmann/cgltf?ref=v1.15#";
    const at = (std.mem.find(u8, manifest, marker) orelse return error.UpstreamPinMissing) + marker.len;
    const commit = manifest[at..][0..40];
    if (std.mem.find(u8, record, commit) == null) {
        std.log.err("the vendor record does not name the pinned commit {s}", .{commit});
        return error.VendorRecordStale;
    }
}
