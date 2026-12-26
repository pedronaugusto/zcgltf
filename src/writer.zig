//! Idiomatic layer: the glTF writer (`cgltf_write.h`), with the size-query
//! dance folded into an allocating wrapper.
//!
//! Scope, upstream's: the writer serializes document STRUCTURE — buffer
//! payloads are written only as GLB bin chunks or carried in existing URIs.

const std = @import("std");
const aegis = @import("aegis");
const airlock = @import("airlock");
const c = @import("c.zig");
const span = @import("span.zig");
const t = c.types;
const document = @import("document.zig");
const failure_ = @import("failure.zig");
const extensions = @import("extensions.zig");
const values = @import("values.zig");

/// How much of a written file a power cut may not take, airlock's `Level`:
/// `.none` syncs nothing, `.data` the contents and the name.
pub const Level = airlock.Level;
/// What the file system did of the `Level` it was asked for, airlock's
/// `Reached`: less than asked where it refuses a sync.
pub const Reached = airlock.Reached;

/// What `writeAlloc` refuses with.
pub const SerializeError = error{ ExtensionDropped, InvalidGltf, OutOfMemory };

/// What `writeFile` refuses with.
pub const WriteError = SerializeError || std.Io.Cancelable || error{ FileNotFound, InvalidOptions, IoError, TooLargeForGlb };

/// Writes the document to `sub_path` in `dir`: `writeAlloc`'s JSON, or a GLB
/// of it and `data.bin`; `.invalid` in `options.type` is the type it was
/// parsed from. JSON is refused, as `InvalidOptions`, while a buffer is in
/// the bin chunk alone. airlock writes beside the destination, syncs at
/// `level` and renames, so a refused write leaves the destination old, or
/// new and whole. Returns what the filesystem reached.
pub fn writeFile(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    sub_path: []const u8,
    options: *const t.Options,
    data: *const t.Data,
    level: Level,
    failure: *document.Failure,
) WriteError!Reached {
    return publish(allocator, io, dir, sub_path, options, data, level, failure);
}

fn publish(
    allocator: std.mem.Allocator,
    io: std.Io,
    dir: std.Io.Dir,
    sub_path: []const u8,
    options: *const t.Options,
    data: *const t.Data,
    level: Level,
    failure: *document.Failure,
) !Reached {
    const as_glb = switch (options.type) {
        .glb => true,
        .gltf => false,
        .invalid, .max_enum => data.file_type == .glb,
    };
    if (!as_glb and onlyInBin(data)) return failure_.refuse(failure, .write_file, .buffer_in_bin_chunk, .buffer(0), error.InvalidOptions);
    const json = try serialize(allocator, options, data, .write_file, failure);
    defer allocator.free(json);
    const bin = binChunk(data);
    const layout: ?GlbLayout = if (as_glb) try glbLayout(json.len, bin.len, failure) else null;

    var pending = airlock.create(io, dir, sub_path, .{}) catch |e| return switch (e) {
        error.FileNotFound => failure_.refuse(failure, .write_file, .file_not_found, .none, error.FileNotFound),
        error.Canceled => canceled(failure),
        else => ioError(failure, .io_error),
    };
    // Removes the file beside the destination unless `commit` renamed it.
    defer pending.discard(io);
    var buffer: [4096]u8 = undefined;
    const w = pending.writer(io, &buffer);
    const wrote = if (layout) |l| writeGlb(w, l, json, bin) else w.writeAll(json);
    wrote catch {}; // glint-ignore: Z026 -- a failed write poisons the file, and `commit` returns what failed it
    const committed = pending.commit(io, .{ .level = level }) catch |e| return switch (e) {
        error.PublishedNotDurable => ioError(failure, .published_not_durable),
        error.Canceled => canceled(failure),
        else => ioError(failure, .io_error),
    };
    return committed.reached;
}

fn ioError(failure: *document.Failure, rule: failure_.Rule) error{IoError} {
    return failure_.refuse(failure, .write_file, rule, .none, error.IoError);
}

fn canceled(failure: *document.Failure) error{Canceled} {
    return failure_.refuse(failure, .write_file, .canceled, .none, error.Canceled);
}

/// Whether the first buffer, which glTF 2.0 §3.6.1.2 lets a GLB store, has no
/// URI of its own and is the bin chunk.
fn onlyInBin(data: *const t.Data) bool {
    const buffers = span.of(t.Buffer, data.buffers, data.buffers_count);
    return buffers.len != 0 and buffers[0].uri == null and data.bin != null;
}

/// The bytes upstream writes as the bin chunk: `data.bin`, or none.
fn binChunk(data: *const t.Data) []const u8 {
    const bin = data.bin orelse return &.{};
    // cgltf_write_file writes `bin_size` bytes from `bin` too; the document promises that many
    return span.of(u8, @ptrCast(bin), data.bin_size);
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

/// The document's JSON in a block of `allocator`'s, its strings in the form the
/// document has them, with what JSON does not take escaped. `InvalidGltf` for a
/// float with no number (`number_not_finite`) or a value of one of glTF's lists
/// the parser did not know (`value_unknown`). An extension cgltf does not read
/// is written as the JSON it was; one that `parse` dropped is
/// `ExtensionDropped`: see `droppedExtension`.
pub fn writeAlloc(
    allocator: std.mem.Allocator,
    options: *const t.Options,
    data: *const t.Data,
    failure: *document.Failure,
) SerializeError![:0]u8 {
    return serialize(allocator, options, data, .write, failure);
}

/// `call` is the one a refusal's frame names: `writeAlloc` or `writeFile`.
fn serialize(
    allocator: std.mem.Allocator,
    options: *const t.Options,
    data: *const t.Data,
    call: failure_.Call,
    failure: *document.Failure,
) ![:0]u8 {
    if (droppedExtension(data) != null) return failure_.refuse(failure, call, .extension_dropped, .none, error.ExtensionDropped);
    if (values.unknown(data)) |object| return failure_.refuse(failure, call, .value_unknown, object, error.InvalidGltf);
    const needed = c.write.cgltf_write(options, null, 0, data);
    if (needed == 0) return failure_.refuse(failure, call, .number_not_finite, .none, error.InvalidGltf);
    const buffer = allocator.alloc(u8, needed) catch return failure_.refuse(failure, call, .out_of_memory, .none, error.OutOfMemory);
    errdefer allocator.free(buffer);
    const written = c.write.cgltf_write(options, buffer.ptr, buffer.len, data);
    if (written != needed or buffer[needed - 1] != 0) return failure_.refuse(failure, call, .invalid_gltf, .none, error.InvalidGltf);
    return buffer[0 .. needed - 1 :0];
}

/// The name of the first extension `parse` met on an object cgltf keeps none
/// for (a texture info, a camera's projection, a sparse part), or null. It is
/// read in the JSON `data` was parsed from, which must be as it was. A caller
/// who writes the document without the extension sets `data.json` to null.
pub fn droppedExtension(data: *const t.Data) ?[]const u8 {
    return extensions.dropped(span.of(u8, data.json, data.json_size));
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
    try document.loadBuffers(data, test_asset_path, &failure);

    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var glb_options = std.mem.zeroes(t.Options);
    glb_options.type = .glb;
    const reached = try writeFile(std.testing.allocator, std.testing.io, tmp.dir, "triangle.glb", &glb_options, data, .none, &failure);
    try std.testing.expectEqual(Reached.none, reached);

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

test "a float JSON has no number for is refused by name" {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parse(&options, .init("{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{\"scale\":[1,2,3]}]}"), &failure);
    defer parsed.deinit();
    parsed.data.nodes.?[0].scale[2] = std.math.inf(f32);
    try std.testing.expectError(error.InvalidGltf, writeAlloc(std.testing.allocator, &options, parsed.data, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .write, .rule = .number_not_finite }}, failure.frames());
}

test "the writers are declared to refuse with what they return, and nothing else" {
    try expectSame(SerializeError, @TypeOf(serialize));
    try expectSame(WriteError, @TypeOf(publish));
}

/// `Function` returns each error of `Declared`, as its body has it inferred,
/// and no other.
fn expectSame(comptime Declared: type, comptime Function: type) !void {
    const Returned = @typeInfo(@typeInfo(Function).@"fn".return_type.?).error_union.error_set;
    const declared = @typeInfo(Declared).error_set.error_names.?;
    const returned = @typeInfo(Returned).error_set.error_names.?;
    try std.testing.expectEqual(declared.len, returned.len);
    inline for (declared) |name| try std.testing.expect(comptime named(name, returned));
}

fn named(name: []const u8, names: []const [:0]const u8) bool {
    for (names) |other| if (std.mem.eql(u8, name, other)) return true;
    return false;
}

test "a document writeFile cannot serialize is refused as its own" {
    var options = std.mem.zeroes(t.Options);
    var failure: document.Failure = .{};
    const parsed = try document.parse(&options, .init("{\"asset\":{\"version\":\"2.0\"},\"materials\":[{\"alphaMode\":\"HASHED\"}]}"), &failure);
    defer parsed.deinit();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try std.testing.expectError(error.InvalidGltf, writeFile(std.testing.allocator, std.testing.io, tmp.dir, "out", &options, parsed.data, .none, &failure));
    try std.testing.expectEqualSlices(failure_.Frame, &.{.{ .call = .write_file, .rule = .value_unknown, .object = .material(0) }}, failure.frames());
}
