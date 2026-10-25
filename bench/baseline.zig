//! The C twins of the bench rows, defined in bench/baseline.c.
const c = @import("zcgltf").c.types;

pub extern fn zcgltf_baseline_parse(bytes: [*]const u8, size: usize, times: u64) u64;
pub extern fn zcgltf_baseline_unpack(accessor: *const c.Accessor, out: [*]f32, count: usize, times: u64) u64;
pub extern fn zcgltf_baseline_read(accessor: *const c.Accessor, times: u64) f32;
pub extern fn zcgltf_baseline_node_index(data: *const c.Data, times: u64) u64;
pub extern fn zcgltf_baseline_unpack_indices(accessor: *const c.Accessor, out: [*]u32, count: usize, times: u64) u64;
pub extern fn zcgltf_baseline_validate(data: *c.Data, times: u64) c_int;
