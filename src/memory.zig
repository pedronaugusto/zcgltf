//! Idiomatic layer: routing cgltf's allocations through a
//! `std.mem.Allocator`.
//!
//! The C hooks hand the free callback a bare pointer, and a Zig allocator
//! needs the allocation's length back — so the adapter prefixes every
//! allocation with a 16-byte header holding the total size. 16 bytes keeps
//! the pointer cgltf sees aligned the way malloc would align it.
//!
//! Unlike a global-hook design, cgltf's hooks live in `Options`, so the
//! adapter is per-call and two documents can use two allocators.

const std = @import("std");
const aegis = @import("aegis");
const t = @import("c.zig").types;

/// A `MemoryOptions` backed by `allocator`. The POINTER is captured as
/// `user_data`, so it must outlive every use of these options — including
/// the final `Document.deinit` of any document parsed with them.
pub fn memoryOptions(allocator: *const std.mem.Allocator) t.MemoryOptions {
    return .{
        .alloc_func = zigAlloc,
        .free_func = zigFree,
        .user_data = @ptrCast(@constCast(allocator)), // the hooks cast it back to *const std.mem.Allocator and never write through it
    };
}

const header_size = 16;
const alignment = std.mem.Alignment.@"16";

comptime {
    // The header must not lower the alignment of what follows it.
    std.debug.assert(header_size % alignment.toByteUnits() == 0);
    std.debug.assert(header_size >= @sizeOf(usize));
}

fn zigAlloc(user: ?*anyopaque, size: t.Size) callconv(.c) ?*anyopaque {
    const allocator: *const std.mem.Allocator = @ptrCast(@alignCast(user orelse // memoryOptions stored a *const std.mem.Allocator here
        aegis.assert.never("memoryOptions installs its allocator beside the hooks")));
    const total = (aegis.int.Checked(usize).init(size).add(header_size) catch return null).raw();
    const memory = allocator.alignedAlloc(u8, alignment, total) catch return null;
    @as(*usize, @ptrCast(memory.ptr)).* = total; // the block is 16-aligned and starts with the header
    return memory.ptr + header_size;
}

fn zigFree(user: ?*anyopaque, ptr: ?*anyopaque) callconv(.c) void {
    const p = ptr orelse return;
    const allocator: *const std.mem.Allocator = @ptrCast(@alignCast(user orelse // memoryOptions stored a *const std.mem.Allocator here
        aegis.assert.never("memoryOptions installs its allocator beside the hooks")));
    const base: [*]align(alignment.toByteUnits()) u8 = @alignCast(@as([*]u8, @ptrCast(p)) - header_size); // zigAlloc handed out the 16-aligned base plus the header
    const total = @as(*const usize, @ptrCast(base)).*; // zigAlloc wrote the total there
    allocator.free(base[0..total]);
}

/// `count` numbers, not set to anything, from `memory`'s allocator or C's, or
/// null; `freeThrough` frees them.
pub fn numbers(memory: *const t.MemoryOptions, count: usize) ?[]usize {
    const size = (aegis.int.Checked(usize).init(count).mul(@sizeOf(usize)) catch return null).raw();
    const block = (if (memory.alloc_func) |f| f(memory.user_data, size) else std.c.malloc(size)) orelse return null;
    return @as([*]usize, @ptrCast(@alignCast(block)))[0..count]; // an allocator's block is aligned for any scalar
}

/// Releases a block the C layer allocated through `memory` (`Decoded.deinit`
/// calls it; so may a caller of `zcgltf.c`): the options' `free_func`, else
/// `std.c.free`. The ONLY correct release when the options came from
/// `memoryOptions`: the pointer cgltf sees sits past a 16-byte header, so
/// `std.mem.Allocator.free` would be given the wrong base and length.
pub fn freeThrough(memory: *const t.MemoryOptions, ptr: ?*anyopaque) void {
    if (memory.free_func) |f| return f(memory.user_data, ptr);
    std.c.free(ptr);
}

const document = @import("document.zig");

test memoryOptions {
    // std.testing.allocator fails the test on any leak, so parse + free
    // through the adapter is also the balance proof.
    var options = std.mem.zeroes(t.Options);
    options.memory = memoryOptions(&std.testing.allocator);
    var failure: document.Failure = .{};

    const path = "tests/data/triangle.gltf";
    const parsed = try document.parseFile(&options, path, &failure);
    defer parsed.deinit();
    const data = parsed.data;
    try document.loadBuffers(data, path, &failure);
    try document.validate(data, &failure);
    try std.testing.expectEqual(@as(usize, 2), data.accessors_count);
}

test freeThrough {
    // The base64 buffer comes back past the adapter's header, so the only
    // correct release is through the options. `std.testing.allocator` fails
    // the test on a leak or a bad free, which is what proves it.
    var options = std.mem.zeroes(t.Options);
    options.memory = memoryOptions(&std.testing.allocator);
    var failure: document.Failure = .{};

    // "zcgltf" in base64, decoded into its 6 bytes.
    const decoded = try document.loadBufferBase64(&options, 6, "emNnbHRm", &failure);
    try std.testing.expectEqualStrings("zcgltf", decoded.bytes);
    freeThrough(&options.memory, decoded.bytes.ptr);

    // With no hooks installed the same call routes to cgltf's own
    // allocator, and `freeThrough` must reach `std.c.free` instead.
    var plain = std.mem.zeroes(t.Options);
    const c_owned = try document.loadBufferBase64(&plain, 6, "emNnbHRm", &failure);
    try std.testing.expectEqualStrings("zcgltf", c_owned.bytes);
    freeThrough(&plain.memory, c_owned.bytes.ptr);
}
