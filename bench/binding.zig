//! Each binding against the same cgltf work written in C (bench/baseline.c),
//! measured through shakedown in ReleaseFast, so the Zig layer's cost is a
//! number. Timings are evidence, never a correctness gate; `--smoke` runs
//! each row once.
const std = @import("std");
const shakedown = @import("shakedown");
const zcgltf = @import("zcgltf");
const baseline = @import("baseline");
const provenance = @import("preflight_bench_options");

/// The document parsed: this many named nodes with a translation, and one
/// accessor of this many float3 positions in a GLB bin chunk.
const node_count = 1000;
const vertex_count = 100_000;
/// Documents parsed, untimed, before the first row.
const warmup_documents = 200;

const Context = struct {
    gpa: std.mem.Allocator,
    glb: []const u8,
    data: *zcgltf.Data,
    positions: *const zcgltf.Accessor,
    out: []f32,

    fn parseZig(c: *Context, n: u64) error{Failed}!void {
        var options = std.mem.zeroes(zcgltf.Options);
        var nodes: usize = 0;
        for (0..n) |_| {
            const data = zcgltf.parse(&options, .init(c.glb)) catch return error.Failed;
            nodes += data.nodes_count;
            zcgltf.free(data);
        }
        std.mem.doNotOptimizeAway(nodes);
    }

    fn parseAllocator(c: *Context, n: u64) error{Failed}!void {
        var options = std.mem.zeroes(zcgltf.Options);
        options.memory = zcgltf.memoryOptions(&c.gpa);
        var nodes: usize = 0;
        for (0..n) |_| {
            const data = zcgltf.parse(&options, .init(c.glb)) catch return error.Failed;
            nodes += data.nodes_count;
            zcgltf.free(data);
        }
        std.mem.doNotOptimizeAway(nodes);
    }

    fn parseC(c: *Context, n: u64) error{Failed}!void {
        if (baseline.zcgltf_baseline_parse(c.glb.ptr, c.glb.len, n) == std.math.maxInt(u64)) return error.Failed;
    }

    fn unpackZig(c: *Context, n: u64) error{Failed}!void {
        var written: usize = 0;
        for (0..n) |_| written += zcgltf.unpackFloats(c.positions, c.out).len;
        std.mem.doNotOptimizeAway(written);
    }

    fn unpackC(c: *Context, n: u64) error{Failed}!void {
        std.mem.doNotOptimizeAway(baseline.zcgltf_baseline_unpack(c.positions, c.out.ptr, c.out.len, n));
    }

    fn readZig(c: *Context, n: u64) error{Failed}!void {
        var sum: f32 = 0;
        var element: [3]f32 = undefined;
        for (0..n) |i| {
            _ = zcgltf.readFloat(c.positions, i % c.positions.count, &element);
            sum += element[0];
        }
        std.mem.doNotOptimizeAway(sum);
    }

    fn readC(c: *Context, n: u64) error{Failed}!void {
        std.mem.doNotOptimizeAway(baseline.zcgltf_baseline_read(c.positions, n));
    }

    fn indexZig(c: *Context, n: u64) error{Failed}!void {
        const nodes = c.data.nodes.?[0..c.data.nodes_count];
        var sum: usize = 0;
        for (0..n) |i| sum += (zcgltf.indexOf(c.data, &nodes[i % nodes.len]) catch return error.Failed).raw();
        std.mem.doNotOptimizeAway(sum);
    }

    fn indexC(c: *Context, n: u64) error{Failed}!void {
        std.mem.doNotOptimizeAway(baseline.zcgltf_baseline_node_index(c.data, n));
    }
};

/// The bench document as a GLB: header, JSON chunk, bin chunk.
fn document(gpa: std.mem.Allocator) ![]u8 {
    var json: std.Io.Writer.Allocating = .init(gpa);
    defer json.deinit();
    const w = &json.writer;
    try w.writeAll("{\"asset\":{\"version\":\"2.0\"},\"scene\":0,\"scenes\":[{\"nodes\":[0]}],\"nodes\":[");
    for (0..node_count) |i| {
        if (i != 0) try w.writeAll(",");
        try w.print("{{\"name\":\"node {d}\",\"translation\":[{d},0,0]{s}}}", .{ i, i, if (i == 0) ",\"mesh\":0" else "" });
    }
    try w.print("],\"meshes\":[{{\"primitives\":[{{\"attributes\":{{\"POSITION\":0}}}}]}}]," ++
        "\"accessors\":[{{\"bufferView\":0,\"componentType\":5126,\"count\":{d},\"type\":\"VEC3\"}}]," ++
        "\"bufferViews\":[{{\"buffer\":0,\"byteLength\":{d}}}],\"buffers\":[{{\"byteLength\":{d}}}]}}", .{ vertex_count, vertex_count * 12, vertex_count * 12 });
    while (json.writer.end % 4 != 0) try w.writeByte(' ');
    const text = json.written();
    const bin_len = vertex_count * 12;

    var out: std.Io.Writer.Allocating = .init(gpa);
    errdefer out.deinit();
    const o = &out.writer;
    try o.writeAll("glTF");
    try o.writeInt(u32, 2, .little);
    try o.writeInt(u32, @intCast(12 + 8 + text.len + 8 + bin_len), .little); // safe: the document is a few MiB
    try o.writeInt(u32, @intCast(text.len), .little); // safe: the JSON is well under 4 GiB
    try o.writeAll("JSON");
    try o.writeAll(text);
    try o.writeInt(u32, bin_len, .little);
    try o.writeAll("BIN\x00");
    for (0..vertex_count) |i| {
        for ([3]f32{ @floatFromInt(i), 1, 2 }) |value| try o.writeInt(u32, @bitCast(value), .little); // safe: a float's bits, as glTF stores them
    }
    return out.toOwnedSlice();
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = try shakedown.bench.Options.fromArguments(args[1..]);

    const glb = try document(gpa);
    defer gpa.free(glb);
    var parse_options = std.mem.zeroes(zcgltf.Options);
    const data = try zcgltf.parse(&parse_options, .init(glb));
    defer zcgltf.free(data);
    try zcgltf.loadBuffers(&parse_options, data, null);
    try zcgltf.validate(data);
    const out = try gpa.alloc(f32, vertex_count * 3);
    defer gpa.free(out);
    var context: Context = .{ .gpa = gpa, .glb = glb, .data = data, .positions = &data.accessors.?[0], .out = out };
    // The heap reaches its steady size before the first row, untimed. Without
    // this the first parse rows paid for its growth: measured 2026-10-25 on
    // Windows, parse_zig ran 263 µs first and 195 µs after parse_c, level with
    // C's 196 µs.
    if (!options.smoke) {
        try context.parseC(warmup_documents);
        try context.parseAllocator(warmup_documents);
    }

    var stdout_buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &stdout_buffer);
    const Row = shakedown.bench.Row(Context, error{Failed});
    const rows = [_]Row{
        .{ .name = "parse_zig", .unit = "document", .initial = 1, .run = Context.parseZig },
        .{ .name = "parse_zig_allocator", .unit = "document", .initial = 1, .run = Context.parseAllocator },
        .{ .name = "parse_c", .unit = "document", .initial = 1, .run = Context.parseC },
        .{ .name = "unpack_floats_zig", .unit = "accessor", .initial = 1, .run = Context.unpackZig },
        .{ .name = "unpack_floats_c", .unit = "accessor", .initial = 1, .run = Context.unpackC },
        .{ .name = "read_float_zig", .unit = "element", .initial = 10_000, .run = Context.readZig },
        .{ .name = "read_float_c", .unit = "element", .initial = 10_000, .run = Context.readC },
        .{ .name = "node_index_zig", .unit = "lookup", .initial = 10_000, .run = Context.indexZig },
        .{ .name = "node_index_c", .unit = "lookup", .initial = 10_000, .run = Context.indexC },
    };
    try shakedown.bench.run(error{Failed}, gpa, init.io, &stdout.interface, &context, &rows, .{ .commit = provenance.commit }, options);
    try stdout.interface.flush();
}
