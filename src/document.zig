//! Idiomatic layer: document lifecycle — parse, load, validate, deinit — with
//! `cgltf_result` folded into a Zig error set.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const span = @import("span.zig");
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

/// Resolves every buffer: GLB bin chunk, base64 data URIs, and files
/// relative to `gltf_path` (null forbids file URIs), filling `Buffer.data`.
/// It uses the hooks the document was parsed with, which `deinit` frees by.
/// Upstream allocates a data URI's buffer at the size the document claims
/// before decoding it (cgltf.h:1514, 1325); a claim the URI cannot encode is
/// refused first, as the `IoError` upstream returns after allocating.
pub fn loadBuffers(data: *t.Data, gltf_path: ?[:0]const u8, failure: *Failure) Error!void {
    for (span.of(t.Buffer, data.buffers, data.buffers_count), 0..) |*buffer, i| {
        if (!claimFits(buffer)) return failure_.refuse(failure, .load_buffers, .claim_past_encoding, .buffer(i), error.IoError);
    }
    var options = std.mem.zeroes(t.Options);
    options.memory = data.memory;
    options.file = data.file;
    try check(failure, .load_buffers, c.document.cgltf_load_buffers(&options, data, if (gltf_path) |p| p.ptr else null));
}

/// Whether a buffer's base64 data URI can hold the `byteLength` it claims.
fn claimFits(buffer: *const t.Buffer) bool {
    if (buffer.data != null) return true;
    const uri = std.mem.span(buffer.uri orelse return true);
    if (!std.mem.startsWith(u8, uri, "data:")) return true;
    const comma = std.mem.findScalar(u8, uri, ',') orelse return true;
    if (!std.mem.endsWith(u8, uri[0..comma], ";base64")) return true;
    return !base64Capacity(uri.len - comma - 1).exceeds(buffer.size);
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

/// Structural validation beyond what parsing enforces: accessor alignment,
/// accessor bounds against buffer views, sparse indices, required
/// attributes. A refusal of zcgltf's own names the rule and the accessor;
/// cgltf's names neither, so its frame is cgltf's result, on the document.
pub fn validate(data: *t.Data, failure: *Failure) Error!void {
    try checkAlignment(data, failure);
    try check(failure, .validate, c.document.cgltf_validate(data));
}

/// Refuses, as `InvalidGltf`, an accessor whose offset into its view or
/// buffer, or whose view's stride, is not a multiple of its component size,
/// a sparse part that does not start on such a multiple, and a misaligned
/// vertex attribute: glTF 2.0.1 §3.6.2.4, §5.3.1 and §5.4 forbid them and
/// cgltf_validate checks none.
fn checkAlignment(data: *const t.Data, failure: *Failure) Error!void {
    for (span.of(t.Accessor, data.accessors, data.accessors_count), 0..) |*accessor, i| {
        const size = c.access.cgltf_component_size(accessor.component_type);
        // An invalid component type has no size; cgltf_validate refuses it.
        if (size == 0) continue;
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
    if (size == 0) return true;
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
    const claims = [_]struct { buffers: []const u8, refused: ?failure_.Object }{
        .{ .buffers = six, .refused = null },
        .{ .buffers = seven, .refused = .buffer(0) },
        .{ .buffers = huge, .refused = .buffer(0) },
        // The frame names the buffer that claims too much.
        .{ .buffers = six ++ "," ++ seven, .refused = .buffer(1) },
    };
    for (claims) |claim| {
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
    // Four floats read from an eight-byte view: aligned, and past the view's
    // end, which cgltf_validate reports as too short.
    const parsed = try parse(&options, .init("{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":4,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}],\"buffers\":[{\"byteLength\":8}]}"), &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try std.testing.expectError(error.DataTooShort, validate(data, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .validate, .rule = .data_too_short }}, failure.frames());
}
