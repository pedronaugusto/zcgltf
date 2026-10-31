//! Idiomatic layer: object-to-index lookup, one comptime-dispatched entry
//! point over the 16 per-type C helpers. Upstream asserts that the object
//! belongs to the document (cgltf.h:2537), but the assert is compiled out
//! under `NDEBUG`, so a foreign object yields a garbage index. Here an object
//! the document does not hold is refused before the C helper runs, and the
//! index that comes back is branded with its object's type.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const t = c.types;

/// A position in the document's array of `T`: an `Index(Mesh)` is not an
/// `Index(Node)`. `get` reads it back against a slice, checking the bound.
pub fn Index(comptime T: type) type {
    return aegis.handle.Index(T, usize);
}

/// The object is not an element of the array it was looked up in.
pub const IndexError = error{ForeignObject};

/// The element's position in its owning array on `data`. Dispatches on the
/// pointee type; a type without an upstream index helper is a compile error.
pub fn indexOf(data: *const t.Data, object: anytype) IndexError!Index(Pointee(@TypeOf(object))) {
    const T = Pointee(@TypeOf(object));
    const i = c.index;
    const helper, const field = switch (T) {
        t.Mesh => .{ i.cgltf_mesh_index, "meshes" },
        t.Material => .{ i.cgltf_material_index, "materials" },
        t.Accessor => .{ i.cgltf_accessor_index, "accessors" },
        t.BufferView => .{ i.cgltf_buffer_view_index, "buffer_views" },
        t.Buffer => .{ i.cgltf_buffer_index, "buffers" },
        t.Image => .{ i.cgltf_image_index, "images" },
        t.Texture => .{ i.cgltf_texture_index, "textures" },
        t.Sampler => .{ i.cgltf_sampler_index, "samplers" },
        t.Skin => .{ i.cgltf_skin_index, "skins" },
        t.Camera => .{ i.cgltf_camera_index, "cameras" },
        t.Light => .{ i.cgltf_light_index, "lights" },
        t.Node => .{ i.cgltf_node_index, "nodes" },
        t.Scene => .{ i.cgltf_scene_index, "scenes" },
        t.Animation => .{ i.cgltf_animation_index, "animations" },
        else => @compileError("cgltf has no index helper for " ++ @typeName(T)),
    };
    const items = held(T, @field(data, field), @field(data, field ++ "_count"));
    if (!owns(T, items, object)) return error.ForeignObject;
    return Index(T).from(helper(data, object), items.len) catch
        aegis.assert.never("an element's index is below its array's length");
}

/// Same, for the two types owned by an animation rather than the document.
pub fn animationIndexOf(animation: *const t.Animation, object: anytype) IndexError!Index(Pointee(@TypeOf(object))) {
    const T = Pointee(@TypeOf(object));
    const i = c.index;
    const helper, const field = switch (T) {
        t.AnimationSampler => .{ i.cgltf_animation_sampler_index, "samplers" },
        t.AnimationChannel => .{ i.cgltf_animation_channel_index, "channels" },
        else => @compileError("an animation owns no " ++ @typeName(T)),
    };
    const items = held(T, @field(animation, field), @field(animation, field ++ "_count"));
    if (!owns(T, items, object)) return error.ForeignObject;
    return Index(T).from(helper(animation, object), items.len) catch
        aegis.assert.never("an element's index is below its array's length");
}

fn Pointee(comptime P: type) type {
    return @typeInfo(P).pointer.child;
}

fn held(comptime T: type, items: ?[*]T, count: usize) []const T {
    return if (items) |many| many[0..count] else &.{};
}

/// Whether `object` is the address of one of `items`, by address alone, so
/// a foreign pointer is never dereferenced or subtracted from in C.
fn owns(comptime T: type, items: []const T, object: *const T) bool {
    if (items.len == 0) return false;
    const base = @intFromPtr(items.ptr); // safe: compared as an address, never turned back into a pointer
    const at = @intFromPtr(object); // safe: compared as an address, never turned back into a pointer
    if (at < base) return false;
    const offset = at - base;
    return offset % @sizeOf(T) == 0 and offset / @sizeOf(T) < items.len;
}

const document = @import("document.zig");

test indexOf {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, "tests/data/triangle.gltf", &failure);
    defer parsed.deinit();
    const data = parsed.data;

    const mesh = try indexOf(data, &data.meshes.?[0]);
    try std.testing.expectEqual(@as(usize, 0), mesh.raw());
    try std.testing.expectEqual(&data.meshes.?[0], try mesh.get(data.meshes.?[0..data.meshes_count]));
    try std.testing.expectEqual(@as(usize, 0), (try indexOf(data, &data.nodes.?[0])).raw());
    try std.testing.expectEqual(@as(usize, 1), (try indexOf(data, &data.accessors.?[1])).raw());
    try std.testing.expectEqual(@as(usize, 1), (try indexOf(data, &data.buffer_views.?[1])).raw());
    try std.testing.expectEqual(@as(usize, 0), (try indexOf(data, &data.buffers.?[0])).raw());
    try std.testing.expectEqual(@as(usize, 0), (try indexOf(data, &data.scenes.?[0])).raw());
    // The brand: a mesh's index is not a node's.
    try std.testing.expect(Index(t.Mesh) != Index(t.Node));
}

test "an object the document does not hold is refused" {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, "tests/data/triangle.gltf", &failure);
    defer parsed.deinit();
    const data = parsed.data;
    const other_document = try document.parseFile(&options, "tests/data/triangle.gltf", &failure);
    defer other_document.deinit();
    const other = other_document.data;

    // Another document's accessor, a stack copy, and an address inside an
    // element rather than at its start.
    try std.testing.expectError(error.ForeignObject, indexOf(data, &other.accessors.?[0]));
    const copy = data.accessors.?[0];
    try std.testing.expectError(error.ForeignObject, indexOf(data, &copy));
    const inside: *const t.Accessor = @ptrFromInt(@intFromPtr(&data.accessors.?[0]) + 8); // safe: compared as an address by owns, never dereferenced
    try std.testing.expectError(error.ForeignObject, indexOf(data, inside));
    // A type the document holds none of.
    var camera = std.mem.zeroes(t.Camera);
    try std.testing.expectError(error.ForeignObject, indexOf(data, &camera));
}
