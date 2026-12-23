/*
 * zcgltf — the one translation unit. cgltf is implementation-in-header;
 * this file instantiates parser and writer together, exactly once.
 * cgltf_impl.h includes cgltf_write.h, and that cgltf.h, so one include
 * serves all.
 */
#define CGLTF_IMPLEMENTATION
#define CGLTF_WRITE_IMPLEMENTATION
#include "cgltf_impl.h"

cgltf_result zcgltf_index_bounds(const cgltf_data* data, cgltf_size* bounds, cgltf_size* out_reads)
{
	return cgltf_index_bounds(data, bounds, out_reads);
}
