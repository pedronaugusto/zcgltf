//! Externs: what `src/cgltf_impl.c` adds to cgltf's own, declared in
//! `src/cgltf_impl.h`. No part of `zcgltf.c`, whose modules are upstream's.

const t = @import("types.zig");

/// Fills four numbers for each accessor, `index_bounds.Bound`'s; `out_reads`
/// is how many indices were read. The accessors are inside their views.
/// `invalid_gltf` is for sparse parts that share too many bytes.
pub extern fn zcgltf_index_bounds(data: *const t.Data, bounds: [*]t.Size, out_reads: *t.Size) t.Result;
