//! Idiomatic layer: document lifecycle — parse, load, validate, free — with
//! `cgltf_result` folded into a Zig error set.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const t = c.types;

/// The bytes of a glTF or GLB document from outside the program. `parse` is
/// the only way they reach cgltf.
pub const Input = aegis.input.Untrusted([]const u8);

/// `Result` minus `success`, one error per failure enumerator.
pub const Error = error{
    DataTooShort,
    UnknownFormat,
    InvalidJson,
    InvalidGltf,
    InvalidOptions,
    FileNotFound,
    IoError,
    OutOfMemory,
    LegacyGltf,
};

/// The `Result` -> `Error` fold every wrapper goes through.
pub fn check(result: t.Result) Error!void {
    return switch (result) {
        .success => {},
        .data_too_short => error.DataTooShort,
        .unknown_format => error.UnknownFormat,
        .invalid_json => error.InvalidJson,
        .invalid_gltf => error.InvalidGltf,
        .invalid_options => error.InvalidOptions,
        .file_not_found => error.FileNotFound,
        .io_error => error.IoError,
        .out_of_memory => error.OutOfMemory,
        .legacy_gltf => error.LegacyGltf,
        // The sentinel, which no upstream return site produces. Mapped to an
        // error rather than `unreachable` so that if a future upstream ever
        // does return it, the caller sees a failure instead of undefined
        // behaviour in release builds.
        .max_enum => error.InvalidGltf,
    };
}

/// Parses an in-memory glTF or GLB (`options.type = .invalid` auto-detects).
/// The document keeps pointers INTO the input's bytes, which must outlive it;
/// free with `free`.
pub fn parse(options: *const t.Options, input: Input) Error!*t.Data {
    return input.parse(options, parseBytes);
}

fn parseBytes(options: *const t.Options, bytes: []const u8) Error!*t.Data {
    var out: ?*t.Data = null;
    try check(c.document.cgltf_parse(options, bytes.ptr, bytes.len, &out));
    return out orelse aegis.assert.never("cgltf_parse succeeded without a document");
}

/// Reads and parses a file through `options.file` — fopen/fread when null;
/// `file.fileOptions()` swaps in the Zig-backed reader. The file's contents
/// are as untrusted as `parse`'s input and reach the same parser.
pub fn parseFile(options: *const t.Options, path: [:0]const u8) Error!*t.Data {
    var out: ?*t.Data = null;
    try check(c.document.cgltf_parse_file(options, path.ptr, &out));
    return out orelse aegis.assert.never("cgltf_parse_file succeeded without a document");
}

/// Resolves every buffer: GLB bin chunk, base64 data URIs, and files
/// relative to `gltf_path` (null forbids file URIs), filling `Buffer.data`.
/// Upstream allocates a data URI's buffer at the size the document claims
/// before decoding it (cgltf.h:1514, 1325); a claim the URI cannot encode is
/// refused first, as the `IoError` upstream returns after allocating.
pub fn loadBuffers(options: *const t.Options, data: *t.Data, gltf_path: ?[:0]const u8) Error!void {
    const buffers: []const t.Buffer = if (data.buffers) |many| many[0..data.buffers_count] else &.{};
    for (buffers) |*buffer| try claimFits(buffer);
    try check(c.document.cgltf_load_buffers(options, data, if (gltf_path) |p| p.ptr else null));
}

/// Whether a buffer's base64 data URI can hold the `byteLength` it claims.
fn claimFits(buffer: *const t.Buffer) Error!void {
    if (buffer.data != null) return;
    const uri = std.mem.span(buffer.uri orelse return);
    if (!std.mem.startsWith(u8, uri, "data:")) return;
    const comma = std.mem.findScalar(u8, uri, ',') orelse return;
    if (!std.mem.endsWith(u8, uri[0..comma], ";base64")) return;
    base64Capacity(uri.len - comma - 1).check(buffer.size) catch return error.IoError;
}

/// Decodes base64 into `size` bytes allocated through `options.memory`,
/// refusing a `size` the text cannot encode as `IoError` before allocating.
/// The caller owns the result and MUST release it with
/// `memory.freeThrough(&options.memory, buf.ptr)`, never with the
/// `std.mem.Allocator`: `memoryOptions` returns a pointer past its header.
pub fn loadBufferBase64(options: *const t.Options, size: usize, base64: [:0]const u8) Error![]u8 {
    base64Capacity(base64.len).check(size) catch return error.IoError;
    var out: ?*anyopaque = null;
    try check(c.document.cgltf_load_buffer_base64(options, size, base64.ptr, &out));
    const block = out orelse aegis.assert.never("cgltf_load_buffer_base64 succeeded without a block");
    return @as([*]u8, @ptrCast(block))[0..size]; // aegis: no-danger: cgltf returns a block of exactly `size` bytes
}

/// The most bytes `len` base64 characters encode: six bits each.
fn base64Capacity(len: usize) aegis.bounded.Limit(usize) {
    return .init(len / 4 * 3 + (len % 4) * 3 / 4);
}

/// Decodes JSON escape sequences in place and returns the decoded prefix
/// (never longer than the input).
pub fn decodeString(string: [:0]u8) []u8 {
    return string[0..c.document.cgltf_decode_string(string.ptr)];
}

/// Decodes percent-encoding in place and returns the decoded prefix.
pub fn decodeUri(uri: [:0]u8) []u8 {
    return uri[0..c.document.cgltf_decode_uri(uri.ptr)];
}

/// Structural validation beyond what parsing enforces: accessor alignment,
/// accessor bounds against buffer views, sparse indices, required
/// attributes.
pub fn validate(data: *t.Data) Error!void {
    try checkAlignment(data);
    try check(c.document.cgltf_validate(data));
}

/// Refuses, as `InvalidGltf`, an accessor whose offset into its view or
/// buffer, or whose view's stride, is not a multiple of its component size,
/// and a misaligned vertex attribute: glTF 2.0.1 §3.6.2.4 forbids both and
/// cgltf_validate checks neither.
fn checkAlignment(data: *const t.Data) Error!void {
    const accessors = if (data.accessors) |list| list[0..data.accessors_count] else &.{};
    for (accessors) |*accessor| {
        const size = c.access.cgltf_component_size(accessor.component_type);
        // An invalid component type has no size; cgltf_validate refuses it.
        if (size == 0) continue;
        if (accessor.offset % size != 0) return error.InvalidGltf;
        const view = accessor.buffer_view orelse continue;
        if (view.offset % size != 0 or view.stride % size != 0) return error.InvalidGltf;
    }
    const meshes = if (data.meshes) |list| list[0..data.meshes_count] else &.{};
    for (meshes) |*mesh| {
        const primitives = if (mesh.primitives) |list| list[0..mesh.primitives_count] else &.{};
        for (primitives) |*primitive| {
            try checkVertexAttributes(primitive.attributes, primitive.attributes_count);
            const targets = if (primitive.targets) |list| list[0..primitive.targets_count] else &.{};
            for (targets) |*target| try checkVertexAttributes(target.attributes, target.attributes_count);
        }
    }
}

/// Refuses a vertex attribute whose elements do not each start on a 4-byte
/// boundary in its view, which §3.6.2.4 also requires: its offset, and its
/// stride (the view's, or the element's size when the view sets none).
fn checkVertexAttributes(list: ?[*]t.Attribute, count: usize) Error!void {
    const attributes = if (list) |many| many[0..count] else &.{};
    for (attributes) |*attribute| {
        const accessor = attribute.data orelse continue;
        if (accessor.buffer_view == null) continue;
        if (accessor.offset % 4 != 0) return error.InvalidGltf;
        if (accessor.count > 1 and accessor.stride % 4 != 0) return error.InvalidGltf;
    }
}

/// Frees the document and everything it owns, through the memory and file
/// options it was parsed with.
pub fn free(data: *t.Data) void {
    c.document.cgltf_free(data);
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
    const data = try parse(&options, .init(bytes));
    defer free(data);
    try loadBuffers(&options, data, test_asset_path);
    try validate(data);

    try std.testing.expectEqual(@as(usize, 1), data.meshes_count);
    try std.testing.expectEqual(@as(usize, 2), data.accessors_count);
    try std.testing.expectEqual(@as(usize, 1), data.buffers_count);
    try std.testing.expect(data.buffers.?[0].data != null);
}

test "parse failures map to the error set" {
    var options = std.mem.zeroes(t.Options);
    // Auto-detection treats anything without the GLB magic as JSON text, so
    // non-glTF prose fails as JSON rather than as an unknown format.
    try std.testing.expectError(error.InvalidJson, parse(&options, .init("not gltf at all")));
    try std.testing.expectError(error.DataTooShort, parse(&options, .init("")));
    try std.testing.expectError(error.FileNotFound, parseFile(&options, "tests/data/no_such_file.gltf"));
}

test decodeString {
    var buf = "a\\nb".*;
    try std.testing.expectEqualStrings("a\nb", decodeString(buf[0..4 :0]));
    var uri = "a%20b".*;
    try std.testing.expectEqualStrings("a b", decodeUri(uri[0..5 :0]));
}

test loadBufferBase64 {
    var options = std.mem.zeroes(t.Options);
    // Eight characters carry 48 bits: six bytes, and not a seventh.
    for ([_][2]usize{ .{ 8, 6 }, .{ 2, 1 }, .{ 3, 2 }, .{ 0, 0 } }) |pair| {
        try std.testing.expect(!base64Capacity(pair[0]).exceeds(pair[1]));
        try std.testing.expect(base64Capacity(pair[0]).exceeds(pair[1] + 1));
    }
    try std.testing.expectError(error.IoError, loadBufferBase64(&options, 7, "emNnbHRm"));
    try std.testing.expectError(error.IoError, loadBufferBase64(&options, std.math.maxInt(usize), "emNnbHRm"));
    const decoded = try loadBufferBase64(&options, 6, "emNnbHRm");
    defer @import("memory.zig").freeThrough(&options.memory, decoded.ptr);
    try std.testing.expectEqualStrings("zcgltf", decoded);
}

test "a data URI claiming more than it encodes is refused before the claim is allocated" {
    var counting: @import("shakedown").alloc.Counting = .init(std.testing.allocator);
    const gpa = counting.allocator();
    var options = std.mem.zeroes(t.Options);
    options.memory = @import("memory.zig").memoryOptions(&gpa);
    const claims = [_]struct { json: []const u8, loads: bool }{
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":6,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}]}", .loads = true },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":7,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}]}", .loads = false },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":1099511627776,\"uri\":\"data:application/octet-stream;base64,emNnbHRm\"}]}", .loads = false },
    };
    for (claims) |claim| {
        const data = try parse(&options, .init(claim.json));
        defer free(data);
        const before = counting.total_bytes;
        if (claim.loads) {
            try loadBuffers(&options, data, null);
            try std.testing.expectEqualStrings("zcgltf", @as([*]const u8, @ptrCast(data.buffers.?[0].data.?))[0..6]); // safe: the buffer was loaded 6 bytes long
        } else {
            try std.testing.expectError(error.IoError, loadBuffers(&options, data, null));
            try std.testing.expectEqual(before, counting.total_bytes);
        }
    }
}

test "an accessor misaligned for its component type is refused before cgltf reads it" {
    var options = std.mem.zeroes(t.Options);
    const documents = [_]struct { json: []const u8, valid: bool }{
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"byteOffset\":2,\"componentType\":5123,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}],\"buffers\":[{\"byteLength\":8}]}", .valid = true },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"byteOffset\":1,\"componentType\":5123,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}],\"buffers\":[{\"byteLength\":8}]}", .valid = false },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteOffset\":2,\"byteLength\":4}],\"buffers\":[{\"byteLength\":8}]}", .valid = false },
        .{ .json = "{\"asset\":{\"version\":\"2.0\"},\"accessors\":[{\"bufferView\":0,\"componentType\":5126,\"count\":1,\"type\":\"SCALAR\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8,\"byteStride\":6}],\"buffers\":[{\"byteLength\":8}]}", .valid = false },
    };
    for (documents) |document| {
        const data = try parse(&options, .init(document.json));
        defer free(data);
        if (document.valid) try validate(data) else try std.testing.expectError(error.InvalidGltf, validate(data));
    }
}

test "a vertex attribute whose elements are not 4-byte aligned is refused" {
    var options = std.mem.zeroes(t.Options);
    const head = "{\"asset\":{\"version\":\"2.0\"},\"buffers\":[{\"byteLength\":12}],";
    const color = "{\"bufferView\":0,\"componentType\":5121,\"normalized\":true,\"count\":2,\"type\":\"VEC3\"";
    const documents = [_]struct { json: []const u8, valid: bool }{
        // Three-byte colors, each element padded to four by the stride.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0}}]}],\"accessors\":[" ++ color ++ "}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8,\"byteStride\":4}]}", .valid = true },
        // The same, tightly packed: the second element starts at byte 3.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0}}]}],\"accessors\":[" ++ color ++ "}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":6}]}", .valid = false },
        // Aligned for its u16 components, not to four.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"TEXCOORD_0\":0}}]}],\"accessors\":[{\"bufferView\":0,\"byteOffset\":2,\"componentType\":5123,\"normalized\":true,\"count\":1,\"type\":\"VEC2\"}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":8}]}", .valid = false },
        // A morph target's attribute two bytes into its view.
        .{ .json = head ++ "\"meshes\":[{\"primitives\":[{\"attributes\":{\"COLOR_0\":0},\"targets\":[{\"COLOR_0\":1}]}]}],\"accessors\":[" ++ color ++ "}," ++ color ++ ",\"byteOffset\":2}],\"bufferViews\":[{\"buffer\":0,\"byteLength\":12,\"byteStride\":4}]}", .valid = false },
    };
    for (documents) |document| {
        const data = try parse(&options, .init(document.json));
        defer free(data);
        if (document.valid) try validate(data) else try std.testing.expectError(error.InvalidGltf, validate(data));
    }
}
