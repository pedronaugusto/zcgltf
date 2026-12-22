//! Idiomatic layer: reading parsed data — node transforms, buffer views and
//! accessors — with slices in and out instead of pointer/length pairs.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const span = @import("span.zig");
const t = c.types;

/// The node's local transform as a column-major 4x4, composing TRS when no
/// matrix is present.
pub fn nodeTransformLocal(node: *const t.Node) [16]f32 {
    var out: [16]f32 = undefined;
    c.access.cgltf_node_transform_local(node, &out);
    return out;
}

/// The local transform pre-multiplied by every ancestor's, same layout.
pub fn nodeTransformWorld(node: *const t.Node) [16]f32 {
    var out: [16]f32 = undefined;
    c.access.cgltf_node_transform_world(node, &out);
    return out;
}

/// The view's bytes: `view.data` when an extension decoded it, else
/// `buffer.data + offset`. Null until the backing buffer is loaded, and null
/// when the view runs past its buffer: parsing does not check that, only
/// `validate` does, and upstream's pointer arithmetic trusts it.
pub fn bufferViewData(view: *const t.BufferView) ?[]const u8 {
    if (view.data == null) {
        const buffer = view.buffer orelse return null;
        const end = aegis.int.Checked(usize).init(view.offset).add(view.size) catch return null;
        aegis.bounded.Limit(usize).init(buffer.size).check(end.raw()) catch return null;
    }
    return span.of(u8, c.access.cgltf_buffer_view_data(view) orelse return null, view.size);
}

/// The primitive's accessor for (`attribute_type`, `index`), or null.
pub fn findAccessor(prim: *const t.Primitive, attribute_type: t.AttributeType, index: i32) ?*const t.Accessor {
    return c.access.cgltf_find_accessor(prim, attribute_type, index);
}

// The three per-element readers below guard `index` themselves. Upstream
// checks `is_sparse` and a null view, then computes
// `element += accessor->offset + accessor->stride * index` against nothing
// (cgltf.h:2371, 2515, 2534), so an out-of-range index reads past the view.
// The bulk `unpack*` entry points need no guard: upstream clamps them.

/// Reads element `index` as floats into the front of `out`, converting and
/// normalizing per the accessor; an accessor with no view reads as zeros.
/// False when `index` is past the accessor's last element, `out` is shorter
/// than the element's component count, or the accessor is sparse or not
/// loaded: `unpackFloats` reads a sparse accessor.
pub fn readFloat(accessor: *const t.Accessor, index: usize, out: []f32) bool {
    const element = elementOut(f32, accessor, index, out) orelse return false;
    return c.access.cgltf_accessor_read_float(accessor, index, element.ptr, element.len) != 0;
}

/// Same, for integer components, a signed one sign-extended. False for float
/// components and matrices too.
pub fn readUint(accessor: *const t.Accessor, index: usize, out: []u32) bool {
    switch (accessor.type) {
        .scalar, .vec2, .vec3, .vec4 => {},
        .mat2, .mat3, .mat4, .invalid, .max_enum => return false,
    }
    if (accessor.component_type == .r_32f) return false;
    const element = elementOut(u32, accessor, index, out) orelse return false;
    return c.access.cgltf_accessor_read_uint(accessor, index, element.ptr, element.len) != 0;
}

/// Where element `index` goes, or null for one no reader may read.
fn elementOut(comptime T: type, accessor: *const t.Accessor, index: usize, out: []T) ?[]T {
    if (index >= accessor.count or accessor.is_sparse != 0) return null;
    const components = numComponents(accessor.type);
    return if (out.len < components) null else out[0..components];
}

/// Reads element `index` of an index accessor; 0, which a real index may be
/// too, when `index` is past the last element or the accessor is none
/// `unpackIndices` reads.
pub fn readIndex(accessor: *const t.Accessor, index: usize) usize {
    if (index >= accessor.count or !holdsIndices(accessor)) return 0;
    return c.access.cgltf_accessor_read_index(accessor, index);
}

/// Whether the accessor is what glTF gives a primitive's indices: scalars of
/// u8, u16 or u32 in a view, none of them sparse.
fn holdsIndices(accessor: *const t.Accessor) bool {
    return accessor.type == .scalar and isIndex(accessor.component_type) and
        accessor.buffer_view != null and accessor.is_sparse == 0;
}

/// Whether the component type is one glTF gives an index.
fn isIndex(component_type: t.ComponentType) bool {
    return switch (component_type) {
        .r_8u, .r_16u, .r_32u => true,
        .invalid, .r_8, .r_16, .r_32f, .max_enum => false,
    };
}

/// Component count of a `Type` (`.vec3` -> 3).
pub fn numComponents(kind: t.Type) usize {
    return c.access.cgltf_num_components(kind);
}

/// Byte size of one component (`.r_16u` -> 2).
pub fn componentSize(component_type: t.ComponentType) usize {
    return c.access.cgltf_component_size(component_type);
}

/// Byte size of one element, matrix column padding included.
pub fn calcSize(kind: t.Type, component_type: t.ComponentType) usize {
    return c.access.cgltf_calc_size(kind, component_type);
}

/// How many floats `unpackFloats` needs for the whole accessor.
pub fn unpackFloatsCount(accessor: *const t.Accessor) usize {
    return c.access.cgltf_accessor_unpack_floats(accessor, null, 0);
}

/// Unpacks as many whole elements as fit into `out`, converting and
/// normalizing per the accessor; returns the written prefix (empty when the
/// backing data is missing).
pub fn unpackFloats(accessor: *const t.Accessor, out: []f32) []f32 {
    return out[0..c.access.cgltf_accessor_unpack_floats(accessor, out.ptr, out.len)];
}

/// How many values `unpackIndices` needs for the whole accessor; 0 for one
/// it reads into no type.
pub fn unpackIndicesCount(accessor: *const t.Accessor) usize {
    if (!holdsIndices(accessor)) return 0;
    return c.access.cgltf_accessor_unpack_indices(accessor, null, 8, 0);
}

/// Unpacks an index accessor's values into `out` (`T` one of
/// u8/u16/u32/u64); returns the written prefix. It is empty for an accessor
/// that is not scalars of u8, u16 or u32 in a view, is sparse or is not
/// loaded, and when `T` is narrower than its component type: nothing is
/// truncated, so pick `T` from the component type.
pub fn unpackIndices(accessor: *const t.Accessor, comptime T: type, out: []T) []T {
    if (T != u8 and T != u16 and T != u32 and T != u64)
        @compileError("unpackIndices writes u8, u16, u32 or u64, not " ++ @typeName(T));
    if (!holdsIndices(accessor)) return out[0..0];
    return out[0..c.access.cgltf_accessor_unpack_indices(accessor, out.ptr, @sizeOf(T), out.len)];
}

const document = @import("document.zig");
const test_asset_path = "tests/data/triangle.gltf";

fn parseTestAsset(options: *const t.Options) !document.Document {
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(options, test_asset_path, &failure);
    errdefer parsed.deinit();
    try document.loadBuffers(parsed.data, test_asset_path, &failure);
    return parsed;
}

test readFloat {
    var options = std.mem.zeroes(t.Options);
    const parsed = try parseTestAsset(&options);
    defer parsed.deinit();
    const data = parsed.data;

    const prim = &data.meshes.?[0].primitives.?[0];
    const positions = findAccessor(prim, .position, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 3), numComponents(positions.type));
    try std.testing.expectEqual(@as(usize, 4), componentSize(positions.component_type));
    try std.testing.expectEqual(@as(usize, 12), calcSize(positions.type, positions.component_type));

    var v: [3]f32 = undefined;
    try std.testing.expect(readFloat(positions, 2, &v));
    try std.testing.expectEqual([3]f32{ 0, 1, 0 }, v);

    try std.testing.expectEqual(@as(usize, 9), unpackFloatsCount(positions));
    var all: [9]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 9), unpackFloats(positions, &all).len);
    try std.testing.expectEqual(@as(f32, 1), all[3]);

    const indices = prim.indices orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 3), unpackIndicesCount(indices));
    var idx: [3]u16 = undefined;
    try std.testing.expectEqualSlices(u16, &.{ 0, 1, 2 }, unpackIndices(indices, u16, &idx));
    try std.testing.expectEqual(@as(usize, 2), readIndex(indices, 2));
    var one: [1]u32 = undefined;
    try std.testing.expect(readUint(indices, 1, &one));
    try std.testing.expectEqual(@as(u32, 1), one[0]);

    const view = indices.buffer_view orelse return error.TestUnexpectedResult;
    const bytes = bufferViewData(view) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 6), bytes.len);
}

test "the per-element readers refuse an index past the accessor's end" {
    // Upstream would compute `offset + stride * index` and read past the
    // buffer view; the guards in this module are what make that a refusal.
    var options = std.mem.zeroes(t.Options);
    const parsed = try parseTestAsset(&options);
    defer parsed.deinit();
    const data = parsed.data;

    const prim = &data.meshes.?[0].primitives.?[0];
    const positions = findAccessor(prim, .position, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(@as(usize, 3), positions.count);

    var v: [3]f32 = undefined;
    try std.testing.expect(readFloat(positions, 2, &v));
    try std.testing.expect(!readFloat(positions, 3, &v));
    try std.testing.expect(!readFloat(positions, std.math.maxInt(usize), &v));

    const indices = prim.indices orelse return error.TestUnexpectedResult;
    var one: [1]u32 = undefined;
    try std.testing.expect(readUint(indices, 2, &one));
    try std.testing.expect(!readUint(indices, 3, &one));
    try std.testing.expectEqual(@as(usize, 0), readIndex(indices, 3));
}

test readUint {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    // Eight bytes as two floats, as signed bytes, as pairs of u16, and as an
    // accessor with no view.
    const parsed = try document.parse(&options, .init(
        \\{"asset":{"version":"2.0"},"accessors":[
        \\{"bufferView":0,"componentType":5126,"count":2,"type":"SCALAR"},
        \\{"bufferView":0,"componentType":5120,"count":8,"type":"SCALAR"},
        \\{"bufferView":0,"componentType":5123,"count":2,"type":"VEC2"},
        \\{"componentType":5123,"count":2,"type":"VEC2"}],
        \\"bufferViews":[{"buffer":0,"byteLength":8}],
        \\"buffers":[{"byteLength":8,"uri":"data:application/octet-stream;base64,/wECAwQFBgc="}]}
    ), &failure);
    defer parsed.deinit();
    try document.loadBuffers(parsed.data, null, &failure);
    const floats, const bytes, const pairs, const zeros = parsed.data.accessors.?[0..4].*;

    // A float is no unsigned integer, and was once read as 0.
    var out: [3]u32 = @splat(9);
    try std.testing.expect(!readUint(&floats, 0, &out));
    try std.testing.expect(readUint(&bytes, 0, &out));
    try std.testing.expectEqual([3]u32{ std.math.maxInt(u32), 9, 9 }, out);
    try std.testing.expect(readUint(&pairs, 1, &out));
    try std.testing.expectEqual([3]u32{ 0x0504, 0x0706, 9 }, out);
    // Too short for the element, whether or not a view holds it.
    try std.testing.expect(!readUint(&pairs, 1, out[0..1]));
    try std.testing.expect(!readUint(&zeros, 1, out[0..1]));
    try std.testing.expect(readUint(&zeros, 1, &out));
    try std.testing.expectEqual([3]u32{ 0, 0, 9 }, out);

    // Only scalars of an unsigned component are indices.
    var indices: [8]u32 = undefined;
    for ([_]*const t.Accessor{ &floats, &bytes, &pairs, &zeros }) |accessor| {
        try std.testing.expectEqual(@as(usize, 0), unpackIndices(accessor, u32, &indices).len);
        try std.testing.expectEqual(@as(usize, 0), unpackIndicesCount(accessor));
        try std.testing.expectEqual(@as(usize, 0), readIndex(accessor, 1));
    }
}

test nodeTransformLocal {
    var options = std.mem.zeroes(t.Options);
    const parsed = try parseTestAsset(&options);
    defer parsed.deinit();
    const data = parsed.data;

    // The asset's one node carries no TRS, so both transforms are identity.
    const node = &data.nodes.?[0];
    const local = nodeTransformLocal(node);
    const world = nodeTransformWorld(node);
    try std.testing.expectEqual(@as(f32, 1), local[0]);
    try std.testing.expectEqual(@as(f32, 1), local[15]);
    try std.testing.expectEqualSlices(f32, &local, &world);
}

test "a sparse accessor unpacks its base with its own values in place" {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    // Bytes 0 to 7, read as four u8 elements two bytes apart (0, 2, 4, 6);
    // the values at bytes 5 and 6 go to elements 1 and 3.
    const parsed = try document.parse(&options, .init(
        \\{"asset":{"version":"2.0"},"accessors":[{"bufferView":0,"componentType":5121,"count":4,"type":"SCALAR",
        \\"sparse":{"count":2,"indices":{"bufferView":1,"componentType":5121},"values":{"bufferView":2}}}],
        \\"bufferViews":[{"buffer":0,"byteLength":8,"byteStride":2},{"buffer":0,"byteOffset":8,"byteLength":2},
        \\{"buffer":0,"byteOffset":5,"byteLength":2}],
        \\"buffers":[{"byteLength":10,"uri":"data:application/octet-stream;base64,AAECAwQFBgcBAw=="}]}
    ), &failure);
    defer parsed.deinit();
    try document.loadBuffers(parsed.data, null, &failure);
    try document.validate(parsed.data, &failure);
    var out: [4]f32 = undefined;
    try std.testing.expectEqualSlices(f32, &.{ 0, 5, 4, 6 }, unpackFloats(&parsed.data.accessors.?[0], &out));
}
