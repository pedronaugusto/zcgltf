//! A view a host decoded: its bytes are the host's, as many as the
//! extension's count and stride say, and no reader goes past them by the
//! view's own length, whether or not the document was validated.
const std = @import("std");
const zcgltf = @import("../zcgltf.zig");

test "a compressed view as long as anything but its count and stride is read by nobody" {
    var options = std.mem.zeroes(zcgltf.Options);
    // Eight bytes decode to two elements; the view says so, or says more.
    for ([_]struct { []const u8, bool }{ .{ "8", true }, .{ "12", false }, .{ "4", false } }) |case| {
        var failure: zcgltf.Failure = .{};
        const json = try std.mem.concat(std.testing.allocator, u8, &.{
            "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":16}],\"accessors\":[{\"bufferView\":0,\"componentType\":5125,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":",
            case[0],
            ",\"extensions\":{\"EXT_meshopt_compression\":{\"buffer\":0,\"byteLength\":16,\"byteStride\":4,\"count\":2,\"mode\":\"ATTRIBUTES\"}}}]}",
        });
        defer std.testing.allocator.free(json);
        const parsed = try zcgltf.parse(&options, .init(json), &failure);
        defer parsed.deinit();
        const view = &parsed.data.buffer_views.?[0];
        var bytes: [8]u8 align(4) = @splat(1);
        view.data = &bytes;
        // cgltf would free what is the test's.
        defer view.data = null;
        const accessor = &parsed.data.accessors.?[0];
        var element: [1]u32 = undefined;
        try std.testing.expectEqual(case[1], zcgltf.bufferViewData(view) != null);
        try std.testing.expectEqual(case[1], zcgltf.readUint(accessor, 0, &element));
        try std.testing.expectEqual(@as(usize, @intFromBool(case[1])), zcgltf.unpackIndices(accessor, u32, &element).len);
        if (case[1]) {
            try zcgltf.validate(parsed.data, &failure);
        } else {
            try std.testing.expectError(error.InvalidGltf, zcgltf.validate(parsed.data, &failure));
            try std.testing.expectEqualSlices(zcgltf.Frame, &.{.{ .call = .validate, .rule = .compressed_size_mismatch, .object = .bufferView(0) }}, failure.frames());
        }
    }
}
