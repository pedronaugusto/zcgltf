# zcgltf

Zig bindings for [cgltf](https://github.com/jkuhlmann/cgltf), a glTF 2.0
parser and writer. Parse glTF and GLB from memory or from a file, load
buffers, validate, read vertex data back through the accessor API, and write
documents out again.

## Usage

The block below is a region of [`examples/usage.zig`](examples/usage.zig),
which the tests build and run; the gate fails if this copy has drifted from
it.

<!-- BEGIN GENERATED zig build docs -- usage -->
```zig
const zcgltf = @import("zcgltf");

var options = std.mem.zeroes(zcgltf.Options);
options.memory = zcgltf.memoryOptions(&gpa);
var failure: zcgltf.Failure = .{};

const path = "tests/data/triangle.gltf";
const parsed = try zcgltf.parseFile(&options, path, &failure);
defer parsed.deinit();
const data = parsed.data;
try zcgltf.loadBuffers(&options, data, path, &failure);
try zcgltf.validate(data, &failure);

const prim = &data.meshes.?[0].primitives.?[0];
const positions = zcgltf.findAccessor(prim, .position, 0) orelse
    return error.MissingPositions;
const indices = prim.indices orelse return error.MissingIndices;

var corners: [9]f32 = undefined;
const floats = zcgltf.unpackFloats(positions, &corners);
var index_values: [3]u32 = undefined;
const idx = zcgltf.unpackIndices(indices, u32, &index_values);
```
<!-- END GENERATED -->

## Install

Requires Zig 0.17.1 and libc:

```sh
zig fetch --save git+https://github.com/pedronaugusto/zcgltf#main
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
  and the object it refused, slices in and out, and one `indexOf` for every
  object type, returning an index branded with its type.
- Documents are untrusted input. `parse` takes an `Input`; a buffer size a
  data URI cannot encode, an accessor index past its count, a buffer view
  running past its buffer, an accessor misaligned for its component type
  and an object the document does not hold are refused before upstream
  reads or allocates them.
- Allocation through any `std.mem.Allocator` (`memoryOptions`), file reads
  through `std.Io` with a byte limit and the reason for each refusal
  (`fileOptions`), and serialization into a Zig allocator (`writeAlloc`).
  Every hook is per document; nothing is process-wide.
- `writeFile` replaces a file atomically at the durability `Level` you ask
  for and returns what the filesystem `Reached`: the destination is the old
  file, or the new one whole.
- cgltf is upstream's v1.15, pinned by hash, with two patches the build
  applies exactly or fails: [the first](patches/cgltf/0001-set-an-attribute-list-s-count-only-once-its-array-ex.patch)
  fixes a crash in `cgltf_parse_json_attribute_list` (`cgltf.h:2928`) when
  an allocation is refused mid-parse, and
  [the second](patches/cgltf/0002-read-every-multi-byte-component-through-memcpy.patch)
  makes the component reads (`cgltf.h:1566`, `2217`) defined at a misaligned
  address.

| | |
|---|---|
| Document lifecycle | `parse`, `parseFile`, `loadBuffers`, `loadBufferBase64`, `validate`; `Document` and `Decoded`, each freed by its `deinit` |
| Strings | `decodeString`, `decodeUri` |
| Accessor reading | `findAccessor`, `readFloat`, `readUint`, `readIndex`, `unpackFloats`, `unpackIndices`, `unpackFloatsCount`, `unpackIndicesCount`, `bufferViewData` |
| Element sizing | `numComponents`, `componentSize`, `calcSize` |
| Node transforms | `nodeTransformLocal`, `nodeTransformWorld` |
| Object to index | `indexOf`, `animationIndexOf` |
| Writing | `writeFile`, `writeAlloc` |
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

MIT, see [LICENSE](LICENSE). cgltf is MIT, copyright Johannes
Kuhlmann; its inlined jsmn JSON tokenizer is MIT, copyright Serge Zaitsev.
