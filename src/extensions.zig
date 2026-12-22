//! What a document's JSON holds of its extensions that cgltf's parser has no
//! place for. cgltf keeps an extension it does not read as JSON, on the
//! objects listed here, and drops it anywhere else without a word: a
//! document written back would name an extension it no longer holds.

const std = @import("std");

/// The objects whose extensions cgltf keeps, each as the keys from the root
/// down to it, with those it reads itself.
const Kept = struct { path: []const u8, read: []const []const u8 = &.{} };

const kept = [_]Kept{
    .{ .path = "", .read = &.{ "KHR_lights_punctual", "KHR_materials_variants" } },
    .{ .path = "/asset" },
    .{ .path = "/accessors" },
    .{ .path = "/bufferViews", .read = &.{"EXT_meshopt_compression"} },
    .{ .path = "/buffers" },
    .{ .path = "/images" },
    .{ .path = "/samplers" },
    .{ .path = "/textures", .read = &.{ "KHR_texture_basisu", "EXT_texture_webp" } },
    .{ .path = "/materials", .read = &.{
        "KHR_materials_anisotropy",           "KHR_materials_clearcoat",
        "KHR_materials_diffuse_transmission", "KHR_materials_dispersion",
        "KHR_materials_emissive_strength",    "KHR_materials_ior",
        "KHR_materials_iridescence",          "KHR_materials_pbrSpecularGlossiness",
        "KHR_materials_sheen",                "KHR_materials_specular",
        "KHR_materials_transmission",         "KHR_materials_unlit",
        "KHR_materials_volume",
    } },
    .{ .path = "/meshes" },
    .{ .path = "/meshes/primitives", .read = &.{ "KHR_draco_mesh_compression", "KHR_materials_variants" } },
    .{ .path = "/nodes", .read = &.{ "KHR_lights_punctual", "EXT_mesh_gpu_instancing" } },
    .{ .path = "/scenes" },
    .{ .path = "/skins" },
    .{ .path = "/cameras" },
    .{ .path = "/animations" },
    .{ .path = "/animations/samplers" },
    .{ .path = "/animations/channels/target" },
};

/// The name of the first extension in `json` that cgltf dropped, or null.
/// `json` is a text cgltf's parser took, so its brackets match and its
/// strings end. Keys are compared as they are spelled, as cgltf compares
/// them.
pub fn dropped(json: []const u8) ?[]const u8 {
    var walk: Walk = .{ .json = json };
    return walk.next();
}

const Walk = struct {
    json: []const u8,
    at: usize = 0,
    /// The open objects and arrays. No object cgltf reads lies as deep as
    /// this; below it, any `extensions` is one it dropped.
    open: [16]Open = undefined,
    depth: usize = 0,
    /// The keys of the open objects, each after a slash. An array's element
    /// adds nothing.
    path: [256]u8 = undefined,

    const Open = struct {
        array: bool,
        /// How much of `path` leads here, or null for a path it cannot hold.
        path_len: ?usize,
    };

    fn next(w: *Walk) ?[]const u8 {
        var key: ?[]const u8 = null;
        while (w.at < w.json.len) switch (w.json[w.at]) {
            '{', '[' => |bracket| {
                w.push(bracket == '[', key);
                key = null;
                w.at += 1;
            },
            '}', ']' => {
                w.depth -|= 1;
                w.at += 1;
            },
            '"' => {
                const text = w.string();
                if (!w.isKey()) {
                    if (key) |k| if (w.unreadable(k, text)) return "EXT_meshopt_compression";
                    key = null;
                    continue;
                }
                key = text;
                if (std.mem.eql(u8, text, "extras")) {
                    w.skipValue();
                    key = null;
                } else if (w.here() == null) {
                    if (std.mem.eql(u8, text, "extensions")) return text;
                } else if (w.holder()) |object| switch (disposition(object, text)) {
                    .read => {},
                    .kept => {
                        w.skipValue();
                        key = null;
                    },
                    .dropped => return text,
                };
            },
            ',' => {
                key = null;
                w.at += 1;
            },
            else => w.at += 1,
        };
        return null;
    }

    fn here(w: *const Walk) ?[]const u8 {
        if (w.depth == 0 or w.depth > w.open.len) return null;
        return w.path[0 .. w.open[w.depth - 1].path_len orelse return null];
    }

    fn push(w: *Walk, array: bool, key: ?[]const u8) void {
        const from: ?usize = if (w.depth == 0) 0 else if (w.here()) |path| path.len else null;
        w.depth += 1;
        if (w.depth > w.open.len) return;
        w.open[w.depth - 1] = .{ .array = array, .path_len = w.extend(from, key orelse "") };
    }

    fn extend(w: *Walk, from: ?usize, key: []const u8) ?usize {
        const len = from orelse return null;
        if (key.len == 0) return len;
        if (key.len + 1 > w.path.len - len) return null;
        w.path[len] = '/';
        @memcpy(w.path[len + 1 ..][0..key.len], key);
        return len + 1 + key.len;
    }

    /// The path of the object whose `extensions` is the innermost thing open,
    /// or null where something else is.
    fn holder(w: *const Walk) ?[]const u8 {
        const path = w.here() orelse return null;
        if (w.open[w.depth - 1].array or !std.mem.endsWith(u8, path, "/extensions")) return null;
        return path[0 .. path.len - "/extensions".len];
    }

    /// Whether `value` of `key` is one of a compressed view's that cgltf
    /// reads as none.
    fn unreadable(w: *const Walk, key: []const u8, value: []const u8) bool {
        const path = w.here() orelse return false;
        if (!std.mem.eql(u8, path, "/bufferViews/extensions/EXT_meshopt_compression")) return false;
        if (std.mem.eql(u8, key, "mode")) return !oneOf(value, &.{ "ATTRIBUTES", "TRIANGLES", "INDICES" });
        if (std.mem.eql(u8, key, "filter")) return !oneOf(value, &.{ "NONE", "OCTAHEDRAL", "QUATERNION", "EXPONENTIAL" });
        return false;
    }

    /// The string that starts at the quote here, without its quotes.
    fn string(w: *Walk) []const u8 {
        const from = w.at + 1;
        w.at = from;
        while (w.at < w.json.len and w.json[w.at] != '"') w.at += if (w.json[w.at] == '\\') 2 else 1;
        w.at = @min(w.at, w.json.len);
        const text = w.json[@min(from, w.at)..w.at];
        w.at = @min(w.at + 1, w.json.len);
        return text;
    }

    /// Whether the string just read is a key: a colon follows it.
    fn isKey(w: *Walk) bool {
        w.at = std.mem.findNonePos(u8, w.json, w.at, " \t\r\n") orelse w.json.len;
        if (w.at == w.json.len or w.json[w.at] != ':') return false;
        w.at += 1;
        return true;
    }

    /// Moves past the value that starts here.
    fn skipValue(w: *Walk) void {
        var nested: usize = 0;
        while (w.at < w.json.len) switch (w.json[w.at]) {
            '"' => _ = w.string(),
            '{', '[' => {
                nested += 1;
                w.at += 1;
            },
            '}', ']' => {
                // The end of what holds the value, for `next` to read.
                if (nested == 0) return;
                nested -= 1;
                w.at += 1;
            },
            ',' => {
                if (nested == 0) return;
                w.at += 1;
            },
            else => w.at += 1,
        };
    }
};

/// What cgltf does with the extension `name` of the object at `path`.
fn disposition(path: []const u8, name: []const u8) enum { read, kept, dropped } {
    for (kept) |place| {
        if (std.mem.eql(u8, place.path, path)) return if (oneOf(name, place.read)) .read else .kept;
    }
    // Every texture info's key ends so.
    return if (std.mem.endsWith(u8, path, "Texture") and std.mem.eql(u8, name, "KHR_texture_transform")) .read else .dropped;
}

fn oneOf(text: []const u8, names: []const []const u8) bool {
    for (names) |name| if (std.mem.eql(u8, name, text)) return true;
    return false;
}

/// Deeper, or longer, than `Walk` follows.
fn repeated(comptime text: []const u8, comptime times: usize) [text.len * times]u8 {
    var all: [text.len * times]u8 = undefined;
    for (&all, 0..) |*byte, i| byte.* = text[i % text.len];
    return all;
}

test dropped {
    const none: ?[]const u8 = null;
    const takes = [_][]const u8{
        "{\"asset\":{\"version\":\"2.0\"}}",
        // Kept where it is, with whatever is in it.
        "{\"asset\":{\"extensions\":{\"V_a\":{\"extensions\":{\"V_b\":{}}}}},\"extensions\":{\"V_c\":[]}}",
        "{\"animations\":[{\"channels\":[{\"target\":{\"extensions\":{\"V_a\":{}}}}]}]}",
        "{\"extras\":{\"extensions\":{\"V_a\":{}}},\"nodes\":[{\"extras\":[\"}\",{\"b\":\"\\\"\"}]}]}",
        "{\"materials\":[{\"normalTexture\":{\"index\":0,\"extensions\":{\"KHR_texture_transform\":{\"scale\":[1,2]}}}}]}",
        // A string that says it, and a name that is a value.
        "{\"extensionsUsed\":[\"extensions\"],\"nodes\":[{\"name\":\"extensions\"}]}",
        "{\"bufferViews\":[{\"extensions\":{\"EXT_meshopt_compression\":{\"mode\":\"TRIANGLES\",\"filter\" : \"NONE\"}}}]}",
    };
    for (takes) |json| try std.testing.expectEqualDeep(none, dropped(json));
    const refuses = [_][2][]const u8{
        .{ "{\"animations\":[{\"channels\":[{\"extensions\":{\"V_a\":{}}}]}]}", "V_a" },
        .{ "{\"accessors\":[{\"sparse\":{\"indices\":{\"extensions\":{ \"V_a\" : {}}}}}]}", "V_a" },
        .{ "{\"materials\":[{\"normalTexture\":{\"extensions\":{\"KHR_texture_transform\":{},\"V_b\":{}}}}]}", "V_b" },
        .{ "{\"materials\":[{\"extensions\":{\"V_a\":{},\"KHR_materials_ior\":{\"extensions\":{\"V_b\":1}}}}]}", "V_b" },
        .{ "{\"cameras\":[{\"perspective\":{\"extensions\":{\"KHR_texture_transform\":{}}}}]}", "KHR_texture_transform" },
        .{ "{\"bufferViews\":[{\"extensions\":{\"EXT_meshopt_compression\":{\"mode\":\"NEWER\"}}}]}", "EXT_meshopt_compression" },
        .{ comptime &repeated("{\"a\":", 20) ++ "{\"extensions\":{\"V_a\":{}}}" ++ repeated("}", 20), "extensions" },
        .{ comptime "{\"" ++ repeated("a", 300) ++ "\":{\"extensions\":{\"V_a\":{}}}}", "extensions" },
    };
    for (refuses) |case| try std.testing.expectEqualStrings(case[1], dropped(case[0]) orelse return error.Missed);
}
