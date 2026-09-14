# Decoding EXT_meshopt_compression

cgltf parses `EXT_meshopt_compression` and stops there: decoding is
meshoptimizer's, and it is the sibling package zmeshopt that binds it. Neither
package depends on the other. The decode is a loop the host writes, and the
two packages meet only in `tests/interop/`, a package of its own that depends
on both.

## The contract

1. A compressed buffer view has `has_meshopt_compression` set, and
   `meshopt_compression` names the source buffer, the region, the element
   count and the stride.
2. Decode that region with zmeshopt — `decodeVertexBuffer`,
   `decodeIndexBuffer` or `decodeIndexSequence` according to its `mode`, then
   the filter named by its `filter`.
3. Write the decoded pointer into `view.data`. `bufferViewData`, and through
   it the whole accessor API, prefers `view.data` over the underlying buffer,
   so the decoded bytes are read transparently from then on.

## Ownership

Ownership transfers with the pointer. `free` releases every non-null
`view.data` through `memory.free_func` (`cgltf.h:1875`), so the decoded bytes
must be allocated through the document's own `MemoryOptions` and must not be
freed by the caller. `Buffer.data` carries the same rule: a caller-set pointer
marked `.memory_free` is released by `cgltf_free` through `memory.free_func`
(`cgltf.h:1890`).

## What is tested

`tests/interop/` runs the contract end to end — zmeshopt encodes a mesh,
zcgltf parses the asset written around it, zmeshopt decodes what cgltf's
metadata points at, and cgltf's accessor API reads the result — through every
`mode` and the exponential filter, against a released zmeshopt pinned by URL
and hash. It is a default step of `ci/run.sh` and a job of its own in CI. On
its own:

```sh
zig build --build-file tests/interop/build.zig run
```

## Writing back

`cgltf_write.h` has no handling for the extension at all, so a document parsed
from a meshopt-compressed asset writes back without it. Parsing support is
one-way; see UPSTREAM.md.
