//! One accessor, its views, offsets, counts and strides drawn from the
//! whole range JSON can state, its buffer loaded before `validate`, after
//! it, or with no `validate` at all. A model in 128-bit arithmetic says
//! what lies inside the buffer and what each element holds: `validate`
//! accepts exactly what the model holds, and every reader returns the
//! model's values, writes nothing past the slice it was given, and refuses
//! what the model refuses.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("../zcgltf.zig");
const gen = shakedown.gen;

/// The bytes of the one buffer.
const buffer_len = 96;

const View = struct {
    offset: u64,
    len: u64,
    /// 0 when the document states none.
    stride: u64 = 0,

    fn inBuffer(view: View) bool {
        return @as(u128, view.offset) + view.len <= buffer_len;
    }
};

const Component = enum(u32) {
    i8 = 5120,
    u8 = 5121,
    i16 = 5122,
    u16 = 5123,
    u32 = 5125,
    f32 = 5126,

    fn size(component: Component) u64 {
        return switch (component) {
            .i8, .u8 => 1,
            .i16, .u16 => 2,
            .u32, .f32 => 4,
        };
    }

    fn unsigned(component: Component) bool {
        return switch (component) {
            .u8, .u16, .u32 => true,
            .i8, .i16, .f32 => false,
        };
    }

    /// Whether glTF lets an accessor of these be normalized.
    fn normalizes(component: Component) bool {
        return component.size() < 4;
    }

    /// The value as glTF 2.0.1 §3.11 converts it.
    fn read(component: Component, normalized: bool, bytes: []const u8) f32 {
        const value = component.float(bytes);
        if (!normalized) return value;
        const most: f32 = switch (component) {
            .i8 => 127,
            .u8 => 255,
            .i16 => 32767,
            .u16 => 65535,
            .u32, .f32 => unreachable, // unreachable: `normalizes` is false for them
        };
        return @max(value / most, -1);
    }

    fn float(component: Component, bytes: []const u8) f32 {
        return switch (component) {
            .i8 => @floatFromInt(std.mem.readInt(i8, bytes[0..1], .little)),
            .u8 => @floatFromInt(bytes[0]),
            .i16 => @floatFromInt(std.mem.readInt(i16, bytes[0..2], .little)),
            .u16 => @floatFromInt(std.mem.readInt(u16, bytes[0..2], .little)),
            .u32 => @floatFromInt(std.mem.readInt(u32, bytes[0..4], .little)),
            .f32 => @bitCast(std.mem.readInt(u32, bytes[0..4], .little)), // safe: the four bytes a glTF float is stored in
        };
    }

    /// The value of an unsigned component.
    fn int(component: Component, bytes: []const u8) u32 {
        return switch (component) {
            .u8 => bytes[0],
            .u16 => std.mem.readInt(u16, bytes[0..2], .little),
            .u32 => std.mem.readInt(u32, bytes[0..4], .little),
            .i8, .i16, .f32 => unreachable, // unreachable: the callers ask `unsigned` first
        };
    }
};

const Shape = enum {
    SCALAR,
    VEC2,
    VEC3,
    VEC4,
    MAT2,
    MAT3,
    MAT4,

    fn columns(shape: Shape) u64 {
        return switch (shape) {
            .SCALAR, .VEC2, .VEC3, .VEC4 => 1,
            .MAT2 => 2,
            .MAT3 => 3,
            .MAT4 => 4,
        };
    }

    fn rows(shape: Shape) u64 {
        return switch (shape) {
            .SCALAR => 1,
            .VEC2, .MAT2 => 2,
            .VEC3, .MAT3 => 3,
            .VEC4, .MAT4 => 4,
        };
    }

    fn components(shape: Shape) u64 {
        return shape.columns() * shape.rows();
    }

    /// Bytes from one column to the next: glTF 2.0.1 §3.6.2.4 starts each
    /// column of a matrix on a 4-byte boundary.
    fn columnStride(shape: Shape, component: Component) u64 {
        const column = shape.rows() * component.size();
        return if (shape.columns() == 1) column else std.mem.alignForward(u64, column, 4);
    }

    fn size(shape: Shape, component: Component) u64 {
        return shape.columns() * shape.columnStride(component);
    }
};

const Sparse = struct {
    count: u64,
    indices: Component,
    indices_offset: u64,
    values_offset: u64,
};

const Order = enum { load_then_validate, validate_then_load, load_alone, no_load };

/// What a case draws, and the model over it.
const Drawn = struct {
    bytes: [buffer_len]u8,
    /// The accessor's, the sparse indices' and the sparse values'.
    views: [3]View,
    has_view: bool,
    component: Component,
    normalized: bool,
    shape: Shape,
    offset: u64,
    count: u64,
    sparse: ?Sparse,
    order: Order,

    fn draw(s: *shakedown.Source) Drawn {
        var drawn: Drawn = undefined;
        // Bytes that make small indices of any width, and the least and the
        // most a signed component holds.
        for (&drawn.bytes) |*byte| byte.* = switch (gen.weighted(s, &.{ 8, 5, 2, 1 })) {
            0 => 0,
            1 => gen.intRange(s, u8, 1, 3),
            2 => gen.oneOf(s, u8, &.{ 0x7f, 0x80, 0x81, 0xff }),
            else => gen.int(s, u8),
        };
        drawn.component = gen.enumValue(s, Component);
        drawn.normalized = drawn.component.normalizes() and gen.boolean(s);
        drawn.shape = gen.enumValue(s, Shape);
        const size = drawn.shape.size(drawn.component);
        drawn.has_view = gen.weighted(s, &.{ 7, 1 }) == 0;
        // A case lies inside the buffer but for a number or two, and half of
        // them but for none: any other mix leaves hardly a sparse one to read.
        const wild: Wild = switch (gen.weighted(s, &.{ 4, 3, 1 })) {
            0 => .{ .none, .none },
            1 => .{ gen.enumValue(s, Number), .none },
            else => .{ gen.enumValue(s, Number), gen.enumValue(s, Number) },
        };
        drawn.offset = number(s, wild, .offset, 0, 16);
        drawn.count = number(s, wild, .count, 0, 5);
        const stride: u64 = if (gen.boolean(s)) 0 else size + 4 * gen.intRange(s, u64, 0, 3);
        drawn.views[0] = view(s, wild, .view_offset, .view_len, stride);
        drawn.views[1] = view(s, wild, .indices_view_offset, .indices_view_len, 0);
        drawn.views[2] = view(s, wild, .values_view_offset, .values_view_len, 0);
        drawn.sparse = if (gen.weighted(s, &.{ 1, 2 }) == 1) .{
            // §5.2.1: at least one.
            .count = number(s, wild, .sparse_count, 1, 4),
            .indices = gen.oneOf(s, Component, &.{ .u8, .u16, .u32 }),
            .indices_offset = number(s, wild, .indices_offset, 0, 16),
            .values_offset = number(s, wild, .values_offset, 0, 32),
        } else null;
        drawn.order = gen.enumValue(s, Order);
        return drawn;
    }

    fn view(s: *shakedown.Source, wild: Wild, offset: Number, len: Number, stride: u64) View {
        if (!isWild(wild, offset) and !isWild(wild, len) and gen.weighted(s, &.{ 3, 1 }) == 0) return .{ .offset = 0, .len = buffer_len, .stride = stride };
        return .{ .offset = number(s, wild, offset, 0, 48), .len = number(s, wild, len, 0, buffer_len), .stride = stride };
    }

    fn step(drawn: *const Drawn) u64 {
        const stated = drawn.views[0].stride;
        return if (drawn.has_view and stated != 0) stated else drawn.shape.size(drawn.component);
    }

    /// Whether every span the accessor names is inside its view, and the
    /// view inside the buffer.
    fn inside(drawn: *const Drawn) bool {
        // Counted in components, the elements are a `usize`.
        if (@as(u128, drawn.count) * drawn.shape.components() > std.math.maxInt(usize)) return false;
        const size = drawn.shape.size(drawn.component);
        if (drawn.has_view) {
            const spanned: u128 = if (drawn.count == 0) 0 else @as(u128, drawn.step()) * (drawn.count - 1) + size;
            if (!spanInside(drawn.views[0], drawn.offset, spanned)) return false;
        }
        const sparse = drawn.sparse orelse return true;
        return spanInside(drawn.views[1], sparse.indices_offset, @as(u128, sparse.count) * sparse.indices.size()) and
            spanInside(drawn.views[2], sparse.values_offset, @as(u128, sparse.count) * size);
    }

    fn spanInside(of: View, offset: u64, len: u128) bool {
        return of.inBuffer() and @as(u128, offset) + len <= of.len;
    }

    /// glTF 2.0.1 §3.6.2.4 for the accessor, §5.3.1 for its sparse indices
    /// and §5.4 for its sparse values.
    fn aligned(drawn: *const Drawn) bool {
        const size = drawn.component.size();
        if (drawn.offset % size != 0) return false;
        if (drawn.has_view and (drawn.views[0].offset % size != 0 or drawn.views[0].stride % size != 0)) return false;
        const sparse = drawn.sparse orelse return true;
        return drawn.views[1].offset % sparse.indices.size() == 0 and sparse.indices_offset % sparse.indices.size() == 0 and
            drawn.views[2].offset % size == 0 and sparse.values_offset % size == 0;
    }

    /// glTF 2.0.1 §3.6.2.3: no more sparse elements than elements.
    fn counted(drawn: *const Drawn) bool {
        const sparse = drawn.sparse orelse return true;
        return sparse.count <= drawn.count;
    }

    /// Whether each sparse index names an element of the accessor. Asked
    /// only of what is `inside`.
    fn indexed(drawn: *const Drawn) bool {
        const sparse = drawn.sparse orelse return true;
        for (0..sparse.count) |i| if (drawn.sparseIndex(sparse, i) >= drawn.count) return false;
        return true;
    }

    fn sparseIndex(drawn: *const Drawn, sparse: Sparse, i: u64) u64 {
        return sparse.indices.int(drawn.bytes[drawn.views[1].offset + sparse.indices_offset + i * sparse.indices.size() ..]);
    }

    /// Component `k` of element `index`: the last sparse value given for it,
    /// else the view's, else zero.
    fn value(drawn: *const Drawn, index: u64, k: u64) f32 {
        const at = (k / drawn.shape.rows()) * drawn.shape.columnStride(drawn.component) + (k % drawn.shape.rows()) * drawn.component.size();
        var result: f32 = if (drawn.has_view) drawn.component.read(drawn.normalized, drawn.bytes[drawn.views[0].offset + drawn.offset + index * drawn.step() + at ..]) else 0;
        const sparse = drawn.sparse orelse return result;
        for (0..sparse.count) |i| if (drawn.sparseIndex(sparse, i) == index) {
            result = drawn.component.read(drawn.normalized, drawn.bytes[drawn.views[2].offset + sparse.values_offset + i * drawn.shape.size(drawn.component) + at ..]);
        };
        return result;
    }

    /// Component `k` of element `index` of the view, as an unsigned integer.
    fn uint(drawn: *const Drawn, index: u64, k: u64) u32 {
        return drawn.component.int(drawn.bytes[drawn.views[0].offset + drawn.offset + index * drawn.step() + k * drawn.component.size() ..]);
    }

    fn write(drawn: *const Drawn, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{{\"asset\":{{\"version\":\"2.0\"}},\"accessors\":[{{\"componentType\":{d},\"count\":{d},\"type\":\"{t}\",\"byteOffset\":{d},\"normalized\":{}", .{ @backingInt(drawn.component), drawn.count, drawn.shape, drawn.offset, drawn.normalized });
        if (drawn.has_view) try w.writeAll(",\"bufferView\":0");
        if (drawn.sparse) |sparse| try w.print(",\"sparse\":{{\"count\":{d},\"indices\":{{\"bufferView\":1,\"byteOffset\":{d},\"componentType\":{d}}},\"values\":{{\"bufferView\":2,\"byteOffset\":{d}}}}}", .{ sparse.count, sparse.indices_offset, @backingInt(sparse.indices), sparse.values_offset });
        try w.writeAll("}],\"bufferViews\":[");
        for (drawn.views, 0..) |of, i| {
            if (i != 0) try w.writeByte(',');
            try w.print("{{\"buffer\":0,\"byteOffset\":{d},\"byteLength\":{d}", .{ of.offset, of.len });
            if (of.stride != 0) try w.print(",\"byteStride\":{d}", .{of.stride});
            try w.writeByte('}');
        }
        var text: [std.base64.standard.Encoder.calcSize(buffer_len)]u8 = undefined;
        try w.print("],\"buffers\":[{{\"byteLength\":{d},\"uri\":\"data:application/octet-stream;base64,{s}\"}}]}}", .{ buffer_len, std.base64.standard.Encoder.encode(&text, &drawn.bytes) });
    }
};

/// The numbers a document states of one accessor.
const Number = enum {
    none,
    offset,
    count,
    view_offset,
    view_len,
    indices_view_offset,
    indices_view_len,
    values_view_offset,
    values_view_len,
    sparse_count,
    indices_offset,
    values_offset,
};

/// The numbers a case draws from the whole range.
const Wild = [2]Number;

fn isWild(wild: Wild, which: Number) bool {
    return wild[0] == which or wild[1] == which;
}

/// `which`, in `min` to `max` and as a rule a multiple of 4, unless it is
/// wild.
fn number(s: *shakedown.Source, wild: Wild, which: Number, min: u64, max: u64) u64 {
    if (isWild(wild, which)) return wildNumber(s);
    const any = gen.intRange(s, u64, min, max);
    return if (max < 8 or gen.weighted(s, &.{ 7, 1 }) == 1) any else any / 4 * 4;
}

/// Beside the buffer's end, or beside a power of two near the top of what
/// JSON's integers reach through `atoll`, where a product with an element's
/// size wraps a 64-bit sum.
fn wildNumber(s: *shakedown.Source) u64 {
    return switch (gen.weighted(s, &.{ 2, 4, 1 })) {
        0 => gen.intRange(s, u64, 1, buffer_len + 8),
        1 => (@as(u64, 1) << gen.intRange(s, u6, 58, 62)) + gen.intRange(s, u64, 0, 8),
        else => std.math.maxInt(i64) - gen.intRange(s, u64, 0, 8),
    };
}

/// Floats and integers no document of a case holds, to tell what a reader
/// wrote from what it left.
const unwritten: f32 = @bitCast(@as(u32, 0x7fa5a5a5)); // safe: a signaling NaN's bits, compared as bits alone
const unwritten_int: u8 = 0xa5;

fn readsWhatTheModelHolds(_: void, case: *shakedown.Case) !void {
    const s = case.source;
    const drawn: Drawn = .draw(s);
    var text: [2048]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    try drawn.write(&w);
    case.note("{s}, {t}", .{ w.buffered(), drawn.order });

    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(w.buffered()), &failure);
    defer parsed.deinit();
    const data = parsed.data;

    const inside = drawn.inside();
    const loaded = drawn.order != .no_load;
    if (drawn.order == .load_then_validate or drawn.order == .load_alone) try zcgltf.loadBuffers(data, null, &failure);
    switch (drawn.order) {
        .load_then_validate, .validate_then_load, .no_load => {
            const views_inside = for (drawn.views) |view| {
                if (!view.inBuffer()) break false;
            } else true;
            // The indices can be read only once the buffer is loaded.
            const indexed = !inside or drawn.order != .load_then_validate or drawn.indexed();
            const accepts = inside and views_inside and drawn.aligned() and drawn.counted() and indexed;
            const accepted = if (zcgltf.validate(data, &failure)) |_| true else |_| false;
            try std.testing.expectEqual(accepts, accepted);
        },
        .load_alone => {},
    }
    if (drawn.order == .validate_then_load) try zcgltf.loadBuffers(data, null, &failure);

    const accessor = &data.accessors.?[0];
    case.note("inside {}, loaded {}", .{ inside, loaded });
    for (data.buffer_views.?[0..drawn.views.len], drawn.views) |*view, model| {
        const bytes = zcgltf.bufferViewData(view);
        if (!loaded or !model.inBuffer()) try std.testing.expect(bytes == null) else try std.testing.expectEqualSlices(u8, drawn.bytes[model.offset..][0..model.len], bytes.?);
    }
    const readable = inside and (loaded or !drawn.has_view);
    try readsElement(s, &drawn, accessor, readable);
    try unpacksFloats(s, &drawn, accessor, inside and (loaded or (!drawn.has_view and drawn.sparse == null)));
    inline for (.{ u8, u16, u32, u64 }) |T| try unpacksIndices(T, s, &drawn, accessor, inside and loaded);
}

fn readsElement(s: *shakedown.Source, drawn: *const Drawn, accessor: *const zcgltf.Accessor, readable: bool) !void {
    const index = switch (gen.weighted(s, &.{ 2, 1, 1 })) {
        0 => gen.intRange(s, u64, 0, 8),
        1 => drawn.count -| 1,
        else => wildNumber(s),
    };
    const components = drawn.shape.components();
    const room = gen.intRange(s, usize, 0, 16);
    const reads = readable and drawn.sparse == null and index < drawn.count;

    var floats: [32]f32 = @splat(unwritten);
    const read = zcgltf.readFloat(accessor, index, floats[0..room]);
    try std.testing.expectEqual(reads and room >= components, read);
    if (read) for (floats[0..components], 0..) |got, k| try expectFloat(drawn.value(index, k), got);
    for (floats[room..]) |kept| try expectFloat(unwritten, kept);

    var ints: [32]u32 = @splat(0xa5a5a5a5);
    const integral = drawn.component != .f32 and drawn.shape.columns() == 1;
    const read_ints = zcgltf.readUint(accessor, index, ints[0..room]);
    try std.testing.expectEqual(reads and integral and room >= components, read_ints);
    if (read_ints and drawn.component.unsigned()) for (ints[0..components], 0..) |got, k|
        try std.testing.expectEqual(if (drawn.has_view) drawn.uint(index, k) else 0, got);
    for (ints[room..]) |kept| try std.testing.expectEqual(@as(u32, 0xa5a5a5a5), kept);

    const indexes = reads and drawn.has_view and drawn.shape == .SCALAR and drawn.component.unsigned();
    try std.testing.expectEqual(@as(usize, if (indexes) drawn.uint(index, 0) else 0), zcgltf.readIndex(accessor, index));
}

fn unpacksFloats(s: *shakedown.Source, drawn: *const Drawn, accessor: *const zcgltf.Accessor, readable: bool) !void {
    const components = drawn.shape.components();
    var floats: [160]f32 = @splat(unwritten);
    const room = gen.intRange(s, usize, 0, 128);
    const got = zcgltf.unpackFloats(accessor, floats[0..room]);
    const unpacks = readable and drawn.indexed();
    const elements = if (unpacks) @min(drawn.count, room / components) else 0;
    try std.testing.expectEqual(elements * components, got.len);
    for (got, 0..) |value, i| try expectFloat(drawn.value(i / components, i % components), value);
    for (floats[room..]) |kept| try expectFloat(unwritten, kept);
}

fn unpacksIndices(comptime T: type, s: *shakedown.Source, drawn: *const Drawn, accessor: *const zcgltf.Accessor, readable: bool) !void {
    var ints: [40]T = undefined;
    @memset(std.mem.sliceAsBytes(&ints), unwritten_int);
    const kept: T = @truncate(0xa5a5a5a5a5a5a5a5);
    const room = gen.intRange(s, usize, 0, 32);
    const got = zcgltf.unpackIndices(accessor, T, ints[0..room]);
    const unpacks = readable and drawn.has_view and drawn.sparse == null and drawn.shape == .SCALAR and
        drawn.component.unsigned() and drawn.component.size() <= @sizeOf(T);
    try std.testing.expectEqual(if (unpacks) @min(drawn.count, room) else 0, got.len);
    for (got, 0..) |value, i| try std.testing.expectEqual(@as(T, @intCast(drawn.uint(i, 0))), value);
    for (ints[room..]) |past| try std.testing.expectEqual(kept, past);
}

/// Equal bit for bit, so that a NaN equals itself.
fn expectFloat(expected: f32, actual: f32) !void {
    try std.testing.expectEqual(@as(u32, @bitCast(expected)), @as(u32, @bitCast(actual))); // safe: both floats' bits, compared as bits
}

test "an accessor of any layout is read as the model reads it, or refused" {
    // A fault takes three or four of a case's numbers to be just so, and a
    // case is short: enough of them that every seed meets it.
    try shakedown.check(std.testing.allocator, {}, readsWhatTheModelHolds, .{ .cases = 4096 });
}

/// Every enumerator a document's integers reach, drawn from any integer.
fn holdsItsType(_: void, case: *shakedown.Case) !void {
    var values: [4]i32 = undefined;
    for (&values) |*value| value.* = if (gen.boolean(case.source)) gen.oneOf(case.source, i32, &.{ 0, 9728, 9729, 9984, 9987, 10497, 33071, 33648 }) else gen.int(case.source, i32);
    var text: [256]u8 = undefined;
    const json = try std.mem.print(&text, "{{\"asset\":{{\"version\":\"2.0\"}},\"samplers\":[{{\"magFilter\":{d},\"minFilter\":{d},\"wrapS\":{d},\"wrapT\":{d}}}]}}", .{ values[0], values[1], values[2], values[3] });
    case.note("{s}", .{json});
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(json), &failure);
    defer parsed.deinit();
    const sampler = &parsed.data.samplers.?[0];
    try expectHeld(zcgltf.FilterType, &sampler.mag_filter, values[0]);
    try expectHeld(zcgltf.FilterType, &sampler.min_filter, values[1]);
    try expectHeld(zcgltf.WrapMode, &sampler.wrap_s, values[2]);
    try expectHeld(zcgltf.WrapMode, &sampler.wrap_t, values[3]);
}

/// The integer is one `E` names, or `E` is open and holds any.
fn expectHeld(comptime E: type, at: *const E, stated: i32) !void {
    const raw = std.mem.bytesToValue(c_uint, std.mem.asBytes(at));
    try std.testing.expectEqual(@as(c_uint, @bitCast(stated)), raw); // safe: C's int as the unsigned integer the enum is stored in
    const info = @typeInfo(E).@"enum";
    if (info.mode == .nonexhaustive) return;
    inline for (info.field_values) |value| if (raw == value) return;
    return error.NamesNoValue;
}

test "a sampler holds whatever integer its document states" {
    try shakedown.check(std.testing.allocator, {}, holdsItsType, .{});
}

/// Nodes, their children drawn from any of them, so that some documents'
/// parents go round. cgltf parses those, as long as no node has two
/// parents.
fn climbsOrRefuses(_: void, case: *shakedown.Case) !void {
    const s = case.source;
    const count = gen.intRange(s, usize, 1, 6);
    var parents: [6]?usize = @splat(null);
    for (parents[0..count]) |*parent| parent.* = if (gen.boolean(s)) gen.intRange(s, usize, 0, count - 1) else null;

    var text: [1024]u8 = undefined;
    var w: std.Io.Writer = .fixed(&text);
    try w.writeAll("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[");
    for (0..count) |i| {
        try w.print("{s}{{\"translation\":[1,0,0]", .{if (i == 0) "" else ","});
        var separator: []const u8 = ",\"children\":[";
        for (parents[0..count], 0..) |parent, child| if (parent == i) {
            try w.print("{s}{d}", .{ separator, child });
            separator = ",";
        };
        try w.writeAll(if (separator.len > 1) "}" else "]}");
    }
    try w.writeAll("]}");
    case.note("{s}", .{w.buffered()});

    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(w.buffered()), &failure);
    defer parsed.deinit();
    var any_loops = false;
    for (parsed.data.nodes.?[0..count], 0..) |*node, i| {
        var climbed: usize = 0;
        var at: ?usize = i;
        while (at) |index| : (at = parents[index]) {
            climbed += 1;
            if (climbed > count) break;
        }
        const loops = climbed > count;
        any_loops = any_loops or loops;
        if (loops) {
            try std.testing.expectError(error.NodesLoop, zcgltf.nodeTransformWorld(node));
        } else {
            // One step along x for the node and for each of its ancestors.
            const world = try zcgltf.nodeTransformWorld(node);
            try std.testing.expectEqual(@as(f32, @floatFromInt(climbed)), world[12]);
        }
    }
    const accepted = if (zcgltf.validate(parsed.data, &failure)) |_| true else |_| false;
    try std.testing.expectEqual(!any_loops, accepted);
}

test "nodes whose parents go round are refused, and the others climbed to their root" {
    try shakedown.check(std.testing.allocator, {}, climbsOrRefuses, .{});
}
