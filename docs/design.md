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
   `write.zig`: every function both headers declare, hand-written. `extern`
   appears nowhere else in the package's own code.
3. **The idiomatic layer**, `src/document.zig`, `access.zig`, `indices.zig`,
   `memory.zig`, `file.zig` and `writer.zig`: error unions, slices, the
   adapters and the guards described below.
4. **The bindings**, `src/zcgltf.zig`: everything above re-exported flat, and
   `zcgltf.c` for the raw surface.

The library is one C translation unit, `src/cgltf_impl.c`, which defines
`CGLTF_IMPLEMENTATION` and `CGLTF_WRITE_IMPLEMENTATION` and includes
`cgltf_write.h` once. It is static only: cgltf declares no export macro, so
a shared build would export nothing. The Zig module compiles no C.

`-Dsanitize_c=true` compiles the C with Zig's undefined-behaviour sanitizer.
It is off by default and not tied to `optimize`: the sanitizer calls into a
runtime linked only into a compilation that is itself sanitized, so a
consumer who did not forward `optimize` would get an undefined
`__ubsan_handle_*` symbol naming nothing they can act on. The option is
mirrored into the `zcgltf_options` module, so the Zig side cannot disagree
with how the C was compiled.

## The vendored upstream

| | |
|---|---|
| Source | <https://github.com/jkuhlmann/cgltf> |
| Version | 1.15 (`cgltf.h:4`) |
| Tag | `v1.15` |
| Commit | `360db1a95480fe102ae9c69b27c5d101167ff5ba` |
| License | MIT (`libs/cgltf/LICENSE`); its inlined jsmn tokenizer is MIT too |

Taken: `cgltf.h`, `cgltf_write.h` and `LICENSE`, whole. Left out: upstream's
`test/` and `fuzz/` directories and its repository documentation.

`libs/cgltf` is upstream at that commit with the patches in `libs/patches`
applied, and nothing else. `src/testing/vendor.zig` holds that: the
development build fetches upstream at the commit by URL and hash (the dev
dependency `cgltf`), the test applies each named patch to upstream's file
and compares the result with the vendored one byte for byte, with no
exclusion list. A patch that no longer applies where its hunk says is
refused rather than applied loosely. The test also requires this file to
name the commit `build.zig.zon` pins.

### The patches

Two, applied in this order. A fix for each belongs upstream too.

**`libs/patches/cgltf-attribute-count.patch`.** Upstream's
`cgltf_parse_json_attribute_list` stores a list's count before allocating
the list (upstream `cgltf.h:2928`, then `2929`). When that allocation is
refused the count stays above zero with the list NULL, and `cgltf_free`,
called on the parse's error path, walks it (`cgltf.h:1910`). The process
dies where the caller should get `out_of_memory`.

Measured 2026-10-25 on Windows, by the every-fault sweep in
`src/testing/faults.zig`: unpatched, all four runs (two documents, the C
built with and without the sanitizer) crash at `cgltf.h:1910`, the sanitized
build with "member access within null pointer of type 'cgltf_attribute'".
Patched, every run passes. Upstream's master, `85cd62382d` (its last commit
2026-02-02, read 2026-10-25), has the same code.

**`libs/patches/cgltf-aligned-reads.patch`.** Upstream reads every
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
address, stop on a misaligned load too. Patched, all of them pass. Master `85cd62382d`
has the same reads.

### Re-vendoring

1. Copy the new tag's `cgltf.h`, `cgltf_write.h` and `LICENSE` over
   `libs/cgltf/`, then apply each patch in `libs/patches`; drop a patch
   upstream has taken, and remove it from `vendor_patches` in `build.zig`.
2. Re-pin the dev dependency: `bay add --dev --name cgltf
   git+https://github.com/jkuhlmann/cgltf?ref=<tag>`, then update the table
   above and the version named in `README.md` and `src/zcgltf.zig`.
3. `bay test`. The vendor test refuses a copy that is not upstream plus its
   patches; the ABI check refuses any changed layout, signature or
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
- **Accessor and view reads trust the document.** Upstream's per-element
  readers compute `offset + stride * index` against nothing (`cgltf.h:2371`,
  `2515`, `2534`); `readFloat`, `readUint` and `readIndex` refuse an index
  past the accessor's count. `cgltf_buffer_view_data` adds the view's offset
  to its buffer unchecked; `bufferViewData` refuses a view that runs past its
  buffer, which only `validate` would otherwise catch. Call `validate`
  before reading a document from outside: it bounds every accessor and view.
- **Alignment is not validated.** glTF 2.0.1 §3.6.2.4 requires an accessor's
  offset into its view and into its buffer, and its view's stride, to be
  multiples of its component size; `cgltf_validate` checks none of it.
  `validate` refuses such an accessor as `InvalidGltf` before
  `cgltf_validate` runs. The spec puts no such rule on a sparse accessor's
  offsets (§5.3.2, §5.4.2), so those are not refused; the aligned-reads patch
  makes reading them defined. `validate` also refuses a vertex attribute,
  of a primitive or of a morph target, whose elements do not each start on
  a 4-byte boundary in its view, §3.6.2.4's other rule: its offset, and its
  stride, the view's or the element's size when the view sets none.
- **`unpackIndices` writes nothing when `T` is narrower than the accessor's
  component type** (`cgltf.h:2652`); it does not truncate.
- **Some refused allocations are reported as `InvalidGltf`**: upstream's
  string parse returns a JSON error when its allocation fails. The fault
  sweep therefore accepts any error of `Error` when a fault was injected,
  and still fails on a crash, a leak or a document read back wrong.
- **The default file reader** opens with `fopen(path, "rb")`
  (`cgltf.h:1045`), which reads a narrow path in the ANSI code page on
  Windows, and sizes files with `long`-returning `ftell` outside MSVC
  (`cgltf.h:1060`), so a `.glb` over 2 GiB fails. `fileOptions` replaces it
  with `std.Io`: UTF-8 paths and 64-bit sizes on every toolchain.
- **The file writer, `cgltf_write_file`** (`cgltf_write.h:1245`), has the
  defects its doc comment in `src/c/write.zig` names. `writeFile` replaces
  it: the JSON serialized on the caller's allocator, the GLB assembled in
  Zig (glTF 2.0 §4.4), a size past its u32 refused with a rule naming it,
  and the file written through `std.Io` beside its destination, synced and
  renamed over it, so a refused write leaves the destination old, or new
  and whole, never torn.
  The extern stays in `zcgltf.c`, excused in `ci/coverage.zig`. The writer
  has no handling for `EXT_meshopt_compression`, so a document parsed from
  a compressed asset writes back without the extension.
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
owned object's index resolves, and everything allocated is freed. A third
property hands `loadBufferBase64` mutated base64 text and any claimed size:
it refuses with one frame or decodes exactly the size, and the bytes are
freed through their hooks. `bay fuzz` hands the same properties to Zig's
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
compile time. The development build translates the vendored headers
(`cgltf_h`, on the test module only) and the check walks `src/c/` against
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
both counts are pinned at zero: a re-vendor that brings one is refused.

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
rules `ci/preflight.json` gates (aegis's A001 to A006 among them), the
documentation region, test imports, package paths, the version and the
changelog, the checks in `ci/`, a consumer build with fetching off, then the
suite twice,
against the C under Zig's undefined-behaviour sanitizer and without it:

- the ABI check and its drift proofs, and the vendor test;
- behavioural tests per area, the adapters against `std.testing.allocator`;
- the every-fault sweep (`src/testing/faults.zig`): shakedown's
  `everyFault` loads a document from files through `memoryOptions` and the
  `FileReader`, refusing each allocation once and failing, shortening or
  canceling each `std.Io` call once, for the triangle and the document
  holding every kind of object;
- the fuzz properties, 256 cases each;
- the C smoke test, which includes `<cgltf.h>` through the artifact's
  installed headers with no Zig in the picture, the examples, built and
  run, and one smoke run of the bench.

The development build reaches zcgltf as a dependency, so the artifact,
headers and module tested are the ones a consumer gets.

## Measured cost

`bay dev bench` times each binding beside the same work written in C
(`bench/baseline.c`), which loops inside C. ReleaseFast, Windows laptop,
2026-10-25, medians of three runs:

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

## Contributing

- A change to `libs/cgltf` is a patch in `libs/patches`, named in
  `build.zig`, with its reason and its evidence in the patch's header and
  here; the vendor test refuses anything else. A fix belongs upstream too.
- Comments state contracts, not narrative; `ci/comments.zig` holds the
  register and the block caps.
- `bay test` is the bar, and the gate is the same in CI.
