//! Idiomatic layer: the glTF writer (`cgltf_write.h`), with the size-query
//! dance folded into an allocating wrapper.
//!
//! Scope, upstream's: the writer serializes document STRUCTURE — buffer
//! payloads are written only as GLB bin chunks or carried in existing URIs,
//! and `EXT_meshopt_compression` is parse-only (see docs/design.md).

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const t = c.types;
const document = @import("document.zig");
const failure_ = @import("failure.zig");

/// What `writeFile` refuses with.
pub const WriteError = document.Error || error{TooLargeForGlb};

/// Writes the document to `sub_path` in `dir`: its JSON, or with
/// `options.type = .glb` a GLB (glTF 2.0 §4.4) holding the JSON and
/// `data.bin` as the bin chunk. The JSON is `writeAlloc`'s, serialized on
/// `allocator`; the file is written beside its destination and renamed over
/// it once synced, so a refused write leaves it old, or new and whole.
pub fn writeFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    sub_path: []const u8,
    options: *const t.Options,
    data: *const t.Data,
    failure: *document.Failure,
) WriteError!void {
    const json = try serialize(allocator, options, data, failure, .write_file);
    defer allocator.free(json);
    const bin = binChunk(data);
    const layout: ?GlbLayout = if (options.type == .glb) try glbLayout(json.len, bin.len, failure) else null;

    var atomic = dir.createFileAtomic(io, sub_path, .{ .replace = true }) catch |e| return switch (e) {
        error.FileNotFound => failure_.refuse(failure, .write_file, .file_not_found, .none, error.FileNotFound),
        else => ioError(failure),
    };
    // Deletes the file beside the destination unless `replace` renamed it.
    defer atomic.deinit(io);
    var buffer: [4096]u8 = undefined;
    var file_writer = atomic.file.writer(io, &buffer);
    const w = &file_writer.interface;
    const wrote = if (layout) |l| writeGlb(w, l, json, bin) else w.writeAll(json);
    wrote catch return ioError(failure);
    w.flush() catch return ioError(failure);
    atomic.file.sync(io) catch return ioError(failure);
    atomic.replace(io) catch return ioError(failure);
}

fn ioError(failure: *document.Failure) document.Error {
    return failure_.refuse(failure, .write_file, .io_error, .none, error.IoError);
}

/// The bytes upstream writes as the bin chunk: `data.bin`, or none.
fn binChunk(data: *const t.Data) []const u8 {
    const bin = data.bin orelse return &.{};
    // aegis: no-danger: cgltf_write_file writes `bin_size` bytes from `bin` too; the document promises that many
    const bytes: [*]const u8 = @ptrCast(bin);
    return bytes[0..data.bin_size];
}

const glb_magic: u32 = 0x46546C67; // "glTF"
const glb_version: u32 = 2;
const glb_json: u32 = 0x4E4F534A; // "JSON"
const glb_bin: u32 = 0x004E4942; // "BIN\x00"
const glb_header_len = 12;
const glb_chunk_header_len = 8;

/// The sizes a GLB's headers state (glTF 2.0 §4.4): each chunk's length,
/// padded to 4 bytes, and the whole container's. `bin_chunk` is 0 when the
/// container has no bin chunk.
const GlbLayout = struct { json_chunk: u32, bin_chunk: u32, length: u32 };

/// The layout of a GLB holding `json_len` bytes of JSON and `bin_len` of
/// bin chunk, or a frame naming the size that does not fit its u32.
fn glbLayout(json_len: u64, bin_len: u64, failure: *document.Failure) error{TooLargeForGlb}!GlbLayout {
    const json_chunk = chunkLength(json_len) catch return tooLarge(failure, .glb_json_chunk_past_u32);
    const bin_chunk = chunkLength(bin_len) catch return tooLarge(failure, .glb_bin_chunk_past_u32);
    const bin_part: u64 = if (bin_chunk == 0) 0 else glb_chunk_header_len + @as(u64, bin_chunk);
    const total = glb_header_len + glb_chunk_header_len + @as(u64, json_chunk) + bin_part;
    const length = aegis.int.cast(u32, total) catch return tooLarge(failure, .glb_length_past_u32);
    return .{ .json_chunk = json_chunk, .bin_chunk = bin_chunk, .length = length };
}

/// `len` padded to 4 bytes, as the u32 a chunk header holds.
fn chunkLength(len: u64) aegis.int.CastError!u32 {
    const unpadded = try aegis.int.cast(u32, len);
    return aegis.int.cast(u32, std.mem.alignForward(u64, unpadded, 4));
}

fn tooLarge(failure: *document.Failure, rule: failure_.Rule) error{TooLargeForGlb} {
    return failure_.refuse(failure, .write_file, rule, .none, error.TooLargeForGlb);
}

/// The container: header, JSON chunk padded with spaces, and the bin chunk,
/// when there is one, padded with zeros; every size little-endian.
fn writeGlb(w: *std.Io.Writer, layout: GlbLayout, json: []const u8, bin: []const u8) std.Io.Writer.Error!void {
    try w.writeInt(u32, glb_magic, .little);
    try w.writeInt(u32, glb_version, .little);
    try w.writeInt(u32, layout.length, .little);
    try w.writeInt(u32, layout.json_chunk, .little);
    try w.writeInt(u32, glb_json, .little);
    try w.writeAll(json);
    try w.splatByteAll(' ', layout.json_chunk - json.len);
    if (layout.bin_chunk == 0) return;
    try w.writeInt(u32, layout.bin_chunk, .little);
    try w.writeInt(u32, glb_bin, .little);
    try w.writeAll(bin);
    try w.splatByteAll(0, layout.bin_chunk - bin.len);
}

/// Serializes the document's JSON into memory owned by `allocator`. The
/// result is the exact JSON text (the C terminator is dropped). cgltf
/// reports no reason a write fails, so a refusal's frame is `invalid_gltf`;
/// a refused allocation's is `out_of_memory`.
pub fn writeAlloc(
    allocator: std.mem.Allocator,
    options: *const t.Options,
    data: *const t.Data,
    failure: *document.Failure,
) (document.Error || std.mem.Allocator.Error)![]u8 {
    const json = try serialize(allocator, options, data, failure, .write);
    // The block holds the terminator too; the shrink drops it.
    const block = json.ptr[0 .. json.len + 1];
    return allocator.realloc(block, json.len) catch {
        allocator.free(block);
        return refuse(failure, .write, .out_of_memory, error.OutOfMemory);
    };
}

/// The JSON in one block of exactly cgltf's size, its terminator the
/// sentinel, so `allocator.free` releases the block it came in.
fn serialize(
    allocator: std.mem.Allocator,
    options: *const t.Options,
    data: *const t.Data,
    failure: *document.Failure,
    call: failure_.Call,
) document.Error![:0]u8 {
    const needed = c.write.cgltf_write(options, null, 0, data);
    if (needed == 0) return refuse(failure, call, .invalid_gltf, error.InvalidGltf);
    const buffer = allocator.alloc(u8, needed) catch return refuse(failure, call, .out_of_memory, error.OutOfMemory);
    errdefer allocator.free(buffer);
    const written = c.write.cgltf_write(options, buffer.ptr, buffer.len, data);
    if (written != needed or buffer[needed - 1] != 0) return refuse(failure, call, .invalid_gltf, error.InvalidGltf);
    return buffer[0 .. needed - 1 :0];
}

fn refuse(failure: *document.Failure, call: failure_.Call, rule: failure_.Rule, e: document.Error) document.Error {
    return failure_.refuse(failure, call, rule, .none, e);
}

const test_asset_path = "tests/data/triangle.gltf";

test writeAlloc {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, test_asset_path, &failure);
    defer parsed.deinit();
    const data = parsed.data;

    const json = try writeAlloc(std.testing.allocator, &options, data, &failure);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.startsWith(u8, json, "{"));

    // Round trip: the writer's output parses back to the same shape.
    const reparsed_document = try document.parse(&options, .init(json), &failure);
    defer reparsed_document.deinit();
    const reparsed = reparsed_document.data;
    try document.validate(reparsed, &failure);
    try std.testing.expectEqual(data.accessors_count, reparsed.accessors_count);
    try std.testing.expectEqual(data.meshes_count, reparsed.meshes_count);
}

test writeFile {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parseFile(&options, test_asset_path, &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try document.loadBuffers(&options, data, test_asset_path, &failure);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var glb_options = std.mem.zeroes(t.Options);
    glb_options.type = .glb;
    try writeFile(std.testing.allocator, std.testing.io, tmp.dir, "triangle.glb", &glb_options, data, &failure);

    // Round trip through the binary container, read back from memory.
    var bytes: [1 << 12]u8 = undefined;
    const glb = try tmp.dir.readFile(std.testing.io, "triangle.glb", &bytes);
    const reparsed_document = try document.parse(&glb_options, .init(glb), &failure);
    defer reparsed_document.deinit();
    const reparsed = reparsed_document.data;
    try document.validate(reparsed, &failure);
    try std.testing.expectEqual(data.accessors_count, reparsed.accessors_count);
    try std.testing.expectEqual(data.meshes_count, reparsed.meshes_count);
}

test "a GLB whose sizes do not fit their u32 is refused, naming the size" {
    var failure: document.Failure = .{};
    const max: u64 = std.math.maxInt(u32);
    // JSON one byte short of a u32 boundary pads past it.
    try std.testing.expectError(error.TooLargeForGlb, glbLayout(max, 0, &failure));
    try std.testing.expectError(error.TooLargeForGlb, glbLayout(4, max + 1, &failure));
    // Each chunk fits; the container does not.
    try std.testing.expectError(error.TooLargeForGlb, glbLayout(1 << 31, 1 << 31, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{
        .{ .call = .write_file, .rule = .glb_json_chunk_past_u32 },
        .{ .call = .write_file, .rule = .glb_bin_chunk_past_u32 },
        .{ .call = .write_file, .rule = .glb_length_past_u32 },
    }, failure.frames());
    // 12 header bytes, 8 per chunk header, and each chunk padded to 4.
    try std.testing.expectEqual(GlbLayout{ .json_chunk = 4, .bin_chunk = 8, .length = 40 }, try glbLayout(3, 5, &failure));
    try std.testing.expectEqual(GlbLayout{ .json_chunk = 4, .bin_chunk = 0, .length = 24 }, try glbLayout(4, 0, &failure));
    // The largest container that fits is not refused.
    _ = try glbLayout(max - 12 - 8 - 3, 0, &failure);
}
