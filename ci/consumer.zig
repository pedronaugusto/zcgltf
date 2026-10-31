//! What a project that depends on zcgltf writes.
const std = @import("std");
const zcgltf = @import("zcgltf");

const gltf_json =
    \\{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],"nodes":[{"name":"root"}]}
;

pub fn main() !void {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&std.heap.page_allocator);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(gltf_json), &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try zcgltf.validate(data, &failure);
}
