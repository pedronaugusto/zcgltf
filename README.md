# zcgltf

Zig bindings for [cgltf](https://github.com/jkuhlmann/cgltf), a glTF 2.0
parser and writer. Parse glTF and GLB from memory or from a file, load
buffers, validate, read vertex data back through the accessor API, and write
documents out again.

## Usage

A triangle is read, checked and printed. This is
[`examples/usage.zig`](examples/usage.zig), which the tests build and run; the
gate fails if this copy has drifted from it.

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
const std = @import("std");
const zcgltf = @import("zcgltf");

pub fn main(init: std.process.Init) !void {
    var options = std.mem.zeroes(zcgltf.Options);
    options.memory = zcgltf.memoryOptions(&init.gpa);
    var failure: zcgltf.Failure = .{};

    const path = "tests/data/triangle.gltf";
    const document = try zcgltf.parseFile(&options, path, &failure);
    defer document.deinit();
    try zcgltf.loadBuffers(document.data, path, &failure);
    try zcgltf.validate(document.data, &failure);

    const primitive = &document.data.meshes.?[0].primitives.?[0];
    const positions = zcgltf.findAccessor(primitive, .position, 0) orelse return error.MissingPositions;
    var corners: [9]f32 = undefined;
    const floats = zcgltf.unpackFloats(positions, &corners);
    const accessor = primitive.indices orelse return error.MissingIndices;
    var index_values: [3]u32 = undefined;
    const indices = zcgltf.unpackIndices(accessor, u32, &index_values);

    var buffer: [256]u8 = undefined;
    var stdout = std.Io.File.stdout().writer(init.io, &buffer);
    try stdout.interface.print("{d} vertices, indices {any}\n", .{ positions.count, indices });
    for (0..positions.count) |i| try stdout.interface.print("{any}\n", .{floats[i * 3 ..][0..3]});
    try stdout.interface.flush();
}
```
<!-- END GENERATED -->

## Install

Requires Zig 0.17.1 and libc:

```sh
zig fetch --save git+https://github.com/pedronaugusto/zcgltf?ref=v0.4.0
```

Then in `build.zig`:

```zig
const zcgltf_dep = b.dependency("zcgltf", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zcgltf", zcgltf_dep.module("zcgltf"));
```

Forward `optimize` as shown, or a release executable links a Debug library.
A C or C++ host links the library and includes upstream's own headers, which
the artifact installs:

```zig
exe.root_module.linkLibrary(zcgltf_dep.artifact("zcgltf"));  // then #include <cgltf.h>
```

zcgltf is built on [aegis](https://github.com/pedronaugusto/aegis) and
[airlock](https://github.com/pedronaugusto/airlock), and its build applies the
patches with [retrofit](https://github.com/pedronaugusto/retrofit). Zig
fetches cgltf itself, pinned by hash.

## Features

- Every function `cgltf.h` and `cgltf_write.h` declare is bound, and every
  struct, enum and union is mirrored under Zig names (`cgltf_buffer_view` is
  `BufferView`), with optionals where upstream documents a field as
  omittable. A compile-time check fails the build if a layout, signature or
  enumerator drifts from the headers, or if a header function is not bound.
- An idiomatic layer: one `Error` set for `cgltf_result`, each refusal
  pushing a frame onto the caller's `Failure` that names the call, the rule
  and the object it refused (it keeps the first four; `reset` empties it for
  the next document), slices in and out, and one `indexOf` for every
  object type, returning an index branded with its type.
- Documents are untrusted input. `parse` takes an `Input`; a buffer size a
  data URI cannot encode, an object the document does not hold, and an
  accessor, a sparse part or a view that is not inside what holds it are
  refused before upstream reads or allocates them, by every reader and
  whether or not `validate` was called. `validate` says which object and why.
- Allocation through any `std.mem.Allocator` (`memoryOptions`), file reads
  through `std.Io` with a byte limit and the reason for each refusal
  (`fileOptions`), and serialization into a Zig allocator (`writeAlloc`).
  Every hook is per document; nothing is process-wide.
- `writeFile` replaces a file atomically at the durability `Level` you ask
  for and returns what the filesystem `Reached`: the destination is the old
  file, or the new one whole.
- cgltf is upstream's v1.15, pinned by hash, with patches the build applies
  exactly or fails: reads and writes past what holds them, sums that wrap, a
  crash when an allocation is refused, and what the writer lost.
  [docs/design.md](docs/design.md#the-patches) lists each.

| | |
|---|---|
| Document lifecycle | `parse`, `parseFile`, `loadBuffers`, `loadBufferBase64`, `validate`; `Document` and `Decoded`, each freed by its `deinit` |
| Strings | `decodeString`, `decodeUri` |
| Accessor reading | `findAccessor`, `readFloat`, `readUint`, `readIndex`, `unpackFloats`, `unpackIndices`, `unpackFloatsCount`, `unpackIndicesCount`, `bufferViewData` |
| Element sizing | `numComponents`, `componentSize`, `calcSize` |
| Node transforms | `nodeTransformLocal`, `nodeTransformWorld` |
| Object to index | `indexOf`, `animationIndexOf` |
| Writing | `writeFile`, `writeAlloc`, `droppedExtension` |
| Adapters | `memoryOptions`, `freeThrough`, `fileOptions` |
| The raw C surface | `zcgltf.c` |

`EXT_meshopt_compression` is parsed, not decoded; the host decodes with
meshoptimizer and hands the bytes back through `BufferView.data`.
[docs/design.md](docs/design.md) has that contract, what upstream does that
zcgltf guards against, the measured cost of each binding beside the same work
in C, and how the upstream pin moves.

## Testing

```sh
bay test
```

runs the gate: formatting, structure, lint and documentation, the checks in
`ci/`, a consumer build, and the suite twice, against the C under Zig's
undefined-behaviour sanitizer and without it. The suite holds the ABI check,
behavioural tests per area, a sweep that refuses every
allocation and fails every I/O call of a document load once, fuzz properties
over both parsers and the base64 decoder, the C smoke test against the
installed headers, the examples, and one run of the bench. `bay dev bench` runs the bench in full.

## Licence

MIT, see [LICENSE](LICENSE). cgltf is MIT, copyright Johannes Kuhlmann; its
writer is MIT, copyright Philip Rideout; its inlined jsmn JSON tokenizer is
MIT, copyright Serge Zaitsev. A binary that links zcgltf contains all three:
ship [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt) with it.
