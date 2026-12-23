//! What a document says against what is written of it, value by value: the
//! JSON it came from is the oracle, so a key the writer misspells, a value
//! it rounds or a list it leaves out is seen without a line for it here.
const std = @import("std");

/// Every value the JSON `source` states is stated by the JSON `written`.
pub fn expectHolds(gpa: std.mem.Allocator, source: []const u8, written: []const u8) !void {
    errdefer std.log.err("written:\n{s}\nof:\n{s}", .{ written, source });
    try compare(gpa, source, written);
}

fn compare(gpa: std.mem.Allocator, source: []const u8, written: []const u8) !void {
    const from = try std.json.parseFromSlice(std.json.Value, gpa, source, .{});
    defer from.deinit();
    const to = try std.json.parseFromSlice(std.json.Value, gpa, written, .{});
    defer to.deinit();
    try holds(from.value, to.value);
}

fn holds(from: std.json.Value, to: std.json.Value) !void {
    switch (from) {
        .object => |object| {
            if (to != .object) return error.Changed;
            var members = object.iterator();
            while (members.next()) |member| {
                try holds(member.value_ptr.*, to.object.get(member.key_ptr.*) orelse return error.Lost);
            }
        },
        .array => |array| {
            if (to != .array or to.array.items.len != array.items.len) return error.Changed;
            for (array.items, to.array.items) |a, b| try holds(a, b);
        },
        .string => |text| if (to != .string or !std.mem.eql(u8, text, to.string)) return error.Changed,
        .float => if (try number(from) != try number(to)) return error.Changed,
        .integer => |integer| if (to == .integer) {
            if (to.integer != integer) return error.Changed;
        } else if (try number(from) != try number(to)) return error.Changed,
        .bool, .null, .number_string => if (!std.meta.eql(from, to)) return error.Changed,
    }
}

/// A JSON number as cgltf holds it.
fn number(value: std.json.Value) !f32 {
    return switch (value) {
        .integer => |integer| @floatFromInt(integer),
        .float => |float| @floatCast(float),
        else => error.Changed,
    };
}

test expectHolds {
    const gpa = std.testing.allocator;
    const source = "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"d\",\"e\":4294967295}";
    try expectHolds(gpa, source, "{\"e\":4294967295,\"a\":[1.0,1.00000001e-01,{\"b\":true}],\"c\":\"\\u0064\",\"more\":1}");
    const lost = [_][]const u8{ "{\"a\":[1,0.1,{}],\"c\":\"d\",\"e\":4294967295}", "{\"a\":[1,0.1,{\"b\":true}],\"e\":4294967295}" };
    for (lost) |written| try std.testing.expectError(error.Lost, compare(gpa, source, written));
    const changed = [_][]const u8{
        "{\"a\":[1,0.1],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.2,{\"b\":true}],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":false}],\"c\":\"d\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"e\",\"e\":4294967295}",
        "{\"a\":[1,0.1,{\"b\":true}],\"c\":\"d\",\"e\":4294967296}",
    };
    for (changed) |written| try std.testing.expectError(error.Changed, compare(gpa, source, written));
}
