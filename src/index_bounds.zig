//! What `cgltf_validate` holds the indices of a document to, patches 0035 and
//! 0038. Asked for again only to name the accessor of a refusal.
const std = @import("std");
const t = @import("c.zig").types;
const impl = @import("c/impl.zig");
const span = @import("span.zig");
const memory = @import("memory.zig");
const Rule = @import("failure.zig").Rule;

/// The numbers of each accessor, in cgltf's order.
const Bound = enum(u2) {
    /// The largest index of its own view a primitive takes; when that one is
    /// past its vertices, the largest that no sparse value is put over.
    base,
    /// The largest sparse value a primitive takes.
    values,
    /// The largest index its sparse part has.
    sparse,
    /// The vertices of the primitive that has the fewest of those it is the
    /// indices of, 0 when it is of none.
    vertices,

    const kinds = std.enums.values(Bound).len;

    fn of(bound: Bound, bounds: []const usize, accessor: usize) usize {
        return bounds[kinds * accessor + @backingInt(bound)];
    }
};

/// The rule an accessor's indices broke.
pub const Refused = struct { rule: Rule, accessor: usize };

/// The first accessor with a sparse index that names none of its elements,
/// or with an index past the vertices of a primitive, or null. `Shared` when
/// its sparse parts share too many bytes to say. Call once every span has
/// been checked.
pub fn refused(data: *const t.Data) error{ OutOfMemory, Shared }!?Refused {
    const accessors = span.of(t.Accessor, data.accessors, data.accessors_count);
    if (accessors.len == 0) return null;
    const bounds = memory.numbers(&data.memory, accessors.len * Bound.kinds) orelse return error.OutOfMemory;
    defer memory.freeThrough(&data.memory, bounds.ptr);
    var reads: usize = 0;
    switch (impl.zcgltf_index_bounds(data, bounds.ptr, &reads)) {
        .success => {},
        .invalid_gltf => return error.Shared,
        else => return error.OutOfMemory,
    }
    for (accessors, 0..) |*accessor, i| {
        if (accessor.is_sparse != 0 and accessor.sparse.count != 0 and Bound.sparse.of(bounds, i) >= accessor.count)
            return .{ .rule = .sparse_index_past_count, .accessor = i };
        const vertices = Bound.vertices.of(bounds, i);
        if (vertices != 0 and @max(Bound.base.of(bounds, i), Bound.values.of(bounds, i)) >= vertices)
            return .{ .rule = .index_past_vertices, .accessor = i };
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
    /// `POSITION` of every primitive, whose elements are its vertices.
    positions: t.Accessor = std.mem.zeroes(t.Accessor),
    attribute: t.Attribute = std.mem.zeroes(t.Attribute),
    mesh: t.Mesh = std.mem.zeroes(t.Mesh),
    data: t.Data = std.mem.zeroes(t.Data),
    count: usize = 0,
    bounds: [Bound.kinds * max]usize = @splat(0),

    const max = 200;
    const types = [_]t.ComponentType{ .r_8u, .r_16u, .r_32u };

    fn add(fixture: *Fixture, sparse: bool, log2_size: u2, offset: usize, count: usize) void {
        const accessor = &fixture.accessors[fixture.count];
        if (sparse) {
            accessor.type = .scalar;
            accessor.is_sparse = 1;
            accessor.sparse = .{ .count = count, .indices_buffer_view = &fixture.view, .indices_byte_offset = offset, .indices_component_type = types[log2_size], .values_buffer_view = null, .values_byte_offset = 0 };
        } else {
            accessor.* = std.mem.zeroes(t.Accessor);
            accessor.type = .scalar;
            accessor.component_type = types[log2_size];
            accessor.stride = @as(usize, 1) << log2_size;
            accessor.offset = offset;
            accessor.count = count;
            accessor.buffer_view = &fixture.view;
        }
        fixture.primitives[fixture.count].indices = if (sparse) null else accessor;
        fixture.count += 1;
    }

    /// Indices with a sparse part, both of them, and its values, in the view.
    fn addOver(fixture: *Fixture, log2_size: u2, offset: usize, count: usize, sparse: t.AccessorSparse) void {
        fixture.add(false, log2_size, offset, count);
        const accessor = &fixture.accessors[fixture.count - 1];
        accessor.is_sparse = 1;
        accessor.sparse = sparse;
    }

    /// How many indices were read for the bounds.
    fn ask(fixture: *Fixture) !usize {
        fixture.view.data = fixture.bytes.ptr;
        fixture.view.size = fixture.bytes.len;
        if (fixture.positions.count == 0) fixture.positions.count = std.math.maxInt(usize);
        fixture.attribute.data = &fixture.positions;
        for (&fixture.primitives) |*primitive| {
            primitive.attributes = (&fixture.attribute)[0..1];
            primitive.attributes_count = 1;
        }
        fixture.mesh.primitives = &fixture.primitives;
        fixture.mesh.primitives_count = fixture.count;
        fixture.data.memory = memory.memoryOptions(&std.testing.allocator);
        fixture.data.accessors = &fixture.accessors;
        fixture.data.accessors_count = fixture.count;
        fixture.data.buffer_views = (&fixture.view)[0..1];
        fixture.data.buffer_views_count = 1;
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
        var expected: [Bound.kinds * Fixture.max]usize = @splat(0);
        const accessors = random.intRangeAtMost(usize, 1, if (seed % 2 == 0) 6 else Fixture.max);
        for (0..accessors) |i| {
            const sparse = random.boolean();
            const log2_size = random.uintLessThan(u2, 3);
            const offset = random.uintLessThan(usize, bytes.len);
            const count = random.uintAtMost(usize, (bytes.len - offset) >> log2_size);
            fixture.add(sparse, log2_size, offset, count);
            expected[Bound.kinds * i + @backingInt(if (sparse) Bound.sparse else Bound.base)] = largest(&bytes, log2_size, offset, count);
            if (!sparse) expected[Bound.kinds * i + @backingInt(Bound.vertices)] = std.math.maxInt(usize);
        }
        // Three widths, each at as many alignments as it has bytes.
        try std.testing.expect(try fixture.ask() <= bytes.len + 2 * (bytes.len / 2) + 4 * (bytes.len / 4));
        try std.testing.expectEqualSlices(usize, expected[0 .. Bound.kinds * accessors], fixture.bounds[0 .. Bound.kinds * accessors]);
    }
}

test "an index is past the vertices when it is one as the accessor is read, its sparse values in place" {
    const vertices = 200;
    var seen: std.EnumArray(enum { good, sparse_index_past_count, index_past_vertices }, usize) = .initFill(0);
    for (0..4000) |seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        // Mostly good indices, in 64 bytes the base, the sparse part's
        // indices and its values take overlapping pieces of.
        var bytes: [64]u8 = undefined;
        for (&bytes) |*byte| byte.* = if (random.uintLessThan(u8, 24) == 0) random.intRangeAtMost(u8, vertices, 255) else random.uintLessThan(u8, 40);
        std.mem.sort(u8, bytes[32..48], {}, std.sort.asc(u8));
        var fixture: Fixture = .{ .bytes = &bytes };
        fixture.positions.count = vertices;
        const accessors = random.intRangeAtMost(usize, 1, 3);
        var past: ?Refused = null;
        for (0..accessors) |i| {
            const offset = random.uintLessThan(usize, 24);
            const count = random.intRangeAtMost(usize, 1, 40);
            const sparse: t.AccessorSparse = .{
                .count = random.uintAtMost(usize, @min(count, 12)),
                .indices_buffer_view = &fixture.view,
                .indices_byte_offset = random.intRangeAtMost(usize, 32, 36),
                .indices_component_type = .r_8u,
                .values_buffer_view = &fixture.view,
                .values_byte_offset = random.uintAtMost(usize, 52),
            };
            fixture.addOver(0, offset, count, sparse);
            const naive = readAsIs(&bytes, offset, count, sparse, vertices) orelse continue;
            if (past == null) past = .{ .rule = naive, .accessor = i };
        }
        try std.testing.expect(try fixture.ask() <= bytes.len * 2 + 3 * 12);
        errdefer std.log.err("seed {d}", .{seed});
        try std.testing.expectEqualDeep(past, try refused(&fixture.data));
        seen.getPtr(if (past) |refusal| if (refusal.rule == .index_past_vertices) .index_past_vertices else .sparse_index_past_count else .good).* += 1;
    }
    for (seen.values) |times| try std.testing.expect(times > 400);
}

/// The rule the accessor breaks, its elements put together one by one. A
/// sparse value another one replaces counts too, and an entry whose index is
/// not above those before it replaces nothing: no document may have either.
fn readAsIs(bytes: []const u8, offset: usize, count: usize, sparse: t.AccessorSparse, vertices: usize) ?Rule {
    var elements: [64]u8 = undefined;
    @memcpy(elements[0..count], bytes[offset..][0..count]);
    var next: usize = 0;
    var bad = false;
    for (bytes[sparse.indices_byte_offset..][0..sparse.count], bytes[sparse.values_byte_offset..][0..sparse.count]) |index, value| {
        if (index >= count) return .sparse_index_past_count;
        bad = bad or value >= vertices;
        if (index < next) continue;
        elements[index] = value;
        next = @as(usize, index) + 1;
    }
    for (elements[0..count]) |element| bad = bad or element >= vertices;
    return if (bad) .index_past_vertices else null;
}

test "sparse parts that share their bytes are read no more than the document is long" {
    // The indices 0 to 63, then a base of 255 at each, then the values 0.
    var bytes: [192]u8 = @splat(0);
    for (bytes[0..64], 0..) |*byte, i| byte.* = @intCast(i);
    @memset(bytes[64..128], 255);
    var fixture: Fixture = .{ .bytes = &bytes };
    fixture.positions.count = 3;
    const sparse: t.AccessorSparse = .{ .count = 64, .indices_buffer_view = &fixture.view, .indices_byte_offset = 0, .indices_component_type = .r_8u, .values_buffer_view = &fixture.view, .values_byte_offset = 128 };
    // Three times 64 are the view's 192 bytes, and a fourth is past them.
    for (0..3) |_| {
        fixture.addOver(0, 64, 64, sparse);
        _ = try fixture.ask();
        try std.testing.expectEqual(@as(?Refused, null), try refused(&fixture.data));
    }
    fixture.addOver(0, 64, 64, sparse);
    fixture.data.accessors_count = fixture.count;
    fixture.mesh.primitives_count = fixture.count;
    try std.testing.expectError(error.Shared, refused(&fixture.data));
    // They may share as they like while nothing they replace is past.
    @memset(bytes[64..128], 2);
    try std.testing.expectEqual(@as(?Refused, null), try refused(&fixture.data));
}
