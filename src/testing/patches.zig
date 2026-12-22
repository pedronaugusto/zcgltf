//! What each patch in patches/cgltf changes, seen from C: these call
//! `zcgltf.c` alone, since the idiomatic layer refuses most of it first and
//! a caller of the raw surface has only the patches.
const std = @import("std");
const zcgltf = @import("../zcgltf.zig");
const c = zcgltf.c;

/// `body` is what follows `"asset"` in the document's root object.
fn parsed(comptime body: []const u8) !zcgltf.Document {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&std.testing.allocator);
    var failure: zcgltf.Failure = .{};
    return zcgltf.parse(&options, .init("{\"asset\":{\"version\":\"2.0\"}," ++ body ++ "}"), &failure);
}

/// Gives the document's one buffer the bytes of `payload`.
fn lend(data: *zcgltf.Data, payload: []const u8) void {
    data.buffers.?[0].data = @constCast(payload.ptr); // cgltf only reads it, and frees no buffer marked `.none`
    data.buffers.?[0].data_free_method = .none;
}

/// Four zero floats and two sparse values, 1 at the element `payload[0]`
/// names and 2 at `payload[1]`'s.
const sparse_zeros =
    \\"accessors":[{"componentType":5126,"count":4,"type":"SCALAR","sparse":{"count":2,
    \\"indices":{"bufferView":0,"componentType":5121},"values":{"bufferView":1}}}],
    \\"bufferViews":[{"buffer":0,"byteLength":2},{"buffer":0,"byteOffset":4,"byteLength":8}],
    \\"buffers":[{"byteLength":12}]
;

fn sparsePayload(first: u8, second: u8) [12]u8 {
    return [_]u8{ first, second, 0, 0 } ++ std.mem.toBytes([2]f32{ 1, 2 });
}

test "a sparse value past the caller's slice is left out, and one past the accessor refuses the read" {
    const document = try parsed(sparse_zeros);
    defer document.deinit();
    const accessor = &document.data.accessors.?[0];

    // Room for elements 0 and 1; the value for element 3 would land in the guard.
    const inside = sparsePayload(1, 3);
    lend(document.data, &inside);
    var out: [6]f32 = @splat(-7);
    try std.testing.expectEqual(@as(usize, 2), c.access.cgltf_accessor_unpack_floats(accessor, &out, 2));
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, -7, -7, -7, -7 }, &out);

    const past = sparsePayload(1, 5);
    lend(document.data, &past);
    out = @splat(-7);
    try std.testing.expectEqual(@as(usize, 0), c.access.cgltf_accessor_unpack_floats(accessor, &out, 4));
    try std.testing.expectEqualSlices(f32, &.{ -7, -7 }, out[4..]);
}

test "sparse values are read tightly packed, whatever the base view's stride" {
    const document = try parsed(
        \\"accessors":[{"bufferView":0,"componentType":5121,"count":2,"type":"SCALAR","sparse":{"count":2,
        \\"indices":{"bufferView":1,"componentType":5121},"values":{"bufferView":2}}}],
        \\"bufferViews":[{"buffer":0,"byteLength":5,"byteStride":4},{"buffer":0,"byteOffset":5,"byteLength":2},{"buffer":0,"byteOffset":7,"byteLength":2}],
        \\"buffers":[{"byteLength":9}]
    );
    defer document.deinit();
    // The base, the indices 0 and 1, the values 8 and 9, and past the
    // buffer what a step of 4 would read.
    lend(document.data, &.{ 1, 0, 0, 0, 1, 0, 1, 8, 9, 0, 0, 77 });
    var out: [2]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 2), c.access.cgltf_accessor_unpack_floats(&document.data.accessors.?[0], &out, 2));
    try std.testing.expectEqualSlices(f32, &.{ 8, 9 }, &out);
}
