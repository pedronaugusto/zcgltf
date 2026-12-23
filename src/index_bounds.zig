//! What patch 0035's `cgltf_validate` holds the indices of a document to: the
//! largest one a primitive takes from each accessor, and the largest one each
//! sparse part has. Asked for again only to name the accessor of a refusal.
const std = @import("std");
const t = @import("c.zig").types;
const impl = @import("c/impl.zig");
const span = @import("span.zig");
const memory = @import("memory.zig");

/// The first accessor with a sparse index that names none of its elements,
/// or null. Call once `cgltf_validate` has passed every span.
pub fn firstPast(data: *const t.Data) error{OutOfMemory}!?usize {
    const accessors = span.of(t.Accessor, data.accessors, data.accessors_count);
    if (accessors.len == 0) return null;
    const bounds = memory.numbers(&data.memory, accessors.len * 2) orelse return error.OutOfMemory;
    defer memory.freeThrough(&data.memory, bounds.ptr);
    var reads: usize = 0;
    if (impl.zcgltf_index_bounds(data, bounds.ptr, &reads) != .success) return error.OutOfMemory;
    for (accessors, 0..) |*accessor, i| {
        if (accessor.is_sparse != 0 and accessor.sparse.count != 0 and bounds[2 * i + 1] >= accessor.count) return i;
    }
    return null;
}

/// Accessors over the bytes of one view, each the indices of a primitive, or
/// sparse with its indices there.
const Fixture = struct {
    bytes: []u8,
    view: t.BufferView = std.mem.zeroes(t.BufferView),
    accessors: [max]t.Accessor = @splat(std.mem.zeroes(t.Accessor)),
    primitives: [max]t.Primitive = @splat(std.mem.zeroes(t.Primitive)),
    mesh: t.Mesh = std.mem.zeroes(t.Mesh),
    data: t.Data = std.mem.zeroes(t.Data),
    count: usize = 0,
    bounds: [2 * max]usize = @splat(0),

    const max = 200;
    const types = [_]t.ComponentType{ .r_8u, .r_16u, .r_32u };

    fn add(fixture: *Fixture, sparse: bool, log2_size: u2, offset: usize, count: usize) void {
        const accessor = &fixture.accessors[fixture.count];
        if (sparse) {
            accessor.is_sparse = 1;
            accessor.sparse = .{ .count = count, .indices_buffer_view = &fixture.view, .indices_byte_offset = offset, .indices_component_type = types[log2_size], .values_buffer_view = null, .values_byte_offset = 0 };
        } else {
            accessor.* = std.mem.zeroes(t.Accessor);
            accessor.component_type = types[log2_size];
            accessor.stride = @as(usize, 1) << log2_size;
            accessor.offset = offset;
            accessor.count = count;
            accessor.buffer_view = &fixture.view;
        }
        fixture.primitives[fixture.count].indices = if (sparse) null else accessor;
        fixture.count += 1;
    }

    /// How many indices were read for the bounds.
    fn ask(fixture: *Fixture) !usize {
        fixture.view.data = fixture.bytes.ptr;
        fixture.view.size = fixture.bytes.len;
        fixture.mesh.primitives = &fixture.primitives;
        fixture.mesh.primitives_count = fixture.count;
        fixture.data.memory = memory.memoryOptions(&std.testing.allocator);
        fixture.data.accessors = &fixture.accessors;
        fixture.data.accessors_count = fixture.count;
        fixture.data.meshes = (&fixture.mesh)[0..1];
        fixture.data.meshes_count = 1;
        var reads: usize = 0;
        try std.testing.expectEqual(t.Result.success, impl.zcgltf_index_bounds(&fixture.data, &fixture.bounds, &reads));
        return reads;
    }
};

/// The largest index, read one by one.
fn largest(bytes: []const u8, log2_size: u2, offset: usize, count: usize) usize {
    var bound: usize = 0;
    for (0..count) |i| {
        const at = bytes[offset + (i << log2_size) ..];
        bound = @max(bound, switch (log2_size) {
            0 => at[0],
            1 => std.mem.readInt(u16, at[0..2], .native),
            2 => std.mem.readInt(u32, at[0..4], .native),
            3 => unreachable,
        });
    }
    return bound;
}

test "an index is read once however many accessors and primitives share it" {
    var bytes: [4096]u8 = undefined;
    var random: std.Random.DefaultPrng = .init(1);
    random.fill(&bytes);
    // No two alike, sparse and not, and all of them over most of the view.
    var fixture: Fixture = .{ .bytes = &bytes };
    for (0..Fixture.max) |i| fixture.add(i % 2 == 0, 0, i / 2, bytes.len - i);
    try std.testing.expectEqual(bytes.len, try fixture.ask());

    // All alike, and every primitive with the indices of the first.
    fixture = .{ .bytes = &bytes };
    for (0..Fixture.max) |_| fixture.add(false, 1, 0, bytes.len / 2);
    for (&fixture.primitives) |*primitive| primitive.indices = &fixture.accessors[0];
    try std.testing.expectEqual(bytes.len / 2, try fixture.ask());
}

test "the largest index of every run is the one reading it alone finds" {
    var bytes: [256]u8 = undefined;
    for (0..200) |seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        random.bytes(&bytes);
        // Rising, falling and equal indices too, not only scattered ones.
        if (seed % 4 == 1) std.mem.sort(u8, &bytes, {}, std.sort.asc(u8));
        if (seed % 4 == 2) std.mem.sort(u8, &bytes, {}, std.sort.desc(u8));
        if (seed % 4 == 3) @memset(bytes[0..200], 7);
        var fixture: Fixture = .{ .bytes = &bytes };
        var expected: [2 * Fixture.max]usize = @splat(0);
        const accessors = random.intRangeAtMost(usize, 1, if (seed % 2 == 0) 6 else Fixture.max);
        for (0..accessors) |i| {
            const sparse = random.boolean();
            const log2_size = random.uintLessThan(u2, 3);
            const offset = random.uintLessThan(usize, bytes.len);
            const count = random.uintAtMost(usize, (bytes.len - offset) >> log2_size);
            fixture.add(sparse, log2_size, offset, count);
            expected[2 * i + @intFromBool(sparse)] = largest(&bytes, log2_size, offset, count);
        }
        // Three widths, each at as many alignments as it has bytes.
        try std.testing.expect(try fixture.ask() <= bytes.len + 2 * (bytes.len / 2) + 4 * (bytes.len / 4));
        try std.testing.expectEqualSlices(usize, expected[0 .. 2 * accessors], fixture.bounds[0 .. 2 * accessors]);
    }
}
