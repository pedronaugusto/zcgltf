/* The work of each bench row, written in C against cgltf directly: the
 * number the binding's own row is read against. Each loops `times` times
 * inside C, so no call crosses from Zig per unit. */
#include <stdint.h>

#include "cgltf.h"

uint64_t zcgltf_baseline_parse(const void* bytes, size_t size, uint64_t times)
{
	uint64_t nodes = 0;
	cgltf_options options = {0};
	for (uint64_t i = 0; i < times; ++i)
	{
		cgltf_data* data = NULL;
		if (cgltf_parse(&options, bytes, size, &data) != cgltf_result_success)
			return UINT64_MAX;
		nodes += data->nodes_count;
		cgltf_free(data);
	}
	return nodes;
}

uint64_t zcgltf_baseline_unpack(const cgltf_accessor* accessor, float* out, size_t count, uint64_t times)
{
	uint64_t written = 0;
	for (uint64_t i = 0; i < times; ++i)
		written += cgltf_accessor_unpack_floats(accessor, out, count);
	return written;
}

float zcgltf_baseline_read(const cgltf_accessor* accessor, uint64_t times)
{
	float sum = 0;
	float element[3];
	for (uint64_t i = 0; i < times; ++i)
	{
		cgltf_accessor_read_float(accessor, i % accessor->count, element, 3);
		sum += element[0];
	}
	return sum;
}

uint64_t zcgltf_baseline_node_index(const cgltf_data* data, uint64_t times)
{
	uint64_t sum = 0;
	for (uint64_t i = 0; i < times; ++i)
		sum += cgltf_node_index(data, &data->nodes[i % data->nodes_count]);
	return sum;
}

uint64_t zcgltf_baseline_unpack_indices(const cgltf_accessor* accessor, uint32_t* out, size_t count, uint64_t times)
{
	uint64_t written = 0;
	for (uint64_t i = 0; i < times; ++i)
		written += cgltf_accessor_unpack_indices(accessor, out, sizeof(uint32_t), count);
	return written;
}

int zcgltf_baseline_validate(cgltf_data* data, uint64_t times)
{
	for (uint64_t i = 0; i < times; ++i)
		if (cgltf_validate(data) != cgltf_result_success)
			return 1;
	return 0;
}
