//! The notices a binary has to carry: every one in the headers the library is
//! compiled from is in the file that repeats them for a distributor.
const std = @import("std");

test "THIRD-PARTY-NOTICES.txt has every notice of the headers, word for word" {
    const gpa = std.testing.allocator;
    const file = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "THIRD-PARTY-NOTICES.txt", gpa, .limited(1 << 16));
    defer gpa.free(file);
    const repeated = try words(gpa, file);
    defer gpa.free(repeated);
    var notices: usize = 0;
    for ([_][]const u8{ @embedFile("cgltf.h"), @embedFile("cgltf_write.h") }) |header| {
        var from: usize = 0;
        while (std.mem.findPos(u8, header, from, "Copyright (c)")) |at| {
            const end = std.mem.findPos(u8, header, at, "*/") orelse return error.Unended;
            const notice = try words(gpa, header[at..end]);
            defer gpa.free(notice);
            errdefer std.log.err("not repeated: {s}", .{notice});
            try std.testing.expect(std.mem.find(u8, repeated, notice) != null);
            notices += 1;
            from = end;
        }
    }
    try std.testing.expectEqual(@as(usize, 3), notices);
}

/// `text` with one space between its words and none of a comment's stars.
fn words(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var all: std.ArrayList(u8) = .empty;
    errdefer all.deinit(gpa);
    var it = std.mem.tokenizeAny(u8, text, " \t\r\n*");
    while (it.next()) |word| {
        if (all.items.len != 0) try all.append(gpa, ' ');
        try all.appendSlice(gpa, word);
    }
    return all.toOwnedSlice(gpa);
}
