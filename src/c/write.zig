//! Externs: the glTF writer (`cgltf_write.h`).

const t = @import("types.zig");

/// Upstream's file writer (cgltf_write.h:1245), which `writeFile` replaces:
/// it bypasses `options.memory` and `options.file`, leaves `malloc`
/// unchecked, leaks when `fopen` fails, underflows `actual - 1` when the size
/// query returns 0, ignores `fwrite` and `fclose`, and writes GLB sizes as
/// truncated `uint32_t`s in host byte order, assumed little-endian.
// aegis: boundary: cgltf_write.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_write_file(options: *const t.Options, path: [*:0]const u8, data: *const t.Data) t.Result;

/// Serializes JSON into `buffer` (null-terminated) and returns the byte
/// count INCLUDING the terminator; with `buffer == null` returns the size
/// needed. Buffer data itself is not written — only structure.
// aegis: boundary: cgltf_write.h's function; src/testing/abi.zig holds this signature to the header at compile time
pub extern fn cgltf_write(options: *const t.Options, buffer: ?[*]u8, size: t.Size, data: *const t.Data) t.Size;
