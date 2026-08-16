#include "PanoCore.h"

#include <chrono>
#include <cstring>
#include <iostream>
#include <thread>
#include <vector>

namespace {

void print_progress(double progress, const char *stage, void *) {
    std::cout << static_cast<int>(progress * 100) << "% " << (stage ? stage : "") << "\n";
}

struct CancellationState {
    int progress_calls = 0;
};

void count_progress(double, const char *, void *context) {
    static_cast<CancellationState *>(context)->progress_calls += 1;
}

void print_candidate(
    int candidate_index,
    int candidate_count,
    int photo_index,
    int photo_count,
    const char *path,
    double confidence,
    double coverage,
    void *
) {
    if (photo_index == 0) {
        std::cout << "CANDIDATE " << candidate_index + 1 << "/" << candidate_count
                  << " photos=" << photo_count << " confidence=" << confidence
                  << " coverage=" << coverage << "\n";
    }
    std::cout << "  " << (path ? path : "") << "\n";
}

int cancel_after_progress(void *context) {
    return static_cast<CancellationState *>(context)->progress_calls >= 3 ? 1 : 0;
}

}  // namespace

int main(int argc, char **argv) {
    if (std::strcmp(pf_core_version(), "0.6.0") != 0) {
        std::cerr << "Unexpected PanoCore version\n";
        return 1;
    }

    char error[256] = {};
    const int result = pf_stitch_manifest(
        "/path/that/does/not/exist",
        "/tmp/panoforge-smoke.jpg",
        PFProjectionCylindrical,
        1,
        1,
        error,
        sizeof(error)
    );
    if (result == 0 || std::strstr(error, "manifest") == nullptr) {
        std::cerr << "Error propagation smoke test failed\n";
        return 1;
    }

    std::memset(error, 0, sizeof(error));
    const int discovery_validation = pf_discover_panorama_sets(
        nullptr, 0, nullptr, nullptr, nullptr, nullptr, error, sizeof(error)
    );
    if (discovery_validation == 0 || std::strstr(error, "three input") == nullptr) {
        std::cerr << "Discovery input validation smoke test failed\n";
        return 1;
    }

    if (argc == 4 && std::strcmp(argv[1], "--preview") == 0) {
        std::memset(error, 0, sizeof(error));
        int preview_result = 1;
        std::thread decoder([&] {
            preview_result = pf_render_preview(argv[2], argv[3], 2000, error, sizeof(error));
        });
        decoder.join();
        if (preview_result != 0) {
            std::cerr << "RAW preview failed: " << error << "\n";
            return 1;
        }
        std::cout << "Wrote preview to " << argv[3] << "\n";
        return 0;
    }

    if (argc >= 5 && std::strcmp(argv[1], "--discover") == 0) {
        std::vector<const char *> inputs;
        for (int index = 2; index < argc; ++index) {
            inputs.push_back(argv[index]);
        }
        std::memset(error, 0, sizeof(error));
        const int discovery_result = pf_discover_panorama_sets(
            inputs.data(),
            inputs.size(),
            &print_candidate,
            &print_progress,
            nullptr,
            nullptr,
            error,
            sizeof(error)
        );
        if (discovery_result != 0) {
            std::cerr << "Panorama discovery failed: " << error << "\n";
            return 1;
        }
        return 0;
    }

    if (argc >= 4 && (
        std::strcmp(argv[1], "--advanced-preview") == 0 ||
        std::strcmp(argv[1], "--advanced-original") == 0 ||
        std::strcmp(argv[1], "--advanced-fisheye") == 0 ||
        std::strcmp(argv[1], "--advanced-fan") == 0 ||
        std::strcmp(argv[1], "--advanced-fan-negative") == 0 ||
        std::strcmp(argv[1], "--advanced-fisheye-fan") == 0 ||
        std::strcmp(argv[1], "--advanced-fan-original") == 0 ||
        std::strcmp(argv[1], "--advanced-bulge") == 0 ||
        std::strcmp(argv[1], "--advanced-bulge-negative") == 0 ||
        std::strcmp(argv[1], "--advanced-fisheye-bulge") == 0 ||
        std::strcmp(argv[1], "--advanced-bulge-original") == 0 ||
        std::strcmp(argv[1], "--advanced-bulge-unanchored") == 0 ||
        std::strcmp(argv[1], "--advanced-fan-anchored") == 0 ||
        std::strcmp(argv[1], "--advanced-anchored-combined") == 0 ||
        std::strcmp(argv[1], "--advanced-repeat") == 0 ||
        std::strcmp(argv[1], "--advanced-cancel") == 0
    )) {
        std::memset(error, 0, sizeof(error));
        const bool original = std::strcmp(argv[1], "--advanced-original") == 0 ||
            std::strcmp(argv[1], "--advanced-fan-original") == 0 ||
            std::strcmp(argv[1], "--advanced-bulge-original") == 0;
        const bool fisheye = std::strcmp(argv[1], "--advanced-fisheye") == 0 ||
            std::strcmp(argv[1], "--advanced-fisheye-fan") == 0 ||
            std::strcmp(argv[1], "--advanced-fisheye-bulge") == 0;
        const bool fan = std::strcmp(argv[1], "--advanced-fan") == 0 ||
            std::strcmp(argv[1], "--advanced-fisheye-fan") == 0 ||
            std::strcmp(argv[1], "--advanced-fan-original") == 0 ||
            std::strcmp(argv[1], "--advanced-fan-anchored") == 0 ||
            std::strcmp(argv[1], "--advanced-anchored-combined") == 0;
        const bool bulge = std::strcmp(argv[1], "--advanced-bulge") == 0 ||
            std::strcmp(argv[1], "--advanced-bulge-negative") == 0 ||
            std::strcmp(argv[1], "--advanced-fisheye-bulge") == 0 ||
            std::strcmp(argv[1], "--advanced-bulge-original") == 0 ||
            std::strcmp(argv[1], "--advanced-bulge-unanchored") == 0 ||
            std::strcmp(argv[1], "--advanced-anchored-combined") == 0;
        PFStitchOptions options{};
        options.projection = fisheye
            ? PFProjectionFisheye
            : PFProjectionCylindrical;
        options.seamless_tone = 1;
        options.prefer_sharp_regions = 1;
        options.render_quality = original ? PFRenderQualityOriginal : PFRenderQualityPreview;
        options.fan_percent = std::strcmp(argv[1], "--advanced-fan-negative") == 0
            ? -45.0
            : fan ? 45.0 : 0.0;
        options.center_bulge_percent =
            std::strcmp(argv[1], "--advanced-bulge-negative") == 0 ||
            std::strcmp(argv[1], "--advanced-bulge-unanchored") == 0 ||
            std::strcmp(argv[1], "--advanced-anchored-combined") == 0
                ? -45.0
                : bulge ? 45.0 : 0.0;
        options.edge_anchoring =
            std::strcmp(argv[1], "--advanced-bulge-unanchored") == 0 ? 0 : 1;
        PFRenderInfo info{};
        const bool should_cancel = std::strcmp(argv[1], "--advanced-cancel") == 0;
        CancellationState cancellation_state;
        std::vector<const char *> inputs;
        for (int index = 3; index < argc; ++index) {
            inputs.push_back(argv[index]);
        }
        const bool repeat = std::strcmp(argv[1], "--advanced-repeat") == 0;
        int stitch_result = 0;
        const int render_count = repeat ? 2 : 1;
        for (int render = 0; render < render_count; ++render) {
            if (repeat && render == 1) {
                options.center_bulge_percent = -35.0;
                options.crop_percent = 2.0;
            }
            const auto started_at = std::chrono::steady_clock::now();
            stitch_result = pf_stitch_files_ex(
                inputs.data(),
                inputs.size(),
                argv[2],
                &options,
                &info,
                should_cancel ? &count_progress : &print_progress,
                should_cancel ? &cancel_after_progress : nullptr,
                should_cancel ? &cancellation_state : nullptr,
                error,
                sizeof(error)
            );
            const double elapsed = std::chrono::duration<double>(
                std::chrono::steady_clock::now() - started_at
            ).count();
            if (repeat) {
                std::cout << "Render " << render + 1 << " elapsed " << elapsed
                          << " seconds at " << info.width << "x" << info.height << "\n";
            }
            if (stitch_result != 0) {
                break;
            }
        }
        if (should_cancel && stitch_result == 4) {
            std::cout << "Cancellation smoke test passed\n";
            return 0;
        }
        if (stitch_result != 0) {
            std::cerr << "Advanced stitch failed: " << error << "\n";
            return 1;
        }
        std::cout << "Wrote " << info.width << "x" << info.height << " at "
                  << info.bits_per_channel << " bits from " << info.selected_image_count
                  << " selected images\n";
        return 0;
    }

    if (argc >= 4) {
        std::memset(error, 0, sizeof(error));
        std::vector<const char *> inputs;
        for (int index = 2; index < argc; ++index) {
            inputs.push_back(argv[index]);
        }
        const int stitch_result = pf_stitch_files(
            inputs.data(),
            inputs.size(),
            argv[1],
            PFProjectionCylindrical,
            1,
            1,
            error,
            sizeof(error)
        );
        if (stitch_result != 0) {
            std::cerr << "End-to-end stitch failed: " << error << "\n";
            return 1;
        }
        std::cout << "Wrote panorama to " << argv[1] << "\n";
    }

    std::cout << "PanoCore smoke test passed\n";
    return 0;
}
