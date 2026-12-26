//! zcgltf usage: read a glTF document and its buffers, check it, and print the
//! triangle it holds. cgltf allocates through the program's own allocator.

// --- README:usage ---
const std = @import("std");
const zcgltf = @import("zcgltf");

pub fn main(init: std.process.Init) !void {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&init.gpa);
    var failure: zcgltf.Failure = .{};

    const path = "tests/data/triangle.gltf";
    const document = try zcgltf.parseFile(&options, path, &failure);
    defer document.deinit();
    try zcgltf.loadBuffers(document.data, path, &failure);
    try zcgltf.validate(document.data, &failure);

    const primitive = &document.data.meshes.?[0].primitives.?[0];
    const positions = zcgltf.findAccessor(primitive, .position, 0) orelse return error.MissingPositions;
    var corners: [9]f32 = undefined;
    const floats = zcgltf.unpackFloats(positions, &corners);
    const accessor = primitive.indices orelse return error.MissingIndices;
    var index_values: [3]u32 = undefined;
    const indices = zcgltf.unpackIndices(accessor, u32, &index_values);

    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    try stdout.interface.print("{d} vertices, indices {any}\n", .{ positions.count, indices });
    for (0..positions.count) |i| try stdout.interface.print("{any}\n", .{floats[i * 3 ..][0..3]});
    try stdout.interface.flush();
}
// --- README:usage ---
