//! cgltf states an array as a pointer and a count, and a many-item pointer
//! has no length to check the count against: each becomes a slice here and
//! nowhere else, on cgltf's word that the array holds its count.
const std = @import("std");

/// The `count` items at `items`, or none where cgltf holds a null.
pub fn of(comptime T: type, items: ?[*]const T, count: usize) []const T {
    return if (items) |many| many[0..count] else &.{};
}

/// The `count` bytes of a block cgltf allocated and handed over.
pub fn block(ptr: *anyopaque, count: usize) []u8 {
    return @as([*]u8, @ptrCast(ptr))[0..count];
}

test of {
    const items = [_]u32{ 1, 2, 3 };
    try std.testing.expectEqualSlices(u32, items[0..2], of(u32, &items, 2));
    try std.testing.expectEqual(@as(usize, 0), of(u32, null, 3).len);
}

test block {
    var bytes = [_]u8{ 1, 2, 3 };
    try std.testing.expectEqualSlices(u8, bytes[0..2], block(&bytes, 2));
}
