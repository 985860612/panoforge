#ifndef PANOFORGE_PANO_CORE_H
#define PANOFORGE_PANO_CORE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum PFProjection {
    PFProjectionRectilinear = 0,
    PFProjectionCylindrical = 1,
    PFProjectionSpherical = 2,
    PFProjectionFisheye = 3
} PFProjection;

typedef struct PFImageInfo {
    int width;
    int height;
    int is_raw;
    int bits_per_channel;
    char make[64];
    char model[64];
} PFImageInfo;

typedef enum PFRenderQuality {
    PFRenderQualityPreview = 0,
    PFRenderQualityOriginal = 1
} PFRenderQuality;

typedef struct PFStitchOptions {
    int projection;
    int seamless_tone;
    int prefer_sharp_regions;
    int render_quality;
    double crop_percent;
    double fan_percent;
    double center_bulge_percent;
    int edge_anchoring;
    int preserve_full_canvas;
} PFStitchOptions;

typedef struct PFRenderInfo {
    int width;
    int height;
    int bits_per_channel;
    int selected_image_count;
} PFRenderInfo;

typedef void (*PFProgressCallback)(
    double progress,
    const char *stage,
    void *context
);

typedef int (*PFCancelCallback)(void *context);

typedef void (*PFPanoramaCandidateCallback)(
    int candidate_index,
    int candidate_count,
    int photo_index,
    int photo_count,
    const char *path,
    double confidence,
    double coverage,
    void *context
);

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

int pf_stitch_manifest_ex(
    const char *manifest_path,
    const char *output_path,
    const PFStitchOptions *options,
    PFRenderInfo *render_info,
    PFProgressCallback progress_callback,
    PFCancelCallback cancel_callback,
    void *callback_context,
    char *error,
    size_t error_capacity
);

int pf_stitch_files_ex(
    const char *const *input_paths,
    size_t input_count,
    const char *output_path,
    const PFStitchOptions *options,
    PFRenderInfo *render_info,
    PFProgressCallback progress_callback,
    PFCancelCallback cancel_callback,
    void *callback_context,
    char *error,
    size_t error_capacity
);

int pf_discover_panorama_sets(
    const char *const *input_paths,
    size_t input_count,
    PFPanoramaCandidateCallback candidate_callback,
    PFProgressCallback progress_callback,
    PFCancelCallback cancel_callback,
    void *callback_context,
    char *error,
    size_t error_capacity
);

#ifdef __cplusplus
}
#endif

#endif
