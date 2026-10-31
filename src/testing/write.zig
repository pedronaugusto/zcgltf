//! `writeFile` against upstream's `cgltf_write_file`, which it replaces: the
//! same bytes, JSON and GLB; a write the disk cuts short refused; and every
//! single fault refused with a frame, the destination old or whole.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("../zcgltf.zig");
const documents = @import("documents.zig");

test "writeFile writes the bytes upstream's writer wrote, as JSON and as GLB" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    var failure: zcgltf.Failure = .{};
    var parse_options = std.mem.zeroes(zcgltf.Options);
    // The JSON triangle, and the GLB one, which carries a bin chunk.
    for ([_][]const u8{ documents.triangle, documents.triangle_glb }) |source| {
        const parsed = try zcgltf.parse(&parse_options, .init(source), &failure);
        defer parsed.deinit();
        for ([_]zcgltf.FileType{ .gltf, .glb }) |file_type| {
            var options = std.mem.zeroes(zcgltf.Options);
            options.type = file_type;
            // Upstream opens its path with fopen, against the working
            // directory, where the tmp dir sits at this path.
            const old_path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/old", .{tmp.sub_path}, 0);
            defer std.testing.allocator.free(old_path);
            try std.testing.expectEqual(zcgltf.Result.success, zcgltf.c.write.cgltf_write_file(&options, old_path, parsed.data));
            try zcgltf.writeFile(std.testing.allocator, std.testing.io, tmp.dir, "new", &options, parsed.data, &failure);
            const old = try tmp.dir.readFileAlloc(std.testing.io, "old", std.testing.allocator, .limited(1 << 16));
            defer std.testing.allocator.free(old);
            const new = try tmp.dir.readFileAlloc(std.testing.io, "new", std.testing.allocator, .limited(1 << 16));
            defer std.testing.allocator.free(new);
            try std.testing.expectEqualSlices(u8, old, new);
        }
    }
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
}

/// The triangle as a GLB, written through `io` to `out.glb` in `dir`.
fn writeTriangle(io: std.Io, dir: std.Io.Dir, failure: *zcgltf.Failure) !void {
    var options = std.mem.zeroes(zcgltf.Options);
    const parsed = try zcgltf.parse(&options, .init(documents.triangle_glb), failure);
    defer parsed.deinit();
    options.type = .glb;
    try zcgltf.writeFile(std.testing.allocator, io, dir, "out.glb", &options, parsed.data, failure);
}

test "a write the disk cuts short and then refuses is refused, and the destination is left as it was" {
    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    const plan = [_]shakedown.FaultIo.IoPlan.Entry{
        .{ .at = .{ .nth = .{ .call = .fileWritePositional, .n = 1 } }, .fault = .{ .short = 7 } },
        .{ .at = .{ .nth = .{ .call = .fileWritePositional, .n = 2 } }, .fault = .{ .fail = error.NoSpaceLeft } },
    };
    const fio = try shakedown.FaultIo.init(std.testing.allocator, std.testing.io, .{ .plan = &plan });
    defer fio.deinit();
    var failure: zcgltf.Failure = .{};
    try std.testing.expectError(error.IoError, writeTriangle(fio.io(), tmp.dir, &failure));
    try std.testing.expectEqual(@as(usize, 2), fio.fired().len);
    try std.testing.expectEqualSlices(zcgltf.Frame, &.{.{ .call = .write_file, .rule = .io_error }}, failure.frames());
    // Neither the destination nor the file written beside it remains.
    var it = tmp.dir.iterate();
    try std.testing.expectEqual(@as(?std.Io.Dir.Entry, null), try it.next(std.testing.io));
}

test "a write the disk cuts short and the next write completes is written whole" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const plan = [_]shakedown.FaultIo.IoPlan.Entry{
        .{ .at = .{ .nth = .{ .call = .fileWritePositional, .n = 1 } }, .fault = .{ .short = 7 } },
    };
    const fio = try shakedown.FaultIo.init(std.testing.allocator, std.testing.io, .{ .plan = &plan });
    defer fio.deinit();
    var failure: zcgltf.Failure = .{};
    try writeTriangle(fio.io(), tmp.dir, &failure);
    try std.testing.expectEqual(@as(usize, 1), fio.fired().len);
    var whole: [1 << 12]u8 = undefined;
    const written = try tmp.dir.readFile(std.testing.io, "out.glb", &whole);
    // A GLB states its own length at bytes 8 to 12.
    try std.testing.expectEqual(written.len, std.mem.readInt(u32, written[8..12], .little));
    var options = std.mem.zeroes(zcgltf.Options);
    const reparsed = try zcgltf.parse(&options, .init(written), &failure);
    reparsed.deinit();
}

/// One GLB write of the triangle over an older `out.glb`, for `everyFault`.
const Write = struct {
    dir: std.Io.Dir,
    data: *const zcgltf.Data,
    expected: []const u8,
    counting: shakedown.alloc.Counting = undefined,
    gpa: std.mem.Allocator = undefined,
    failure: zcgltf.Failure = .{},

    const old = "the destination as it was";

    pub fn setUp(w: *Write, fio: *shakedown.FaultIo) !void {
        w.counting = .init(std.testing.allocator);
        w.gpa = try fio.allocator(w.counting.allocator());
        w.failure = .{};
        try w.dir.writeFile(std.testing.io, .{ .sub_path = "out.glb", .data = old });
    }

    pub fn run(w: *Write, io: std.Io) !void {
        var options = std.mem.zeroes(zcgltf.Options);
        options.type = .glb;
        try zcgltf.writeFile(w.gpa, io, w.dir, "out.glb", &options, w.data, &w.failure);
    }

    pub fn check(w: *Write, io: std.Io, result: anyerror!void, injected: ?shakedown.Injected) !void {
        _ = io;
        var buffer: [1 << 12]u8 = undefined;
        const written = try w.dir.readFile(std.testing.io, "out.glb", &buffer);
        if (result) |_| {
            if (!std.mem.eql(u8, written, w.expected)) return error.Miswritten;
        } else |err| {
            if (injected == null) return err;
            if (!isWriteError(err)) return err;
            if (w.failure.frames().len == 0) return error.Unframed;
            // The old file, or the new one whole when the rename was done
            // and then reported as failed.
            if (!std.mem.eql(u8, written, old) and !std.mem.eql(u8, written, w.expected)) return error.Torn;
        }
        var it = w.dir.iterate();
        while (try it.next(std.testing.io)) |entry|
            if (!std.mem.eql(u8, entry.name, "out.glb")) return error.LeftBehind;
        if (w.counting.live_bytes != 0) return error.Leaked;
    }

    pub fn tearDown(w: *Write) void {
        _ = w;
    }
};

fn isWriteError(err: anyerror) bool {
    inline for (@typeInfo(zcgltf.WriteError).error_set.error_names.?) |name|
        if (err == @field(anyerror, name)) return true;
    return false;
}

test "writing a GLB survives every single fault: refused with a frame, the destination old or whole, nothing left behind" {
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(documents.triangle_glb), &failure);
    defer parsed.deinit();
    options.type = .glb;
    var reference = std.testing.tmpDir(.{});
    defer reference.cleanup();
    try zcgltf.writeFile(std.testing.allocator, std.testing.io, reference.dir, "out.glb", &options, parsed.data, &failure);
    var expected: [1 << 12]u8 = undefined;
    const bytes = try reference.dir.readFile(std.testing.io, "out.glb", &expected);

    var tmp = std.testing.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var write: Write = .{ .dir = tmp.dir, .data = parsed.data, .expected = bytes };
    var diagnostics: shakedown.EveryFaultReport = .{};
    defer diagnostics.deinit();
    const report = shakedown.everyFault(std.testing.allocator, std.testing.io, &write, .{ .diagnostics = &diagnostics }) catch |err| {
        if (diagnostics.failure) |f| std.log.err("{t} with {any} injected; the run:\n{s}", .{ f.err, f.injected, f.trace });
        return err;
    };
    // The allocation, the create, writes, sync, close and rename.
    try std.testing.expect(report.steps >= 5);
}

/// One `writeAlloc` of the triangle, for `everyFault`.
const Serialize = struct {
    data: *const zcgltf.Data,
    counting: shakedown.alloc.Counting = undefined,
    gpa: std.mem.Allocator = undefined,
    failure: zcgltf.Failure = .{},

    pub fn setUp(s: *Serialize, fio: *shakedown.FaultIo) !void {
        s.counting = .init(std.testing.allocator);
        s.gpa = try fio.allocator(s.counting.allocator());
        s.failure = .{};
    }

    pub fn run(s: *Serialize, io: std.Io) !void {
        _ = io;
        var options = std.mem.zeroes(zcgltf.Options);
        const json = try zcgltf.writeAlloc(s.gpa, &options, s.data, &s.failure);
        defer s.gpa.free(json);
        if (!std.mem.startsWith(u8, json, "{")) return error.Miswritten;
    }

    pub fn check(s: *Serialize, io: std.Io, result: anyerror!void, injected: ?shakedown.Injected) !void {
        _ = io;
        if (result) |_| {} else |err| {
            if (injected == null) return err;
            if (err != error.OutOfMemory) return err;
            if (s.failure.frames().len == 0) return error.Unframed;
        }
        if (s.counting.live_bytes != 0) return error.Leaked;
    }

    pub fn tearDown(s: *Serialize) void {
        _ = s;
    }
};

test "serializing takes one allocation of cgltf's size, the same every run" {
    var options = std.mem.zeroes(zcgltf.Options);
    var failure: zcgltf.Failure = .{};
    const parsed = try zcgltf.parse(&options, .init(documents.triangle), &failure);
    defer parsed.deinit();
    var serialize: Serialize = .{ .data = parsed.data };
    var diagnostics: shakedown.EveryFaultReport = .{};
    defer diagnostics.deinit();
    const report = shakedown.everyFault(std.testing.allocator, std.testing.io, &serialize, .{ .diagnostics = &diagnostics }) catch |err| {
        if (diagnostics.failure) |f| std.log.err("{t} with {any} injected; the run:\n{s}", .{ f.err, f.injected, f.trace });
        return err;
    };
    // One allocation and nothing else: no shrink that could be refused.
    try std.testing.expectEqual(@as(usize, 1), report.steps);
}
