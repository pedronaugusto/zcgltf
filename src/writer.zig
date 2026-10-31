//! Idiomatic layer: the glTF writer (`cgltf_write.h`), with the size-query
//! dance folded into an allocating wrapper.
//!
//! Scope, upstream's: the writer serializes document STRUCTURE — buffer
//! payloads are written only as GLB bin chunks or carried in existing URIs,
//! and `EXT_meshopt_compression` is parse-only (see docs/design.md).

const std = @import("std");
const c = @import("c.zig");
const t = c.types;
const document = @import("document.zig");

/// Writes the document to `path`; `options.type = .glb` emits JSON and
/// `buffers[0]`'s bin chunk in one container. Upstream allocates the
/// serialization buffer with `malloc` and opens the file with `fopen`
/// (`cgltf_write.h:1248`, `cgltf_write.h:1253`): `options.memory` and
/// `options.file` do not reach it. `writeAlloc` serializes through a Zig
/// allocator.
pub fn writeFile(options: *const t.Options, path: [:0]const u8, data: *const t.Data, failure: *document.Failure) document.Error!void {
    try document.check(failure, .write_file, c.write.cgltf_write_file(options, path.ptr, data));
}

/// Serializes the document's JSON into memory owned by `allocator`. The
/// result is the exact JSON text (the C terminator is dropped). cgltf
/// reports no reason a write fails, so a refusal's frame is `invalid_gltf`.
pub fn writeAlloc(
    allocator: std.mem.Allocator,
    options: *const t.Options,
    data: *const t.Data,
    failure: *document.Failure,
) (document.Error || std.mem.Allocator.Error)![]u8 {
    const needed = c.write.cgltf_write(options, null, 0, data);
    if (needed == 0) return refuse(failure);

    const buffer = try allocator.alloc(u8, needed);
    errdefer allocator.free(buffer);
    const written = c.write.cgltf_write(options, buffer.ptr, buffer.len, data);
    if (written != needed) return refuse(failure);
    return allocator.realloc(buffer, needed - 1);
}

fn refuse(failure: *document.Failure) document.Error {
    failure.push(.{ .call = .write, .rule = .invalid_gltf });
    return error.InvalidGltf;
}

const test_asset_path = "tests/data/triangle.gltf";

test writeAlloc {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, test_asset_path, &failure);
    defer parsed.deinit();
    const data = parsed.data;

    const json = try writeAlloc(std.testing.allocator, &options, data, &failure);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.startsWith(u8, json, "{"));

    // Round trip: the writer's output parses back to the same shape.
    const reparsed_document = try document.parse(&options, .init(json), &failure);
    defer reparsed_document.deinit();
    const reparsed = reparsed_document.data;
    try document.validate(reparsed, &failure);
    try std.testing.expectEqual(data.accessors_count, reparsed.accessors_count);
    try std.testing.expectEqual(data.meshes_count, reparsed.meshes_count);
}

test writeFile {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, test_asset_path, &failure);
    defer parsed.deinit();
    const data = parsed.data;
    // GLB needs the bin payload in memory.
    try document.loadBuffers(&options, data, test_asset_path, &failure);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    // The tmp dir lives at this cwd-relative path by construction, and the
    // writer goes through fopen, which resolves against the cwd too.
    const glb_path = try std.testing.allocator.printSentinel(
        ".zig-cache/tmp/{s}/triangle.glb",
        .{tmp.sub_path},
        0,
    );
    defer std.testing.allocator.free(glb_path);

    var glb_options = std.mem.zeroes(t.Options);
    glb_options.type = .glb;
    try writeFile(&glb_options, glb_path, data, &failure);

    // Round trip through the binary container, bin chunk included.
    const reparsed_document = try document.parseFile(&glb_options, glb_path, &failure);
    defer reparsed_document.deinit();
    const reparsed = reparsed_document.data;
    try document.loadBuffers(&glb_options, reparsed, glb_path, &failure);
    try document.validate(reparsed, &failure);

    const prim = &reparsed.meshes.?[0].primitives.?[0];
    const positions = @import("access.zig").findAccessor(prim, .position, 0) orelse
        return error.TestUnexpectedResult;
    var v: [3]f32 = undefined;
    try std.testing.expect(@import("access.zig").readFloat(positions, 1, &v));
    try std.testing.expectEqual([3]f32{ 1, 0, 0 }, v);
}
