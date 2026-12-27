# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html); before
1.0 the minor is the breaking one.

## [Unreleased]

## [0.4.1] - 2026-12-27

### Fixed

- A build with `--fuzz` that compiles zcgltf in two configurations at once no
  longer loses cgltf's patched sources under the compiler (`file_open
  FileNotFound`): retrofit 0.2.1 puts each file in place whole, where 0.2.0
  emptied the directory first.

### Changed

- Pins retrofit 0.2.1. Development on preflight 0.26.0.

## [0.4.0] - 2026-12-26

### Breaking

- `Failure`, `Refusals`, `Input` and `Index` are aegis 0.6.0's types, and
  `Level` and `Reached` airlock 0.9.0's; their members are what they were. A
  program that hands these to aegis or airlock itself pins the same versions
  of them.

### Changed

- Pins aegis 0.6.0, airlock 0.9.0 and retrofit 0.2.0.
- Every public name has a doc comment.
- The README's example is a whole program, and prints what it read.
- The options module names the version `zcgltf_version`. Zig names a generated
  file by its bytes, so two packages at one version shared one, and a build
  with both was refused: a file belongs to one module.
- Development on preflight 0.25.1 and shakedown 0.10.0.

### Fixed

- `writeFile`, by airlock 0.9.0: the file beside the destination is never open
  to more than the file it replaces, and a destination at a drive's root on
  Windows (`C:\model.gltf`) is written there, where it was written to the
  drive's current directory.

## [0.3.0] - 2026-12-25

### Breaking

- `parse` refuses, as `InvalidGltf`, a size that is negative, that a `usize`
  does not hold or that is no number: a negative one was read as 0, and on a
  32-bit target 4294967299 as 3.
- `parse` refuses, as `InvalidGltf`, an integer with a fraction and one past
  an `int`, or for a size past a `usize`: `1.5` was 1. So is what is no number
  by RFC 8259 where an integer is read, such as `null`, `"1"`, `01` or `0x10`:
  a `mode`, `texCoord`, `wrapS` or `componentType` of `null` was 0.
  So is a `texCoord` below 0.
- `parse` refuses, as `InvalidGltf`, what is no number where a number is read
  and what is neither `true` nor `false` where a boolean is: a factor of
  `"1"` was -1, of `null` 0, `NaN` was one, and `doubleSided` of 1 was false.
- `loadBuffers` refuses, as `InvalidGltf` by the rule `uri_holds_nul`, a
  buffer whose `uri` has a NUL in it: `a.bin%00.png` opened `a.bin`
  (`cgltf.h:1308`).
- `nodeTransformWorld` returns `NodeError![16]f32`: `error.NodesLoop` for a
  node whose parents go round.
- `loadBuffers` takes no options: it allocates and reads through the hooks
  the document was parsed with, which free what it loaded. Other options than
  the parse's would have been freed through the wrong hooks.
- `FilterType` and `WrapMode`, which are `zcgltf.c.types.FilterType` and
  `zcgltf.c.types.WrapMode`, are open enums, so a `switch` on one needs an
  `else` or a `_` prong.
- `readUint` is false for a float accessor, which it read as zeros. For an
  accessor that is not scalars of u8, u16 or u32 in a view, `readIndex` and
  `unpackIndicesCount` return 0 and `unpackIndices` an empty slice.
- `writeFile` writes the type the document was parsed from when
  `options.type` is `.invalid`, where it wrote JSON and lost a GLB's bin
  chunk. It refuses JSON, as `InvalidOptions`, while a buffer is in the bin
  chunk alone. `writeFile` can return `Canceled`, and `Refusal.Reason` has
  `canceled`, where a canceled read was `unreadable`.
- `writeFile` renames over its destination, so a symbolic link there is
  replaced and not followed. A destination that cannot be opened is
  `IoError`; only a directory that is not there is `FileNotFound`.
- `writeAlloc` and `writeFile` refuse, as `InvalidGltf` by the rule
  `value_unknown`, a document with a value of one of glTF's lists that the
  parser did not know: a primitive's mode 9 was written as -1, an unknown
  target path as `invalid`, an unknown interpolation as LINEAR.
- An alpha mode, an interpolation, a buffer view's target or a compressed
  view's filter that the parser does not know is the enum's `max_enum`, where
  it was what the document gets by leaving it out. An animation channel's
  path is too, where it was `.invalid`, which is now a channel with no target
  or the path `pointer`.
- `writeAlloc` and `writeFile` refuse, with `error.ExtensionDropped`, a
  document that had an extension where cgltf keeps none, and wrote the
  document without it before.
- `writeAlloc` returns the new `SerializeError` and `writeFile` the new
  `WriteError`, which name only what each can return. Both returned `Error`.
- `writeAlloc` and `writeFile` read the document's JSON where `parse` was
  given it, through `Data.json`, to find an extension cgltf dropped; 0.2.0's
  did not. A caller who frees or changes that input first sets `data.json` to
  null, and nothing is then found.
- `validate`, and `c.document.cgltf_validate` under it, allocates through the
  hooks the document was parsed with, by its nodes, its accessors and the
  indices that share a view, so each can refuse with `OutOfMemory`.
- `cgltf_validate` refuses a primitive whose index accessor is not one of the
  document's.
- `validate` refuses, as `InvalidGltf` by the rule `value_unknown`, a value of
  one of glTF's lists that glTF does not define: a material's `alphaMode`
  "mask", a target path, a sampler's filter or wrap mode.
- A file that writes -1 for "none" no longer loads. `parse` refuses it as
  `InvalidGltf` in a node's `mesh`, `skin` or `camera`, a primitive's
  `material` or `indices`, a texture's `source`, the `scene` and everywhere
  else one object refers to another. Leave the key out instead, as glTF does
  for none; 0.2.0 took -1 as if it were not there (`cgltf.h:2699`).
- `parse` refuses, as `InvalidGltf`, an index that is no number, where
  `"skin":null` was skin 0; one past an `int`, which could be another
  object's; and a material's texture with no index, which was a material
  without the texture.
- `validate` refuses, as `DataTooShort` by the rule `index_past_vertices`, a
  sparse value past the vertices of a primitive it is an index of. An index
  that a sparse value replaces may be past them, and was refused.
- `validate` refuses, as `InvalidGltf` by the rule `sparse_indices_shared`, a
  document whose index accessors replace indices past the vertices by more
  sparse indices, over all of them, than the document has bytes. glTF does not
  forbid that, so a valid file can be refused: one whose accessors share the
  bytes of their sparse parts, as four over the same 64 indices in a buffer of
  192 bytes.
- `validate` refuses, as `InvalidGltf` by the rule
  `sparse_count_past_accessor`, a sparse accessor with more sparse elements
  than elements, which glTF 2.0.1 §3.6.2.3 forbids.
- `validate` refuses a sparse accessor whose indices or values are
  misaligned, which glTF 2.0.1 §5.3.1 and §5.4 forbid.
- `parse`, `parseFile`, `loadBuffers`, `loadBufferBase64`, `validate`,
  `writeFile` and `writeAlloc` take a `*Failure` last, and `check` takes the
  `*Failure` and the `Call` before the result. A refusal pushes one `Frame`:
  the call, the rule (cgltf's result, or the check zcgltf runs before cgltf)
  and the object the rule names, an `Object` holding its kind and index or
  `none` for the call as a whole. `validate` names the accessor it refuses
  for §3.6.2.4 and `loadBuffers` the buffer whose data URI claims more than
  it encodes, where cgltf reported `InvalidGltf` or `IoError` alone.
- `parse` and `parseFile` return a `Document`, which the caller owns and
  frees with `deinit`; `free` is gone. Its `data` is the `*Data` they
  returned before.
- `loadBufferBase64` returns a `Decoded`, which the caller owns and frees
  with `deinit`: `bytes` is the slice it returned before, released through
  the hooks it was allocated with, kept in the value, where the caller had
  to pass the same options to `freeThrough`.
- `writeFile(allocator, io, dir, sub_path, options, data, level, failure)`
  writes to `sub_path` in `dir`, where it took a `[:0]const u8` path, and
  publishes through [airlock](https://github.com/pedronaugusto/airlock) at
  the durability `level` given, returning what was `Reached`. It no longer
  calls `cgltf_write_file`: the JSON is serialized on the caller's allocator
  and the GLB assembled in Zig, written beside the destination, synced and
  renamed over it. A GLB whose sizes do not fit their u32 is refused as
  `error.TooLargeForGlb`, naming the size.
- `writeAlloc` returns `[:0]u8`: one block of exactly the size cgltf asks
  for, its terminator the sentinel, freed with `allocator.free`. It no
  longer shrinks the block, a second allocation step that could be refused.
- The `sanitize_c` build option and `zcgltf.options` are gone: a package's
  options make a second instance of it for each set of arguments. The tests
  build the sanitized library themselves.
- Requires Zig 0.17.1.

### Added

- `Failure`, `Frame`, `Object`, `Call` and `Rule`.
- `Level` and `Reached`, airlock's, as `writeFile` takes and returns them.
- `WriteError`, what `writeFile` refuses with.
- `Document` and `Decoded`.
- `validate` names what it refuses: a view past its buffer, an accessor or a
  sparse part past its view, a sparse index past the count, an index past a
  primitive's vertices, a component type
  or a type glTF does not define, a node that is its own ancestor. The errors
  are the ones cgltf gave for them.
- `NodeError`.
- `THIRD-PARTY-NOTICES.txt`, the notices of cgltf, of its writer, whose
  author the documents did not name, and of jsmn, for whoever ships a binary.
- `droppedExtension`, the name of an extension a document had and cgltf did
  not keep, and `SerializeError`, what `writeAlloc` refuses with.

### Changed

- cgltf is a dependency pinned by hash, its patches a `git format-patch`
  series in `patches/cgltf` that
  [retrofit](https://github.com/pedronaugusto/retrofit) applies in the build,
  exactly or not at all. The vendored copy in `libs/` is gone, and the test
  that compared it with upstream.
- `readFloat` takes about twice as long an element as in 0.2.0, for working
  out where the bytes are on every call. `unpackFloats` does it once an
  accessor and takes what it took.
- Pins aegis 0.5.1, airlock 0.8.2 and retrofit 0.1.1.
- Development on preflight 0.24.0 and shakedown 0.8.1. The hardened tier
  fuzzes the sanitized test binary alone, the new `test-ubsan` step: Zig keeps
  a fuzz test's corpus by its name, so fuzzing both test binaries had them
  contend for one.
- `loadBufferBase64` has a fuzz target, and `ci/preflight.json` names
  `parse`, `parseFile`, `loadBuffers` and `loadBufferBase64` as parsers, so
  preflight's report counts all four: it found one, then three of four
  fuzzed.

### Fixed

- Writing a file went through `cgltf_write_file`, which left its `malloc`
  unchecked, leaked its buffer when `fopen` failed, underflowed `actual - 1`
  when the size query returned 0, ignored `fwrite` and `fclose`, and
  truncated a GLB's sizes to `uint32_t` (cgltf_write.h:1204-1268). A
  refused write leaves the destination old or new and whole, never torn,
  and every refusal, a short write or a failed sync or rename among them,
  is a frame.
- `parse` out of memory is `OutOfMemory` at every allocation; the name of an
  attribute was `InvalidGltf`. A mapping's variant of -2 or -3 is
  `InvalidGltf`, where it was `OutOfMemory` or `LegacyGltf`.
- `loadBuffers` takes a buffer's `uri` without the escapes JSON has it in
  (`cgltf.h:1503`): `dir\/b.bin` was a file not found, and a data URI with a
  `\/` in it was not decoded.
- `parse` reads an integer written with an exponent or a zero fraction, which
  glTF 2.0 §2.7 allows: `1e3` was 1 (`cgltf.h:2711`, `2721`), so a
  `byteLength`, a `count` or an index was another number than the file's.
- `parse` reads a number of any length, to the nearest double and that to the
  nearest `f32`. It kept the first 127 characters (`cgltf.h:2735`), and an
  exponent after them was lost.
- `parse` reads a number past the largest `f32`, as a light's `range` of
  1e39, as the largest one of its sign, where it was infinite. glTF sets no
  such limit, and files say with one that there is none.
- `parse` reads a number whole under any locale. Under one with a decimal
  comma it read 1.5 as 1, and said nothing (`cgltf.h:2739`). What is written
  has a point where the locale has a slash too.
- A normalized signed component reads no lower than -1, as glTF 2.0.1 §3.11
  gives it; -128 read as -1.0079.
- `decodeString` decodes a surrogate pair to its one character, where it
  wrote bytes that are not UTF-8, and half a pair to U+FFFD.
- A document written keeps the names in its `extensionsUsed` and
  `extensionsRequired`, its asset's `minVersion`, and an accessor's offsets
  and counts past 2^31. A string is escaped where JSON needs it, a float
  that is infinite or not a number is refused by name, and no locale's comma
  is written in a number.
- A document written has the extensions it had. One cgltf does not read, and
  `EXT_meshopt_compression`, was left out while `extensionsUsed` still named
  it. A material both unlit and of a later extension was written as text that
  is not JSON.
- `Extras.data` of extras that are a string has its quotes, so it is JSON as
  it is for any other value, and is written as such. A mesh's extras have
  their `data`, which was null, and an animation channel's are written in its
  target, where they are read.
- An animation channel's path `pointer`, of `KHR_animation_pointer`, is
  written back; it became `invalid`.
- A document written has its buffer views' `target`, every digit of an
  integer accessor's `min` and `max`, and one mapping for the variants of
  one. It no longer names `KHR_lights_punctual`, `KHR_materials_variants` or
  `EXT_mesh_gpu_instancing` as used when the list of it is empty, which it
  never wrote. `docs/design.md` lists what the writer does not keep.
- `KHR_materials_anisotropy`'s strength is written under its name,
  `anisotropyStrength`; under the one it had, the next read lost it.
- `FileReader` takes a read that returns nothing for what it is, and reads
  again; a file that ended early is `short`, not `unreadable`.

### Security

A document from outside could make 0.2.0, and every release before it, read
or write memory that was not its own. Each of these is in the 0.2.0 tag:
- `unpackFloats` wrote a sparse accessor's values past the slice it was
  given, wherever the document's sparse indices said. `validate` refuses an
  index past the accessor's count; a caller who gave a shorter slice than
  `unpackFloatsCount` was overrun by a valid document.
- `unpackFloats` read sparse values past their view when the base view has a
  stride (`cgltf.h:2436`).
- `validate` worked out where an accessor, a view and a sparse part end with
  sums that wrap (`cgltf.h:1605`, `1615`, `1616`, `1648`), so a document
  could claim offsets of terabytes and pass, and be read there. It read
  sparse indices before it checked the view they are in, so it could be made
  to read past the buffer itself.
- `validate` held a channel's output to its input's count by a product that
  wraps (`cgltf.h:1791`), so an output of four values passed for 2^62 + 1 keys
  of four weights.
- Every reader trusted that `validate` had run. On a document nobody
  validated, or one whose buffers were loaded after it, `readFloat`,
  `readUint`, `readIndex`, `unpackFloats` and `unpackIndices` read wherever
  the document's offsets said.
- A compressed view a host had decoded was read as far as its own
  `byteLength`, past the block when the extension's count and stride said
  less. A view where the two differ is refused by every reader, not by
  `validate` alone.
- `unpackIndices` returned a prefix it had not written, the caller's
  uninitialized memory, for `u64`, and for `u8` from a view with a stride.
- `parse` wrote through a null pointer when the allocation of a primitive's
  material mappings was refused.
- `parse` wrote past its block of tokens when their size wrapped: on a
  32-bit target for a document of 214,748,364 bytes of `[`, anywhere for an
  `Options.json_token_count` as large (`cgltf.h:6559`).
- `parse` of JSON of 2 GiB or more could index in front of the text.
- `decodeString` read and wrote past a string that ends in a backslash or in
  a `\u` with fewer than four digits; `parse` keeps no such string.
- A sampler's filter or wrap mode outside glTF's list was an invalid value
  of an exhaustive enum: a `switch` on one is undefined in a release build.
- `c.access.cgltf_copy_extras_json` wrote up to two bytes past a destination
  as long as the extras or a byte shorter, and before one of no bytes.
- `validate` climbed from every node to its root (`cgltf.h:1749`), as many
  steps as the square of a chain's length, which a document chooses. It
  passes each node once.
- `validate` read an accessor's indices again for every primitive that uses
  it (`cgltf.h:1714`), and a view's for every sparse accessor on it
  (`cgltf.h:1627`), as many reads as the product of the two. Each index is
  read once for each width and alignment something reads it at.
- `validate` took a primitive's indices from their accessor's own view
  (`cgltf.h:1714`) and not from its sparse part, so an index past the
  vertices passed there, and every one of an accessor with no view of its
  own. Indices are held to the vertices with the sparse values in place.
- `parse` copied a variant mapping's extras once for each of its variants
  (`cgltf.h:3186`), so 100 KB of JSON allocated 1.25 GB. The entries of one
  mapping share one copy.
- `nodeTransformWorld` never returned for a node that is its own ancestor,
  which `validate` refuses and `parse` does not.

## [0.2.0] - 2026-10-25

### Breaking

- `parse` takes an `Input`, the document's bytes marked untrusted
  (`aegis.input.Untrusted([]const u8)`): `parse(&options, .init(bytes))`.
- `indexOf` and `animationIndexOf` return `IndexError!Index(T)`, a position
  branded with its object's type, so a mesh's index is not a node's. An
  object the document does not hold is refused as `error.ForeignObject`
  before the C helper runs; upstream's check is an `assert` that `NDEBUG`
  compiles out, after which it returned a garbage index.
- `fileOptions` takes a `*FileReader`: the `std.Io` it reads through, a
  `Limit` on the bytes one read may allocate, and `refusals`, which says why
  reads were refused, since cgltf reports every failed read as `io_error`.
- `validate` refuses, as `InvalidGltf`, an accessor whose offset into its
  view or buffer, or whose view's stride, is not a multiple of its component
  size, and a vertex attribute whose elements do not each start on a 4-byte
  boundary in its view; glTF 2.0.1 §3.6.2.4 forbids both and cgltf did not
  check either.

### Added

- `Input`, `Index`, `IndexError`, `FileReader`, `Refusals` and `Refusal`.
- zcgltf depends on aegis, whose runtime is `std` only.

### Changed

- `bench/` measures each binding against the same cgltf work written in C
  (`bay dev bench`); `bay test` runs it once as a smoke test.
- `parse` and `parseFile` have fuzz targets: shakedown properties that mutate
  valid documents, JSON, GLB and one holding every kind of object, and then
  parse, load, validate, read every accessor and view back, transform every
  node, index every object and write the document out. `bay fuzz` hands them
  to Zig's fuzzer, and preflight's hardened tier runs them with runtime
  safety on.
- Builds on Zig 0.17.0, which `build.zig.zon` now requires. The ABI
  cross-check reads the vendored headers through the build's translate-c
  step, since 0.17 removes `@cImport`, and walks the 0.17 reflection lists.
- The development gate is preflight's, run with `bay test`: formatting,
  structure layers, lint, documentation drift, the tests under the C
  sanitizer and without it, the C smoke test, the examples and a consumer
  build. Every check that was a shell script is a Zig program or a test.
- The ABI guard's drift proofs are ordinary comptime tests, one per kind of
  drift, so they run on every target the gate compiles for instead of
  rewriting the tree and rebuilding.
- The vendored headers are compared byte for byte, in a test, against
  upstream fetched by URL and hash at the commit the vendor record names.

### Removed

- `ci/*.sh`, `tools/`, `tests/consumer` and `tests/interop`. The consumer
  build is preflight's consumer check; the pairing with zmeshopt moves to
  zmeshopt, the later package, which pins a released zcgltf.
- `BINDING.md`, `UPSTREAM.md` and `docs/abi-guard.md`, `contributing.md`
  and `meshopt-pairing.md`: their content is `docs/design.md`, the one design
  document, which also records the vendor pin, the patch and the bench's
  measured numbers.

### Fixed

- A document's buffer sizes are untrusted, and both readers allocated them
  before reading. The Zig reader now refuses a read larger than the file, or
  over its limit, before allocating. `loadBuffers` and `loadBufferBase64`
  refuse a base64 data URI claiming more bytes than it encodes before
  upstream allocates the claim (cgltf.h:1514, 1325).
- `bufferViewData` returned a slice running past its buffer for a view that
  does, in a document not yet validated; it returns null.
- An unwrap after a call upstream promises fills its result was undefined
  behaviour in ReleaseFast if the promise broke; it stops in every build.
- A refused allocation while parsing a primitive's attributes crashed the
  process: upstream set the list's count before allocating it (cgltf.h:2928),
  and `cgltf_free` walked the NULL array (cgltf.h:1910). The vendored header
  carries `libs/patches/cgltf-attribute-count.patch`, which sets the count
  once the array exists; a test proves the vendored file is upstream with
  exactly that patch, and the every-fault sweep that found it runs in the
  suite.
- cgltf read components through typed pointers at addresses nothing
  aligns: a GLB's bin chunk in the caller's bytes, and offsets a document
  gives (cgltf.h:1566, 2217-2261, 2462-2468), undefined behaviour the C
  sanitizer stopped on. The vendored header carries
  `libs/patches/cgltf-aligned-reads.patch`, which reads each through
  `memcpy`.
- `unpackIndices`' doc said values wider than `T` are truncated. Upstream
  writes nothing then (cgltf.h:2652), which the doc now says.

## [0.1.2] - 2026-09-04

### Fixed

- `readFloat`, `readUint` and `readIndex` forwarded `index` to upstream
  unchecked. Upstream checks `is_sparse` and a null buffer view, then
  computes `element += accessor->offset + accessor->stride * index` with no
  comparison against `accessor->count` (`cgltf.h:2371`, `cgltf.h:2515`,
  `cgltf.h:2534`), so an out-of-range index read past the buffer view. The
  three now refuse such an index (`false`, and `0` for `readIndex`). The bulk
  `unpack*` entry points need no guard: upstream clamps them to the accessor.
- `loadBufferBase64`'s doc told the caller to release the result "through
  that same allocator". With `memoryOptions` in play that corrupts the heap:
  the returned pointer is past the adapter's 16-byte size header. The doc now
  names `freeThrough`.
- `Buffer.data`'s doc omitted the allocator-provenance warning its
  `BufferView.data` neighbour carries: a caller-set pointer marked
  `.memory_free` is released by `cgltf_free` through `memory.free_func`
  (`cgltf.h:1890`).
- `src/indices.zig` claimed "No bounds check upstream". Upstream asserts the
  object belongs to the document (`cgltf.h:2537`); the assert is compiled out
  under `NDEBUG`, which is what the header now says.

### Added

- `freeThrough(&options.memory, ptr)`, which releases a block cgltf handed
  back through the options' `free_func`, or `std.c.free` when the document
  ran on cgltf's own allocator.

## [0.1.1] - 2026-09-03

### Fixed

- The zmeshopt pairing was described as part of the test suite while nothing
  ran it. It became a default step and a CI job, pinned a released zmeshopt
  by URL and hash, and covered every `EXT_meshopt_compression` mode and the
  exponential filter.
- The C smoke test was compiled with `libs/cgltf` on its include path as well
  as the installed header, so it did not prove the installed headers. The
  extra path is gone.
- The version test was said to compare two copies of the version; it checks
  the shape of the one in `build.zig.zon`, and the docs say so.
- The MSVC drift arm is justified by what it proves: the header preprocessed
  for a second target, laid out by the other compiler's rules.
- A deprecation citation one line off, the pin's date labelled as the commit
  date, the `fopen` claim sourced, the deprecated `Extras` offsets noted, and
  the re-vendor procedure naming every home of the upstream version string.

## [0.1.0] - 2026-09-02

### Added

- Bindings for cgltf v1.15: every function both headers declare, the writer
  included, and a mirror of every struct, enum and the one union, proved
  against the vendored headers by a comptime cross-check whose reverse sweep
  makes completeness a build property.
- An idiomatic layer: `cgltf_result` folded into an error set, slice-based
  accessor reading and unpacking, comptime-dispatched object-to-index lookup,
  and error-union parse, load, validate and write.
- Allocations through a `std.mem.Allocator` (a size-prefix header, since
  `free_func` gets no size back), and file reading through `std.Io`, which
  also opens paths outside the ANSI code page on Windows and sizes files over
  2 GiB.

[Unreleased]: https://github.com/pedronaugusto/zcgltf/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/pedronaugusto/zcgltf/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/pedronaugusto/zcgltf/compare/v0.2.0...v0.3.0
[0.2.0]: https://github.com/pedronaugusto/zcgltf/compare/v0.1.2...v0.2.0
[0.1.2]: https://github.com/pedronaugusto/zcgltf/compare/v0.1.1...v0.1.2
[0.1.1]: https://github.com/pedronaugusto/zcgltf/compare/v0.1.0...v0.1.1
[0.1.0]: https://github.com/pedronaugusto/zcgltf/releases/tag/v0.1.0
