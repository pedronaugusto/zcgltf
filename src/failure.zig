//! What refused: every call that can fail takes a `Failure` and pushes one
//! frame where it refuses, naming the call, the rule and the object, since
//! cgltf reports a refusal as one `cgltf_result` and nothing else.

const std = @import("std");
const aegis = @import("aegis");
const c = @import("c.zig");
const t = c.types;

/// The call that refused, by its C name less the prefix.
pub const Call = enum {
    parse,
    parse_file,
    load_buffers,
    load_buffer_base64,
    validate,
    write_file,
    write,
};

/// Why it refused: cgltf's result, or the check zcgltf runs before cgltf.
pub const Rule = enum {
    data_too_short,
    unknown_format,
    invalid_json,
    invalid_gltf,
    invalid_options,
    file_not_found,
    io_error,
    out_of_memory,
    legacy_gltf,
    /// A base64 data URI claims more bytes than its text encodes; `object`
    /// is the buffer, or `none` for `loadBufferBase64`'s text.
    claim_past_encoding,
    /// A buffer's `uri` has a NUL, as the JSON escape `\u0000` or as `%00`,
    /// where the name of the file would end; `object` is the buffer.
    uri_holds_nul,
    /// glTF 2.0.1 §3.6.2.4: an accessor's offset into its view is not a
    /// multiple of its component size; `object` is the accessor.
    accessor_offset_misaligned,
    /// §3.6.2.4: the offset of the accessor's view into its buffer is not a
    /// multiple of the accessor's component size; `object` is the accessor.
    view_offset_misaligned,
    /// §3.6.2.4: the stride of the accessor's view is not a multiple of the
    /// accessor's component size; `object` is the accessor.
    view_stride_misaligned,
    /// §3.6.2.4: a vertex attribute's offset is not a multiple of 4;
    /// `object` is its accessor.
    attribute_offset_misaligned,
    /// §3.6.2.4: a vertex attribute's elements are not 4 bytes apart or a
    /// multiple of it; `object` is its accessor.
    attribute_stride_misaligned,
    /// §5.3.1: a sparse accessor's indices do not start on a multiple of their
    /// component size in their view and in its buffer; `object` is the
    /// accessor.
    sparse_indices_misaligned,
    /// §5.4: the same for its values and the accessor's component size.
    sparse_values_misaligned,
    /// An accessor has a component type glTF does not define; `object` is the
    /// accessor.
    component_type_invalid,
    /// An accessor has a type glTF does not define; `object` is the accessor.
    type_invalid,
    /// An accessor has more components than a `usize` counts; `object` is the
    /// accessor.
    accessor_count_past_range,
    /// §3.6.2.4: an accessor's elements end past its view; `object` is the
    /// accessor.
    accessor_past_view,
    /// A view ends past its buffer; `object` is the view.
    view_past_buffer,
    /// A view's length is not its `EXT_meshopt_compression`'s count times its
    /// stride, the bytes a host decodes for it; `object` is the view.
    compressed_size_mismatch,
    /// A view's `EXT_meshopt_compression` region ends past its buffer;
    /// `object` is the view.
    compressed_region_past_buffer,
    /// A sparse accessor's indices are not u8, u16 or u32; `object` is the
    /// accessor.
    sparse_indices_type_invalid,
    /// A sparse accessor's indices end past their view; `object` is the
    /// accessor.
    sparse_indices_past_view,
    /// A sparse accessor's values end past their view; `object` is the
    /// accessor.
    sparse_values_past_view,
    /// §3.6.2.3: a sparse accessor has more sparse elements than elements;
    /// `object` is the accessor.
    sparse_count_past_accessor,
    /// A sparse index names no element of its accessor; `object` is the
    /// accessor.
    sparse_index_past_count,
    /// An index is past the vertices of a primitive it is of: one of the
    /// accessor's own view, unless its sparse part has a value for it, or a
    /// sparse value; `object` is the accessor.
    index_past_vertices,
    /// Accessors whose sparse parts replace indices past the vertices have
    /// more sparse indices between them than the document has bytes, so they
    /// share them, and `validate` does not read them once for each accessor.
    sparse_indices_shared,
    /// A node is its own ancestor, or has one that is; `object` is the node.
    nodes_loop,
    /// A buffer's bytes are in the GLB's bin chunk alone, and the write asked
    /// for JSON, which has nowhere to put them; `object` is the buffer.
    buffer_in_bin_chunk,
    /// The document holds a float that is infinite or not a number, which
    /// JSON cannot write.
    number_not_finite,
    /// A value that is one of a list, as a primitive's mode or a material's
    /// `alphaMode` is, is none of glTF's; `object` holds it. A write refuses
    /// it where there is nothing to write for it, `validate` always.
    value_unknown,
    /// The document's JSON gives an extension to an object cgltf keeps none
    /// for, so what would be written names an extension it lost.
    extension_dropped,
    /// The `Io` was canceled.
    canceled,
    /// glTF 2.0 §4.4: the JSON chunk, padded to 4 bytes, is longer than the
    /// u32 its chunk header gives it.
    glb_json_chunk_past_u32,
    /// §4.4: the bin chunk, padded to 4 bytes, is longer than its u32.
    glb_bin_chunk_past_u32,
    /// §4.4: the whole GLB is longer than the u32 its header gives it.
    glb_length_past_u32,
    /// The new file is in place and whole, but syncing its directory failed,
    /// so the name may not survive a power cut.
    published_not_durable,
};

/// The object a rule names: its kind and its index in the document's array
/// of that kind, or `none` for a rule on the call as a whole. Built only
/// through `none` and the function of each kind; the fields are read, not
/// set.
pub const Object = struct {
    pub const aegis_public_frame = true;
    kind: Kind = .none,
    /// Meaningful only when `kind` is not `none`, and 0 when it is.
    index: u64 = 0,

    pub const Kind = enum { none, accessor, animation, buffer, buffer_view, camera, light, material, mesh, node, sampler };

    pub const none: Object = .{};

    pub fn accessor(index: usize) Object {
        return .{ .kind = .accessor, .index = index };
    }

    pub fn animation(index: usize) Object {
        return .{ .kind = .animation, .index = index };
    }

    pub fn buffer(index: usize) Object {
        return .{ .kind = .buffer, .index = index };
    }

    pub fn bufferView(index: usize) Object {
        return .{ .kind = .buffer_view, .index = index };
    }

    pub fn camera(index: usize) Object {
        return .{ .kind = .camera, .index = index };
    }

    pub fn light(index: usize) Object {
        return .{ .kind = .light, .index = index };
    }

    pub fn material(index: usize) Object {
        return .{ .kind = .material, .index = index };
    }

    pub fn mesh(index: usize) Object {
        return .{ .kind = .mesh, .index = index };
    }

    pub fn node(index: usize) Object {
        return .{ .kind = .node, .index = index };
    }

    pub fn sampler(index: usize) Object {
        return .{ .kind = .sampler, .index = index };
    }
};

/// One refusal.
pub const Frame = struct {
    pub const aegis_public_frame = true;
    call: Call,
    rule: Rule,
    object: Object = .none,
};

/// What refused, oldest first. Four frames are kept, and a fifth sets
/// `truncated`.
pub const Failure = aegis.err.Context(Frame, 4);

/// `Result` minus `success`, one error per failure enumerator.
pub const Error = error{
    DataTooShort,
    UnknownFormat,
    InvalidJson,
    InvalidGltf,
    InvalidOptions,
    FileNotFound,
    IoError,
    OutOfMemory,
    LegacyGltf,
};

/// The `Result` -> `Error` fold every wrapper goes through: nothing on
/// success, else a frame naming `call` and the result, and its error.
pub fn check(failure: *Failure, call: Call, result: t.Result) Error!void {
    const rule: Rule, const e: Error = switch (result) {
        .success => return,
        .data_too_short => .{ .data_too_short, error.DataTooShort },
        .unknown_format => .{ .unknown_format, error.UnknownFormat },
        .invalid_json => .{ .invalid_json, error.InvalidJson },
        .invalid_gltf => .{ .invalid_gltf, error.InvalidGltf },
        .invalid_options => .{ .invalid_options, error.InvalidOptions },
        .file_not_found => .{ .file_not_found, error.FileNotFound },
        .io_error => .{ .io_error, error.IoError },
        .out_of_memory => .{ .out_of_memory, error.OutOfMemory },
        .legacy_gltf => .{ .legacy_gltf, error.LegacyGltf },
        // The sentinel, which no upstream return site produces. Mapped to an
        // error rather than `unreachable` so that if a future upstream ever
        // does return it, the caller sees a failure instead of undefined
        // behaviour in release builds.
        .max_enum => .{ .invalid_gltf, error.InvalidGltf },
    };
    failure.push(.{ .call = call, .rule = rule });
    return e;
}

/// A refusal of zcgltf's own: a frame naming `call`, `rule` and `object`,
/// and `e`, from `Error` or a caller's wider set.
pub fn refuse(failure: *Failure, call: Call, rule: Rule, object: Object, e: anytype) @TypeOf(e) {
    aegis.assert.invariant(object.kind != .none or object.index == 0, "a frame on the whole call carries no index");
    failure.push(.{ .call = call, .rule = rule, .object = object });
    return e;
}

test check {
    var failure: Failure = .{};
    try check(&failure, .parse, .success);
    try std.testing.expectEqual(@as(usize, 0), failure.frames().len);
    try std.testing.expectError(error.InvalidJson, check(&failure, .parse, .invalid_json));
    try std.testing.expectError(error.IoError, check(&failure, .load_buffers, .io_error));
    try std.testing.expectError(error.InvalidGltf, check(&failure, .validate, .max_enum));
    try std.testing.expectEqualSlices(Frame, &.{
        .{ .call = .parse, .rule = .invalid_json },
        .{ .call = .load_buffers, .rule = .io_error },
        .{ .call = .validate, .rule = .invalid_gltf },
    }, failure.frames());
}

test "every failure result has its own rule" {
    const info = @typeInfo(t.Result).@"enum";
    inline for (info.field_names, info.field_values) |name, value| {
        const result: t.Result = @fromBackingInt(@intCast(value));
        if (result == .success or result == .max_enum) continue;
        var failure: Failure = .{};
        const refused = if (check(&failure, .parse, result)) |_| false else |_| true;
        try std.testing.expect(refused);
        try std.testing.expectEqualStrings(name, @tagName(failure.frames()[0].rule));
    }
}

test "a frame on the whole call is not a frame on the object at index 0" {
    const whole: Frame = .{ .call = .validate, .rule = .invalid_gltf };
    const first: Frame = .{ .call = .validate, .rule = .invalid_gltf, .object = .accessor(0) };
    try std.testing.expect(!std.meta.eql(whole, first));
    try std.testing.expect(!std.meta.eql(Object.accessor(0), Object.buffer(0)));
    try std.testing.expect(std.meta.eql(whole.object, Object.none));
}
