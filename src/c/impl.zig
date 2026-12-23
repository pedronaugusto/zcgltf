//! Externs: what `src/cgltf_impl.c` adds to cgltf's own, declared in
//! `src/cgltf_impl.h`. No part of `zcgltf.c`, whose modules are upstream's.

const t = @import("types.zig");

/// Fills two numbers for each accessor, the largest index a primitive takes
/// from it and the largest its sparse part has; `out_reads` is how many
/// indices were read. The accessors are inside their views.
pub extern fn zcgltf_index_bounds(data: *const t.Data, bounds: [*]t.Size, out_reads: *t.Size) t.Result;
