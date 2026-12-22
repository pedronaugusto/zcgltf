//! Idiomatic layer: a `FileOptions` whose reader is `std.Io` instead of
//! fopen/fread. That closes both portability holes in upstream's default
//! reader on Windows (documented in docs/design.md): paths beyond the ANSI
//! code page (std converts WTF-8 to UTF-16 for the OS call, fopen does
//! not), and files over 2 GiB on non-MSVC toolchains (upstream sizes them
//! through long-returning ftell; std sizes are 64-bit everywhere).

const std = @import("std");
const aegis = @import("aegis");
const t = @import("c.zig").types;

/// What the Zig-backed reader reads through, and the most it may read. A
/// document names its buffers' files and sizes, so a read's size is as
/// untrusted as the document: one over `limit`, or past the file's end, is
/// refused before it allocates. cgltf reports every failed read as
/// `io_error`, so why the reader refused is kept in `refusals`.
pub const FileReader = struct {
    io: std.Io,
    limit: aegis.bounded.Limit(usize),
    refusals: Refusals = .{},
};

/// The reads a `FileReader` refused, oldest first.
pub const Refusals = aegis.err.Context(Refusal, 4);

/// One refused read.
pub const Refusal = struct {
    pub const aegis_public_frame = true;
    reason: Reason,
    /// The bytes the read asked for, or the file held.
    bytes: u64,

    pub const Reason = enum(u8) {
        /// No file at the path.
        not_found,
        /// The file would not open, size or read.
        unreadable,
        /// The `Io` was canceled.
        canceled,
        /// More than the reader's limit.
        over_limit,
        /// More than the file holds, or the file ended early.
        short,
    };
};

/// A `FileOptions` backed by `reader`. The POINTER is captured as
/// `user_data`, so it must outlive every use, including the final
/// `Document.deinit` of any document parsed with these options. Relative paths resolve against
/// the current working directory, exactly like the fopen default; allocation
/// still goes through the `MemoryOptions` alongside, so a document parsed
/// with this reader frees normally.
pub fn fileOptions(reader: *FileReader) t.FileOptions {
    return .{
        .read = zigRead,
        .release = zigRelease,
        .user_data = reader,
    };
}

fn allocThrough(memory: *const t.MemoryOptions, size: usize) ?*anyopaque {
    if (memory.alloc_func) |f| return f(memory.user_data, size);
    return std.c.malloc(size);
}

const freeThrough = @import("memory.zig").freeThrough;

fn zigRead(
    memory: *const t.MemoryOptions,
    file_opts: *const t.FileOptions,
    path: [*:0]const u8,
    size: *t.Size,
    data: *?*anyopaque,
) callconv(.c) t.Result {
    const reader: *FileReader = @ptrCast(@alignCast(file_opts.user_data orelse // fileOptions stored a *FileReader here
        return .invalid_options));
    const io = reader.io;

    const file = std.Io.Dir.cwd().openFile(io, std.mem.span(path), .{}) catch |err| return switch (err) {
        error.FileNotFound => refuse(reader, .not_found, 0, .file_not_found),
        else => refuse(reader, whyUnread(err), 0, .io_error),
    };
    defer file.close(io);

    const stat = file.stat(io) catch |err| return refuse(reader, whyUnread(err), 0, .io_error);
    const holds = aegis.int.cast(usize, stat.size) catch return refuse(reader, .over_limit, stat.size, .io_error);
    // A caller-provided size is what the document says the file holds
    // (a buffer's `byteLength`); zero means read the whole file, upstream's
    // contract.
    const want: usize = if (size.* == 0) holds else size.*;
    if (want > holds) return refuse(reader, .short, want, .io_error);
    reader.limit.check(want) catch return refuse(reader, .over_limit, want, .io_error);

    const buffer = allocThrough(memory, want) orelse return .out_of_memory;
    const bytes = @as([*]u8, @ptrCast(buffer))[0..want]; // the block was allocated `want` bytes long
    var got: usize = 0;
    while (got < want) {
        // A read of nothing is no end: `error.EndOfStream` is.
        got += file.readStreaming(io, &.{bytes[got..]}) catch |err| {
            freeThrough(memory, buffer);
            return switch (err) {
                error.EndOfStream => refuse(reader, .short, got, .io_error),
                else => refuse(reader, whyUnread(err), want, .io_error),
            };
        };
    }

    size.* = want;
    data.* = buffer;
    return .success;
}

fn whyUnread(err: anyerror) Refusal.Reason {
    return if (err == error.Canceled) .canceled else .unreadable;
}

fn refuse(reader: *FileReader, reason: Refusal.Reason, bytes: u64, result: t.Result) t.Result {
    reader.refusals.push(.{ .reason = reason, .bytes = bytes });
    return result;
}

fn zigRelease(
    memory: *const t.MemoryOptions,
    _: *const t.FileOptions,
    data: ?*anyopaque,
) callconv(.c) void {
    freeThrough(memory, data);
}

const document = @import("document.zig");
const memory_adapter = @import("memory.zig");
const shakedown = @import("shakedown");

test fileOptions {
    // The full Zig-backed stack: std.Io reads, std.testing.allocator
    // allocates (and fails the test on any leak).
    var options = std.mem.zeroes(t.Options);
    options.memory = memory_adapter.memoryOptions(&std.testing.allocator);
    var reader: FileReader = .{ .io = std.testing.io, .limit = .init(1 << 20) };
    options.file = fileOptions(&reader);
    var failure: document.Failure = .{};

    const path = "tests/data/triangle.gltf";
    const parsed = try document.parseFile(&options, path, &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try document.loadBuffers(data, path, &failure);
    try document.validate(data, &failure);
    try std.testing.expectEqual(@as(usize, 1), data.meshes_count);
    try std.testing.expectEqual(@as(usize, 0), reader.refusals.frames().len);

    try std.testing.expectError(
        error.FileNotFound,
        document.parseFile(&options, "tests/data/no_such_file.gltf", &failure),
    );
    try std.testing.expectEqual(@as(usize, 1), reader.refusals.frames().len);
    try std.testing.expectEqual(Refusal.Reason.not_found, reader.refusals.frames()[0].reason);
}

/// A document whose one buffer is the file `payload.bin`, `length` bytes
/// long by its own account.
fn bufferDocument(dir: std.Io.Dir, length: usize) !void {
    var text: [128]u8 = undefined;
    const json = try std.mem.print(&text, "{{\"asset\":{{\"version\":\"2.0\"}},\"buffers\":[{{\"byteLength\":{d},\"uri\":\"payload.bin\"}}]}}", .{length});
    try dir.writeFile(std.testing.io, .{ .sub_path = "doc.gltf", .data = json });
}

test "the reader refuses a read past the file's end, or over its limit, before allocating it" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const payload: [4096]u8 = @splat(7);
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "payload.bin", .data = &payload });
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);

    var counting: shakedown.alloc.Counting = .init(std.testing.allocator);
    const gpa = counting.allocator();
    var options = std.mem.zeroes(t.Options);
    options.memory = memory_adapter.memoryOptions(&gpa);
    var reader: FileReader = .{ .io = std.testing.io, .limit = .init(1024) };
    options.file = fileOptions(&reader);

    const cases = [_]struct { length: usize, refused: ?Refusal.Reason }{
        .{ .length = 1000, .refused = null },
        // The document claims more than the file holds.
        .{ .length = 1 << 40, .refused = .short },
        // The file holds it, but it is more than the reader may read.
        .{ .length = 4096, .refused = .over_limit },
    };
    for (cases) |case| {
        reader.refusals.reset();
        var failure: document.Failure = .{};
        try bufferDocument(tmp.dir, case.length);
        const parsed = try document.parseFile(&options, path, &failure);
        defer parsed.deinit();
        const data = parsed.data;
        const before = counting.total_bytes;
        const loaded = document.loadBuffers(data, path, &failure);
        const refused = case.refused orelse {
            try loaded;
            continue;
        };
        try std.testing.expectError(error.IoError, loaded);
        const frames = reader.refusals.frames();
        try std.testing.expectEqual(@as(usize, 1), frames.len);
        try std.testing.expectEqual(refused, frames[0].reason);
        try std.testing.expectEqual(@as(u64, case.length), frames[0].bytes);
        // Refused before the claimed size was allocated: loading allocated
        // only the joined path, never the buffer.
        try std.testing.expect(counting.total_bytes - before < 1000);
    }
}

test "a read of nothing is read again, and a file that ended early or a canceled read says so" {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try bufferDocument(tmp.dir, 4);
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);
    const cases = [_]struct { fault: shakedown.IoFault, refused: ?Refusal.Reason }{
        .{ .fault = .{ .short = 0 }, .refused = null },
        .{ .fault = .{ .fail = error.EndOfStream }, .refused = .short },
        .{ .fault = .{ .fail = error.InputOutput }, .refused = .unreadable },
        .{ .fault = .cancel, .refused = .canceled },
    };
    for (cases) |case| {
        const plan = [_]shakedown.FaultIo.IoPlan.Entry{.{ .at = .{ .nth = .{ .call = .file_read_streaming, .n = 1 } }, .fault = case.fault }};
        const fio = try shakedown.FaultIo.init(std.testing.allocator, std.testing.io, .{ .plan = &plan });
        defer fio.deinit();
        var options = std.mem.zeroes(t.Options);
        options.memory = memory_adapter.memoryOptions(&std.testing.allocator);
        var reader: FileReader = .{ .io = fio.io(), .limit = .init(1024) };
        options.file = fileOptions(&reader);
        var failure: document.Failure = .{};
        const loaded = document.parseFile(&options, path, &failure);
        try std.testing.expectEqual(@as(usize, 1), fio.fired().len);
        const frames = reader.refusals.frames();
        if (case.refused) |reason| {
            try std.testing.expectError(error.IoError, loaded);
            try std.testing.expectEqual(@as(usize, 1), frames.len);
            try std.testing.expectEqual(reason, frames[0].reason);
        } else {
            (try loaded).deinit();
            try std.testing.expectEqual(@as(usize, 0), frames.len);
        }
    }
}
