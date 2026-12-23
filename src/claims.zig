//! Where a document says its bytes are, worked out before cgltf reads by it.
//! Offsets, counts, strides and lengths are the document's own numbers: a
//! span is taken here with checked arithmetic, inside its view and the view
//! inside its buffer, or refused by name. `validate` and every reader go
//! through this file, so a reader is as safe on a document nobody validated,
//! or whose buffers were loaded after `validate`, as on any other.
const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const span = @import("span.zig");
const t = c.types;
const Rule = @import("failure.zig").Rule;

/// Why an accessor, a view or a node cannot be read, each named as its
/// `Rule`.
pub const Refusal = error{
    component_type_invalid,
    type_invalid,
    accessor_count_past_range,
    accessor_past_view,
    view_past_buffer,
    compressed_size_mismatch,
    compressed_region_past_buffer,
    sparse_indices_type_invalid,
    sparse_indices_past_view,
    sparse_values_past_view,
    sparse_index_past_count,
    nodes_loop,
};

/// The refusal as the rule of a frame.
pub fn rule(refusal: Refusal) Rule {
    return switch (refusal) {
        inline else => |e| @field(Rule, @errorName(e)),
    };
}

/// Refuses an accessor whose elements, or whose sparse indices or values,
/// are not inside their view, or whose views are not inside their buffers.
pub fn accessor(a: *const t.Accessor) Refusal!void {
    if (a.type == .invalid or a.type == .max_enum) return error.type_invalid;
    const size = c.access.cgltf_calc_size(a.type, a.component_type);
    if (size == 0) return error.component_type_invalid;
    // Counted in components by `unpackFloats`, so that many must be a usize.
    _ = Checked.init(a.count).mul(c.access.cgltf_num_components(a.type)) catch return error.accessor_count_past_range;
    if (a.buffer_view) |view| {
        if (!fits(view.size, a.offset, a.stride, a.count, size)) return error.accessor_past_view;
        try bufferView(view);
    }
    if (a.is_sparse == 0) return;
    const sparse = &a.sparse;
    if (!isIndex(sparse.indices_component_type)) return error.sparse_indices_type_invalid;
    const index_size = c.access.cgltf_component_size(sparse.indices_component_type);
    const indices = sparse.indices_buffer_view orelse return error.sparse_indices_past_view;
    if (!fits(indices.size, sparse.indices_byte_offset, index_size, sparse.count, index_size)) return error.sparse_indices_past_view;
    try bufferView(indices);
    const values = sparse.values_buffer_view orelse return error.sparse_values_past_view;
    if (!fits(values.size, sparse.values_byte_offset, size, sparse.count, size)) return error.sparse_values_past_view;
    try bufferView(values);
}

/// Refuses a view that is not inside its buffer. One an extension decoded
/// has bytes of its own: a host decodes `count` elements of `stride` bytes, so
/// a compressed view of any other length is refused, decoded or not.
pub fn bufferView(view: *const t.BufferView) Refusal!void {
    if (view.has_meshopt_compression != 0) {
        const compression = &view.meshopt_compression;
        const decoded = Checked.init(compression.count).mul(compression.stride) catch return error.compressed_size_mismatch;
        if (decoded.compare(.init(view.size)) != .eq) return error.compressed_size_mismatch;
    }
    if (view.data != null) return;
    const buffer = view.buffer orelse return;
    if (!fits(buffer.size, view.offset, 1, view.size, 1)) return error.view_past_buffer;
}

/// Refuses a compressed region that is not inside its buffer: what a host
/// hands its decoder.
pub fn compressedRegion(region: *const t.MeshoptCompression) Refusal!void {
    const buffer = region.buffer orelse return error.compressed_region_past_buffer;
    if (!fits(buffer.size, region.offset, 1, region.size, 1)) return error.compressed_region_past_buffer;
}

/// The view's bytes, or null before its buffer is loaded.
pub fn bytes(view: *const t.BufferView) Refusal!?[]const u8 {
    try bufferView(view);
    if (view.data == null and view.buffer == null) return null;
    // As long as the view: its buffer holds that many past the view's offset
    return span.of(u8, c.access.cgltf_buffer_view_data(view) orelse return null, view.size);
}

/// Whether every byte the accessor names is where it says and loaded.
pub fn readable(a: *const t.Accessor) bool {
    accessor(a) catch return false;
    if (a.buffer_view) |view| if (!loaded(view)) return false;
    if (a.is_sparse == 0) return true;
    return loaded(a.sparse.indices_buffer_view.?) and loaded(a.sparse.values_buffer_view.?); // safe: `accessor` refuses a sparse part with no view
}

fn loaded(view: *const t.BufferView) bool {
    return view.data != null or (view.buffer orelse return false).data != null;
}

/// Refuses a sparse index that names no element. Asked once `accessor`
/// passed; nothing to refuse before the indices are loaded.
pub fn sparseIndices(a: *const t.Accessor) Refusal!void {
    if (a.is_sparse == 0) return;
    const sparse = &a.sparse;
    const all = try bytes(sparse.indices_buffer_view orelse return) orelse return;
    const size = c.access.cgltf_component_size(sparse.indices_component_type);
    for (0..sparse.count) |i| {
        const at = all[sparse.indices_byte_offset + i * size ..]; // in the view: `accessor` passed
        const index = switch (size) {
            1 => at[0],
            2 => std.mem.readInt(u16, at[0..2], .native),
            4 => std.mem.readInt(u32, at[0..4], .native),
            else => aegis.assert.never("an index component is 1, 2 or 4 bytes"),
        };
        if (index >= a.count) return error.sparse_index_past_count;
    }
}

/// Whether the component type is one glTF gives an index.
pub fn isIndex(component_type: t.ComponentType) bool {
    return switch (component_type) {
        .r_8u, .r_16u, .r_32u => true,
        .invalid, .r_8, .r_16, .r_32f, .max_enum => false,
    };
}

/// Refuses a node whose parents go round. cgltf parses such a document, and
/// climbing from the node would never end.
pub fn ancestors(node: *const t.Node) Refusal!void {
    var slow = node;
    var fast = node;
    while (true) {
        fast = fast.parent orelse return;
        fast = fast.parent orelse return;
        slow = slow.parent orelse return;
        if (slow == fast) return error.nodes_loop;
    }
}

/// What climbing from every node found: the first that is its own ancestor
/// or has one that is, and how many nodes the climbs stood on.
pub const Climbed = struct { loops: ?usize, steps: usize };

/// Climbs from each of `nodes` in turn, up to its root or to a node an
/// earlier climb passed, whose way up is known: no node is passed twice.
/// `passed` holds a number for each node, and nothing yet.
pub fn climb(nodes: []const t.Node, passed: []usize) Climbed {
    @memset(passed, 0);
    var steps: usize = 0;
    for (0..nodes.len) |from| {
        var at = from;
        while (passed[at] == 0) {
            passed[at] = from + 1;
            steps += 1;
            at = indexIn(nodes, nodes[at].parent orelse break) orelse break;
            if (passed[at] == from + 1) return .{ .loops = from, .steps = steps };
        }
    }
    return .{ .loops = null, .steps = steps };
}

/// Where `node` is in `nodes`, or null for one a caller took elsewhere.
fn indexIn(nodes: []const t.Node, node: *const t.Node) ?usize {
    const offset = std.math.sub(usize, @intFromPtr(node), @intFromPtr(nodes.ptr)) catch return null;
    const index = offset / @sizeOf(t.Node);
    return if (index < nodes.len) index else null;
}

test climb {
    var nodes: [1000]t.Node = undefined;
    var passed: [nodes.len]usize = undefined;
    // A chain, climbed from its deepest node first and from its root first.
    for ([_]bool{ true, false }) |deepest_first| {
        for (&nodes, 0..) |*node, i| {
            node.* = std.mem.zeroes(t.Node);
            if (deepest_first) {
                if (i + 1 < nodes.len) node.parent = &nodes[i + 1];
            } else if (i > 0) node.parent = &nodes[i - 1];
        }
        try std.testing.expectEqual(Climbed{ .loops = null, .steps = nodes.len }, climb(&nodes, &passed));
    }
    // The chain's root under its node 600: every node leads into the loop.
    nodes[0].parent = &nodes[600];
    try std.testing.expectEqual(@as(?usize, 0), climb(&nodes, &passed).loops);
    // The loop is of the nodes from 500 on, the first of those it names.
    nodes[0].parent = null;
    nodes[500].parent = &nodes[999];
    const climbed = climb(&nodes, &passed);
    try std.testing.expectEqual(@as(?usize, 500), climbed.loops);
    try std.testing.expectEqual(nodes.len, climbed.steps);
}

const Checked = aegis.int.Checked(usize);

/// Whether `count` elements of `element` bytes, `stride` bytes apart from
/// `offset` on, end inside `size` bytes. An end past what a usize holds is
/// not inside.
fn fits(size: usize, offset: usize, stride: usize, count: usize, element: usize) bool {
    const len = if (count == 0) Checked.init(0) else (Checked.init(count - 1).mul(stride) catch return false).add(element) catch return false;
    const end = Checked.init(offset).add(len.raw()) catch return false;
    return end.compare(.init(size)) != .gt;
}

test fits {
    // Three elements of 4 bytes, 8 apart: 20 bytes from the offset on.
    try std.testing.expect(fits(22, 2, 8, 3, 4));
    try std.testing.expect(!fits(21, 2, 8, 3, 4));
    try std.testing.expect(fits(2, 2, 8, 0, 4));
    try std.testing.expect(!fits(1, 2, 8, 0, 4));
    const max = std.math.maxInt(usize);
    try std.testing.expect(fits(max, 0, 1, max, 1));
    // Each of these ends at 4 or below when a step wraps.
    try std.testing.expect(!fits(4, 0, 4, max / 4 + 2, 4));
    try std.testing.expect(!fits(4, max - 3, 4, 1, 8));
    try std.testing.expect(!fits(4, 0, max, 2, 5));
}

test rule {
    inline for (@typeInfo(Refusal).error_set.error_names.?) |name|
        try std.testing.expectEqualStrings(name, @tagName(rule(@field(Refusal, name))));
}
