//! What each patch in patches/cgltf changes, seen from C: these call
//! `zcgltf.c` alone, since the idiomatic layer refuses most of it first and
//! a caller of the raw surface has only the patches.
const std = @import("std");
const zcgltf = @import("../zcgltf.zig");
const c = zcgltf.c;

/// `body` is what follows `"asset"` in the document's root object.
fn parsed(comptime body: []const u8) !zcgltf.Document {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&std.testing.allocator);
    var failure: zcgltf.Failure = .{};
    return zcgltf.parse(&options, .init("{\"asset\":{\"version\":\"2.0\"}," ++ body ++ "}"), &failure);
}

/// Gives the document's one buffer the bytes of `payload`.
fn lend(data: *zcgltf.Data, payload: []const u8) void {
    data.buffers.?[0].data = @constCast(payload.ptr); // cgltf only reads it, and frees no buffer marked `.none`
    data.buffers.?[0].data_free_method = .none;
}

/// Four zero floats and two sparse values, 1 at the element `payload[0]`
/// names and 2 at `payload[1]`'s.
const sparse_zeros =
    \\"accessors":[{"componentType":5126,"count":4,"type":"SCALAR","sparse":{"count":2,
    \\"indices":{"bufferView":0,"componentType":5121},"values":{"bufferView":1}}}],
    \\"bufferViews":[{"buffer":0,"byteLength":2},{"buffer":0,"byteOffset":4,"byteLength":8}],
    \\"buffers":[{"byteLength":12}]
;

fn sparsePayload(first: u8, second: u8) [12]u8 {
    return [_]u8{ first, second, 0, 0 } ++ std.mem.toBytes([2]f32{ 1, 2 });
}

test "a channel's output has a value for each key, whatever their product wraps to" {
    const keys = @as(comptime_int, 1) << (@bitSizeOf(usize) - 2);
    inline for (.{ keys + 1, 2, 1 }, .{ .invalid_gltf, .invalid_gltf, .success }) |count, want| {
        const document = try parsed(std.fmt.comptimePrint(
            \\"accessors":[{{"componentType":5126,"count":1,"type":"VEC3"}},{{"componentType":5126,"count":{d},"type":"SCALAR"}},{{"componentType":5126,"count":4,"type":"SCALAR"}}],
            \\"meshes":[{{"primitives":[{{"attributes":{{"POSITION":0}},"targets":[{{"POSITION":0}},{{"POSITION":0}},{{"POSITION":0}},{{"POSITION":0}}]}}]}}],
            \\"nodes":[{{"mesh":0}}],
            \\"animations":[{{"samplers":[{{"input":1,"output":2}}],"channels":[{{"sampler":0,"target":{{"node":0,"path":"weights"}}}}]}}]
        , .{count}));
        defer document.deinit();
        try std.testing.expectEqual(@as(zcgltf.Result, want), c.document.cgltf_validate(document.data));
    }
}

test "a sparse value past the caller's slice is left out, and one past the accessor refuses the read" {
    const document = try parsed(sparse_zeros);
    defer document.deinit();
    const accessor = &document.data.accessors.?[0];

    // Room for elements 0 and 1; the value for element 3 would land in the guard.
    const inside = sparsePayload(1, 3);
    lend(document.data, &inside);
    var out: [6]f32 = @splat(-7);
    try std.testing.expectEqual(@as(usize, 2), c.access.cgltf_accessor_unpack_floats(accessor, &out, 2));
    try std.testing.expectEqualSlices(f32, &.{ 0, 1, -7, -7, -7, -7 }, &out);

    const past = sparsePayload(1, 5);
    lend(document.data, &past);
    out = @splat(-7);
    try std.testing.expectEqual(@as(usize, 0), c.access.cgltf_accessor_unpack_floats(accessor, &out, 4));
    try std.testing.expectEqualSlices(f32, &.{ -7, -7 }, out[4..]);
}

test "sparse values are read tightly packed, whatever the base view's stride" {
    const document = try parsed(
        \\"accessors":[{"bufferView":0,"componentType":5121,"count":2,"type":"SCALAR","sparse":{"count":2,
        \\"indices":{"bufferView":1,"componentType":5121},"values":{"bufferView":2}}}],
        \\"bufferViews":[{"buffer":0,"byteLength":5,"byteStride":4},{"buffer":0,"byteOffset":5,"byteLength":2},{"buffer":0,"byteOffset":7,"byteLength":2}],
        \\"buffers":[{"byteLength":9}]
    );
    defer document.deinit();
    // The base, the indices 0 and 1, the values 8 and 9, and past the
    // buffer what a step of 4 would read.
    lend(document.data, &.{ 1, 0, 0, 0, 1, 0, 1, 8, 9, 0, 0, 77 });
    var out: [2]f32 = undefined;
    try std.testing.expectEqual(@as(usize, 2), c.access.cgltf_accessor_unpack_floats(&document.data.accessors.?[0], &out, 2));
    try std.testing.expectEqualSlices(f32, &.{ 8, 9 }, &out);
}

/// Four positions `stride` bytes apart, the second of them (1, 2, 3), and
/// three sparse ones that end where the buffer does.
fn sparsePositions(comptime stride: comptime_int) type {
    const base = 3 * stride + 12;
    return struct {
        const size = base + 4 + 36;
        const values = [9]f32{ 10, 11, 12, 20, 21, 22, 30, 31, 32 };
        const body = std.fmt.comptimePrint(
            \\"accessors":[{{"bufferView":0,"componentType":5126,"count":4,"type":"VEC3","sparse":{{"count":3,
            \\"indices":{{"bufferView":1,"componentType":5121}},"values":{{"bufferView":2}}}}}}],
            \\"bufferViews":[{{"buffer":0,"byteLength":{d},"byteStride":{d}}},{{"buffer":0,"byteOffset":{d},"byteLength":3}},{{"buffer":0,"byteOffset":{d},"byteLength":36}}],
            \\"buffers":[{{"byteLength":{d}}}]
        , .{ base, stride, base, base + 4, size });

        /// Fills `buffer`, every byte that is no element's 0x7f, and expects
        /// the four positions of it, of a document `validate` accepts.
        fn expectRead(buffer: *[size]u8) !void {
            @memset(buffer, 0x7f);
            for (0..4) |i| buffer[i * stride ..][0..12].* = std.mem.toBytes([3]f32{ 1, 2, 3 });
            buffer[base..][0..3].* = .{ 0, 2, 3 };
            buffer[base + 4 ..][0..36].* = std.mem.toBytes(values);
            const document = try parsed(body);
            defer document.deinit();
            lend(document.data, buffer);
            var failure: zcgltf.Failure = .{};
            try zcgltf.validate(document.data, &failure);
            var out: [12]f32 = undefined;
            try std.testing.expectEqual(@as(usize, 12), c.access.cgltf_accessor_unpack_floats(&document.data.accessors.?[0], &out, 12));
            try std.testing.expectEqualSlices(f32, &.{ 10, 11, 12, 1, 2, 3, 20, 21, 22, 30, 31, 32 }, &out);
        }
    };
}

test "three sparse positions over an interleaved view are the document's, to the last bit" {
    const Positions = sparsePositions(24);
    var buffer: [Positions.size]u8 = undefined;
    try Positions.expectRead(&buffer);
}

test "sparse values that end at the buffer's last byte are read without the byte after it, at the widest stride" {
    const Positions = sparsePositions(252);
    const page = std.heap.pageSize();
    const pages = try std.heap.page_allocator.alignedAlloc(u8, .fromByteUnits(std.heap.page_size_min), 2 * page);
    defer std.heap.page_allocator.free(pages);
    // The buffer ends where a page no access may touch begins.
    const shut = pages[page..];
    try std.process.protectMemory(@alignCast(shut), .{}); // safe: one page past a page's start
    defer std.process.protectMemory(@alignCast(shut), .{ .read = true, .write = true }) catch |e| std.debug.panic("the page stays shut: {t}", .{e}); // safe: as above
    try Positions.expectRead(pages[page - Positions.size ..][0..Positions.size]);
}

test "a span whose end wraps does not pass for one inside its view" {
    const tail = "\"bufferViews\":[{\"buffer\":0,\"byteLength\":12}],\"buffers\":[{\"byteLength\":12}]";
    inline for (.{
        // Each ends inside 12 bytes when its sum or product is taken modulo 2^64.
        "\"accessors\":[{\"bufferView\":0,\"byteOffset\":4611686018427387904,\"componentType\":5126,\"count\":3458764513820540929,\"type\":\"SCALAR\"}]," ++ tail,
        "\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":4611686018427387905,\"type\":\"VEC4\"}]," ++ tail,
        "\"accessors\":[{\"componentType\":5126,\"count\":4,\"type\":\"SCALAR\",\"sparse\":{\"count\":4611686018427387904,\"indices\":{\"bufferView\":0,\"componentType\":5125},\"values\":{\"bufferView\":0}}}]," ++ tail,
        "\"bufferViews\":[{\"buffer\":0,\"byteOffset\":9223372036854775807,\"byteLength\":9223372036854775807},{\"buffer\":0,\"byteOffset\":8,\"byteLength\":8}],\"buffers\":[{\"byteLength\":12}]",
        "\"bufferViews\":[{\"buffer\":0,\"byteLength\":0,\"extensions\":{\"EXT_meshopt_compression\":{\"buffer\":0,\"byteLength\":4,\"byteStride\":4,\"count\":4611686018427387904,\"mode\":\"ATTRIBUTES\"}}}],\"buffers\":[{\"byteLength\":12}]",
    }) |body| {
        const document = try parsed(body);
        defer document.deinit();
        try std.testing.expect(c.document.cgltf_validate(document.data) != .success);
    }
}

test "validate reads no index from a view it has not placed in its buffer" {
    // The indices' view starts a terabyte past its buffer.
    const document = try parsed(
        \\"accessors":[{"componentType":5126,"count":4,"type":"SCALAR","sparse":{"count":2,
        \\"indices":{"bufferView":0,"componentType":5121},"values":{"bufferView":1}}}],
        \\"bufferViews":[{"buffer":0,"byteOffset":1099511627776,"byteLength":2},{"buffer":0,"byteOffset":4,"byteLength":8}],
        \\"buffers":[{"byteLength":12}]
    );
    defer document.deinit();
    const payload = sparsePayload(0, 1);
    lend(document.data, &payload);
    try std.testing.expectEqual(zcgltf.Result.data_too_short, c.document.cgltf_validate(document.data));
}

test "validate reads a decoded view's indices from the view's own bytes" {
    const document = try parsed(sparse_zeros);
    defer document.deinit();
    // The buffer's own indices name no element; the decoded ones do.
    const payload = sparsePayload(9, 9);
    lend(document.data, &payload);
    try std.testing.expectEqual(zcgltf.Result.data_too_short, c.document.cgltf_validate(document.data));
    var indices = [_]u8{ 0, 1 };
    const view = &document.data.buffer_views.?[0];
    view.data = &indices;
    // Not the document's to free.
    defer view.data = null;
    try std.testing.expectEqual(zcgltf.Result.success, c.document.cgltf_validate(document.data));
}

test "indices are unpacked into every size, from a view with a stride too" {
    const document = try parsed(
        \\"accessors":[{"bufferView":0,"componentType":5121,"count":3,"type":"SCALAR"}],
        \\"bufferViews":[{"buffer":0,"byteLength":9,"byteStride":4}],"buffers":[{"byteLength":9}]
    );
    defer document.deinit();
    lend(document.data, &.{ 7, 0, 0, 0, 8, 0, 0, 0, 9 });
    const accessor = &document.data.accessors.?[0];
    inline for (.{ u8, u16, u32, u64 }) |T| {
        var out: [3]T = @splat(0);
        try std.testing.expectEqual(@as(usize, 3), c.access.cgltf_accessor_unpack_indices(accessor, &out, @sizeOf(T), 3));
        try std.testing.expectEqualSlices(T, &.{ 7, 8, 9 }, &out);
    }
    var none: [3]u32 = undefined;
    try std.testing.expectEqual(@as(usize, 0), c.access.cgltf_accessor_unpack_indices(accessor, &none, 3, 3));
}

test "a normalized signed component is never below -1" {
    const document = try parsed(
        \\"accessors":[{"bufferView":0,"componentType":5120,"normalized":true,"count":3,"type":"SCALAR"},
        \\{"bufferView":0,"byteOffset":4,"componentType":5122,"normalized":true,"count":3,"type":"SCALAR"}],
        \\"bufferViews":[{"buffer":0,"byteLength":10}],"buffers":[{"byteLength":10}]
    );
    defer document.deinit();
    const payload = std.mem.toBytes([_]i8{ -128, -127, 127, 0 }) ++ std.mem.toBytes([_]i16{ -32768, -32767, 32767 });
    lend(document.data, &payload);
    for (document.data.accessors.?[0..2]) |*accessor| {
        var out: [3]f32 = undefined;
        try std.testing.expectEqual(@as(usize, 3), c.access.cgltf_accessor_unpack_floats(accessor, &out, 3));
        try std.testing.expectEqualSlices(f32, &.{ -1, -1, 1 }, &out);
    }
}

test "a string's escapes are decoded within it, a surrogate pair to its one character" {
    const cases = [_]struct { in: [:0]const u8, out: []const u8 }{
        .{ .in = "\\\"\\\\\\/\\b\\f\\n\\r\\t", .out = "\"\\/\x08\x0c\n\r\t" },
        .{ .in = "\\u00e9 \\u20AC", .out = "\u{e9} \u{20ac}" },
        .{ .in = "\\ud83d\\uDE00!", .out = "\u{1F600}!" },
        // Half a pair is no character.
        .{ .in = "\\ud83d", .out = "\u{FFFD}" },
        .{ .in = "\\ude00\\ud83dx", .out = "\u{FFFD}\u{FFFD}x" },
        .{ .in = "\\ud83d\\u0041", .out = "\u{FFFD}A" },
        // What is no escape stays.
        .{ .in = "end\\", .out = "end\\" },
        .{ .in = "\\u12", .out = "\\u12" },
        .{ .in = "\\q\\u12zz", .out = "\\q\\u12zz" },
    };
    for (cases) |case| {
        // The text, its terminator, and a guard no decoding may reach.
        var buffer: [48]u8 = @splat('G');
        @memcpy(buffer[0 .. case.in.len + 1], case.in[0 .. case.in.len + 1]);
        const len = c.document.cgltf_decode_string(buffer[0..case.in.len :0]);
        try std.testing.expectEqualStrings(case.out, buffer[0..len]);
        try std.testing.expectEqual(@as(u8, 0), buffer[len]);
        for (buffer[case.in.len + 1 ..]) |guard| try std.testing.expectEqual(@as(u8, 'G'), guard);
    }
}

/// A reader of files that holds one short document and says it is 2 GiB
/// long: jsmn stops at the terminator, so nothing past it is read either way.
fn longFile(_: *const zcgltf.MemoryOptions, _: *const zcgltf.FileOptions, _: [*:0]const u8, size: *zcgltf.Size, data: *?*anyopaque) callconv(.c) zcgltf.Result {
    size.* = 1 << 31;
    data.* = @constCast(@as([:0]const u8, "{\"asset\":{\"version\":\"2.0\"}}").ptr); // cgltf only reads it, and `keepFile` frees nothing
    return .success;
}

fn keepFile(_: *const zcgltf.MemoryOptions, _: *const zcgltf.FileOptions, _: ?*anyopaque) callconv(.c) void {}

test "JSON longer than an int counts is refused" {
    var options = std.mem.zeroes(zcgltf.Options);
    options.file = .{ .read = longFile, .release = keepFile, .user_data = null };
    var out: ?*zcgltf.Data = null;
    defer c.document.cgltf_free(out);
    try std.testing.expectEqual(zcgltf.Result.invalid_json, c.document.cgltf_parse_file(&options, "long.gltf", &out));
}

/// The document as cgltf writes it, from the testing allocator.
fn written(data: *const zcgltf.Data) ![]u8 {
    const options = std.mem.zeroes(zcgltf.Options);
    const needed = c.write.cgltf_write(&options, null, 0, data);
    const text = try std.testing.allocator.alloc(u8, needed);
    errdefer std.testing.allocator.free(text);
    try std.testing.expectEqual(needed, c.write.cgltf_write(&options, text.ptr, text.len, data));
    return text;
}

fn expectWritten(data: *const zcgltf.Data, parts: []const []const u8) !void {
    const text = try written(data);
    defer std.testing.allocator.free(text);
    for (parts) |part| if (std.mem.find(u8, text, part) == null) {
        std.log.err("not written: {s}\nin:\n{s}", .{ part, text });
        return error.NotWritten;
    };
}

test "an offset and a count past an int are written whole" {
    const document = try parsed(
        \\"accessors":[{"bufferView":0,"byteOffset":4294967297,"componentType":5121,"count":2147483648,"type":"SCALAR",
        \\"sparse":{"count":4294967296,"indices":{"bufferView":0,"byteOffset":6442450944,"componentType":5121},"values":{"bufferView":0,"byteOffset":8589934592}}}],
        \\"bufferViews":[{"buffer":0,"byteLength":4}],"buffers":[{"byteLength":4}]
    );
    defer document.deinit();
    try expectWritten(document.data, &.{
        "\"byteOffset\": 4294967297", "\"count\": 2147483648",      "\"count\": 4294967296",
        "\"byteOffset\": 6442450944", "\"byteOffset\": 8589934592",
    });
}

test "the asset's minVersion comes back from what is written" {
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const document = try zcgltf.parse(&options, .init("{\"asset\":{\"version\":\"2.1\",\"minVersion\":\"2.0\"}}"), &failure);
    defer document.deinit();
    const text = try written(document.data);
    defer std.testing.allocator.free(text);
    const again = try zcgltf.parse(&options, .init(text[0 .. text.len - 1]), &failure);
    defer again.deinit();
    try std.testing.expectEqualStrings("2.0", std.mem.span(again.data.asset.min_version orelse return error.Lost));
}

test "a string the caller set is escaped, and one the parser kept is written as it was" {
    const document = try parsed("\"nodes\":[{\"name\":\"a \\\"b\\\" \\u00e9 \\\\n\"},{\"name\":\"b\"}]");
    defer document.deinit();
    const nodes = document.data.nodes.?;
    var name = "say \"hi\"\n\\q \\".*;
    const kept = nodes[1].name;
    nodes[1].name = &name;
    defer nodes[1].name = kept;
    try expectWritten(document.data, &.{
        "\"name\": \"a \\\"b\\\" \\u00e9 \\\\n\"",
        "\"name\": \"say \\\"hi\\\"\\u000a\\\\q \\\\\"",
    });
}

test "a document's own extension names are written, and what the writer used beside them" {
    const document = try parsed(
        \\"extensionsUsed":["VENDOR_new","EXT_mesh_gpu_instancing","KHR_materials_unlit"],"extensionsRequired":["VENDOR_new","KHR_materials_unlit"],
        \\"materials":[{"extensions":{"KHR_materials_unlit":{}}},{"extensions":{"KHR_materials_ior":{"ior":1.4}}}],
        \\"nodes":[{"mesh":0,"extensions":{"EXT_mesh_gpu_instancing":{"attributes":{"TRANSLATION":0}}}}],
        \\"meshes":[{"primitives":[{"attributes":{"POSITION":0}}]}],"accessors":[{"componentType":5126,"count":1,"type":"VEC3"}]
    );
    defer document.deinit();
    const text = try written(document.data);
    defer std.testing.allocator.free(text);
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const again = try zcgltf.parse(&options, .init(text[0 .. text.len - 1]), &failure);
    defer again.deinit();
    try expectNames(&.{ "VENDOR_new", "EXT_mesh_gpu_instancing", "KHR_materials_unlit", "KHR_materials_ior" }, again.data.extensions_used, again.data.extensions_used_count);
    // Instancing was used and not required, and stays so.
    try expectNames(&.{ "VENDOR_new", "KHR_materials_unlit" }, again.data.extensions_required, again.data.extensions_required_count);
}

fn expectNames(expected: []const []const u8, names: anytype, count: usize) !void {
    try std.testing.expectEqual(expected.len, count);
    for (expected, names.?[0..count]) |name, actual| try std.testing.expectEqualStrings(name, std.mem.span(actual orelse return error.Unnamed));
}

test "a float JSON has no number for makes the write return 0" {
    const document = try parsed("\"nodes\":[{\"translation\":[1,2,3]}],\"materials\":[{\"alphaMode\":\"MASK\",\"alphaCutoff\":0.25}]");
    defer document.deinit();
    const options = std.mem.zeroes(zcgltf.Options);
    const data = document.data;
    try expectWritten(data, &.{ "[1, 2, 3]", "0.25" });
    for ([_]*f32{ &data.nodes.?[0].translation[1], &data.materials.?[0].alpha_cutoff }) |value| {
        const finite = value.*;
        for ([_]f32{ std.math.inf(f32), -std.math.inf(f32), std.math.nan(f32) }) |bad| {
            value.* = bad;
            try std.testing.expectEqual(@as(usize, 0), c.write.cgltf_write(&options, null, 0, data));
        }
        value.* = finite;
    }
}

test "the extras are copied inside their destination, whatever its size" {
    const text = "{\"a\":1}";
    const document = try parsed("\"extras\":" ++ text);
    defer document.deinit();
    for (1..text.len + 3) |room| {
        var bytes: [text.len + 4]u8 = @splat(0xa5);
        var size: usize = room;
        try std.testing.expectEqual(zcgltf.Result.success, c.access.cgltf_copy_extras_json(document.data, &document.data.extras, &bytes, &size));
        const held = @min(room - 1, text.len);
        try std.testing.expectEqualStrings(text[0..held], bytes[0..held]);
        try std.testing.expectEqual(@as(u8, 0), bytes[held]);
        for (bytes[room..]) |byte| try std.testing.expectEqual(@as(u8, 0xa5), byte);
    }
    var byte: [1]u8 = .{0xa5};
    var none: usize = 0;
    try std.testing.expectEqual(zcgltf.Result.invalid_options, c.access.cgltf_copy_extras_json(document.data, &document.data.extras, &byte, &none));
}

/// The last size cgltf asked for, of an allocator that has nothing.
const Asked = struct {
    size: ?usize = null,

    fn alloc(user: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
        const asked: *Asked = @ptrCast(@alignCast(user.?)); // safe: the test's own `Asked`
        asked.size = size;
        return null;
    }

    fn free(_: ?*anyopaque, _: ?*anyopaque) callconv(.c) void {}
};

test "tokens whose size no block holds are refused, and never asked for as a smaller one" {
    const token = 32; // jsmntok_t with parent links, on 64 bits; 20 on 32, where 2^32 / 20 of them wrap
    var options = std.mem.zeroes(zcgltf.Options);
    var data: ?*zcgltf.Data = null;
    const text = "{\"asset\":{\"version\":\"2.0\"}}";
    const max = std.math.maxInt(usize);
    for ([_]usize{ max, max / token, max / token + 1, max / 20, max / 2, 8 }) |count| {
        var asked: Asked = .{};
        options.memory = .{ .alloc_func = Asked.alloc, .free_func = Asked.free, .user_data = &asked };
        options.json_token_count = count;
        try std.testing.expectEqual(zcgltf.Result.out_of_memory, c.document.cgltf_parse(&options, text, text.len, &data));
        if (asked.size) |size| try std.testing.expect(size / 16 > count);
    }
}

test "validate climbs over nodes it marks, one number each, and refuses a loop or a mark it cannot have" {
    var counting: @import("shakedown").alloc.Counting = .init(std.testing.allocator);
    const gpa = counting.allocator();
    // 0 is the parent of 1 and 1 of 2; 3 has no parent.
    const document = try parsed("\"nodes\":[{\"children\":[1]},{\"children\":[2]},{},{}]");
    defer document.deinit();
    const data = document.data;
    const memory = data.memory;
    defer data.memory = memory;
    data.memory = zcgltf.memoryOptions(&gpa);
    const before = counting.total_bytes;
    try std.testing.expectEqual(zcgltf.Result.success, c.document.cgltf_validate(data));
    try std.testing.expect(counting.total_bytes - before >= 4 * @sizeOf(usize));
    try std.testing.expect(counting.total_bytes - before < 8 * @sizeOf(usize));
    const nodes = data.nodes.?;
    nodes[0].parent = &nodes[2];
    defer nodes[0].parent = null;
    try std.testing.expectEqual(zcgltf.Result.invalid_gltf, c.document.cgltf_validate(data));
    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
    var asked: Asked = .{};
    data.memory = .{ .alloc_func = Asked.alloc, .free_func = Asked.free, .user_data = &asked };
    try std.testing.expectEqual(zcgltf.Result.out_of_memory, c.document.cgltf_validate(data));
}

test "the extras of a mapping are copied once for all its variants" {
    var counting: @import("shakedown").alloc.Counting = .init(std.testing.allocator);
    const gpa = counting.allocator();
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    // Two mappings of 200 variants, each with a kilobyte of extras.
    const extras: [1000]u8 = @splat('x');
    var text: [1 << 12]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    try w.writeAll("{\"asset\":{\"version\":\"2.0\"},\"materials\":[{}],\"meshes\":[{\"primitives\":[{\"attributes\":{},\"extensions\":{\"KHR_materials_variants\":{\"mappings\":[");
    for (0..2) |mapping| {
        try w.print("{s}{{\"material\":0,\"extras\":\"{d}{s}\",\"variants\":[0", .{ if (mapping == 0) "" else ",", mapping, &extras });
        for (1..200) |_| try w.writeAll(",0");
        try w.writeAll("]}");
    }
    try w.writeAll("]}}}]}]}");
    var failure: zcgltf.Failure = .{};
    const document = try zcgltf.parse(&options, .init(w.buffered()), &failure);
    const mappings = document.data.meshes.?[0].primitives.?[0].mappings.?[0..400];
    for (mappings, 0..) |*mapping, i| {
        const kept = std.mem.span(mapping.extras.data.?);
        try std.testing.expectEqual(extras.len + 3, kept.len);
        try std.testing.expectEqual(@as(u8, if (i < 200) '0' else '1'), kept[1]);
    }
    try std.testing.expect(counting.total_bytes < 200 * extras.len);
    document.deinit();
    try std.testing.expectEqual(@as(usize, 0), counting.live_bytes);
}

test "a size that no usize holds is refused wherever a size is read, and the largest is read" {
    const past = std.fmt.comptimePrint("{d}", .{std.math.maxInt(usize) + 1});
    const largest = std.fmt.comptimePrint("{d}", .{std.math.maxInt(usize)});
    const meshopt = "\"bufferViews\":[{\"buffer\":0,\"extensions\":{\"EXT_meshopt_compression\":{\"";
    const sparse = "\"accessors\":[{\"sparse\":{\"";
    // Each place of a size, with the text that closes what it opened.
    inline for (.{
        .{ "\"buffers\":[{\"byteLength\":", "}]" },
        .{ "\"bufferViews\":[{\"byteLength\":", "}]" },
        .{ "\"bufferViews\":[{\"byteOffset\":", "}]" },
        .{ "\"bufferViews\":[{\"byteStride\":", "}]" },
        .{ meshopt ++ "byteLength\":", "}}}]" },
        .{ meshopt ++ "byteOffset\":", "}}}]" },
        .{ meshopt ++ "byteStride\":", "}}}]" },
        .{ meshopt ++ "count\":", "}}}]" },
        .{ "\"accessors\":[{\"count\":", "}]" },
        .{ "\"accessors\":[{\"byteOffset\":", "}]" },
        .{ sparse ++ "count\":", "}}]" },
        .{ sparse ++ "indices\":{\"byteOffset\":", "}}}]" },
        .{ sparse ++ "values\":{\"byteOffset\":", "}}}]" },
    }) |place| {
        inline for (.{ past, "-1", "99999999999999999999999" }) |size| {
            errdefer std.log.err("{s}{s}", .{ place[0], size });
            if (parsed(place[0] ++ size ++ place[1])) |document| {
                document.deinit();
                return error.Taken;
            } else |err| try std.testing.expectEqual(error.InvalidGltf, err);
        }
    }
    const document = try parsed("\"buffers\":[{\"byteLength\":" ++ largest ++ "},{\"byteLength\":-0}]");
    defer document.deinit();
    try std.testing.expectEqual(std.math.maxInt(usize), document.data.buffers.?[0].size);
    try std.testing.expectEqual(@as(usize, 0), document.data.buffers.?[1].size);
}

test "a parent that is no node of the document is refused, on either side of its nodes" {
    // The document's two nodes in the middle, with a caller's own around them.
    var nodes: [4]zcgltf.Node = @splat(std.mem.zeroes(zcgltf.Node));
    const document = try parsed("\"nodes\":[{},{}]");
    defer document.deinit();
    const data = document.data;
    const own = data.nodes;
    defer data.nodes = own;
    data.nodes = nodes[1..].ptr;
    try std.testing.expectEqual(zcgltf.Result.success, c.document.cgltf_validate(data));
    for ([_]usize{ 0, 3 }) |outside| {
        nodes[1].parent = &nodes[outside];
        try std.testing.expectEqual(zcgltf.Result.invalid_gltf, c.document.cgltf_validate(data));
        var failure: zcgltf.Failure = .{};
        try std.testing.expectError(error.InvalidGltf, zcgltf.validate(data, &failure));
    }
}

test "the entries of mappings are freed once in any order a caller puts them" {
    const body = "\"materials\":[{}],\"meshes\":[{\"primitives\":[{\"attributes\":{},\"extensions\":{\"KHR_materials_variants\":{\"mappings\":[" ++
        "{\"material\":0,\"variants\":[0,1,3],\"extras\":1},{\"material\":0,\"variants\":[2,4],\"extras\":2},{\"material\":0,\"variants\":[5]}]}}}]}]";
    // Every order of the six entries. The allocator of `parsed` fails the
    // test on a copy freed twice and on one never freed.
    for (0..6 * 5 * 4 * 3 * 2) |order| {
        const document = try parsed(body);
        defer document.deinit();
        const mappings = document.data.meshes.?[0].primitives.?[0].mappings.?[0..6];
        var rest = order;
        for (0..mappings.len) |i| {
            const left = mappings.len - i;
            std.mem.swap(@TypeOf(mappings[0]), &mappings[i], &mappings[i + rest % left]);
            rest /= left;
        }
    }
}

test "an index that is negative or no number is refused wherever one is read, and so is a texture without one" {
    const accessor = "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],";
    // Each with room for one index, and what it is of.
    const places = [_][2][]const u8{
        .{ "\"materials\":[{\"normalTexture\":{\"index\":", "}}],\"textures\":[{}]" },
        .{ "\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorTexture\":{\"texCoord\":1,\"index\":", "}}}],\"textures\":[{}]" },
        .{ "\"materials\":[{\"extensions\":{\"KHR_materials_clearcoat\":{\"clearcoatTexture\":{\"index\":", "}}}}],\"textures\":[{}]" },
        .{ "\"textures\":[{\"source\":", "}],\"images\":[{}]" },
        .{ "\"textures\":[{\"sampler\":", "}],\"samplers\":[{}]" },
        .{ "\"nodes\":[{\"mesh\":", "}],\"meshes\":[{\"primitives\":[]}]" },
        .{ "\"nodes\":[{\"skin\":", "}],\"skins\":[{\"joints\":[0]}]" },
        .{ "\"nodes\":[{\"children\":[", "]}]" },
        .{ "\"scenes\":[{}],\"scene\":", "" },
        .{ accessor ++ "\"materials\":[{}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"material\":", "}]}]" },
        .{ accessor ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":", "}}]}]" },
    };
    inline for (places, 0..) |place, i| {
        errdefer std.log.err("place {d}", .{i});
        (try parsed(place[0] ++ "0" ++ place[1])).deinit();
        inline for (.{ "-1", "-2", "1", "null", "true", "\"0\"", "4294967295", "4294967296" }) |index| {
            errdefer std.log.err("index {s}", .{index});
            if (parsed(place[0] ++ index ++ place[1])) |document| {
                document.deinit();
                return error.NotRefused;
            } else |e| try std.testing.expectEqual(error.InvalidGltf, e);
        }
    }
    try std.testing.expectError(error.InvalidGltf, parsed("\"materials\":[{\"normalTexture\":{\"scale\":2}}],\"textures\":[{}]"));
    try std.testing.expectError(error.InvalidGltf, parsed("\"materials\":[{\"normalTexture\":{}}]"));
}

test "cgltf puts a document's integer in an enum only where the enum is open" {
    const header = @embedFile("cgltf.h");
    const open = [_][]const u8{ "(cgltf_filter_type)", "(cgltf_wrap_mode)", "(cgltf_size)", "(int)" };
    try std.testing.expect(@typeInfo(zcgltf.FilterType).@"enum".mode == .nonexhaustive);
    try std.testing.expect(@typeInfo(zcgltf.WrapMode).@"enum".mode == .nonexhaustive);
    var casts: usize = 0;
    var rest: []const u8 = header;
    while (std.mem.find(u8, rest, ")value;")) |at| : (rest = rest[at + 1 ..]) {
        const start = std.mem.findLast(u8, rest[0..at], "(").?;
        const cast = rest[start .. at + 1];
        errdefer std.log.err("{s}", .{cast});
        for (open) |name| {
            if (std.mem.eql(u8, cast, name)) break;
        } else return error.ClosedEnum;
        casts += @intFromBool(std.mem.startsWith(u8, cast, "(cgltf_") and !std.mem.eql(u8, cast, "(cgltf_size)"));
    }
    try std.testing.expectEqual(@as(usize, 4), casts);
}

test "a primitive's indices are held to its vertices as they are read, sparse values in place" {
    // Three vertices, and four indices whose last the sparse part replaces.
    const tail = "\"count\":4,\"componentType\":5121,\"type\":\"SCALAR\",\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":1,\"componentType\":5121},\"values\":{\"bufferView\":2}}}]," ++
        "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}],\"buffers\":[{\"byteLength\":6}]," ++
        "\"bufferViews\":[{\"buffer\":0,\"byteLength\":4},{\"buffer\":0,\"byteOffset\":4,\"byteLength\":1},{\"buffer\":0,\"byteOffset\":5,\"byteLength\":1}]";
    const vertices = "\"accessors\":[{\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"},{";
    const Case = struct { payload: [6]u8, with_base: zcgltf.Result, without: zcgltf.Result };
    for ([_]Case{
        .{ .payload = .{ 0, 1, 2, 0, 3, 1 }, .with_base = .success, .without = .success },
        // The value is past the vertices.
        .{ .payload = .{ 0, 1, 2, 0, 3, 200 }, .with_base = .data_too_short, .without = .data_too_short },
        .{ .payload = .{ 0, 1, 2, 0, 3, 3 }, .with_base = .data_too_short, .without = .data_too_short },
        // The index past them is replaced, and is not.
        .{ .payload = .{ 0, 1, 2, 200, 3, 1 }, .with_base = .success, .without = .success },
        .{ .payload = .{ 0, 1, 200, 0, 3, 1 }, .with_base = .data_too_short, .without = .success },
        .{ .payload = .{ 200, 1, 2, 200, 3, 1 }, .with_base = .data_too_short, .without = .success },
    }, 0..) |case, i| {
        errdefer std.log.err("case {d}", .{i});
        inline for (.{ "\"bufferView\":0,", "" }, .{ case.with_base, case.without }) |base, expected| {
            const document = try parsed(vertices ++ base ++ tail);
            defer document.deinit();
            // Nothing is known of indices that are not loaded.
            try std.testing.expectEqual(zcgltf.Result.success, c.document.cgltf_validate(document.data));
            lend(document.data, &case.payload);
            try std.testing.expectEqual(expected, c.document.cgltf_validate(document.data));
        }
    }
}

test "a sparse part has no more elements than its accessor" {
    inline for (.{ 1, 2, 3 }, .{ .invalid_gltf, .success, .success }) |count, want| {
        const document = try parsed(std.fmt.comptimePrint(
            \\"accessors":[{{"componentType":5126,"count":{d},"type":"SCALAR","sparse":{{"count":2,
            \\"indices":{{"bufferView":0,"componentType":5121}},"values":{{"bufferView":1}}}}}}],
            \\"bufferViews":[{{"buffer":0,"byteLength":2}},{{"buffer":0,"byteOffset":4,"byteLength":8}}],
            \\"buffers":[{{"byteLength":12}}]
        , .{count}));
        defer document.deinit();
        try std.testing.expectEqual(@as(zcgltf.Result, want), c.document.cgltf_validate(document.data));
    }
}

fn noughts(comptime count: usize) *const [count]u8 {
    const text: [count]u8 = @splat('0');
    return &text;
}

/// Not written as JSON has a number, or none at all.
const no_numbers = [_][]const u8{ "null", "true", "\"1\"", "[1]", "01", "-01", "+1", ".5", "1.", "1.e1", "1e", "1e+", "1ex", "1x", "1.5.5", "-", "--1", "0x10", "1-1", "NaN", "nan", "Infinity", "1_000" };

test "an integer is the same one with an exponent or a zero fraction, and any other fraction is refused" {
    const Case = struct { text: []const u8, value: ?usize };
    const zeros = comptime noughts(200);
    const cases = comptime [_]Case{
        .{ .text = "1000", .value = 1000 },
        .{ .text = "1e3", .value = 1000 },
        .{ .text = "1E+3", .value = 1000 },
        .{ .text = "1000.0", .value = 1000 },
        .{ .text = "0.01e5", .value = 1000 },
        .{ .text = "1000000e-3", .value = 1000 },
        .{ .text = "1" ++ zeros ++ "e-197", .value = 1000 },
        .{ .text = "0." ++ zeros ++ "1e204", .value = 1000 },
        .{ .text = "1000." ++ zeros ++ "e0", .value = 1000 },
        .{ .text = "0", .value = 0 },
        .{ .text = "-0.0", .value = 0 },
        .{ .text = "0e99999999999999999999", .value = 0 },
        .{ .text = "2147483647", .value = 2147483647 },
        .{ .text = "2.147483647e9", .value = 2147483647 },
        .{ .text = "1.5", .value = null },
        .{ .text = "-0.5", .value = null },
        .{ .text = "-1", .value = null },
        .{ .text = "1e-1", .value = null },
        .{ .text = "1000." ++ zeros ++ "1", .value = null },
        .{ .text = "1000." ++ noughts(1000) ++ "1", .value = null },
        .{ .text = "1e-99999999999999999999", .value = null },
        .{ .text = "1e99999999999999999999", .value = null },
        .{ .text = "1" ++ zeros, .value = null },
    };
    inline for (cases) |case| {
        errdefer std.log.err("{s}", .{case.text});
        const size = parsed("\"buffers\":[{\"byteLength\":" ++ case.text ++ "}]");
        const int = parsed("\"textures\":[{}],\"materials\":[{\"normalTexture\":{\"index\":0,\"texCoord\":" ++ case.text ++ "}}]");
        if (case.value) |value| {
            const sized = try size;
            defer sized.deinit();
            try std.testing.expectEqual(value, sized.data.buffers.?[0].size);
            const counted = try int;
            defer counted.deinit();
            try std.testing.expectEqual(value, @as(usize, @intCast(counted.data.materials.?[0].normal_texture.texcoord)));
        } else {
            try std.testing.expectError(error.InvalidGltf, size);
            try std.testing.expectError(error.InvalidGltf, int);
        }
    }
    // An index: the eleventh node, and not the second.
    inline for (.{ "1e1", "10.0", "10", "100e-1" }) |text| {
        const document = try parsed("\"nodes\":[{},{},{},{},{},{},{},{},{},{},{\"name\":\"ten\"}],\"scenes\":[{\"nodes\":[" ++ text ++ "]}]");
        defer document.deinit();
        try std.testing.expectEqualStrings("ten", std.mem.span(document.data.scenes.?[0].nodes.?[0].name.?));
    }
    // An `int`, to both its ends.
    inline for (.{ "-2147483648", "-2.147483648e9" }) |text| {
        const document = try parsed("\"samplers\":[{\"wrapT\":" ++ text ++ "}]");
        defer document.deinit();
        try std.testing.expectEqual(std.math.minInt(i32), std.mem.bytesToValue(i32, std.mem.asBytes(&document.data.samplers.?[0].wrap_t)));
    }
    inline for (.{ "-2147483649", "2147483648" }) |text|
        try std.testing.expectError(error.InvalidGltf, parsed("\"samplers\":[{\"wrapT\":" ++ text ++ "}]"));
    const most = std.fmt.comptimePrint("{d}", .{std.math.maxInt(usize)});
    const sized = try parsed("\"buffers\":[{\"byteLength\":" ++ most ++ "},{\"byteLength\":0." ++ most ++ "e" ++ std.fmt.comptimePrint("{d}", .{most.len}) ++ "}]");
    defer sized.deinit();
    for (sized.data.buffers.?[0..2]) |*buffer| try std.testing.expectEqual(std.math.maxInt(usize), buffer.size);
    try std.testing.expectError(error.InvalidGltf, parsed("\"buffers\":[{\"byteLength\":" ++ most ++ "0}]"));
}

test "wherever an integer is read, it is read as JSON has it or refused" {
    const accessor = "\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],";
    // Each with room for one integer, one it takes, and the same otherwise.
    const places = [_][4][]const u8{
        .{ "\"buffers\":[{\"byteLength\":", "}]", "8", "0.8e1" },
        .{ "\"accessors\":[{\"componentType\":5126,\"type\":\"SCALAR\",\"count\":", "}]", "8", "0.8e1" },
        .{ "\"nodes\":[{},{}],\"scenes\":[{\"nodes\":[", "]}]", "1", "1.0" },
        .{ accessor ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"mode\":", "}]}]", "4", "40e-1" },
        .{ "\"accessors\":[{\"count\":1,\"type\":\"SCALAR\",\"componentType\":", "}]", "5126", "5.126e3" },
        .{ "\"buffers\":[{\"byteLength\":1}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":1,\"target\":", "}]", "34962", "34962.0" },
        .{ "\"samplers\":[{\"magFilter\":", "}]", "9728", "9728e0" },
        .{ "\"samplers\":[{\"minFilter\":", "}]", "9728", "9728e0" },
        .{ "\"samplers\":[{\"wrapS\":", "}]", "10497", "10497.0" },
        .{ "\"samplers\":[{\"wrapT\":", "}]", "10497", "10497.0" },
        .{ "\"textures\":[{}],\"materials\":[{\"normalTexture\":{\"index\":0,\"extensions\":{\"KHR_texture_transform\":{\"texCoord\":", "}}}}]", "1", "1.0" },
    };
    inline for (places, 0..) |place, i| {
        errdefer std.log.err("place {d}", .{i});
        inline for (place[2..]) |text| {
            const document = try parsed(place[0] ++ text ++ place[1]);
            defer document.deinit();
            var failure: zcgltf.Failure = .{};
            try zcgltf.validate(document.data, &failure);
        }
        inline for (no_numbers ++ [_][]const u8{ place[2] ++ ".5", place[2] ++ "e-9", "1e30" }) |text| {
            errdefer std.log.err("{s}", .{text});
            if (parsed(place[0] ++ text ++ place[1])) |document| {
                document.deinit();
                return error.NotRefused;
            } else |e| try std.testing.expect(e == error.InvalidGltf or e == error.InvalidJson);
        }
    }
}

fn metallic(number: []const u8) !f32 {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&std.testing.allocator);
    var failure: zcgltf.Failure = .{};
    const json = try std.mem.concat(std.testing.allocator, u8, &.{ "{\"asset\":{\"version\":\"2.0\"},\"materials\":[{\"pbrMetallicRoughness\":{\"metallicFactor\":", number, "}}]}" });
    defer std.testing.allocator.free(json);
    const document = try zcgltf.parse(&options, .init(json), &failure);
    defer document.deinit();
    return document.data.materials.?[0].pbr_metallic_roughness.metallic_factor;
}

test "a number is read whole, whatever its length" {
    const zeros = comptime noughts(900);
    // One and 2^-24 is halfway between two floats, and 2^-53 more between two
    // doubles, of which the upper is the upper float: a digit past 900 zeros
    // decides it.
    const halfway = "1.00000005960464488641292746251565404236316680908203125";
    const cases = comptime [_]struct { []const u8, f32 }{
        .{ "1" ++ noughts(127) ++ "e-127", 1 },
        .{ "0." ++ noughts(130) ++ "25e131", 2.5 },
        .{ zeros[0..1] ++ "." ++ zeros ++ "1e901", 1 },
        .{ "1" ++ zeros ++ "e-900", 1 },
        .{ "-0.0", -0.0 },
        .{ "1e-400", 0 },
        .{ "0e400", 0 },
        .{ "3.4028234663852886e38", std.math.floatMax(f32) },
        // The next double, and past every float, the largest one.
        .{ "3.4028234663852889e38", std.math.floatMax(f32) },
        .{ "3.4028235e38", std.math.floatMax(f32) },
        .{ "-3.4028235e38", -std.math.floatMax(f32) },
        .{ "3.4028236e38", std.math.floatMax(f32) },
        .{ "-3.4028236e38", -std.math.floatMax(f32) },
        .{ "3.5e38", std.math.floatMax(f32) },
        .{ "1e39", std.math.floatMax(f32) },
        .{ "-1e39", -std.math.floatMax(f32) },
        .{ "1e400", std.math.floatMax(f32) },
        .{ "-1e99999999999999999999", -std.math.floatMax(f32) },
        .{ "1e-45", std.math.floatTrueMin(f32) },
        .{ halfway, 1 },
        .{ halfway ++ zeros, 1 },
        .{ halfway ++ zeros ++ "1", 1.00000011920928955078125 },
    };
    for (cases) |case| {
        errdefer std.log.err("{s}", .{case[0]});
        const read = try metallic(case[0]);
        try std.testing.expectEqual(case[1], read);
        try std.testing.expectEqual(std.math.signbit(case[1]), std.math.signbit(read));
    }

    var buffer: [2000]u8 = undefined;
    for (0..2000) |seed| {
        var prng: std.Random.DefaultPrng = .init(seed);
        const random = prng.random();
        const whole = random.intRangeAtMost(usize, 1, if (seed % 4 == 0) 900 else 12);
        const fraction = random.uintAtMost(usize, if (seed % 5 == 0) 900 else 12);
        var w: std.Io.Writer = .fixed(&buffer);
        if (random.boolean()) try w.writeByte('-');
        try w.writeByte(random.intRangeAtMost(u8, '1', '9'));
        for (1..whole) |_| try w.writeByte(random.intRangeAtMost(u8, '0', '9'));
        if (fraction != 0) try w.writeByte('.');
        for (0..fraction) |_| try w.writeByte(random.intRangeAtMost(u8, '0', '9'));
        try w.print("e{d}", .{random.intRangeAtMost(i32, -40, 36) - @as(i32, @intCast(whole))});
        const text = w.buffered();
        errdefer std.log.err("{s}", .{text});
        try std.testing.expectEqual(@as(f32, @floatCast(try std.fmt.parseFloat(f64, text))), try metallic(text));
    }
}

test "a file that says there is no limit with a number past the largest float loads, and holds that float" {
    const document = try parsed(
        \\"cameras":[{"type":"perspective","perspective":{"yfov":1,"znear":1,"zfar":1e39}}],
        \\"extensions":{"KHR_lights_punctual":{"lights":[{"type":"point","range":1.79e308}]}},
        \\"materials":[{"extensions":{"KHR_materials_volume":{"attenuationDistance":1e40}}}]
    );
    defer document.deinit();
    var failure: zcgltf.Failure = .{};
    try zcgltf.validate(document.data, &failure);
    const most = std.math.floatMax(f32);
    try std.testing.expectEqual(most, document.data.cameras.?[0].data.perspective.zfar);
    try std.testing.expectEqual(most, document.data.lights.?[0].range);
    try std.testing.expectEqual(most, document.data.materials.?[0].volume.attenuation_distance);
}

test "what is no number is refused where one is read, and so is what is no boolean" {
    inline for (no_numbers) |text| {
        errdefer std.log.err("{s}", .{text});
        inline for (.{
            .{ "\"materials\":[{\"alphaCutoff\":", "}]" },
            .{ "\"materials\":[{\"pbrMetallicRoughness\":{\"baseColorFactor\":[1,1,", ",1]}}]" },
            .{ "\"cameras\":[{\"type\":\"perspective\",\"perspective\":{\"znear\":1,\"yfov\":", "}}]" },
            .{ "\"nodes\":[{\"translation\":[", ",0,0]}]" },
        }) |place| {
            if (parsed(place[0] ++ text ++ place[1])) |document| {
                document.deinit();
                return error.NotRefused;
            } else |e| try std.testing.expect(e == error.InvalidGltf or e == error.InvalidJson);
        }
    }
    inline for (.{ "true", "false" }, .{ 1, 0 }) |text, value| {
        const document = try parsed("\"materials\":[{\"doubleSided\":" ++ text ++ "}]");
        defer document.deinit();
        try std.testing.expectEqual(@as(zcgltf.Bool32, value), document.data.materials.?[0].double_sided);
    }
    inline for (.{ "1", "0", "null", "\"true\"", "truth", "[true]" }) |text| {
        errdefer std.log.err("{s}", .{text});
        try std.testing.expectError(error.InvalidGltf, parsed("\"materials\":[{\"doubleSided\":" ++ text ++ "}]"));
    }
    // No value of JSON's starts like this one.
    try std.testing.expectError(error.InvalidJson, parsed("\"materials\":[{\"doubleSided\":True}]"));
}

test "a uri with a NUL in its percent-encoding opens no file" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a.bin", .data = "abcd" });
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&std.testing.allocator);
    inline for (.{ "a.bin", "%61.bin", "a.bin%00.png", "a.bin%00", "%00a.bin" }, 0..) |uri, i| {
        errdefer std.log.err("{s}", .{uri});
        const document = try parsed("\"buffers\":[{\"byteLength\":4,\"uri\":\"" ++ uri ++ "\"}]");
        defer document.deinit();
        const expected: zcgltf.Result = if (i < 2) .success else .invalid_gltf;
        try std.testing.expectEqual(expected, c.document.cgltf_load_buffers(&options, document.data, path));
    }
}
