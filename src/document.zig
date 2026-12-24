//! Idiomatic layer: document lifecycle — parse, load, validate, deinit — with
//! `cgltf_result` folded into a Zig error set.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const claims = @import("claims.zig");
const index_bounds = @import("index_bounds.zig");
const span = @import("span.zig");
const values = @import("values.zig");
const t = c.types;
const failure_ = @import("failure.zig");
const memory = @import("memory.zig");

pub const Failure = failure_.Failure;

/// The bytes of a glTF or GLB document from outside the program. `parse` is
/// the only way they reach cgltf.
pub const Input = aegis.input.Untrusted([]const u8);

/// `Result` minus `success`, one error per failure enumerator.
pub const Error = failure_.Error;

/// The `Result` -> `Error` fold every wrapper goes through, with the frame
/// it pushes on a refusal.
pub const check = failure_.check;

/// A parsed document, which the caller owns. Borrow `data` freely; it lives
/// until `deinit`.
pub const Document = struct {
    data: *t.Data,

    /// Frees the document and everything it owns, through the memory and
    /// file options it was parsed with.
    pub fn deinit(self: Document) void {
        c.document.cgltf_free(self.data);
    }
};

/// Decoded base64, which the caller owns. Borrow `bytes` freely; they live
/// until `deinit`.
pub const Decoded = struct {
    bytes: []u8,
    /// The hooks the bytes were allocated through, kept so that `deinit`
    /// reaches them whatever the options say by then.
    memory: t.MemoryOptions,

    /// Frees the bytes through the hooks they were allocated with, or
    /// cgltf's own allocator when there were none.
    pub fn deinit(self: Decoded) void {
        memory.freeThrough(&self.memory, self.bytes.ptr);
    }
};

/// Parses an in-memory glTF or GLB (`options.type = .invalid` auto-detects).
/// The document keeps pointers INTO the input's bytes, which must outlive it;
/// release it with `deinit`. JSON of 2 GiB or more is `InvalidJson`: the
/// tokenizer counts in `int`.
pub fn parse(options: *const t.Options, input: Input, failure: *Failure) Error!Document {
    return input.parse(Parsing{ .options = options, .failure = failure }, parseBytes);
}

/// What `parse` hands its parser beside the bytes.
const Parsing = struct { options: *const t.Options, failure: *Failure };

fn parseBytes(parsing: Parsing, bytes: []const u8) Error!Document {
    var out: ?*t.Data = null;
    try check(parsing.failure, .parse, c.document.cgltf_parse(parsing.options, bytes.ptr, bytes.len, &out));
    return .{ .data = out orelse aegis.assert.never("cgltf_parse succeeded without a document") };
}

/// Reads and parses a file through `options.file` — fopen/fread when null;
/// `file.fileOptions()` swaps in the Zig-backed reader. The file's contents
/// are as untrusted as `parse`'s input and reach the same parser.
pub fn parseFile(options: *const t.Options, path: [:0]const u8, failure: *Failure) Error!Document {
    var out: ?*t.Data = null;
    try check(failure, .parse_file, c.document.cgltf_parse_file(options, path.ptr, &out));
    return .{ .data = out orelse aegis.assert.never("cgltf_parse_file succeeded without a document") };
}

/// Resolves every buffer: GLB bin chunk, base64 data URIs, and files relative
/// to `gltf_path` (null forbids file URIs), a URI without its JSON escapes.
/// It uses the hooks the document was parsed with, which `deinit` frees by.
/// A claim the data URI cannot encode is refused before upstream allocates it
/// (cgltf.h:1514, 1325), as the `IoError` it returns afterwards, and a URI
/// that names a file up to a NUL as `InvalidGltf`.
pub fn loadBuffers(data: *t.Data, gltf_path: ?[:0]const u8, failure: *Failure) Error!void {
    for (span.of(t.Buffer, data.buffers, data.buffers_count), 0..) |*buffer, i| {
        if (holdsNul(buffer)) return failure_.refuse(failure, .load_buffers, .uri_holds_nul, .buffer(i), error.InvalidGltf);
        if (!claimFits(buffer)) return failure_.refuse(failure, .load_buffers, .claim_past_encoding, .buffer(i), error.IoError);
    }
    var options = std.mem.zeroes(t.Options);
    options.memory = data.memory;
    options.file = data.file;
    try check(failure, .load_buffers, c.document.cgltf_load_buffers(&options, data, if (gltf_path) |p| p.ptr else null));
}

/// Whether the URI a buffer is to be loaded by has a NUL: one of its
/// characters without the JSON escapes, or in a path a `%00`, whose own
/// characters may be escapes.
fn holdsNul(buffer: *const t.Buffer) bool {
    if (buffer.data != null) return false;
    var rest: []const u8 = std.mem.span(buffer.uri orelse return false);
    const path = !std.mem.startsWith(u8, rest, "data:") and !isEscapedData(rest);
    var last: [3]u8 = @splat(' ');
    while (rest.len != 0) {
        var character: u16 = rest[0];
        var len: usize = 1;
        if (escapedUnit(rest)) |unit| {
            character = unit;
            len = 6;
        } else if (rest.len >= 2 and rest[0] == '\\' and rest[1] != 'u') {
            // `\\` and `\/`; the others stand for no part of `%00`
            character = rest[1];
            len = 2;
        }
        if (character == 0) return true;
        last = .{ last[1], last[2], std.math.cast(u8, character) orelse ' ' };
        if (path and std.mem.eql(u8, &last, "%00")) return true;
        rest = rest[len..];
    }
    return false;
}

/// The UTF-16 unit of the `\uXXXX` that `text` starts with, null where it
/// starts with none.
fn escapedUnit(text: []const u8) ?u16 {
    if (text.len < 6 or !std.mem.startsWith(u8, text, "\\u")) return null;
    var unit: [2]u8 = undefined;
    _ = std.fmt.hexToBytes(&unit, text[2..6]) catch return null;
    return std.mem.readInt(u16, &unit, .big);
}

/// Whether a buffer's base64 data URI can hold the `byteLength` it claims.
fn claimFits(buffer: *const t.Buffer) bool {
    if (buffer.data != null) return true;
    const uri = std.mem.span(buffer.uri orelse return true);
    if (std.mem.findScalar(u8, uri, '\\') != null) return !isEscapedData(uri) or !base64Capacity(uri.len).exceeds(buffer.size);
    if (!std.mem.startsWith(u8, uri, "data:")) return true;
    const comma = std.mem.findScalar(u8, uri, ',') orelse return true;
    if (!std.mem.endsWith(u8, uri[0..comma], ";base64")) return true;
    return !base64Capacity(uri.len - comma - 1).exceeds(buffer.size);
}

/// Whether `uri`, which has escapes, is a data URI without them. Its text is
/// then no longer than `uri`, which bounds what it can encode.
fn isEscapedData(uri: []const u8) bool {
    // Five characters, each six long at most as an escape.
    var start: [30:0]u8 = @splat(0);
    const len = @min(uri.len, start.len);
    @memcpy(start[0..len], uri[0..len]);
    return std.mem.startsWith(u8, decodeString(&start), "data:");
}

/// Decodes base64 into `size` bytes allocated through `options.memory`,
/// refusing a `size` the text cannot encode as `IoError` before allocating.
/// The caller owns the result and releases it with `deinit`, which frees
/// through the hooks `options.memory` held at the call.
pub fn loadBufferBase64(options: *const t.Options, size: usize, base64: [:0]const u8, failure: *Failure) Error!Decoded {
    if (base64Capacity(base64.len).exceeds(size)) return failure_.refuse(failure, .load_buffer_base64, .claim_past_encoding, .none, error.IoError);
    var out: ?*anyopaque = null;
    try check(failure, .load_buffer_base64, c.document.cgltf_load_buffer_base64(options, size, base64.ptr, &out));
    const block = out orelse aegis.assert.never("cgltf_load_buffer_base64 succeeded without a block");
    // cgltf returns a block of exactly `size` bytes
    return .{ .bytes = span.block(block, size), .memory = options.memory };
}

/// The most bytes `len` base64 characters encode: six bits each.
fn base64Capacity(len: usize) aegis.bounded.Limit(usize) {
    return .init(len / 4 * 3 + (len % 4) * 3 / 4);
}

/// Decodes JSON escape sequences in place and returns the decoded prefix
/// (never longer than the input). A surrogate pair decodes to its one
/// character and half a pair to U+FFFD; what is no escape stays as it stands.
pub fn decodeString(string: [:0]u8) []u8 {
    return string[0..c.document.cgltf_decode_string(string.ptr)];
}

/// Decodes percent-encoding in place and returns the decoded prefix.
pub fn decodeUri(uri: [:0]u8) []u8 {
    return uri[0..c.document.cgltf_decode_uri(uri.ptr)];
}

/// Every view inside its buffer, every accessor and its sparse parts inside
/// their views and aligned, required attributes, no node its own ancestor, no
/// value of a list that glTF does not define. zcgltf's own refusals name the
/// rule and the object, cgltf's neither. What indices say is checked once the
/// buffers are loaded; sparse ones that do not strictly increase (glTF 2.0.1
/// §5.2.2) are taken. Allocates through the document's hooks, and frees.
pub fn validate(data: *t.Data, failure: *Failure) Error!void {
    try checkClaims(data, failure);
    if (values.undefinedValue(data)) |object| return failure_.refuse(failure, .validate, .value_unknown, object, error.InvalidGltf);
    try checkAlignment(data, failure);
    const result = c.document.cgltf_validate(data);
    if (result == .data_too_short or result == .invalid_gltf) {
        // cgltf's `invalid_gltf` has other causes, none of them an index
        if (index_bounds.refused(data)) |past| {
            if (result == .data_too_short) if (past) |refusal| return failure_.refuse(failure, .validate, refusal.rule, .accessor(refusal.accessor), error.DataTooShort);
        } else |e| switch (e) {
            error.OutOfMemory => return failure_.refuse(failure, .validate, .out_of_memory, .none, error.OutOfMemory),
            error.Shared => return failure_.refuse(failure, .validate, .sparse_indices_shared, .none, error.InvalidGltf),
        }
    }
    try check(failure, .validate, result);
}

/// Refuses what is not where the document says: `DataTooShort` for a span
/// past what holds it, as cgltf_validate reports it without naming it. And a
/// sparse part of more elements than its accessor: glTF 2.0.1 §3.6.2.3.
fn checkClaims(data: *const t.Data, failure: *Failure) Error!void {
    for (span.of(t.BufferView, data.buffer_views, data.buffer_views_count), 0..) |*view, i| {
        claims.bufferView(view) catch |e| return refuseClaim(failure, e, .bufferView(i));
        if (view.has_meshopt_compression != 0)
            claims.compressedRegion(&view.meshopt_compression) catch |e| return refuseClaim(failure, e, .bufferView(i));
    }
    for (span.of(t.Accessor, data.accessors, data.accessors_count), 0..) |*accessor, i| {
        claims.accessor(accessor) catch |e| return refuseClaim(failure, e, .accessor(i));
        if (accessor.is_sparse != 0 and accessor.sparse.count > accessor.count)
            return failure_.refuse(failure, .validate, .sparse_count_past_accessor, .accessor(i), error.InvalidGltf);
    }
    const nodes = span.of(t.Node, data.nodes, data.nodes_count);
    if (nodes.len == 0) return;
    const passed = memory.numbers(&data.memory, nodes.len) orelse return failure_.refuse(failure, .validate, .out_of_memory, .none, error.OutOfMemory);
    defer memory.freeThrough(&data.memory, passed.ptr);
    if (claims.climb(nodes, passed).loops) |i| return refuseClaim(failure, error.nodes_loop, .node(i));
}

fn refuseClaim(failure: *Failure, refusal: claims.Refusal, object: failure_.Object) Error {
    const e: Error = switch (refusal) {
        error.component_type_invalid, error.type_invalid, error.accessor_count_past_range, error.sparse_indices_type_invalid, error.compressed_size_mismatch, error.nodes_loop => error.InvalidGltf,
        error.accessor_past_view, error.view_past_buffer, error.compressed_region_past_buffer, error.sparse_indices_past_view, error.sparse_values_past_view => error.DataTooShort,
    };
    return failure_.refuse(failure, .validate, claims.rule(refusal), object, e);
}

/// Refuses, as `InvalidGltf`, an accessor whose offset into its view or
/// buffer, or whose view's stride, is not a multiple of its component size,
/// a sparse part that does not start on such a multiple, and a misaligned
/// vertex attribute: glTF 2.0.1 §3.6.2.4, §5.3.1 and §5.4 forbid them and
/// cgltf_validate checks none.
fn checkAlignment(data: *const t.Data, failure: *Failure) Error!void {
    for (span.of(t.Accessor, data.accessors, data.accessors_count), 0..) |*accessor, i| {
        // Not 0: `checkClaims` refused an invalid component type.
        const size = c.access.cgltf_component_size(accessor.component_type);
        const rule: failure_.Rule = misaligned: {
            if (accessor.offset % size != 0) break :misaligned .accessor_offset_misaligned;
            if (accessor.buffer_view) |view| {
                if (view.offset % size != 0) break :misaligned .view_offset_misaligned;
                if (view.stride % size != 0) break :misaligned .view_stride_misaligned;
            }
            if (accessor.is_sparse == 0) continue;
            const sparse = &accessor.sparse;
            const index_size = c.access.cgltf_component_size(sparse.indices_component_type);
            if (!startsOn(index_size, sparse.indices_buffer_view, sparse.indices_byte_offset)) break :misaligned .sparse_indices_misaligned;
            if (!startsOn(size, sparse.values_buffer_view, sparse.values_byte_offset)) break :misaligned .sparse_values_misaligned;
            continue;
        };
        return failure_.refuse(failure, .validate, rule, .accessor(i), error.InvalidGltf);
    }
    for (span.of(t.Mesh, data.meshes, data.meshes_count)) |*mesh| {
        for (span.of(t.Primitive, mesh.primitives, mesh.primitives_count)) |*primitive| {
            try checkVertexAttributes(data, primitive.attributes, primitive.attributes_count, failure);
            for (span.of(t.MorphTarget, primitive.targets, primitive.targets_count)) |*target| try checkVertexAttributes(data, target.attributes, target.attributes_count, failure);
        }
    }
}

/// Whether `offset` into the view, and the view's into its buffer, are
/// multiples of `size`.
fn startsOn(size: usize, view: ?*const t.BufferView, offset: usize) bool {
    return offset % size == 0 and (view orelse return true).offset % size == 0;
}

/// Refuses a vertex attribute whose elements do not each start on a 4-byte
/// boundary in its view, which §3.6.2.4 also requires: its offset, and its
/// stride (the view's, or the element's size when the view sets none).
fn checkVertexAttributes(data: *const t.Data, list: ?[*]t.Attribute, count: usize, failure: *Failure) Error!void {
    for (span.of(t.Attribute, list, count)) |*attribute| {
        const accessor = attribute.data orelse continue;
        if (accessor.buffer_view == null) continue;
        const rule: failure_.Rule = if (accessor.offset % 4 != 0)
            .attribute_offset_misaligned
        else if (accessor.count > 1 and accessor.stride % 4 != 0)
            .attribute_stride_misaligned
        else
            continue;
        // cgltf resolved the attribute's accessor into the document's own.
        return failure_.refuse(failure, .validate, rule, .accessor(c.index.cgltf_accessor_index(data, accessor)), error.InvalidGltf);
    }
}

const test_asset_path = "tests/data/triangle.gltf";

test parse {
    const bytes = try std.Io.Dir.cwd().readFileAlloc(
        std.testing.io,
        test_asset_path,
        std.testing.allocator,
        .limited(1 << 20),
    );
    defer std.testing.allocator.free(bytes);

    var options = std.mem.zeroes(t.Options);
    var failure: Failure = .{};
    const parsed = try parse(&options, .init(bytes), &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try loadBuffers(data, test_asset_path, &failure);
    try validate(data, &failure);
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);

    try std.testing.expectEqual(@as(usize, 1), data.meshes_count);
    try std.testing.expectEqual(@as(usize, 2), data.accessors_count);
    try std.testing.expectEqual(@as(usize, 1), data.buffers_count);
    try std.testing.expect(data.buffers.?[0].data != null);
}

test "parse failures map to the error set, each with its frame" {
    var options = std.mem.zeroes(t.Options);
    var failure: Failure = .{};
    // Auto-detection treats anything without the GLB magic as JSON text, so
    // non-glTF prose fails as JSON rather than as an unknown format.
    try std.testing.expectError(error.InvalidJson, parse(&options, .init("not gltf at all"), &failure));
    try std.testing.expectError(error.DataTooShort, parse(&options, .init(""), &failure));
    try std.testing.expectError(error.FileNotFound, parseFile(&options, "tests/data/no_such_file.gltf", &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{
        .{ .call = .parse, .rule = .invalid_json },
        .{ .call = .parse, .rule = .data_too_short },
        .{ .call = .parse_file, .rule = .file_not_found },
    }, failure.frames());
}

test decodeString {
    var buf = "a\\nb".*;
    try std.testing.expectEqualStrings("a\nb", decodeString(buf[0..4 :0]));
    var uri = "a%20b".*;
    try std.testing.expectEqualStrings("a b", decodeUri(uri[0..5 :0]));
}

test loadBufferBase64 {
    var options = std.mem.zeroes(t.Options);
    var failure: Failure = .{};
    // Eight characters carry 48 bits: six bytes, and not a seventh.
    for ([_][2]usize{ .{ 8, 6 }, .{ 2, 1 }, .{ 3, 2 }, .{ 0, 0 } }) |pair| {
        try std.testing.expect(!base64Capacity(pair[0]).exceeds(pair[1]));
        try std.testing.expect(base64Capacity(pair[0]).exceeds(pair[1] + 1));
    }
    try std.testing.expectError(error.IoError, loadBufferBase64(&options, 7, "emNnbHRm", &failure));
    try std.testing.expectError(error.IoError, loadBufferBase64(&options, std.math.maxInt(usize), "emNnbHRm", &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{
        .{ .call = .load_buffer_base64, .rule = .claim_past_encoding },
        .{ .call = .load_buffer_base64, .rule = .claim_past_encoding },
    }, failure.frames());
    failure.reset();
    const decoded = try loadBufferBase64(&options, 6, "emNnbHRm", &failure);
    defer decoded.deinit();
    try std.testing.expectEqualStrings("zcgltf", decoded.bytes);
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
}

test "decoded bytes are freed through the hooks they were allocated with" {
    // std.testing.allocator fails the test on a leak or a bad free, so the
    // release must reach it after the options stop naming it.
    var options = std.mem.zeroes(t.Options);
    options.memory = memory.memoryOptions(&std.testing.allocator);
    var failure: Failure = .{};
    const decoded = try loadBufferBase64(&options, 6, "emNnbHRm", &failure);
    options.memory = std.mem.zeroes(t.MemoryOptions);
    decoded.deinit();
}

test "a data URI claiming more than it encodes is refused before the claim is allocated" {
    var counting: @import("shakedown").alloc.Counting = .init(std.testing.allocator);
    const gpa = counting.allocator();
    var options = std.mem.zeroes(t.Options);
    options.memory = memory.memoryOptions(&gpa);
    const six = "{\"byteLength\":6,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}";
    const seven = "{\"byteLength\":7,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}";
    const huge = "{\"byteLength\":1099511627776,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}";
    const cases = [_]struct { buffers: []const u8, refused: ?failure_.Object }{
        .{ .buffers = six, .refused = null },
        .{ .buffers = seven, .refused = .buffer(0) },
        .{ .buffers = huge, .refused = .buffer(0) },
        // The frame names the buffer that claims too much.
        .{ .buffers = six ++ "," ++ seven, .refused = .buffer(1) },
    };
    for (cases) |claim| {
        var failure: Failure = .{};
        const json = try std.mem.concat(std.testing.allocator, u8, &.{ "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[", claim.buffers, "]}" });
        defer std.testing.allocator.free(json);
        const parsed = try parse(&options, .init(json), &failure);
        defer parsed.deinit();
        const data = parsed.data;
        const before = counting.total_bytes;
        if (claim.refused) |buffer| {
            try std.testing.expectError(error.IoError, loadBuffers(data, null, &failure));
            try std.testing.expectEqual(before, counting.total_bytes);
            try std.testing.expectEqualSlices(failure_.Frame, &.{
                .{ .call = .load_buffers, .rule = .claim_past_encoding, .object = buffer },
            }, failure.frames());
        } else {
            try loadBuffers(data, null, &failure);
            try std.testing.expectEqualStrings("zcgltf", @as([*]const u8, @ptrCast(data.buffers.?[0].data.?))[0..6]); // safe: the buffer was loaded 6 bytes long
        }
    }
}

test "what lies past what holds it is refused, naming the object" {
    var options = std.mem.zeroes(t.Options);
    const Case = struct { body: []const u8, rule: failure_.Rule, object: failure_.Object, e: Error = error.DataTooShort };
    const buffer = "\"buffers\":[{\"byteLength\":8,\"uri\":\"data:application/octet-stream;base64,AAECAwQFBgc=\"}]";
    // The second view is the last four bytes, 4 to 7; as bytes they name no
    // element of an accessor of four.
    const views = ",\"bufferViews\":[{\"buffer\":0,\"byteLength\":8},{\"buffer\":0,\"byteOffset\":4,\"byteLength\":4}],";
    const float = "\"accessors\":[{\"componentType\":5126,\"type\":\"SCALAR\",\"count\":";
    const cases = [_]Case{
        .{ .body = buffer ++ ",\"bufferViews\":[{\"buffer\":0,\"byteLength\":8},{\"buffer\":0,\"byteOffset\":4,\"byteLength\":5}]", .rule = .view_past_buffer, .object = .bufferView(1) },
        .{ .body = buffer ++ ",\"bufferViews\":[{\"buffer\":0,\"byteLength\":8,\"extensions\":{\"EXT_meshopt_compression\":{\"buffer\":0,\"byteOffset\":4,\"byteLength\":5,\"byteStride\":4,\"count\":2,\"mode\":\"ATTRIBUTES\"}}}]", .rule = .compressed_region_past_buffer, .object = .bufferView(0) },
        .{ .body = buffer ++ views ++ float ++ "2,\"bufferView\":0},{\"componentType\":5126,\"type\":\"SCALAR\",\"count\":2,\"bufferView\":1}]", .rule = .accessor_past_view, .object = .accessor(1) },
        .{ .body = buffer ++ views ++ float ++ "4,\"sparse\":{\"count\":5,\"indices\":{\"bufferView\":1,\"componentType\":5121},\"values\":{\"bufferView\":0}}}]", .rule = .sparse_indices_past_view, .object = .accessor(0) },
        .{ .body = buffer ++ views ++ float ++ "4,\"sparse\":{\"count\":3,\"indices\":{\"bufferView\":0,\"componentType\":5121},\"values\":{\"bufferView\":0}}}]", .rule = .sparse_values_past_view, .object = .accessor(0) },
        .{ .body = buffer ++ views ++ float ++ "4,\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":1,\"componentType\":5121},\"values\":{\"bufferView\":0}}}]", .rule = .sparse_index_past_count, .object = .accessor(0) },
        .{ .body = buffer ++ views ++ float ++ "4},{\"componentType\":5126,\"type\":\"SCALAR\",\"count\":1,\"sparse\":{\"count\":2,\"indices\":{\"bufferView\":0,\"componentType\":5121},\"values\":{\"bufferView\":0}}}]", .rule = .sparse_count_past_accessor, .object = .accessor(1), .e = error.InvalidGltf },
        .{ .body = buffer ++ views ++ float ++ "4},{\"componentType\":5121,\"type\":\"SCALAR\",\"count\":4,\"bufferView\":1}],\"meshes\":[{\"primitives\":[{\"attributes\":{\"POSITION\":0},\"indices\":1}]}]", .rule = .index_past_vertices, .object = .accessor(1) },
        .{ .body = buffer ++ views ++ float ++ "4,\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":0,\"componentType\":5126},\"values\":{\"bufferView\":0}}}]", .rule = .sparse_indices_type_invalid, .object = .accessor(0), .e = error.InvalidGltf },
        .{ .body = "\"accessors\":[{\"componentType\":5124,\"type\":\"SCALAR\",\"count\":1}]", .rule = .component_type_invalid, .object = .accessor(0), .e = error.InvalidGltf },
        .{ .body = "\"accessors\":[{\"componentType\":5126,\"type\":\"VEC5\",\"count\":1}]", .rule = .type_invalid, .object = .accessor(0), .e = error.InvalidGltf },
        .{ .body = "\"accessors\":[{\"componentType\":5126,\"type\":\"MAT4\",\"count\":9223372036854775807}]", .rule = .accessor_count_past_range, .object = .accessor(0), .e = error.InvalidGltf },
        .{ .body = "\"nodes\":[{},{\"children\":[2]},{\"children\":[1]}]", .rule = .nodes_loop, .object = .node(1), .e = error.InvalidGltf },
    };
    for (cases) |case| {
        var failure: Failure = .{};
        const json = try std.mem.concat(std.testing.allocator, u8, &.{ "{\"asset\":{\"version\":\"2.0\"},", case.body, "}" });
        defer std.testing.allocator.free(json);
        const parsed = try parse(&options, .init(json), &failure);
        defer parsed.deinit();
        try loadBuffers(parsed.data, null, &failure);
        try std.testing.expectError(case.e, validate(parsed.data, &failure));
        try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .validate, .rule = case.rule, .object = case.object }}, failure.frames());
    }
}

test "a file whose accessors share their sparse parts is refused where they have more indices than it has bytes" {
    // The indices 0 to 63, then a base of 255 at each, then the values 0.
    var bytes: [192]u8 = @splat(0);
    for (bytes[0..64], 0..) |*byte, i| byte.* = @intCast(i);
    @memset(bytes[64..128], 255);
    var base64: [std.base64.standard.Encoder.calcSize(bytes.len)]u8 = undefined;
    // Three times 64 are the file's 192 bytes, and a fourth is past them.
    for ([_]usize{ 3, 4 }) |sharing| {
        var json: std.Io.Writer.Allocating = .init(std.testing.allocator);
        defer json.deinit();
        const w = &json.writer;
        try w.print("{{\"asset\":{{\"version\":\"2.0\"}},\"buffers\":[{{\"byteLength\":192,\"uri\":\"data:application/octet-stream;base64,{s}\"}}]", .{std.base64.standard.Encoder.encode(&base64, &bytes)});
        try w.writeAll(",\"bufferViews\":[{\"buffer\":0,\"byteLength\":192}],\"accessors\":[{\"componentType\":5126,\"count\":3,\"type\":\"VEC3\"}");
        for (0..sharing) |_| try w.writeAll(",{\"bufferView\":0,\"byteOffset\":64,\"componentType\":5121,\"count\":64,\"type\":\"SCALAR\",\"sparse\":{\"count\":64," ++
            "\"indices\":{\"bufferView\":0,\"componentType\":5121},\"values\":{\"bufferView\":0,\"byteOffset\":128}}}");
        try w.writeAll("],\"meshes\":[{\"primitives\":[");
        for (0..sharing) |i| try w.print("{s}{{\"attributes\":{{\"POSITION\":0}},\"indices\":{d}}}", .{ if (i == 0) "" else ",", i + 1 });
        try w.writeAll("]}]}");

        var options = std.mem.zeroes(t.Options);
        var failure: Failure = .{};
        const parsed = try parse(&options, .init(json.written()), &failure);
        defer parsed.deinit();
        try loadBuffers(parsed.data, null, &failure);
        if (sharing == 3) {
            try validate(parsed.data, &failure);
        } else {
            try std.testing.expectError(error.InvalidGltf, validate(parsed.data, &failure));
            try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .validate, .rule = .sparse_indices_shared }}, failure.frames());
        }
    }
}

test "an accessor misaligned for its component type is refused before cgltf reads it" {
    var options = std.mem.zeroes(t.Options);
    const tail = "\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}],\"buffers\":[{\"byteLength\":8}]}";
    const short = "{\"bufferView\":0,\"byteOffset\":2,\"componentType\":5123,\"count\":1,\"type\":\"SCALAR\"}";
    const documents = [_]struct { json: []const u8, refused: ?failure_.Frame }{
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[" ++ short ++ "]," ++ tail, .refused = null },
        // The second accessor, a u16 one byte into its view.
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[" ++ short ++ ",{\"bufferView\":0,\"byteOffset\":1,\"componentType\":5123,\"count\":1,\"type\":\"SCALAR\"}]," ++ tail, .refused = .{ .call = .validate, .rule = .accessor_offset_misaligned, .object = .accessor(1) } },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":2,\"byteLength\":4}],\"buffers\":[{\"byteLength\":8}]}", .refused = .{ .call = .validate, .rule = .view_offset_misaligned, .object = .accessor(0) } },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8,\"byteStride\":6}],\"buffers\":[{\"byteLength\":8}]}", .refused = .{ .call = .validate, .rule = .view_stride_misaligned, .object = .accessor(0) } },
        // §5.3.1 and §5.4: sparse u16 indices at byte 1, and float values in a view at byte 2.
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\",\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":0,\"byteOffset\":1,\"componentType\":5123},\"values\":{\"bufferView\":0}}}]," ++ tail, .refused = .{ .call = .validate, .rule = .sparse_indices_misaligned, .object = .accessor(0) } },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\",\"sparse\":{\"count\":1,\"indices\":{\"bufferView\":0,\"componentType\":5123},\"values\":{\"bufferView\":0}}}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":2,\"byteLength\":6}],\"buffers\":[{\"byteLength\":8}]}", .refused = .{ .call = .validate, .rule = .sparse_values_misaligned, .object = .accessor(0) } },
    };
    for (documents) |document| {
        var failure: Failure = .{};
        const parsed = try parse(&options, .init(document.json), &failure);
        defer parsed.deinit();
        const data = parsed.data;
        if (document.refused) |frame| {
            try std.testing.expectError(error.InvalidGltf, validate(data, &failure));
            try std.testing.expectEqualSlices(failure_.Frame, &.{frame}, failure.frames());
        } else try validate(data, &failure);
    }
}

test "a vertex attribute whose elements are not 4-byte aligned is refused" {
    var options = std.mem.zeroes(t.Options);
    const head = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":12}],";
    const color = "{\"bufferView\":0,\"componentType\":5121,\"normalized\":true,\"count\":2,\"type\":\"VEC3\"";
    const documents = [_]struct { json: []const u8, refused: ?failure_.Frame }{
        // Three-byte colors, each element padded to four by the stride.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0}}]}],\"accessors\":[" ++ color ++ "}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8,\"byteStride\":4}]}", .refused = null },
        // The same, tightly packed: the second element starts at byte 3.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0}}]}],\"accessors\":[" ++ color ++ "}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":6}]}", .refused = .{ .call = .validate, .rule = .attribute_stride_misaligned, .object = .accessor(0) } },
        // Aligned for its u16 components, not to four.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"TEXCOORD_0\":0}}]}],\"accessors\":[{\"bufferView\":0,\"byteOffset\":2,\"componentType\":5123,\"normalized\":true,\"count\":1,\"type\":\"VEC2\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}]}", .refused = .{ .call = .validate, .rule = .attribute_offset_misaligned, .object = .accessor(0) } },
        // A morph target's attribute, the second accessor, two bytes into its view.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0},\"targets\":[{\"COLOR_0\":1}]}]}],\"accessors\":[" ++ color ++ "}," ++ color ++ ",\"byteOffset\":2}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":12,\"byteStride\":4}]}", .refused = .{ .call = .validate, .rule = .attribute_offset_misaligned, .object = .accessor(1) } },
    };
    for (documents) |document| {
        var failure: Failure = .{};
        const parsed = try parse(&options, .init(document.json), &failure);
        defer parsed.deinit();
        const data = parsed.data;
        if (document.refused) |frame| {
            try std.testing.expectError(error.InvalidGltf, validate(data, &failure));
            try std.testing.expectEqualSlices(failure_.Frame, &.{frame}, failure.frames());
        } else try validate(data, &failure);
    }
}

test "a refusal of cgltf_validate's own has its frame" {
    var options = std.mem.zeroes(t.Options);
    var failure: Failure = .{};
    // A primitive with no attribute, which only cgltf_validate looks for.
    const parsed = try parse(&options, .init("{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{\"primitives\":[{\"attributes\":{}}]}]}"), &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try std.testing.expectError(error.InvalidGltf, validate(data, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .validate, .rule = .invalid_gltf }}, failure.frames());
}

test "a buffer's uri is taken without the escapes JSON has it in" {
    const bytes = [_]u8{ 0xff, 0xff, 0xff, 1, 2, 3 };
    const Case = struct { uri: []const u8, len: usize = bytes.len, refused: ?Error = null, rule: ?failure_.Rule = null };
    for ([_]Case{
        .{ .uri = "a b/c.bin" },
        .{ .uri = "a\\u0020b\\/c.bin" },
        .{ .uri = "a%20b\\/c\\u002ebin" },
        .{ .uri = "data:application\\/octet-stream;base64,\\/\\/\\/\\/AQID" },
        .{ .uri = "\\u0064\\u0061\\u0074\\u0061\\u003a;base64,////AQID" },
        .{ .uri = "a b/c.bin\\u0000.png", .refused = error.InvalidGltf, .rule = .uri_holds_nul },
        .{ .uri = "a%20b/c.bin%00.png", .refused = error.InvalidGltf, .rule = .uri_holds_nul },
        .{ .uri = "a%20b/c.bin%%00", .refused = error.InvalidGltf, .rule = .uri_holds_nul },
        .{ .uri = "a%20b\\/c.bin\\u00250\\u0030", .refused = error.InvalidGltf, .rule = .uri_holds_nul },
        // What is no NUL: `%2500` is a percent sign and two zeros.
        .{ .uri = "a b/c.bin%2500", .refused = error.FileNotFound, .rule = .file_not_found },
        .{ .uri = "data:%00;base64,////AQID" },
        .{ .uri = "data:\\u0000;base64,////AQID", .refused = error.InvalidGltf, .rule = .uri_holds_nul },
        .{ .uri = "none\\/c.bin", .refused = error.FileNotFound },
        .{ .uri = "http:\\/\\/c.bin", .refused = error.UnknownFormat },
        // Refused before cgltf allocates it.
        .{ .uri = "\\u0064\\u0061\\u0074\\u0061\\u003a;base64,////AQID", .len = 1 << 40, .refused = error.IoError },
    }) |case| {
        errdefer std.log.err("{s}", .{case.uri});
        var tmp = std.testing.tmpDir(.{});
        defer tmp.cleanup();
        try tmp.dir.createDirPath(std.testing.io, "a b");
        try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "a b/c.bin", .data = &bytes });
        const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
        defer std.testing.allocator.free(path);
        const json = try std.testing.allocator.print("{{\"asset\":{{\"version\":\"2.0\"}},\"buffers\":[{{\"byteLength\":{d},\"uri\":\"{s}\"}}]}}", .{ case.len, case.uri });
        defer std.testing.allocator.free(json);
        var options = std.mem.zeroes(t.Options);
        options.memory = memory.memoryOptions(&std.testing.allocator);
        var failure: Failure = .{};
        const parsed = try parse(&options, .init(json), &failure);
        defer parsed.deinit();
        if (case.refused) |refused| {
            try std.testing.expectError(refused, loadBuffers(parsed.data, path, &failure));
            if (case.rule) |rule| try std.testing.expectEqualDeep(
                failure_.Frame{ .call = .load_buffers, .rule = rule, .object = if (rule == .uri_holds_nul) .buffer(0) else .none },
                failure.frames()[0],
            );
        } else {
            try loadBuffers(parsed.data, path, &failure);
            const buffer = &parsed.data.buffers.?[0];
            try std.testing.expectEqualSlices(u8, &bytes, @as([*]const u8, @ptrCast(buffer.data.?))[0..bytes.len]); // safe: loaded 6 bytes long
        }
    }
}
