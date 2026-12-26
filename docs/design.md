# zcgltf design

zcgltf binds cgltf, a C99 glTF 2.0 parser and writer, for Zig. Its facts are
here: how it is built, what it trusts, what upstream does that it cannot
change, and how each claim is checked.

## Layers

Thinnest first, each importing only the one before it (`ci/layers.zig` is
the map the gate holds):

1. **The document model**, `src/c/types.zig`: every typedef, enum, struct and
   the one union `cgltf.h` declares, mirrored field for field in header
   order, under Zig names (`cgltf_buffer_view` is `BufferView`), with
   optionals where upstream documents a field as omittable.
2. **The externs**, `src/c/document.zig`, `access.zig`, `index.zig` and
   `write.zig`: every function both headers declare, hand-written. `impl.zig`
   has the one function this package adds in C, which `zcgltf.c` does not
   offer: `cgltf_validate` says that an index is past its elements, and
   `src/index_bounds.zig` asks it for the numbers to name the accessor.
   `extern` appears nowhere else in the package's own code.
3. **The claims**, `src/claims.zig`: whether each view, accessor and node of
   a document is where it says, by checked arithmetic. `validate` and every
   reader go through it before they call cgltf.
4. **The idiomatic layer**, `src/document.zig`, `access.zig`, `indices.zig`,
   `memory.zig`, `file.zig` and `writer.zig`: error unions, slices, the
   adapters and the guards described below.
5. **The bindings**, `src/zcgltf.zig`: everything above re-exported flat, and
   `zcgltf.c` for the raw surface.

The library is one C translation unit, `src/cgltf_impl.c`, which defines
`CGLTF_IMPLEMENTATION` and `CGLTF_WRITE_IMPLEMENTATION` and includes the
headers once. It is static only: cgltf declares no export macro, so
a shared build would export nothing. The Zig module compiles no C.

zcgltf takes no build option but the target and mode, so two packages that
depend on it get one instance. The tests build a second library of their own
with the C under Zig's undefined-behaviour sanitizer, whose runtime Zig links
only into a compilation that is itself sanitized.

## The upstream

| | |
|---|---|
| Source | <https://github.com/jkuhlmann/cgltf> |
| Tag | `v1.15`, the newest release (GitHub, 2025-02-09; read 2026-12-21) |
| License | MIT, Johannes Kuhlmann; its writer MIT, Philip Rideout; its inlined jsmn tokenizer MIT, Serge Zaitsev. `THIRD-PARTY-NOTICES.txt` has the three notices |

`build.zig.zon` pins cgltf by commit and hash, and the build compiles that
tree with the series in `patches/cgltf` applied and nothing else. retrofit
applies it: each hunk only at the line it names, its context byte for byte,
or the build fails naming the patch, the file and the line. The installed
headers are the patched tree's. Line numbers cited here as `cgltf.h:N` are
upstream's in the patches and the patched header's elsewhere.

### The patches

Applied in this order; each message has its lines, its reason and whether
upstream's master still has the fault, and says so where the patch does not
apply there after those before it. A fix for each belongs upstream too.
`src/testing/patches.zig` calls the raw C surface for each from `0003` on,
since `zcgltf.c`'s callers have only the patches where the idiomatic layer
refuses first.

**`0001`, the attribute count.** Upstream's
`cgltf_parse_json_attribute_list` stores a list's count before allocating
the list (upstream `cgltf.h:2928`, then `2929`). When that allocation is
refused the count stays above zero with the list NULL, and `cgltf_free`,
called on the parse's error path, walks it (`cgltf.h:1910`). The process
dies where the caller should get `out_of_memory`.

Measured 2026-10-25 on Windows, by the every-fault sweep in
`src/testing/faults.zig`: unpatched, all four runs (two documents, the C
built with and without the sanitizer) crash at `cgltf.h:1910`, the sanitized
build with "member access within null pointer of type 'cgltf_attribute'".
Patched, every run passes.

**`0002`, the aligned reads.** Upstream reads every
multi-byte component through a typed pointer: `cgltf_calc_index_bound`
(`cgltf.h:1566`, `1574`), which `cgltf_validate` calls, and the component
readers behind the accessor API (`cgltf.h:2217` to `2261`, `2462` to
`2468`). Nothing makes those addresses aligned. A GLB's bin chunk is read in
place, at whatever alignment the caller's bytes have, and a document can
give an offset that is not a multiple of its component size, which nothing
in cgltf refuses before it reads. Either way the load is undefined
behaviour; x86 forgives it in practice, and strict-alignment targets need
not. The patch routes each such load through a `memcpy` of the component's
size, which is defined at any address and compiles to the same load where
the target allows.

Measured 2026-10-25 on Windows, with the C under Zig's sanitizer:
unpatched, `validate` stops at `cgltf.h:1566` with "load of misaligned
address ... for type 'unsigned short'" for a document whose index view
starts at byte 37 of an aligned heap buffer, and so does a GLB read in place
from the test binary's data in a release build; `readIndex` on that document
stops at `cgltf.h:2236`, and the fuzz properties, whose cases start at an odd
address, stop on a misaligned load too. Patched, all of them pass.

The whole series. All from `0003` on come from the review of 2026-12-22,
which read upstream with a hostile document in mind:

| patch | upstream |
|---|---|
| `0001` | a refused allocation of an attribute list left its count set, and `cgltf_free` walked the null list |
| `0002` | components of two and four bytes were read through typed pointers, at any address |
| `0003` | a sparse index wrote past the slice `unpack_floats` was given |
| `0004` | sparse values were read at the base view's stride; glTF 2.0.1 §5.4: "The elements are tightly packed" |
| `0005` | `cgltf_validate`'s sums and products wrapped, and it read indices before it checked the views they are in |
| `0006` | a refused allocation of material mappings was written through |
| `0007` | `unpack_indices` returned the count for 8-byte indices, and for 1-byte ones with a stride, and wrote none |
| `0008` | a normalized -128 read below -1; §3.11 gives `max(c / 127.0, -1.0)` |
| `0009` | `decode_string` read past a string that ends in a backslash or a short `\u`, and wrote a surrogate pair as no UTF-8 |
| `0010` | JSON of 2 GiB or more made the tokenizer's `int` positions negative |
| `0011` | the writer put offsets and counts through `int` |
| `0012` | the writer named `minVersion` `min_version` |
| `0013` | the writer put strings between quotes unescaped |
| `0014` | the writer replaced a document's extension names with the ones it knows |
| `0015` | the writer printed `inf` and `nan`, and a comma for a point in some locales |
| `0016` | the writer put no comma after `KHR_materials_unlit` |
| `0017` | the writer left out every extension the parser keeps as JSON |
| `0018` | the writer left out `EXT_meshopt_compression` |
| `0019` | the extras lost their quotes when they are a string, so they were no JSON |
| `0020` | `cgltf_copy_extras_json` wrote up to two bytes past a destination a little short |
| `0021` | a mesh's extras had no `data`, which says there are none |
| `0022` | the writer put a channel's extras where the parser does not read them |
| `0023` | the writer named `anisotropyStrength` `anisotropyFactor`, which the parser does not read |
| `0024` | the writer put `-1` or `invalid` for a value the parser did not know, or left it out, and reported success |
| `0025` | the size of the parser's tokens wrapped, and they were written past the block |
| `0026` | `cgltf_validate` climbed from every node to its root, the square of a chain's length |
| `0027` | a variant mapping's extras were copied for each of its variants: 1.25 GB for 100 KB of JSON |
| `0028` | the writer left out a buffer view's `target` |
| `0029` | the writer cut the bounds of an accessor of integers to 9 digits |
| `0030` | the writer made a mapping of each variant of one |
| `0031` | the writer left out an extension whose list is empty and went on naming it as used |
| `0032` | the parser called a refused allocation of an attribute's name invalid glTF, and a variant of -2 out of memory |
| `0033` | the parser read `1.5` as 1 under a locale with a decimal comma, and the writer undid a comma but no other decimal point |
| `0034` | a size past what a `cgltf_size` holds was cut to its low bits on a 32-bit target, and a negative one was 0 |
| `0035` | `cgltf_validate` read an accessor's indices again for each primitive or sparse accessor that shares them |
| `0036` | the parser took an index of -1 for none, `null` for 0 and one past an `int` for another, and a texture without an index for no texture |
| `0037` | a buffer's `uri` was opened, or decoded, with the escapes JSON has it in |
| `0038` | `cgltf_validate` held a primitive's indices to its vertices without the values of their sparse part |
| `0039` | the parser took the digits an integer starts with, so `1e3` and `1.5` were 1 |
| `0040` | the parser cut a number at 127 characters, and read as one what is no number |
| `0041` | a buffer's `uri` with a `%00` in it named the file before it |
| `0042` | `cgltf_validate` held a channel's output to its input by a product that wraps |
| `0043` | `cgltf_validate` took a sparse part of more elements than its accessor has |

### Moving the pin

1. `bay add --name cgltf git+https://github.com/jkuhlmann/cgltf#<commit>`, the new tag's,
   then update the table above and the version named in `README.md` and
   `src/zcgltf.zig`.
2. In a checkout of the new tag, `git am` the series, drop a patch upstream
   has taken, put what master does about each fault in its message, and
   whether the patch applies there, and write the series again with
   `git format-patch --no-numbered --zero-commit --no-signature`.
3. `bay test`. The ABI check refuses any changed layout, signature or
   enumerator, and any function the headers declare that no extern binds.
4. Re-read "What upstream does" below; the citations make that mechanical.

## What upstream does, and what zcgltf does about it

- **A document's sizes are allocated before they are checked.** A buffer's
  `byteLength` comes from the document. For a base64 data URI, upstream
  allocates that many bytes before decoding a character (`cgltf.h:1514`,
  `1325`), and its default file reader allocates the size before reading. So
  a document of a hundred bytes can ask for terabytes. `loadBuffers` and
  `loadBufferBase64` refuse a claim the URI's text cannot encode, before
  upstream allocates it, as the `IoError` upstream returns for it
  afterwards. The Zig reader refuses a read larger than the file, or over
  its `Limit`, before allocating.
- **The object-to-index helpers check ownership with `assert`**
  (`cgltf.h:2537`), which `NDEBUG` removes, after which a foreign object
  yields a garbage index. `indexOf` refuses an object that is not an
  element of the document's array, by address, before the helper runs, and
  brands the index with its type.
- **A key given twice in one object** is not refused as such: glTF 2.0
  (Specification.adoc, read 2026-12-23) says that keys should be unique, and
  that a client should use the last value. cgltf does that for a number, a
  flag, an index and a word of a list. A value it allocates for, as a name, an
  array, the attributes or the extras, is refused as `InvalidGltf` the second
  time, and two objects under one key are read into one, the later member
  last. A test gives each key of its documents twice. Open: the later of two
  objects should start from the defaults, as it is the last value. Today a
  second `KHR_materials_clearcoat` without a factor keeps the factor of the
  first.
- **Accessor and view reads trust the document.** Upstream's readers add the
  document's offsets and strides to a pointer and read (`cgltf.h:2371`,
  `2515`, `2534`), on the word of a `cgltf_validate` that nobody has to have
  called, or that ran before the buffers were loaded. `src/claims.zig` works
  out each span with checked arithmetic: the accessor's elements, its sparse
  indices and its sparse values inside their views, and the views inside
  their buffers. `validate` refuses by it with the rule and the object, and
  `readFloat`, `readUint`, `readIndex`, `unpackFloats`, `unpackIndices` and
  `bufferViewData` ask it on every call, so they return nothing where they
  would read past, whatever was validated. A sparse index is checked where it
  is read: past the accessor's count it refuses the read, past the caller's
  slice its value is left out, as the elements of the base are.
- **Sparse indices are bounded again with memory for each.** Where an index
  past the vertices may be replaced, patch `0038` takes the runs between the
  sparse indices, 32 bytes for each: 128 MB for a file of 12. Accessors may
  share the bytes of their sparse parts, so there is a limit on them all
  together, `sparse_indices_shared`, and a valid file can be past it. Open:
  glTF has the indices strictly increase. Once `validate` has checked that, a
  walk along both needs no memory.
- **Alignment is not validated.** glTF 2.0.1 (2021-10-11, read 2026-12-22)
  §3.6.2.4: "The offset of an accessor into a bufferView [...] and the offset
  of an accessor into a buffer [...] MUST be a multiple of the size of the
  accessor's component type", and a stated `byteStride` too. §5.3.1, of a
  sparse accessor's indices: "The buffer view and the optional byteOffset
  MUST be aligned to the componentType byte length." §5.4, of its values:
  "The elements are tightly packed. Data MUST be aligned following the same
  rules as the base accessor." `cgltf_validate` checks none of it.
  `validate` refuses each as `InvalidGltf`, naming the rule. It also refuses
  a vertex attribute, of a primitive or of a morph target, whose elements do
  not each start on a 4-byte boundary in its view, §3.6.2.4's other rule: its
  offset, and its stride, the view's or the element's size when the view sets
  none.
- **A document's nodes can go round.** cgltf refuses a node with two parents,
  not one that is its own ancestor, and `cgltf_node_transform_world` climbs
  for as long as there is a parent. `nodeTransformWorld` returns
  `error.NodesLoop` for such a node, and `validate` refuses the document,
  climbing to a node an earlier climb passed and no further, so a chain costs
  its length and not the square of it. A caller who asks for the world
  transform of every node of a chain still pays the square.
  `cgltf_validate` climbs the same way, and nothing else in cgltf follows a
  parent, a child or a skeleton.
- **The sampler's filters and wrap modes are the document's own integers.**
  cgltf casts them to its enums unchecked, so `FilterType` and `WrapMode` are
  open enums. Every other enum it fills it picks by comparison.
- **`unpackIndices` writes nothing when `T` is narrower than the accessor's
  component type** (`cgltf.h:2652`); it does not truncate. An accessor that
  is not scalars of u8, u16 or u32 holds no indices, and upstream read zeros,
  or a signed or a float component's bits, from one; it is refused.
- **A refused allocation is `OutOfMemory` wherever it falls.** Upstream's
  parser says invalid glTF for one of them, an attribute's name; patch `0032`
  returns its cause. The fault sweep refuses each allocation of a load once
  and takes `OutOfMemory` alone for it, and an error of `Error` for a failed
  file call.
- **The default file reader** opens with `fopen(path, "rb")`
  (`cgltf.h:1045`), which reads a narrow path in the ANSI code page on
  Windows, and sizes files with `long`-returning `ftell` outside MSVC
  (`cgltf.h:1060`), so a `.glb` over 2 GiB fails. `fileOptions` replaces it
  with `std.Io`: UTF-8 paths and 64-bit sizes on every toolchain.
- **The file writer, `cgltf_write_file`** (`cgltf_write.h:1245`), has the
  defects its doc comment in `src/c/write.zig` names. `writeFile` replaces
  it: the JSON serialized on the caller's allocator, the GLB assembled in
  Zig (glTF 2.0 §4.4), a size past its u32 refused with a rule naming it,
  and the file published by airlock at the caller's `Level`: written beside
  its destination, synced, renamed over it and its directory synced. It
  returns airlock's `Reached`, what the filesystem did, which can be less
  than was asked. A refused write leaves the destination old, or new and
  whole, never torn; `published_not_durable` is the refusal after the rename.
  The extern stays in `zcgltf.c`, excused in `ci/coverage.zig`. Without a
  type in the options it writes the type the document was parsed from, and it
  refuses to write as JSON a document whose buffer is in the bin chunk alone.
- **The writer** keeps a document's strings in the JSON form the parser left
  them in and escapes only what JSON does not take, so a name set or decoded
  by the caller goes in as it is; one decoded name reads as an escape, the
  one with a backslash before one of JSON's escape letters. It refuses a
  float that is infinite or not a number, and a value of one of glTF's lists
  that the parser did not know (`src/values.zig`), which upstream wrote as -1
  or `invalid`, or left out. One such value is known by its extension: the
  path of a channel with `KHR_animation_pointer` is `pointer`.
- **An extension is written back or the document is refused.** The names in
  `extensionsUsed` and `extensionsRequired` are written as the document has
  them, so a payload left out would make a file that says it has what it has
  not. An extension the parser does not read is kept as its JSON
  (`Extension.data`) and written from it, on every object whose type has
  `extensions`. On anything else the parser drops it without a word: a
  texture info, `pbrMetallicRoughness`, a camera's projection, a sparse
  part, a light, an animation's channel (whose `extensions` are its
  target's), an object inside another extension. `writeAlloc` and
  `writeFile` read the document's JSON for one and refuse with
  `extension_dropped`; `droppedExtension` names it, and a caller who writes
  without it sets `data.json` to null. Kept JSON is written as it was, so a
  caller who moves the objects an index in it names mends it. Extras the
  parser drops in the same places are not refused: no name in the document
  promises them.
- **What the writer does not keep.** The parser has no place for these, or
  the writer no way to tell them, and nothing refuses them:
  - an integer in an accessor's `min` or `max` past 2^24 that a float has
    not: `cgltf_accessor` holds floats, so 16777217 is 16777216 once read.
    4294967295 is written back, as no component is the 2^32 it is read as;
  - a `KHR_materials_variants` mapping's `name`, and a mapping of no
    variants; two neighbours of one material and no extras become one;
  - an `alphaCutoff` on a material that is not `MASK`, where it says nothing;
  - `KHR_lights_punctual`, `KHR_materials_variants` or
    `EXT_mesh_gpu_instancing` with nothing in its list, and its name in
    `extensionsUsed` and `extensionsRequired`: the schema of each
    (KhronosGroup/glTF, read 2026-12-23) asks for one item at least;
  - extras on what cgltf keeps no extras for, as below;
  - a value equal to glTF's default, a key glTF does not define, and a
    number's spelling.
- **Deprecated upstream:** `cgltf_copy_extras_json` (`cgltf.h:886`), bound
  but not wrapped, since `Extras.data` carries the same span; `Extras`'s
  `start_offset` and `end_offset` (`cgltf.h:263`, `264`), mirrored because a
  mirror must be whole. `ci/coverage.zig` excuses it.
- **Draco** (`KHR_draco_mesh_compression`) is parsed as metadata only;
  upstream ships no Draco decoder.
- **An IDE-only block** (`cgltf.h:919`) defines the implementation macros
  under `__INTELLISENSE__` and `__JETBRAINS_IDE__`; real compilations never
  define those.
- **No configuration macro changes a type's layout.** `CGLTF_MALLOC` and its
  kin (`cgltf.h:932`) swap internals at compile time and stay at their
  defaults, so the runtime hooks are the only customization and the caller
  and the library cannot disagree about a layout.

## Untrusted input

A glTF document comes from outside the program. `parse` takes it as
`Input`, aegis's `input.Untrusted([]const u8)`, and `parseFile`'s file
reaches the same parser. Everything a document claims (sizes, indices,
offsets, file names) is checked as above before it allocates or reads.

A document also names files. `loadBuffers` resolves a buffer's URI against
`gltf_path`, so a document from outside can name any path the process can
read, `..` included. Pass `null` to forbid file URIs, or give the reader a
`Limit` that bounds what one read may allocate.

Both parsers have fuzz targets in `src/testing/fuzz.zig`: shakedown
properties that mutate valid documents (the triangle as JSON and as GLB,
and a document holding every kind of object) and one whose index view is
misaligned, each case starting at an odd address, and then do everything a
caller does: load, validate, read each accessor through every reader and
each view, transform every node, index every object and write the document
out. Each step refuses, with one frame naming its call, or succeeds, every
owned object's index resolves, what is written parses again, and everything
allocated is freed. A third
property hands `loadBufferBase64` mutated base64 text and any claimed size:
it refuses with one frame or decodes exactly the size, and the bytes are
freed through their hooks. Three more, in `src/testing/layout.zig`, draw no
bytes but a structure, and hold the readers to a model of it: one accessor's
views, offsets, counts, strides and sparse part, from the whole range JSON
states, with the buffer loaded before `validate`, after it or with none;
nodes whose parents may go round; and a sampler's integers. `bay fuzz` hands the same properties to Zig's
fuzzer; preflight's hardened tier runs them with runtime safety on.
`ci/preflight.json` names the four entry points under `fuzz.parsers`:
preflight's report, which finds a parser by its name and parameters, found
one of them before.

## The caller's resources

Nothing in zcgltf or cgltf is process-wide. cgltf's hooks live in
`Options`, so every document can have its own allocator and its own reader.

- `memoryOptions(&allocator)` routes everything the parser allocates through
  a `std.mem.Allocator`. cgltf's `free_func` gets no size back, so the
  adapter puts a 16-byte header holding the block's length ahead of each
  block, which keeps the pointer cgltf sees aligned the way `malloc` would.
  The document `parse` returns is a `Document`, and the bytes
  `loadBufferBase64` decodes are a `Decoded`: the caller owns each and frees
  it with `deinit`, the bytes through the hooks they were allocated with,
  never with the allocator, whose `free` would get the wrong base and length.
- `fileOptions(&reader)` reads through the `FileReader`'s `std.Io`, refuses
  what its `Limit` does not allow, and keeps why it refused in `refusals`
  (an aegis `err.Context`), since cgltf reports every failed read as
  `io_error`.
- Both adapters capture a pointer, which must outlive every use of the
  options, the final `deinit` of the document included.
- The exception is upstream's: a document parsed without `memoryOptions`
  or `fileOptions` uses cgltf's `malloc`/`free` and `fopen` defaults.

## The ABI check

The externs and the mirror are hand-written, so nothing in either compiler
checks that they still agree with the headers, and a `cgltf_size` narrowed
to `c_int` links cleanly and corrupts. `src/testing/abi.zig` checks it at
compile time. The development build translates the installed headers, and
`src/cgltf_impl.h` over them (`cgltf_h`, on the test module only) and the check walks `src/c/` against
them by reflection:

- every struct field paired by name with its offset, so two same-sized
  fields swapped are caught though every offset holds;
- every scalar's size, alignment, signedness and kind, an enum by its
  backing integer;
- every function's arity and signature, callbacks signature-deep;
- every enumerator rebuilt from the enum's `upstream_prefix` and compared by
  value;
- the one anonymous union, `CameraData`, member by member wherever it is
  embedded.

The sweep runs both ways: a function the headers declare that no extern
binds fails the build, so binding every function is a build property. Floors
on the counts of types, fields and enumerators keep a sweep that matched
nothing from passing. The check's own vigilance is proved by tests that hand
it one drift each (fields swapped, a callback parameter narrowed, a
parameter dropped, signedness flipped, an enumerator renumbered, an enum
narrowed, union members exchanged, a field added, a helper named like an
export, a function no extern binds) and require it to name the drift. They
are comptime tests, so they hold for every target the gate compiles for,
each with the headers laid out for that target.

The check also counts two caller shapes, a float after more than six
integer-class parameters and a small all-float struct returned by value,
which zmeshopt's `docs/design.md` records as miscompiled and dodges with a
forwarding shim. cgltf's surface has neither, so zcgltf has no shim, and
both counts are pinned at zero: a pin that brings one is refused.

## Binding conventions

The check pairs the two sides by name, so a name off convention fails the
build:

| Zig | C |
|---|---|
| extern `cgltf_parse` | `cgltf_parse` |
| type `BufferView` | `cgltf_buffer_view` |
| `Result.data_too_short` | `cgltf_result_data_too_short` |
| typedef `Size` | `cgltf_size`, through the verified scalar table |

The scalar typedefs are the one table, because `Bool32` cannot be derived
from `cgltf_bool`; each row is verified against the real typedef.

The idiomatic layer folds `cgltf_result` into one `Error` set through
`check`, which also pushes a frame onto the caller's `Failure`: the call,
the rule (cgltf's result, or the check zcgltf runs first: a data URI's
claim, §3.6.2.4's alignments) and the object it names by kind and index,
since cgltf's result alone names neither. Values that are answers (a count,
an index) stay values. Wrappers take and return slices and never ask for a
length a slice knows. Functions are re-exported under the prefix-stripped
camelCase name (`parseFile` for `cgltf_parse_file`). A new declaration is a
mirror or an extern, a wrapper in its area, a re-export, and a test that
pins a value; `ci/coverage.zig` fails an extern no wrapper calls.

`build.zig.zon`'s version is the version's one home; `version()` reports it
through the build's options module.

## EXT_meshopt_compression

cgltf parses the extension and does not decode it. The host decodes, with
meshoptimizer (zmeshopt binds it), and the two packages meet only in the
host:

1. A compressed view has `has_meshopt_compression` set; `meshopt_compression`
   names the source buffer, region, element count, stride, mode and filter.
2. Decode the region by its mode and filter.
3. Write the decoded pointer to `view.data`. `bufferViewData`, and the
   accessor API through it, prefers `view.data` to the buffer.

`Document.deinit` releases every non-null `view.data` through
`memory.free_func` (`cgltf.h:1875`), so decoded bytes are allocated through
the document's own `MemoryOptions` and never freed by the caller. A
caller-set `Buffer.data` marked `.memory_free` is released the same way
(`cgltf.h:1890`). zmeshopt's `tests/interop.zig` runs this contract end to
end against a released zcgltf.

## Testing

`bay test` runs preflight's gate: formatting, the layer map, glint with the
rules of the strict profile in `glint.json` (aegis's A001 and A004 among them), the
documentation region, test imports, package paths, the version and the
changelog, the checks in `ci/`, a consumer build with fetching off, then the
suite twice,
against the C under Zig's undefined-behaviour sanitizer and without it:

- the ABI check and its drift proofs;
- behavioural tests per area, the adapters against `std.testing.allocator`;
- the every-fault sweep (`src/testing/faults.zig`): shakedown's
  `everyFault` loads a document from files through `memoryOptions` and the
  `FileReader`, refusing each allocation once and failing, shortening or
  canceling each `std.Io` call once, for the triangle and the document
  holding every kind of object;
- the same sweep over `writeFile` (`src/testing/write.zig`), through
  airlock's test seam, so its raw syncs and renames fail too: every refusal
  has a frame, the destination is old or whole, and nothing is left beside it;
- the fuzz properties, 256 cases each, and 4096 of an accessor's layout;
- the C smoke test, which includes `<cgltf.h>` through the artifact's
  installed headers with no Zig in the picture, the examples, built and
  run, and one smoke run of the bench.

The development build reaches zcgltf as a dependency, so the artifact,
headers and module tested are the ones a consumer gets.

## Measured cost

`bay dev bench` times each binding beside the same work written in C
(`bench/baseline.c`), which loops inside C. 0.2.0, ReleaseFast, Windows
laptop, 2026-10-25, medians of three runs:

| row | Zig | C |
|---|---|---|
| parse, 1000 nodes and 100 000 indexed vertices in a GLB, per document | 325–347 µs | 312–341 µs |
| the same through `memoryOptions` | 331–346 µs | |
| `validate`, the same document | 16.0–17.9 µs | 16.3–17.2 µs |
| `unpackFloats`, 100 000 float3, per accessor | 45.4–45.8 µs | 42.7–44.1 µs |
| `unpackIndices`, 100 000 u16 into u32, per accessor | 33.3–37.1 µs | 33.0–36.9 µs |
| `readFloat`, per element | 4.19–4.68 ns | 4.19–4.56 ns |
| `indexOf` of a node, per lookup | 2.06–2.26 ns | 1.31–1.47 ns |

Parse, `validate`, `unpackIndices` and `readFloat` are within the runs'
spread. `unpackFloats` measured 3–13% over C in every run that day; the
binding is one call and a slice per accessor, so the gap is not its work,
and what it is was not established. `indexOf` pays about 0.8 ns for checking
that the document holds the object, which upstream's NDEBUG build does not
check at all.

The aligned-reads patch was measured against the header without it, three
runs of each, interleaved: every row's ranges overlap (`validate` 15.8–17.6
µs without it, `unpackIndices` 33.2–36.3 µs, `readFloat` 4.25–4.47 ns), so
its cost is below what these runs resolve.

Since 0.2.0 every reader works out where the accessor's bytes are before it
reads. For `unpackFloats` that is once an accessor. For `readFloat` it is once
an element and costs more than the read: against 0.2.0's bench, five runs of
each in turn on 2026-12-23, medians of 30–33 ns an element where 0.2.0 took
14–16 ns, and the C row 14–17 ns in nine of ten. The machine was at other
work, so the times are long and only their ratio, about two, is a result.
`unpackFloats` took the same in both, about 1 to 2 ns an element, so a loop
over an accessor belongs there.

## Contributing

- A change to cgltf is a patch in `patches/cgltf`, with its reason and its
  evidence in its message and here. A fix belongs upstream too.
- Comments state contracts, not narrative; `ci/comments.zig` holds the
  register and the block caps.
- `bay test` is the bar, and the gate is the same in CI.
