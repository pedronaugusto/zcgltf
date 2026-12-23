/*
 * zcgltf C smoke test: proves the installed headers and static library are
 * usable from plain C with no Zig anywhere — the headers resolve through
 * the library's installed headers, not an include path into the tree — and
 * checks values, not just linkage.
 */
#include <cgltf.h>
#include <cgltf_write.h>

#include <locale.h>
#include <stdio.h>
#include <string.h>

static const char k_gltf[] =
    "{\"asset\":{\"version\":\"2.0\"},"
    "\"scene\":0,"
    "\"scenes\":[{\"nodes\":[0]}],"
    "\"nodes\":[{\"name\":\"root\"}]}";

/* A number is written with a point where the locale's is a comma. Returns 0
 * when it is, or when the machine has no such locale, which is printed. */
static int check_comma_locale(const cgltf_options* options, cgltf_data* data) {
    static const char* const names[] = {"de-DE", "de_DE.UTF-8", "de_DE", "fr_FR.UTF-8"};
    char json[1024];
    char number[16];
    size_t i;
    const char* set = NULL;

    for (i = 0; !set && i < sizeof(names) / sizeof(names[0]); ++i)
        set = setlocale(LC_NUMERIC, names[i]);
    snprintf(number, sizeof(number), "%.1f", 0.5);
    if (!set || strcmp(number, "0,5") != 0) {
        setlocale(LC_NUMERIC, "C");
        printf("no locale with a decimal comma here: not checked\n");
        return 0;
    }
    data->nodes[0].has_translation = 1;
    data->nodes[0].translation[0] = 0.5f;
    if (cgltf_write(options, json, sizeof(json), data) == 0 || !strstr(json, "[0.5, 0, 0]")) {
        fprintf(stderr, "written under a decimal comma: %s\n", json);
        return 1;
    }
    setlocale(LC_NUMERIC, "C");
    return 0;
}

int main(void) {
    cgltf_options options;
    cgltf_data* data = NULL;
    cgltf_result result;
    cgltf_size json_size;

    memset(&options, 0, sizeof(options));

    result = cgltf_parse(&options, k_gltf, sizeof(k_gltf) - 1, &data);
    if (result != cgltf_result_success) {
        fprintf(stderr, "cgltf_parse: %d\n", (int)result);
        return 1;
    }
    result = cgltf_validate(data);
    if (result != cgltf_result_success) {
        fprintf(stderr, "cgltf_validate: %d\n", (int)result);
        return 1;
    }
    if (data->scenes_count != 1 || data->nodes_count != 1) {
        fprintf(stderr, "unexpected counts: %d scenes, %d nodes\n",
                (int)data->scenes_count, (int)data->nodes_count);
        return 1;
    }
    if (data->scene != &data->scenes[0] ||
        cgltf_node_index(data, &data->nodes[0]) != 0) {
        fprintf(stderr, "scene/node wiring is wrong\n");
        return 1;
    }

    /* The writer, size-query form: proves cgltf_write.h linked too. */
    json_size = cgltf_write(&options, NULL, 0, data);
    if (json_size == 0) {
        fprintf(stderr, "cgltf_write returned 0 for a valid document\n");
        return 1;
    }

    if (check_comma_locale(&options, data) != 0) return 1;

    cgltf_free(data);
    printf("zcgltf c smoke test passed\n");
    return 0;
}
