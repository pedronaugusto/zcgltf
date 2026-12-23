//! Every single fault at every step of loading a document from files:
//! each allocation cgltf makes through `memoryOptions` refused once, and
//! each `std.Io` call the `FileReader` makes failed, cut short or canceled
//! once. Every run either reads the triangle back whole or fails with an
//! error of the API's own set, `OutOfMemory` for an allocation, and frees
//! everything it allocated.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("../zcgltf.zig");
const documents = @import("documents.zig");

/// One load of the triangle from its files, for `everyFault`.
pub const Load = struct {
    path: [:0]const u8,
    counting: shakedown.alloc.Counting = undefined,
    gpa: std.mem.Allocator = undefined,

    pub fn setUp(load: *Load, fio: *shakedown.FaultIo) !void {
        load.counting = .init(std.testing.allocator);
        load.gpa = try fio.allocator(load.counting.allocator());
    }

    pub fn run(load: *Load, io: std.Io) !void {
        var options = std.mem.zeroes(zcgltf.Options);
        options.memory = zcgltf.memoryOptions(&load.gpa);
        var reader: zcgltf.FileReader = .{ .io = io, .limit = .init(1 << 20) };
        options.file = zcgltf.fileOptions(&reader);
        var failure: zcgltf.Failure = .{};

        const parsed = try zcgltf.parseFile(&options, load.path, &failure);
        defer parsed.deinit();
        const data = parsed.data;
        try zcgltf.loadBuffers(data, load.path, &failure);
        try zcgltf.validate(data, &failure);
        const positions = zcgltf.findAccessor(&data.meshes.?[0].primitives.?[0], .position, 0) orelse
            return error.Unread;
        var corner: [3]f32 = undefined;
        if (!zcgltf.readFloat(positions, 1, &corner)) return error.Unread;
        if (!std.mem.eql(f32, &corner, &.{ 1, 0, 0 })) return error.Misread;
        const json = try zcgltf.writeAlloc(load.gpa, &options, data, &failure);
        load.gpa.free(json);
    }

    pub fn check(load: *Load, io: std.Io, result: anyerror!void, injected: ?shakedown.Injected) !void {
        _ = io;
        if (result) |_| {} else |err| {
            // An error of the API's set, and only when a fault was injected.
            const fault = injected orelse return err;
            if (!isApiError(err)) return err;
            if (fault.call == .alloc and err != error.OutOfMemory) return error.Miscalled;
        }
        if (load.counting.live_bytes != 0) return error.Leaked;
    }

    pub fn tearDown(load: *Load) void {
        _ = load;
    }
};

fn isApiError(err: anyerror) bool {
    inline for (@typeInfo(zcgltf.Error).error_set.error_names.?) |name|
        if (err == @field(anyerror, name)) return true;
    return false;
}

/// One `everyFault` sweep over `document`, written beside its buffer.
fn sweep(document: []const u8) !shakedown.EveryFaultReport {
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = documents.payload_file, .data = &documents.payload });
    try tmp.dir.writeFile(std.testing.io, .{ .sub_path = "doc.gltf", .data = document });
    const path = try std.testing.allocator.printSentinel(".zig-cache/tmp/{s}/doc.gltf", .{tmp.sub_path}, 0);
    defer std.testing.allocator.free(path);

    var load: Load = .{ .path = path };
    var diagnostics: shakedown.EveryFaultReport = .{};
    defer diagnostics.deinit();
    return shakedown.everyFault(std.testing.allocator, std.testing.io, &load, .{ .diagnostics = &diagnostics }) catch |err| {
        if (diagnostics.failure) |failure| std.log.err("{t} with {any} injected; the run:\n{s}", .{ failure.err, failure.injected, failure.trace });
        return err;
    };
}

test "loading from files survives every single fault, and frees everything" {
    const report = try sweep(documents.triangle_file);
    // Two files opened, sized and read, and cgltf's allocations: many steps,
    // and more than one fault at most of them.
    try std.testing.expect(report.steps >= 10);
    try std.testing.expect(report.runs > report.steps);
}

test "every kind of object a document holds survives every single fault" {
    const report = try sweep(documents.everything);
    try std.testing.expect(report.steps >= 30);
}

fn parseOnce(gpa: std.mem.Allocator, document: []const u8) !void {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&gpa);
    var failure: zcgltf.Failure = .{};
    const parsed = zcgltf.parse(&options, .init(document), &failure) catch |err| {
        try std.testing.expect(failure.frames().len != 0);
        return err;
    };
    parsed.deinit();
}

test "every allocation of a parse refused is out of memory, and leaks nothing" {
    for ([_][]const u8{ documents.everything, documents.named, documents.triangle_glb }) |document|
        try std.testing.checkAllAllocationFailures(std.testing.allocator, parseOnce, .{document});
}

test "a variant that is no index is invalid glTF, whatever number it is" {
    inline for (.{ "-1", "-2", "-3" }) |variant| {
        try std.testing.expectError(error.InvalidGltf, parseOnce(std.testing.allocator, "{\"asset\":{\"version\":\"2.0\"},\"meshes\":[{\"primitives\":[{\"attributes\":{},\"extensions\":{" ++
            "\"KHR_materials_variants\":{\"mappings\":[{\"material\":0,\"variants\":[" ++ variant ++ "]}]}}}]}]}"));
    }
}
