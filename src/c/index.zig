//! Externs: object-to-index helpers. Each returns the element's position in
//! its owning array — pointer arithmetic upstream, with no bounds check, so
//! the object must belong to that document (or animation).

const t = @import("types.zig");

// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_mesh_index(data: *const t.Data, object: *const t.Mesh) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_material_index(data: *const t.Data, object: *const t.Material) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_accessor_index(data: *const t.Data, object: *const t.Accessor) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_buffer_view_index(data: *const t.Data, object: *const t.BufferView) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_buffer_index(data: *const t.Data, object: *const t.Buffer) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_image_index(data: *const t.Data, object: *const t.Image) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_texture_index(data: *const t.Data, object: *const t.Texture) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_sampler_index(data: *const t.Data, object: *const t.Sampler) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_skin_index(data: *const t.Data, object: *const t.Skin) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_camera_index(data: *const t.Data, object: *const t.Camera) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_light_index(data: *const t.Data, object: *const t.Light) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_node_index(data: *const t.Data, object: *const t.Node) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_scene_index(data: *const t.Data, object: *const t.Scene) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_animation_index(data: *const t.Data, object: *const t.Animation) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_animation_sampler_index(animation: *const t.Animation, object: *const t.AnimationSampler) t.Size;
// aegis: boundary: cgltf.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_animation_channel_index(animation: *const t.Animation, object: *const t.AnimationChannel) t.Size;
