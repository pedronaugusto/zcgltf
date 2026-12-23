//! The values of a document that are one of a list glTF gives. The parser
//! holds one it has no name for as the enum's `invalid` or its `max_enum`,
//! and the writer has nothing to write for it.

const std = @import("std");
const c = @import("c.zig");
const span = @import("span.zig");
const failure_ = @import("failure.zig");
const t = c.types;
const Object = failure_.Object;

/// The first object that holds such a value, or null: `cgltf_write` returns
/// 0 for the same ones.
pub fn unknown(data: *const t.Data) ?Object {
    for (span.of(t.BufferView, data.buffer_views, data.buffer_views_count), 0..) |*view, i| {
        if (view.type == .max_enum) return .bufferView(i);
        const compression = &view.meshopt_compression;
        if (view.has_meshopt_compression != 0 and (isUnknown(compression.mode) or compression.filter == .max_enum)) return .bufferView(i);
    }
    for (span.of(t.Accessor, data.accessors, data.accessors_count), 0..) |*accessor, i| {
        if (isUnknown(accessor.type) or isUnknown(accessor.component_type)) return .accessor(i);
        if (accessor.is_sparse != 0 and isUnknown(accessor.sparse.indices_component_type)) return .accessor(i);
    }
    for (span.of(t.Material, data.materials, data.materials_count), 0..) |*material, i|
        if (material.alpha_mode == .max_enum) return .material(i);
    for (span.of(t.Mesh, data.meshes, data.meshes_count), 0..) |*mesh, i|
        for (span.of(t.Primitive, mesh.primitives, mesh.primitives_count)) |*primitive|
            if (isUnknown(primitive.type)) return .mesh(i);
    for (span.of(t.Camera, data.cameras, data.cameras_count), 0..) |*camera, i|
        if (isUnknown(camera.type)) return .camera(i);
    for (span.of(t.Light, data.lights, data.lights_count), 0..) |*light, i|
        if (isUnknown(light.type)) return .light(i);
    for (span.of(t.Animation, data.animations, data.animations_count), 0..) |*animation, i| {
        for (span.of(t.AnimationSampler, animation.samplers, animation.samplers_count)) |*sampler|
            if (sampler.interpolation == .max_enum) return .animation(i);
        for (span.of(t.AnimationChannel, animation.channels, animation.channels_count)) |*channel|
            if (channel.target_path == .max_enum or (channel.target_path == .invalid and !isPointer(channel))) return .animation(i);
    }
    return null;
}

/// The first object with a value glTF does not define, or null: those of
/// `unknown`, and a sampler with a filter or a wrap mode that is none of its
/// own, which the writer can still write.
pub fn undefinedValue(data: *const t.Data) ?Object {
    if (unknown(data)) |object| return object;
    for (span.of(t.Sampler, data.samplers, data.samplers_count), 0..) |*sampler, i| {
        switch (sampler.mag_filter) {
            .undefined, .nearest, .linear => {},
            else => return .sampler(i),
        }
        if (std.enums.tagName(t.FilterType, sampler.min_filter) == null) return .sampler(i);
        for ([_]t.WrapMode{ sampler.wrap_s, sampler.wrap_t }) |mode| {
            if (std.enums.tagName(t.WrapMode, mode) == null) return .sampler(i);
        }
    }
    return null;
}

fn isUnknown(value: anytype) bool {
    return value == .invalid or value == .max_enum;
}

/// Whether the channel's target is what `KHR_animation_pointer` says, whose
/// path, "pointer", the parser holds as `.invalid` and the writer writes back.
fn isPointer(channel: *const t.AnimationChannel) bool {
    for (span.of(t.Extension, channel.extensions, channel.extensions_count)) |*extension| {
        const name = std.mem.span(extension.name orelse continue);
        if (std.mem.eql(u8, name, "KHR_animation_pointer")) return true;
    }
    return false;
}
