#ifndef PANOFORGE_PANO_CORE_H
#define PANOFORGE_PANO_CORE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PFProjection {
    PFProjectionRectilinear = 0,
    PFProjectionCylindrical = 1,
    PFProjectionSpherical = 2
} PFProjection;

typedef struct PFImageInfo {
    int width;
    int height;
    int is_raw;
    int bits_per_channel;
    char make[64];
    char model[64];
} PFImageInfo;

const char *pf_core_version(void);

int pf_probe_image(
    const char *path,
    PFImageInfo *info,
    char *error,
    size_t error_capacity
);

int pf_render_preview(
    const char *input_path,
    const char *output_path,
    int maximum_edge,
    char *error,
    size_t error_capacity
);

int pf_stitch_files(
    const char *const *input_paths,
    size_t input_count,
    const char *output_path,
    int projection,
    int seamless_tone,
    int prefer_sharp_regions,
    char *error,
    size_t error_capacity
);

int pf_stitch_manifest(
    const char *manifest_path,
    const char *output_path,
    int projection,
    int seamless_tone,
    int prefer_sharp_regions,
    char *error,
    size_t error_capacity
);

#ifdef __cplusplus
}
#endif

#endif
