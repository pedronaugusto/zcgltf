//! The documents the fuzz and fault suites start from: one triangle, its
//! buffer as a data URI, as a file beside the document and as a GLB bin
//! chunk, and a scene that reaches every kind of object a document holds.
//! Each but `misaligned` is valid, which the tests below hold, so a mutated
//! copy reaches past the first byte the parser would refuse.
const std = @import("std");
const zcgltf = @import("../zcgltf.zig");

/// The buffer: three float3 corners, then three u16 indices, little-endian
/// as glTF stores them.
pub const payload: [42]u8 = payload: {
    var bytes: [42]u8 = undefined;
    for ([9]f32{ 0, 0, 0, 1, 0, 0, 0, 1, 0 }, 0..) |value, i|
        std.mem.writeInt(u32, bytes[i * 4 ..][0..4], @bitCast(value), .little); // safe: a float's bits, written as glTF stores them
    for ([3]u16{ 0, 1, 2 }, 0..) |value, i|
        std.mem.writeInt(u16, bytes[36 + i * 2 ..][0..2], value, .little);
    break :payload bytes;
};

/// The name of the file the file-backed document's buffer lives in.
pub const payload_file = "payload.bin";

const data_uri = "\"uri\":\"data:application/octet-stream;base64," ++ base64(&payload) ++ "\"";

/// The triangle, its buffer inline.
pub const triangle = scene("{\"byteLength\":42," ++ data_uri ++ "}");
/// The triangle, its buffer in `payload_file` beside it.
pub const triangle_file = scene("{\"byteLength\":42,\"uri\":\"" ++ payload_file ++ "\"}");
/// The triangle as a GLB, its buffer the bin chunk.
pub const triangle_glb = glb(scene("{\"byteLength\":42}"), &payload);

/// Nodes with a matrix, with TRS and with children, a skin, a camera, a
/// material with a texture, an image and a sampler, a morph target read
/// through a sparse accessor, an animation, and what each extension cgltf
/// parses adds to the document: a light, material variants and their
/// mappings, Draco and meshopt compression and instancing, beside an
/// extension and extras it only keeps.
pub const everything =
    \\{"asset":{"version":"2.0"},"scene":0,"scenes":[{"nodes":[0]}],
    \\"extensions":{"KHR_lights_punctual":{"lights":[{"name":"lamp","type":"spot","spot":{}}]},
    \\"KHR_materials_variants":{"variants":[{"name":"red"},{"name":"blue"}]}},
    \\"nodes":[{"mesh":0,"skin":0,"children":[1],"extensions":{"KHR_lights_punctual":{"light":0},
    \\"EXT_mesh_gpu_instancing":{"attributes":{"TRANSLATION":0}},"VENDOR_kept":{"a":1}}},
    \\{"translation":[1,2,3],"rotation":[0,0,0,1],"scale":[2,2,2],"camera":0},
    \\{"matrix":[1,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}],
    \\"meshes":[{"primitives":[{"attributes":{"POSITION":0},"indices":1,"material":0,
    \\"targets":[{"POSITION":2}],"extensions":{
    \\"KHR_materials_variants":{"mappings":[{"material":0,"variants":[0,1],"extras":{"b":2}}]},
    \\"KHR_draco_mesh_compression":{"bufferView":2,"attributes":{"POSITION":0}}}}],"weights":[0.5]}],
    \\"materials":[{"pbrMetallicRoughness":{"baseColorTexture":{"index":0}},"alphaMode":"MASK"}],
    \\"textures":[{"source":0,"sampler":0}],"images":[{"uri":"missing.png"}],
    \\"samplers":[{"magFilter":9729,"wrapS":33071}],
    \\"cameras":[{"type":"perspective","perspective":{"yfov":1.0,"znear":0.1}}],
    \\"skins":[{"joints":[1,2]}],
    \\"animations":[{"samplers":[{"input":3,"output":0}],
    \\"channels":[{"sampler":0,"target":{"node":1,"path":"translation"}}]}],
    \\"accessors":[{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3"},
    \\{"bufferView":1,"componentType":5123,"count":3,"type":"SCALAR"},
    \\{"bufferView":0,"componentType":5126,"count":3,"type":"VEC3","sparse":{"count":1,
    \\"indices":{"bufferView":1,"componentType":5123},"values":{"bufferView":0,"byteOffset":24}}},
    \\{"bufferView":0,"componentType":5126,"count":3,"type":"SCALAR"}],
    \\"bufferViews":[{"buffer":0,"byteOffset":0,"byteLength":36},{"buffer":0,"byteOffset":36,"byteLength":6},
    \\{"buffer":0,"byteLength":36,"byteStride":12,"extensions":{"EXT_meshopt_compression":{"buffer":0,
    \\"byteLength":42,"byteStride":12,"count":3,"mode":"ATTRIBUTES"}}}],
++ "\"buffers\":[{\"byteLength\":42," ++ data_uri ++ "}]}";

/// Every string, extras and unread extension the parser copies, each where
/// it can be: all that `everything` does not make it allocate.
pub const named = named: {
    const kept = ",\"extras\":{\"a\":1},\"extensions\":{\"VENDOR_a\":{\"b\":2}}";
    const all = "\"name\":\"n\"" ++ kept;
    break :named "{\"asset\":{\"version\":\"2.0\",\"minVersion\":\"2.0\",\"generator\":\"g\",\"copyright\":\"c\"" ++ kept ++ "}," ++
        "\"extensionsUsed\":[\"VENDOR_a\",\"KHR_lights_punctual\"],\"extensionsRequired\":[\"KHR_lights_punctual\"]," ++
        "\"extras\":[1],\"extensions\":{\"VENDOR_a\":{},\"KHR_lights_punctual\":{\"lights\":[{\"type\":\"point\",\"name\":\"l\",\"extras\":1}]}," ++
        "\"KHR_materials_variants\":{\"variants\":[{\"name\":\"v\",\"extras\":1}]}}," ++
        "\"scenes\":[{\"nodes\":[0]," ++ all ++ "}],\"nodes\":[{\"mesh\":0,\"weights\":[1]," ++ all ++ "}]," ++
        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0,\"_OWN\":0},\"targets\":[{\"POSITION\":0}]" ++ kept ++ "}]," ++
        "\"weights\":[1],\"name\":\"m\",\"extras\":{\"targetNames\":[\"t\"]},\"extensions\":{\"VENDOR_a\":{}}}]," ++
        "\"materials\":[{" ++ all ++ "}],\"textures\":[{" ++ all ++ "}],\"samplers\":[{" ++ all ++ "}]," ++
        "\"images\":[{\"uri\":\"a.png\",\"mimeType\":\"image/png\"," ++ all ++ "}],\"skins\":[{\"joints\":[0]," ++ all ++ "}]," ++
        "\"cameras\":[{\"type\":\"perspective\",\"perspective\":{\"yfov\":1,\"znear\":1,\"extras\":1}," ++ all ++ "}," ++
        "{\"type\":\"orthographic\",\"orthographic\":{\"xmag\":1,\"ymag\":1,\"zfar\":2,\"znear\":1,\"extras\":1}}]," ++
        "\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0" ++ kept ++ "}]," ++
        "\"channels\":[{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"weights\"" ++ kept ++ "}}]," ++ all ++ "}]," ++
        "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"VEC3\"," ++ all ++ "}]," ++
        "\"bufferViews\":[{\"buffer\":0,\"byteLength\":4," ++ all ++ "}],\"buffers\":[{\"byteLength\":4,\"uri\":\"b\"," ++ all ++ "}]}";
};

/// The triangle with one byte before its indices, so their view starts at
/// byte 37: glTF 2.0.1 §3.6.2.4 forbids it, and `validate` refuses it.
pub const misaligned = sceneAt(37, "{\"byteLength\":43,\"uri\":\"data:application/octet-stream;base64," ++
    base64(payload[0..36] ++ [_]u8{0} ++ payload[36..]) ++ "\"}");

fn scene(comptime buffer: []const u8) []const u8 {
    return sceneAt(36, buffer);
}

fn sceneAt(comptime index_offset: usize, comptime buffer: []const u8) []const u8 {
    return "{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[{\"mesh\":0}]," ++
        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]," ++
        "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"," ++
        "\"min\":[0,0,0],\"max\":[1,1,0]},{\"bufferView\":1,\"componentType\":5123,\"count\":3,\"type\":\"SCALAR\"}]," ++
        "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":0,\"byteLength\":36}," ++
        std.fmt.comptimePrint("{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":6}}],", .{index_offset}) ++
        "\"buffers\":[" ++ buffer ++ "]}";
}

fn base64(comptime bytes: []const u8) []const u8 {
    comptime {
        const encoder = std.base64.standard.Encoder;
        var text: [encoder.calcSize(bytes.len)]u8 = undefined;
        _ = encoder.encode(&text, bytes);
        const encoded = text;
        return &encoded;
    }
}

/// A GLB container: the header, then the JSON chunk padded with spaces and
/// the bin chunk padded with zeros, each to four bytes (glTF 2.0, 4.4).
fn glb(comptime json: []const u8, comptime bin: []const u8) []const u8 {
    const text = json ++ "   "[0 .. (4 - json.len % 4) % 4];
    const zeros = [_]u8{ 0, 0, 0 };
    const binary = bin ++ zeros[0 .. (4 - bin.len % 4) % 4];
    const total = 12 + 8 + text.len + 8 + binary.len;
    return "glTF" ++ little(2) ++ little(total) ++
        little(text.len) ++ "JSON" ++ text ++
        little(binary.len) ++ "BIN\x00" ++ binary;
}

fn little(comptime value: u32) [4]u8 {
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, value, .little);
    return bytes;
}

test "every seed document parses, loads and validates" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = payload_file, .data = &payload });
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};

    for ([_][]const u8{ triangle, triangle_glb, everything }) |document| {
        const parsed = try zcgltf.parse(&options, .init(document), &failure);
        defer parsed.deinit();
        const data = parsed.data;
        try zcgltf.loadBuffers(data, null, &failure);
        try zcgltf.validate(data, &failure);
        try std.testing.expect(data.buffers.?[0].data != null);
    }
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "doc.gltf", .data = triangle_file });
    const parsed = try zcgltf.parseFile(&options, path, &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try zcgltf.loadBuffers(data, path, &failure);
    try zcgltf.validate(data, &failure);
    var corner: [3]f32 = undefined;
    try std.testing.expect(zcgltf.readFloat(zcgltf.findAccessor(&data.meshes.?[0].primitives.?[0], .position, 0).?, 1, &corner));
    try std.testing.expectEqual([3]f32{ 1, 0, 0 }, corner);
}

test "the misaligned seed is refused, and cgltf reads its odd-addressed indices" {
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(misaligned), &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try zcgltf.loadBuffers(data, null, &failure);
    try std.testing.expectError(error.InvalidGltf, zcgltf.validate(data, &failure));
    // The view is in its buffer, so the readers may run; under the C
    // sanitizer a misaligned load in cgltf stops the test.
    const indices = data.meshes.?[0].primitives.?[0].indices.?;
    for (0..3) |i| try std.testing.expectEqual(i, zcgltf.readIndex(indices, i));
}
