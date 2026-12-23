//! The Zig surface covers the C surface: every extern src/c/ declares has a
//! caller in the idiomatic layer or a reason in `excused`, and every excuse
//! names an extern that exists and has none. Whether src/c/ binds all of the
//! headers is src/testing/abi.zig's question, decided at compile time. The
//! documents cover the patches the same way: each file of patches/cgltf has a
//! row in docs/design.md's table, and each row a file.
const std = @import("std");
const aegis = @import("aegis");
const Io = std.Io;

const Excuse = struct { name: []const u8, reason: []const u8 };

/// Externs the idiomatic layer leaves to `zcgltf.c`, each with its reason.
const excused = [_]Excuse{
    .{ .name = "cgltf_copy_extras_json", .reason = "deprecated upstream; Extras.data carries the same span" },
    .{ .name = "cgltf_write_file", .reason = "writeFile replaces it; src/c/write.zig names its defects" },
};

/// The largest source file read.
const max_file_bytes = 1 << 20;

pub fn main(init: std.process.Init) !u8 {
    const io = init.io;
    var arena: std.heap.ArenaAllocator = .init(init.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    var declared: Names = .empty;
    var called: Names = .empty;
    try collect(a, io, "src/c", .declared, &declared);
    // src/c.zig and src/c/ are the declarations; src/testing/ is the oracle.
    try collect(a, io, "src", .called, &called);
    var findings: std.ArrayList(u8) = .empty;
    try judge(a, &excused, declared, called, &findings);
    var files: Names = .empty;
    var dir = try Io.Dir.cwd().openDir(io, "patches/cgltf", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| try files.put(a, try a.dupe(u8, entry.name[0..@min(entry.name.len, 4)]), {});
    try pair(a, files, try aegis.own.readFile(io, .cwd(), "docs/design.md", a, .fromRaw(max_file_bytes)), &findings);
    if (findings.items.len == 0) return 0;
    var buffer: [4096]u8 = undefined;
    var stderr = Io.File.stderr().writer(io, &buffer);
    try stderr.interface.writeAll(findings.items);
    try stderr.interface.flush();
    return 1;
}

const Names = std.array_hash_map.String(void);
const Kind = enum { declared, called };

/// The `cgltf_` names of every `.zig` file directly in `path`: the externs it
/// declares, or the ones its code (comments stripped) names.
fn collect(a: std.mem.Allocator, io: Io, path: []const u8, kind: Kind, names: *Names) !void {
    var dir = try Io.Dir.cwd().openDir(io, path, .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file or !std.mem.endsWith(u8, entry.name, ".zig")) continue;
        if (kind == .called and (std.mem.eql(u8, entry.name, "c.zig") or std.mem.eql(u8, entry.name, "tests.zig"))) continue;
        const text = try aegis.own.readFile(io, dir, entry.name, a, .fromRaw(max_file_bytes));
        switch (kind) {
            .declared => try externs(a, text, names),
            .called => try mentions(a, text, names),
        }
    }
}

/// Every `pub extern fn cgltf_…` of `text`.
fn externs(a: std.mem.Allocator, text: []const u8, names: *Names) !void {
    const prefix = "pub extern fn ";
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, prefix)) continue;
        const rest = line[prefix.len..];
        if (std.mem.startsWith(u8, rest, "cgltf_")) try names.put(a, identifier(rest), {});
    }
}

/// Every `cgltf_…` identifier in the code of `text`, comments excluded: a doc
/// comment naming an entry point does not call it.
fn mentions(a: std.mem.Allocator, text: []const u8, names: *Names) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const code = if (std.mem.find(u8, line, "//")) |at| line[0..at] else line;
        var from: usize = 0;
        while (std.mem.findPos(u8, code, from, "cgltf_")) |at| {
            const name = identifier(code[at..]);
            try names.put(a, name, {});
            from = at + name.len;
        }
    }
}

/// The identifier `text` starts with.
fn identifier(text: []const u8) []const u8 {
    var end: usize = 0;
    while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
    return text[0..end];
}

/// Appends a line for every extern with no caller and no excuse, and for
/// every excuse that names an extern which is called or does not exist.
fn judge(a: std.mem.Allocator, excuses: []const Excuse, declared: Names, called: Names, findings: *std.ArrayList(u8)) !void {
    for (declared.keys()) |name| {
        if (called.contains(name) or isExcused(excuses, name)) continue;
        try findings.print(a, "{s}: an extern with no idiomatic caller and no excuse in ci/coverage.zig\n", .{name});
    }
    for (excuses) |e| {
        if (!declared.contains(e.name)) try findings.print(a, "{s}: excused, but src/c/ declares no such extern\n", .{e.name});
        if (called.contains(e.name)) try findings.print(a, "{s}: excused, but the idiomatic layer calls it\n", .{e.name});
    }
}

/// Appends a line for every patch, by its four digits, with no row in the
/// table of `design`, and for every row with no patch.
fn pair(a: std.mem.Allocator, files: Names, design: []const u8, findings: *std.ArrayList(u8)) !void {
    var rows: Names = .empty;
    defer rows.deinit(a);
    var lines = std.mem.splitScalar(u8, design, '\n');
    while (lines.next()) |line| {
        if (line.len < 9 or !std.mem.startsWith(u8, line, "| `0") or !std.mem.eql(u8, line[7..9], "` ")) continue;
        try rows.put(a, line[3..7], {});
    }
    for (files.keys()) |name| if (!rows.contains(name)) try findings.print(a, "patches/cgltf/{s}: no row in docs/design.md's table\n", .{name});
    for (rows.keys()) |name| if (!files.contains(name)) try findings.print(a, "docs/design.md: `{s}` has a row and no file in patches/cgltf\n", .{name});
}

fn isExcused(excuses: []const Excuse, name: []const u8) bool {
    for (excuses) |e| if (std.mem.eql(u8, e.name, name)) return true;
    return false;
}

/// One excuse, so the tests below do not move with `excused`.
const test_excuses = [_]Excuse{.{ .name = "cgltf_copy_extras_json", .reason = "deprecated upstream" }};

test "an extern needs a caller or an excuse, and an excuse needs a stranded extern" {
    const a = std.testing.allocator;
    var declared: Names = .empty;
    defer declared.deinit(a);
    var called: Names = .empty;
    defer called.deinit(a);
    try externs(a, "pub extern fn cgltf_parse(x: u8) u8;\npub extern fn cgltf_copy_extras_json() void;\npub extern fn cgltf_free() void;\n", &declared);
    try mentions(a, "    return c.document.cgltf_parse(x); // cgltf_free is named here only\n", &called);
    var findings: std.ArrayList(u8) = .empty;
    defer findings.deinit(a);
    try judge(a, &test_excuses, declared, called, &findings);
    try std.testing.expectEqualStrings("cgltf_free: an extern with no idiomatic caller and no excuse in ci/coverage.zig\n", findings.items);
}

test "an excuse for an extern the layer calls is refused" {
    const a = std.testing.allocator;
    var declared: Names = .empty;
    defer declared.deinit(a);
    var called: Names = .empty;
    defer called.deinit(a);
    try externs(a, "pub extern fn cgltf_copy_extras_json() void;\n", &declared);
    try mentions(a, "_ = cgltf_copy_extras_json;\n", &called);
    var findings: std.ArrayList(u8) = .empty;
    defer findings.deinit(a);
    try judge(a, &test_excuses, declared, called, &findings);
    try std.testing.expectEqualStrings("cgltf_copy_extras_json: excused, but the idiomatic layer calls it\n", findings.items);
}

test "a patch needs a row, and a row a patch" {
    const a = std.testing.allocator;
    var files: Names = .empty;
    defer files.deinit(a);
    try files.put(a, "0001", {});
    try files.put(a, "0002", {});
    var findings: std.ArrayList(u8) = .empty;
    defer findings.deinit(a);
    try pair(a, files, "**`0002`** in prose\n| patch | upstream |\n| `0001` | a |\n| `0003` | b |\n", &findings);
    try std.testing.expectEqualStrings("patches/cgltf/0002: no row in docs/design.md's table\ndocs/design.md: `0003` has a row and no file in patches/cgltf\n", findings.items);
}
