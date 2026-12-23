//! Production source layers, lowest first. Every production source has one
//! place; test code is in no layer.
const gantry = @import("gantry");

pub const layers: []const gantry.rules.Layer = &.{
    .{ .name = "document model", .patterns = &.{"src/c/types.zig"} },
    .{ .name = "externs", .patterns = &.{
        "src/c/document.zig",
        "src/c/access.zig",
        "src/c/index.zig",
        "src/c/write.zig",
        "src/c/impl.zig",
    } },
    .{ .name = "C surface", .patterns = &.{"src/c.zig"} },
    .{ .name = "refusals and slices", .patterns = &.{ "src/failure.zig", "src/span.zig" } },
    .{ .name = "claims", .patterns = &.{ "src/claims.zig", "src/extensions.zig", "src/values.zig" } },
    .{ .name = "lifecycle and adapters", .patterns = &.{
        "src/document.zig",
        "src/memory.zig",
        "src/index_bounds.zig",
    } },
    .{ .name = "readers and writer", .patterns = &.{
        "src/access.zig",
        "src/file.zig",
        "src/indices.zig",
        "src/writer.zig",
    } },
    .{ .name = "bindings", .patterns = &.{"src/zcgltf.zig"} },
};

pub const entries: []const []const u8 = &.{"src/zcgltf.zig"};

pub const modules: []const gantry.NamedModule = &.{};

pub const references: []const gantry.rules.ReferenceRule = &.{
    .{ .name = "named dependencies", .unresolved_only = true, .except_targets = &.{
        "aegis",
        "airlock",
        "airlock.testing",
        "builtin",
        "cgltf.h",
        "cgltf_h",
        "cgltf_write.h",
        "shakedown",
        "std",
        "zcgltf_options",
    } },
    .{ .name = "source siblings", .suffix = ".zig", .relative = true, .except_targets = &.{"src/**"} },
};

pub const required = [_][]const u8{
    "src/c/types.zig",
    "src/c.zig",
    "src/zcgltf.zig",
    "src/tests.zig",
};

/// Tokens only their owners may spell: the C boundary is declared in src/c/
/// alone, which the ABI check reads, and upstream's headers are translated
/// only for that check.
pub const owned: []const gantry.rules.TokenRule = &.{
    .{ .name = "the C boundary", .tokens = &.{"extern"}, .owners = &.{ "src/c/**", "src/testing/abi.zig" } },
    .{ .name = "the translated headers", .kind = .string, .tokens = &.{"cgltf_h"}, .owners = &.{ "src/testing/abi.zig", "build.zig", "ci/layers.zig" } },
};
