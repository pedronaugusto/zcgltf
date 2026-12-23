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

/* A number is read and written with a point where the locale has a comma, or
 * a slash. Returns 0 when it is; prints when the machine has no such locale. */
static int check_decimal_points(const cgltf_options* options) {
    static const char* const names[] = {"de-DE", "de_DE.UTF-8", "de_DE", "fa-IR", "fa_IR.UTF-8"};
    static const char text[] =
        "{\"asset\":{\"version\":\"2.0\"},\"nodes\":[{\"translation\":[0.5,-1.25e1,3]}]}";
    char json[1024];
    char number[16];
    size_t i;
    int checked = 0;
    int bad = 0;

    for (i = 0; !bad && i < sizeof(names) / sizeof(names[0]); ++i) {
        cgltf_data* data = NULL;
        if (!setlocale(LC_NUMERIC, names[i])) continue;
        snprintf(number, sizeof(number), "%.1f", 0.5);
        if (strcmp(number, "0.5") == 0) continue;
        checked = 1;
        if (cgltf_parse(options, text, sizeof(text) - 1, &data) != cgltf_result_success) {
            fprintf(stderr, "%s: not parsed\n", names[i]);
            bad = 1;
            break;
        }
        if (data->nodes[0].translation[0] != 0.5f || data->nodes[0].translation[1] != -12.5f) {
            fprintf(stderr, "%s: 0.5 and -12.5 read as %g and %g\n", names[i],
                    data->nodes[0].translation[0], data->nodes[0].translation[1]);
            bad = 1;
        }
        data->nodes[0].translation[0] = 0.5f;
        data->nodes[0].translation[1] = -12.5f;
        if (cgltf_write(options, json, sizeof(json), data) == 0 || !strstr(json, "[0.5, -12.5, 3]")) {
            fprintf(stderr, "%s: written as %s\n", names[i], json);
            bad = 1;
        }
        cgltf_free(data);
    }
    setlocale(LC_NUMERIC, "C");
    if (!checked) printf("no locale here has another decimal point: not checked\n");
    return bad;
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

    if (check_decimal_points(&options) != 0) return 1;

    cgltf_free(data);
    printf("zcgltf c smoke test passed\n");
    return 0;
}
