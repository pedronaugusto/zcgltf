//! The fuzz targets. Whatever bytes arrive as a document, parsing, loading,
//! validating, reading every accessor back and writing the document out
//! either refuse, with one frame naming the call, or succeed, and free all
//! they allocated; an object the document holds always has its index. Each property mutates the seed
//! documents, and under `bay fuzz` Zig's fuzzer drives the same properties.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("../zcgltf.zig");
const documents = @import("documents.zig");

/// The most bytes a case's document holds.
const max_document = 4096;

const seeds = [_][]const u8{ documents.triangle, documents.triangle_glb, documents.everything, documents.misaligned };

fn fromMemory(_: void, case: *shakedown.Case) !void {
    // A caller's bytes have any alignment: each case starts at an odd
    // address, where cgltf reads a GLB's bin chunk in place.
    var storage: [max_document + 1]u8 align(2) = undefined;
    const bytes = shakedown.gen.mutated(case.source, storage[1..], &seeds);
    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    const parsed = zcgltf.parse(&options, .init(bytes), &failure) catch return refused(&failure, .parse);
    defer parsed.deinit();
    const data = parsed.data;
    try exercise(gpa, &options, data, null);
}

/// Where the file property writes each case's document, beside the file
/// the seed's buffer names.
const Files = struct {
    dir: std.Io.Dir,
    path: [:0]const u8,
};

fn fromFile(files: *const Files, case: *shakedown.Case) !void {
    var storage: [max_document]u8 = undefined;
    const bytes = shakedown.gen.mutated(case.source, &storage, &.{documents.triangle_file});
    try files.dir.writeFile(std.testing.io, .{ .sub_path = "case.gltf", .data = bytes });
    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    var reader: zcgltf.FileReader = .{ .io = std.testing.io, .limit = .init(1 << 16) };
    options.file = zcgltf.fileOptions(&reader);
    const parsed = zcgltf.parseFile(&options, files.path, &failure) catch return refused(&failure, .parse_file);
    defer parsed.deinit();
    const data = parsed.data;
    try exercise(gpa, &options, data, files.path);
}

/// Everything a caller does with a document it was handed.
fn exercise(gpa: std.mem.Allocator, options: *const zcgltf.Options, data: *zcgltf.Data, gltf_path: ?[:0]const u8) !void {
    var failure: zcgltf.Failure = .{};
    zcgltf.loadBuffers(data, gltf_path, &failure) catch return refused(&failure, .load_buffers);
    zcgltf.validate(data, &failure) catch return refused(&failure, .validate);
    for (items(zcgltf.Accessor, data.accessors, data.accessors_count)) |*accessor| {
        var element: [16]f32 = undefined;
        var whole: [64]f32 = undefined;
        var unsigned: [16]u32 = undefined;
        var indices: [64]u32 = undefined;
        _ = zcgltf.readFloat(accessor, 0, &element);
        _ = zcgltf.readUint(accessor, 0, &unsigned);
        _ = zcgltf.readIndex(accessor, 0);
        _ = zcgltf.unpackFloats(accessor, &whole);
        // The first element alone, into a slice with room for no more.
        _ = zcgltf.unpackFloats(accessor, element[0..zcgltf.numComponents(accessor.type)]);
        _ = zcgltf.unpackIndices(accessor, u32, &indices);
        _ = try zcgltf.indexOf(data, accessor);
    }
    for (items(zcgltf.BufferView, data.buffer_views, data.buffer_views_count)) |*view| {
        if (zcgltf.bufferViewData(view)) |bytes| std.mem.doNotOptimizeAway(std.hash.Crc32.hash(bytes));
        _ = try zcgltf.indexOf(data, view);
    }
    for (items(zcgltf.Node, data.nodes, data.nodes_count)) |*node| {
        std.mem.doNotOptimizeAway(zcgltf.nodeTransformWorld(node));
        _ = try zcgltf.indexOf(data, node);
    }
    for (items(zcgltf.Animation, data.animations, data.animations_count)) |*animation| {
        for (items(zcgltf.AnimationChannel, animation.channels, animation.channels_count)) |*channel|
            _ = try zcgltf.animationIndexOf(animation, channel);
    }
    const json = zcgltf.writeAlloc(gpa, options, data, &failure) catch |err| switch (err) {
        error.OutOfMemory => return err,
        else => return refused(&failure, .write),
    };
    defer gpa.free(json);
    // What was written is a document again.
    const again = try zcgltf.parse(options, .init(json), &failure);
    again.deinit();
}

/// A refusal leaves one frame, naming the call that refused.
fn refused(failure: *const zcgltf.Failure, call: zcgltf.Call) !void {
    try std.testing.expectEqual(@as(usize, 1), failure.frames().len);
    try std.testing.expectEqual(call, failure.frames()[0].call);
}

fn items(comptime T: type, many: ?[*]T, count: usize) []T {
    return if (many) |m| m[0..count] else &.{};
}

test "any bytes parsed from memory are refused or read back within the document" {
    try shakedown.check(std.testing.allocator, {}, fromMemory, .{});
}

test "any bytes parsed from a file, its buffer beside it, are refused or read back within the document" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = documents.payload_file, .data = &documents.payload });
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/case.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);
    const files: Files = .{ .dir = tmp.dir, .path = path };
    try shakedown.check(std.testing.allocator, &files, fromFile, .{});
}

/// Base64 text in each of the shapes a data URI carries: whole groups, a
/// group cut short, every character of the alphabet, and padding.
const base64_seeds = [_][]const u8{ "emNnbHRm", "emNnbHQ", "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/", "QQ==" };

fn fromBase64(_: void, case: *shakedown.Case) !void {
    var storage: [max_document + 1]u8 = undefined;
    const len = shakedown.gen.mutated(case.source, storage[0..max_document], &base64_seeds).len;
    storage[len] = 0;
    const text = storage[0..len :0];
    // A claim the text can hold, or any claim at all.
    const size = if (shakedown.gen.boolean(case.source)) shakedown.gen.intRange(case.source, usize, 0, len) else shakedown.gen.int(case.source, usize);
    const gpa = std.testing.allocator;
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    const decoded = zcgltf.loadBufferBase64(&options, size, text, &failure) catch return refused(&failure, .load_buffer_base64);
    defer decoded.deinit();
    try std.testing.expectEqual(size, decoded.bytes.len);
}

test "any base64 text and claimed size are refused or decoded to the size, and freed" {
    try shakedown.check(std.testing.allocator, {}, fromBase64, .{});
}
