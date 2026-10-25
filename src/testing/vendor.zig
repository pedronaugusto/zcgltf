//! `libs/cgltf` is upstream cgltf at the pinned commit with the patches in
//! `libs/patches` applied, and nothing else. The development build pins
//! upstream at the vendored commit as the dev dependency `cgltf`, whose
//! package hash fixes its bytes, and names each vendored file, its upstream
//! twin and each patch to this file. A vendored file must equal its twin
//! with exactly its patches applied, byte for byte, with no exclusion list.
const std = @import("std");

/// Each vendored file and the patches that make it from upstream's, in the
/// order they apply.
const files = .{
    .{ "cgltf.h", .{ "cgltf-attribute-count.patch", "cgltf-aligned-reads.patch" } },
    .{ "cgltf_write.h", .{} },
    .{ "LICENSE", .{} },
};

test "every vendored file is upstream at the pinned commit with exactly its patches" {
    const gpa = std.testing.allocator;
    inline for (files) |entry| {
        const name = entry[0];
        var expected: []const u8 = try gpa.dupe(u8, @embedFile("upstream/" ++ name));
        defer gpa.free(expected);
        inline for (entry[1]) |patch| {
            const next = apply(gpa, expected, @embedFile("patch/" ++ patch)) catch |err| {
                std.log.err("libs/patches/{s} does not apply to upstream {s}: {t}", .{ patch, name, err });
                return err;
            };
            gpa.free(expected);
            expected = next;
        }
        if (!std.mem.eql(u8, @embedFile("vendored/" ++ name), expected)) {
            std.log.err("libs/cgltf/{s} is not upstream with its patches applied", .{name});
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

pub const ApplyError = error{ PatchMismatch, MalformedPatch } || std.mem.Allocator.Error;

/// `original` with the unified diff `patch` applied: the text before its
/// `+++` line is the patch's description, and every context and removed
/// line must match `original` where its hunk says it stands.
pub fn apply(gpa: std.mem.Allocator, original: []const u8, patch: []const u8) ApplyError![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest = original;
    var line_number: usize = 1;
    var lines = std.mem.splitScalar(u8, patch, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "+++ ")) break;
    } else return error.MalformedPatch;
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "@@ -")) {
            const digits = line["@@ -".len..];
            const end = std.mem.findAny(u8, digits, ", ") orelse return error.MalformedPatch;
            const start = std.fmt.parseInt(usize, digits[0..end], 10) catch return error.MalformedPatch;
            if (start < line_number) return error.MalformedPatch;
            while (line_number < start) : (line_number += 1) {
                try out.appendSlice(gpa, takeLine(&rest) orelse return error.PatchMismatch);
                try out.append(gpa, '\n');
            }
            continue;
        }
        switch (line[0]) {
            ' ', '-' => {
                const was = takeLine(&rest) orelse return error.PatchMismatch;
                if (!std.mem.eql(u8, was, line[1..])) return error.PatchMismatch;
                line_number += 1;
                if (line[0] == ' ') {
                    try out.appendSlice(gpa, was);
                    try out.append(gpa, '\n');
                }
            },
            '+' => {
                try out.appendSlice(gpa, line[1..]);
                try out.append(gpa, '\n');
            },
            '\\' => {},
            else => return error.MalformedPatch,
        }
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

fn takeLine(rest: *[]const u8) ?[]const u8 {
    if (rest.len == 0) return null;
    const end = std.mem.findScalar(u8, rest.*, '\n') orelse rest.len;
    const line = rest.*[0..end];
    rest.* = rest.*[@min(end + 1, rest.len)..];
    return line;
}

test apply {
    const gpa = std.testing.allocator;
    const original = "one\ntwo\nthree\nfour\n";
    const patch = "why\n--- a/f\n+++ b/f\n@@ -2,2 +2,2 @@\n two\n-three\n+3\n";
    const patched = try apply(gpa, original, patch);
    defer gpa.free(patched);
    try std.testing.expectEqualStrings("one\ntwo\n3\nfour\n", patched);
    // A removed or context line that is not where the hunk says is refused,
    // so a patch cannot quietly apply to the wrong text.
    try std.testing.expectError(error.PatchMismatch, apply(gpa, original, "--- a/f\n+++ b/f\n@@ -2,1 +2,1 @@\n-four\n+4\n"));
    try std.testing.expectError(error.PatchMismatch, apply(gpa, original, "--- a/f\n+++ b/f\n@@ -9,1 +9,1 @@\n-x\n+y\n"));
    try std.testing.expectError(error.MalformedPatch, apply(gpa, original, "no header\n"));
}
