//! What a document says against what is written of it, value by value: the
//! JSON it came from is the oracle, so a key the writer misspells, a value
//! it rounds or a list it leaves out is seen without a line for it here.
const std = @import("std");
const zcgltf = @import("../zcgltf.zig");

/// Every value the JSON `source` states is stated by the JSON `written`.
pub fn expectHolds(gpa: std.mem.Allocator, source: []const u8, written: []const u8) !void {
    errdefer std.log.err("written:\n{s}\nof:\n{s}", .{ written, source });
    try compare(gpa, source, written);
}

fn compare(gpa: std.mem.Allocator, source: []const u8, written: []const u8) !void {
    const from = try std.json.parseFromSlice(std.json.Value, gpa, source, .{});
    defer from.deinit();
    const to = try std.json.parseFromSlice(std.json.Value, gpa, written, .{});
    defer to.deinit();
    try holds(from.value, to.value);
}

fn holds(from: std.json.Value, to: std.json.Value) !void {
    switch (from) {
        .object => |object| {
            if (to != .object) return error.Changed;
            var members = object.iterator();
            while (members.next()) |member| {
                try holds(member.value_ptr.*, to.object.get(member.key_ptr.*) orelse return error.Lost);
            }
        },
        .array => |array| {
            if (to != .array or to.array.items.len != array.items.len) return error.Changed;
            for (array.items, to.array.items) |a, b| try holds(a, b);
        },
        .string => |text| if (to != .string or !std.mem.eql(u8, text, to.string)) return error.Changed,
        .float => if (try number(from) != try number(to)) return error.Changed,
        // Whole, whatever it is spelled as: a float near it is another number.
        .integer => |integer| switch (to) {
            .integer => |other| if (other != integer) return error.Changed,
            .float => |float| if (float != @as(f64, @floatFromInt(integer))) return error.Changed,
            else => return error.Changed,
        },
        .bool, .null, .number_string => if (!std.meta.eql(from, to)) return error.Changed,
    }
}

/// A JSON number as cgltf holds it.
fn number(value: std.json.Value) !f32 {
    return switch (value) {
        .integer => |integer| @floatFromInt(integer),
        .float => |float| @floatCast(float),
        else => error.Changed,
    };
}

test expectHolds {
    const gpa = std.testing.allocator;
    const source = "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"d\",\"e\":4294967295}";
    try expectHolds(gpa, source, "{\"e\":4294967295,\"a\":[1.0,1.00000001e-01,{\"b\":true}],\"c\":\"\\u0064\",\"more\":1}");
    const lost = [_][]const u8{ "{\"a\":[1,0.1,{}],\"c\":\"d\",\"e\":4294967295}", "{\"a\":[1,0.1,{\"b\":true}],\"e\":4294967295}" };
    for (lost) |written| try std.testing.expectError(error.Lost, compare(gpa, source, written));
    const changed = [_][]const u8{
        "{\"a\":[1,0.1],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.2,{\"b\":true}],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":false}],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"e\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"d\",\"e\":4294967296}",
        "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"d\",\"e\":4.29496730e+09}",
    };
    for (changed) |written| try std.testing.expectError(error.Changed, compare(gpa, source, written));
}

const head = "{\"asset\":{\"version\":\"2.0\"},";
/// What a channel or a primitive below names.
const accessor = "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],";

/// Documents that say what the writer once lost, one kind each.
const said = [_][]const u8{
    "\"bufferViews\":[{\"buffer\":0,\"byteLength\":4,\"target\":34962},{\"buffer\":0,\"byteLength\":4,\"target\":34963}],\"buffers\":[{\"byteLength\":4}]",
    // Integers a float holds and nine digits do not.
    "\"accessors\":[{\"componentType\":5125,\"count\":1,\"type\":\"VEC2\",\"min\":[1073741952,0],\"max\":[4294966784,3000000000]}]",
    // The largest component there is, which a float makes 2^32.
    "\"accessors\":[{\"componentType\":5125,\"count\":1,\"type\":\"SCALAR\",\"min\":[4294967295],\"max\":[4294967295]}]",
    "\"materials\":[{},{}],\"meshes\":[{\"primitives\":[{\"attributes\":{},\"extensions\":{\"KHR_materials_variants\":{\"mappings\":[" ++
        "{\"material\":0,\"variants\":[0,2],\"extras\":{\"a\":1}},{\"material\":0,\"variants\":[3],\"extras\":{\"a\":1}},{\"material\":1,\"variants\":[1]}]}}}]}]",
    // A path the parser has no name for.
    accessor ++ "\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0,\"interpolation\":\"STEP\"}],\"channels\":[{\"sampler\":0,\"target\":{\"path\":\"pointer\",\"extensions\":{\"KHR_animation_pointer\":{\"pointer\":\"/nodes/0/scale\"}}}}]}]",
};

test "what a document says is said by what is written of it" {
    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    inline for (said) |body| {
        var failure: zcgltf.Failure = .{};
        const parsed = try zcgltf.parse(&options, .init(head ++ body ++ "}"), &failure);
        defer parsed.deinit();
        const written = try zcgltf.writeAlloc(gpa, &options, parsed.data, &failure);
        defer gpa.free(written);
        try expectHolds(gpa, head ++ body ++ "}", written);
    }
}

/// Each value the parser picks by name or number, one it does not know, and
/// the object that holds it.
const unknown = [_]struct { []const u8, zcgltf.Object }{
    .{ accessor ++ "\"meshes\":[{\"primitives\":[{\"mode\":9,\"attributes\":{\"POSITION\":0}}]}]", .mesh(0) },
    .{ "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"VEC5\"}]", .accessor(0) },
    .{ "\"accessors\":[{\"componentType\":5124,\"count\":1,\"type\":\"SCALAR\"}]", .accessor(0) },
    .{ "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\",\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":0,\"componentType\":7},\"values\":{\"bufferView\":0}}}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":4}],\"buffers\":[{\"byteLength\":4}]", .accessor(0) },
    .{ "\"materials\":[{},{\"alphaMode\":\"HASHED\"}]", .material(1) },
    .{ "\"cameras\":[{\"type\":\"fisheye\"}]", .camera(0) },
    .{ "\"extensions\":{\"KHR_lights_punctual\":{\"lights\":[{\"type\":\"area\"}]}}", .light(0) },
    .{ "\"bufferViews\":[{\"buffer\":0,\"byteLength\":4,\"target\":7}],\"buffers\":[{\"byteLength\":4}]", .bufferView(0) },
    .{ compressed("\"mode\":\"NEWER\""), .bufferView(0) },
    .{ compressed("\"mode\":\"ATTRIBUTES\",\"filter\":\"NEWER\""), .bufferView(0) },
    .{ accessor ++ "\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0,\"interpolation\":\"SMOOTH\"}],\"channels\":[]}]", .animation(0) },
    .{ accessor ++ "\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0}],\"channels\":[{\"sampler\":0,\"target\":{\"path\":\"pointer\"}}]}]", .animation(0) },
    .{ channel("\"path\":\"foo\","), .animation(0) },
    .{ channel(""), .animation(0) },
};

/// A channel of `KHR_animation_pointer` whose target says `path`.
fn channel(comptime path: []const u8) []const u8 {
    return accessor ++ "\"animations\":[{\"samplers\":[{\"input\":0,\"output\":0}],\"channels\":[{\"sampler\":0,\"target\":{" ++ path ++ "\"extensions\":{\"KHR_animation_pointer\":{\"pointer\":\"/nodes/0/scale\"}}}}]}]";
}

fn compressed(comptime how: []const u8) []const u8 {
    return "\"bufferViews\":[{\"buffer\":0,\"byteLength\":4,\"extensions\":{\"EXT_meshopt_compression\":{\"buffer\":0,\"byteLength\":4,\"byteStride\":4,\"count\":1," ++ how ++ "}}}],\"buffers\":[{\"byteLength\":4}]";
}

test "a value the parser did not know is refused by the object that holds it, and by the C writer" {
    var options = std.mem.zeroes(zcgltf.Options);
    inline for (unknown, 0..) |case, i| {
        errdefer std.log.err("value {d}", .{i});
        var failure: zcgltf.Failure = .{};
        const parsed = try zcgltf.parse(&options, .init(head ++ case[0] ++ "}"), &failure);
        defer parsed.deinit();
        try std.testing.expectEqual(@as(usize, 0), zcgltf.c.write.cgltf_write(&options, null, 0, parsed.data));
        try std.testing.expectError(error.InvalidGltf, zcgltf.writeAlloc(std.testing.allocator, &options, parsed.data, &failure));
        try std.testing.expectEqualSlices(zcgltf.Frame, &.{.{ .call = .write, .rule = .value_unknown, .object = case[1] }}, failure.frames());
        failure = .{};
        try std.testing.expectError(error.InvalidGltf, zcgltf.validate(parsed.data, &failure));
        // An accessor's have rules of their own.
        try std.testing.expectEqual(case[1], failure.frames()[0].object);
        if (case[1].kind != .accessor) try std.testing.expectEqual(.value_unknown, failure.frames()[0].rule);
    }
}

test "validate refuses a sampler's value glTF does not define, which is written back as it was" {
    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    inline for (.{
        .{ "\"magFilter\":9729,\"minFilter\":9987,\"wrapS\":33071,\"wrapT\":33648", true },
        .{ "\"wrapS\":5", false },
        .{ "\"wrapT\":-1", false },
        .{ "\"minFilter\":5", false },
        .{ "\"magFilter\":5", false },
        // One of the filters, and none a magnification has.
        .{ "\"magFilter\":9987", false },
    }) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        var failure: zcgltf.Failure = .{};
        const parsed = try zcgltf.parse(&options, .init(head ++ "\"samplers\":[{},{" ++ case[0] ++ "}]}"), &failure);
        defer parsed.deinit();
        if (case[1]) try zcgltf.validate(parsed.data, &failure) else {
            try std.testing.expectError(error.InvalidGltf, zcgltf.validate(parsed.data, &failure));
            try std.testing.expectEqualSlices(zcgltf.Frame, &.{.{ .call = .validate, .rule = .value_unknown, .object = .sampler(1) }}, failure.frames());
        }
        const written = try zcgltf.writeAlloc(gpa, &options, parsed.data, &failure);
        defer gpa.free(written);
        const again = try zcgltf.parse(&options, .init(written), &failure);
        defer again.deinit();
        const samplers = .{ &parsed.data.samplers.?[1], &again.data.samplers.?[1] };
        try std.testing.expectEqual(samplers[0].wrap_s, samplers[1].wrap_s);
        try std.testing.expectEqual(samplers[0].wrap_t, samplers[1].wrap_t);
        try std.testing.expectEqual(samplers[0].min_filter, samplers[1].min_filter);
        try std.testing.expectEqual(samplers[0].mag_filter, samplers[1].mag_filter);
    }
}

test "an extension whose list is empty is written nowhere, and neither is its name" {
    const gpa = std.testing.allocator;
    const lists = [_][]const u8{ "KHR_lights_punctual", "KHR_materials_variants", "EXT_mesh_gpu_instancing" };
    const names = "[\"KHR_lights_punctual\",\"KHR_materials_variants\",\"EXT_mesh_gpu_instancing\"";
    const document = head ++ "\"extensionsUsed\":" ++ names ++ ",\"VENDOR_a\"],\"extensionsRequired\":" ++ names ++ "]," ++
        accessor ++ "\"materials\":[{}],\"extensions\":{\"KHR_lights_punctual\":{\"lights\":[{\"type\":\"point\"}]},\"KHR_materials_variants\":{\"variants\":[{\"name\":\"v\"}]}}," ++
        "\"nodes\":[{\"extensions\":{\"EXT_mesh_gpu_instancing\":{\"attributes\":{\"TRANSLATION\":0}}}}]," ++
        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"extensions\":{\"KHR_materials_variants\":{\"mappings\":[{\"material\":0,\"variants\":[0]}]}}}]}]}";
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    // Each of the three emptied or not, in every combination.
    for (0..8) |emptied| {
        const parsed = try zcgltf.parse(&options, .init(document), &failure);
        defer parsed.deinit();
        const data = parsed.data;
        const primitive = &data.meshes.?[0].primitives.?[0];
        const instancing = &data.nodes.?[0].mesh_gpu_instancing;
        const counts = [_]*usize{ &data.lights_count, &data.variants_count, &primitive.mappings_count, &instancing.attributes_count };
        const whole = [_]usize{ 1, 1, 1, 1 };
        const gone = [_]bool{ emptied & 1 != 0, emptied & 2 != 0, emptied & 2 != 0, emptied & 4 != 0 };
        for (counts, gone) |count, empty| if (empty) {
            count.* = 0;
        };
        // What was allocated is freed by its count.
        defer for (counts, whole) |count, all| {
            count.* = all;
        };
        const written = try zcgltf.writeAlloc(gpa, &options, data, &failure);
        defer gpa.free(written);
        errdefer std.log.err("{d}:\n{s}", .{ emptied, written });
        for (lists, 0..) |name, i| {
            const empty = (emptied >> @intCast(i)) & 1 != 0;
            // Used, required, and where it is: twice for the variants.
            const times: usize = if (empty) 0 else if (i == 1) 4 else 3;
            try std.testing.expectEqual(times, std.mem.count(u8, written, name));
        }
        try std.testing.expectEqual(@intFromBool(emptied != 7), std.mem.count(u8, written, "extensionsRequired"));
        try std.testing.expectEqual(@as(usize, 1), std.mem.count(u8, written, "VENDOR_a"));
        const again = try zcgltf.parse(&options, .init(written), &failure);
        again.deinit();
    }
}
