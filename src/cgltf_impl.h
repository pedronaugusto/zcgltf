/*
 * What src/cgltf_impl.c adds to cgltf's own functions. src/c/impl.zig
 * declares it, and src/testing/abi.zig holds the two to each other. It is
 * not installed.
 */
#ifndef ZCGLTF_IMPL_H
#define ZCGLTF_IMPL_H

#include "cgltf_write.h"

/*
 * What cgltf_validate holds the indices of a document to, of which it says
 * only that one is past its elements, not whose it is: four numbers for each
 * accessor, those of the enum with cgltf_bound_kinds. out_reads is how many
 * indices were read. The accessors are inside their views. invalid_gltf is
 * for sparse parts that share more bytes than are read for them.
 */
cgltf_result zcgltf_index_bounds(const cgltf_data* data, cgltf_size* bounds, cgltf_size* out_reads);

#endif
