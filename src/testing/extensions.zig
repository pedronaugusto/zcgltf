//! A document with extensions and extras at every object that can hold
//! them, written and parsed again: each extension cgltf does not read comes
//! back with its name and its JSON, each it reads with every value it had,
//! and one on an object cgltf keeps none for is refused before a byte is written.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("../zcgltf.zig");
const roundtrip = @import("roundtrip.zig");
const gen = shakedown.gen;

/// An object that holds extensions: the text of a document up to where its
/// members go, and extensions of it that cgltf reads.
const Holder = struct { text: []const u8, read: []const []const u8 = &.{} };

/// A texture info, and one with every value of a transform; none of them is
/// a default, which the writer leaves out.
const texture = "{\"index\":0,\"texCoord\":1}";
const moved = "{\"index\":0,\"extensions\":{\"KHR_texture_transform\":{\"offset\":[1,2],\"rotation\":0.5,\"scale\":[2,3],\"texCoord\":1}}}";

const holders = [_]Holder{
    .{ .text = "{\"asset\":{\"version\":\"2.0\"" },
    .{ .text = "},\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"VEC3\"" },
    .{ .text = "}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":4", .read = &.{
        "\"EXT_meshopt_compression\":{\"buffer\":0,\"byteOffset\":4,\"byteLength\":8,\"byteStride\":12,\"count\":1,\"mode\":\"ATTRIBUTES\",\"filter\":\"EXPONENTIAL\"}",
    } },
    .{ .text = "}],\"buffers\":[{\"byteLength\":16" },
    .{ .text = "}],\"images\":[{\"uri\":\"a.png\"" },
    .{ .text = "}],\"samplers\":[{\"wrapS\":33071" },
    .{ .text = "}],\"textures\":[{\"sampler\":0", .read = &.{ "\"KHR_texture_basisu\":{\"source\":0}", "\"EXT_texture_webp\":{\"source\":0}" } },
    .{ .text = "}],\"materials\":[{\"doubleSided\":true", .read = &.{
        "\"KHR_materials_unlit\":{}",
        "\"KHR_materials_ior\":{\"ior\":2}",
        "\"KHR_materials_emissive_strength\":{\"emissiveStrength\":2}",
        "\"KHR_materials_clearcoat\":{\"clearcoatFactor\":0.5,\"clearcoatRoughnessFactor\":0.25,\"clearcoatTexture\":" ++ moved ++ ",\"clearcoatRoughnessTexture\":" ++ texture ++ ",\"clearcoatNormalTexture\":{\"index\":0,\"scale\":2}}",
        "\"KHR_materials_dispersion\":{\"dispersion\":2}",
        "\"KHR_materials_anisotropy\":{\"anisotropyStrength\":0.5,\"anisotropyRotation\":0.25,\"anisotropyTexture\":" ++ texture ++ "}",
        "\"KHR_materials_diffuse_transmission\":{\"diffuseTransmissionFactor\":0.5,\"diffuseTransmissionTexture\":" ++ texture ++ ",\"diffuseTransmissionColorFactor\":[0.5,0.25,0.125],\"diffuseTransmissionColorTexture\":" ++ texture ++ "}",
        "\"KHR_materials_iridescence\":{\"iridescenceFactor\":0.5,\"iridescenceIor\":1.5,\"iridescenceThicknessMinimum\":200,\"iridescenceThicknessMaximum\":300,\"iridescenceTexture\":" ++ texture ++ ",\"iridescenceThicknessTexture\":" ++ texture ++ "}",
        "\"KHR_materials_pbrSpecularGlossiness\":{\"diffuseFactor\":[0.5,0.25,0.125,0.75],\"specularFactor\":[0.5,0.25,0.125],\"glossinessFactor\":0.5,\"diffuseTexture\":" ++ texture ++ ",\"specularGlossinessTexture\":" ++ texture ++ "}",
        "\"KHR_materials_sheen\":{\"sheenColorFactor\":[0.5,0.25,0.125],\"sheenRoughnessFactor\":0.5,\"sheenColorTexture\":" ++ texture ++ ",\"sheenRoughnessTexture\":" ++ texture ++ "}",
        "\"KHR_materials_specular\":{\"specularFactor\":0.5,\"specularColorFactor\":[0.5,0.25,0.125],\"specularTexture\":" ++ texture ++ ",\"specularColorTexture\":" ++ texture ++ "}",
        "\"KHR_materials_transmission\":{\"transmissionFactor\":0.5,\"transmissionTexture\":" ++ texture ++ "}",
        "\"KHR_materials_volume\":{\"thicknessFactor\":0.5,\"attenuationDistance\":2,\"attenuationColor\":[0.5,0.25,0.125],\"thicknessTexture\":" ++ texture ++ "}",
    } },
    .{ .text = "}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0}", .read = &.{
        "\"KHR_draco_mesh_compression\":{\"bufferView\":0,\"attributes\":{\"POSITION\":0}}",
        "\"KHR_materials_variants\":{\"mappings\":[{\"material\":0,\"variants\":[0]}]}",
    } },
    .{ .text = "}]" },
    .{ .text = "}],\"nodes\":[{\"mesh\":0", .read = &.{
        "\"KHR_lights_punctual\":{\"light\":0}",
        "\"EXT_mesh_gpu_instancing\":{\"attributes\":{\"TRANSLATION\":0}}",
    } },
    .{ .text = "}],\"scenes\":[{\"nodes\":[0]" },
    .{ .text = "}],\"skins\":[{\"joints\":[0]" },
    .{ .text = "}],\"cameras\":[{\"type\":\"perspective\",\"perspective\":{\"yfov\":1,\"znear\":1}" },
    .{ .text = "}],\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0" },
    .{ .text = "}],\"channels\":[{\"sampler\":0,\"target\":{\"node\":0,\"path\":\"translation\"" },
    .{ .text = "}}]" },
    // The root, whose lights and variants the document always has.
    .{ .text = "}]" },
};

/// What the document holds at each of `holders`, in their order.
fn kept(data: *const zcgltf.Data) [holders.len]Kept {
    const primitive = &data.meshes.?[0].primitives.?[0];
    const animation = &data.animations.?[0];
    return .{
        .of(&data.asset),
        .of(&data.accessors.?[0]),
        .of(&data.buffer_views.?[0]),
        .of(&data.buffers.?[0]),
        .of(&data.images.?[0]),
        .of(&data.samplers.?[0]),
        .of(&data.textures.?[0]),
        .of(&data.materials.?[0]),
        .of(primitive),
        .of(&data.meshes.?[0]),
        .of(&data.nodes.?[0]),
        .of(&data.scenes.?[0]),
        .of(&data.skins.?[0]),
        .of(&data.cameras.?[0]),
        .of(&animation.samplers.?[0]),
        .of(&animation.channels.?[0]),
        .of(animation),
        .{ .extensions = items(data.data_extensions, data.data_extensions_count), .extras = data.extras },
    };
}

const Kept = struct {
    extensions: []const zcgltf.Extension,
    extras: zcgltf.Extras,

    fn of(object: anytype) Kept {
        return .{ .extensions = items(object.extensions, object.extensions_count), .extras = object.extras };
    }
};

fn items(extensions: ?[*]zcgltf.Extension, count: usize) []const zcgltf.Extension {
    return if (extensions) |many| many[0..count] else &.{};
}

/// The most extensions cgltf reads on one of `holders`.
const most_read = most: {
    var most: usize = 0;
    for (holders) |holder| most = @max(most, holder.read.len);
    break :most most;
};

/// What a case puts on one object: which of the extensions cgltf reads,
/// those it does not, as indices into `payloads`, and its extras.
const Drawn = struct {
    read: [most_read]bool,
    unread: []const usize,
    extras: ?[]const u8,
    room: [2]usize,

    fn draw(drawn: *Drawn, s: *shakedown.Source) void {
        for (&drawn.read) |*reads| reads.* = gen.boolean(s);
        const count = gen.intRange(s, usize, 0, drawn.room.len);
        for (drawn.room[0..count]) |*payload| payload.* = gen.intRange(s, usize, 0, payloads.len - 1);
        drawn.unread = drawn.room[0..count];
        drawn.extras = if (gen.boolean(s)) gen.oneOf(s, []const u8, &extras) else null;
    }

    fn write(drawn: *const Drawn, holder: Holder, w: *std.Io.Writer) std.Io.Writer.Error!void {
        var separator: []const u8 = ",\"extensions\":{";
        for (holder.read, 0..) |text, i| if (drawn.read[i]) {
            try w.print("{s}{s}", .{ separator, text });
            separator = ",";
        };
        for (drawn.unread, 0..) |payload, i| {
            try w.print("{s}\"{s}\":{s}", .{ separator, names[i], payloads[payload] });
            separator = ",";
        }
        if (separator.len == 1) try w.writeByte('}');
        if (drawn.extras) |text| try w.print(",\"extras\":{s}", .{text});
    }
};

const names = [_][]const u8{ "VENDOR_a", "VENDOR_\\u00e9" };
const payloads = [_][]const u8{
    "{}",
    "{ \"spaced\" : [ 1.50 , -2e3, null ] }",
    "{\"text\":\"}\\\"],\\\\\",\"extensions\":{\"VENDOR_in\":{}}}",
    "{\"KHR_texture_transform\":{\"extras\":[{}]}}",
};
const extras = [_][]const u8{ "\"text\"", "\"\"", "{\"extensions\":{\"VENDOR_in\":{}}}", "[1,\"]\"]", "1.50", "true", "null" };

fn comesBackWhole(_: void, case: *shakedown.Case) !void {
    var drawn: [holders.len]Drawn = undefined;
    var text: [1 << 15]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    for (&drawn, holders, 0..) |*object, holder, i| {
        object.draw(case.source);
        try w.writeAll(holder.text);
        if (i == holders.len - 1) {
            try w.writeAll(",\"extensions\":{\"KHR_lights_punctual\":{\"lights\":[{\"type\":\"point\"}]},\"KHR_materials_variants\":{\"variants\":[{\"name\":\"v\"}]}");
            for (object.unread, 0..) |payload, k| try w.print(",\"{s}\":{s}", .{ names[k], payloads[payload] });
            try w.writeByte('}');
            if (object.extras) |any| try w.print(",\"extras\":{s}", .{any});
            try w.writeByte('}');
        } else try object.write(holder, &w);
    }
    case.note("{s}", .{w.buffered()});

    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(w.buffered()), &failure);
    defer parsed.deinit();
    const written = try zcgltf.writeAlloc(gpa, &options, parsed.data, &failure);
    defer gpa.free(written);
    case.note("written: {s}", .{written});
    try roundtrip.expectHolds(gpa, w.buffered(), written);

    const again = try zcgltf.parse(&options, .init(written), &failure);
    defer again.deinit();
    for (kept(again.data), &drawn, holders) |object, *of, holder| {
        try std.testing.expectEqual(of.unread.len, object.extensions.len);
        for (object.extensions, of.unread, 0..) |extension, payload, i| {
            try std.testing.expectEqualStrings(names[i], std.mem.span(extension.name.?));
            try std.testing.expectEqualStrings(payloads[payload], std.mem.span(extension.data.?));
        }
        if (of.extras) |any| try std.testing.expectEqualStrings(any, std.mem.span(object.extras.data.?)) else try std.testing.expect(object.extras.data == null);
        for (holder.read, 0..) |read, i| {
            const name = read[0 .. std.mem.findScalar(u8, read, ':').? + 1];
            // Lights and variants are also the root's.
            const roots: usize = if (std.mem.find(u8, name, "lights") != null or std.mem.find(u8, name, "variants") != null) 1 else 0;
            try std.testing.expectEqual(roots + @intFromBool(of.read[i]), std.mem.count(u8, written, name));
        }
    }
    const view = &again.data.buffer_views.?[0];
    if (drawn[2].read[0]) {
        const from = &parsed.data.buffer_views.?[0].meshopt_compression;
        const to = &view.meshopt_compression;
        try std.testing.expectEqual(@as(usize, 0), (try zcgltf.indexOf(again.data, to.buffer.?)).raw());
        inline for (.{ "offset", "size", "stride", "count", "mode", "filter" }) |field|
            try std.testing.expectEqual(@field(from, field), @field(to, field));
    } else try std.testing.expectEqual(@as(zcgltf.c.types.Bool32, 0), view.has_meshopt_compression);

    // What is written of it is what was written of the first.
    const twice = try zcgltf.writeAlloc(gpa, &options, again.data, &failure);
    defer gpa.free(twice);
    try std.testing.expectEqualStrings(written, twice);
}

test "an extension comes back from every object that can hold one, with the JSON it had" {
    try shakedown.check(std.testing.allocator, {}, comesBackWhole, .{});
}

test "an extension cgltf dropped is refused by name, and nothing is written" {
    const extension = "\"extensions\":{\"VENDOR_a\":{}}";
    const documents = [_][]const u8{
        "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\",\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":0,\"componentType\":5121," ++ extension ++ "},\"values\":{\"bufferView\":0}}}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":4}],\"buffers\":[{\"byteLength\":4}]",
        "\"materials\":[{\"pbrMetallicRoughness\":{\"metallicFactor\":0," ++ extension ++ "}}]",
        "\"materials\":[{\"normalTexture\":{\"index\":0," ++ extension ++ "}}],\"textures\":[{}]",
        "\"cameras\":[{\"type\":\"perspective\",\"perspective\":{\"yfov\":1,\"znear\":1," ++ extension ++ "}}]",
        "\"extensions\":{\"KHR_lights_punctual\":{\"lights\":[{\"type\":\"point\"," ++ extension ++ "}]}}",
        "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0}],\"channels\":[{" ++ extension ++ ",\"sampler\":0,\"target\":{\"path\":\"scale\"}}]}]",
    };
    var options = std.mem.zeroes(zcgltf.Options);
    inline for (documents, 0..) |body, i| {
        errdefer std.log.err("document {d}", .{i});
        var failure: zcgltf.Failure = .{};
        const parsed = try zcgltf.parse(&options, .init("{\"asset\":{\"version\":\"2.0\"}," ++ body ++ "}"), &failure);
        defer parsed.deinit();
        try std.testing.expectError(error.ExtensionDropped, zcgltf.writeAlloc(std.testing.allocator, &options, parsed.data, &failure));
        try std.testing.expectEqualSlices(zcgltf.Frame, &.{.{ .call = .write, .rule = .extension_dropped }}, failure.frames());
        try std.testing.expectEqualStrings("VENDOR_a", zcgltf.droppedExtension(parsed.data).?);

        // A caller who takes the document without it says so.
        parsed.data.json = null;
        const written = try zcgltf.writeAlloc(std.testing.allocator, &options, parsed.data, &failure);
        defer std.testing.allocator.free(written);
        try std.testing.expect(std.mem.find(u8, written, "VENDOR_a") == null);
    }
}
