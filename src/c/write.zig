//! Externs: the glTF writer (`cgltf_write.h`).

const t = @import("types.zig");

/// Upstream's file writer (cgltf_write.h:1245), which `writeFile` replaces:
/// it bypasses `options.memory` and `options.file`, leaves `malloc`
/// unchecked, leaks when `fopen` fails, ignores `fwrite` and `fclose`, and
/// writes GLB sizes as truncated `uint32_t`s in host byte order, assumed
/// little-endian.
pub extern fn cgltf_write_file(options: *const t.Options, path: [*:0]const u8, data: *const t.Data) t.Result;

/// Serializes JSON into `buffer` (null-terminated) and returns the byte
/// count INCLUDING the terminator; with `buffer == null` returns the size
/// needed. Buffer data itself is not written — only structure. Returns 0 for
/// a document holding a float that is infinite or not a number.
pub extern fn cgltf_write(options: *const t.Options, buffer: ?[*]u8, size: t.Size, data: *const t.Data) t.Size;
