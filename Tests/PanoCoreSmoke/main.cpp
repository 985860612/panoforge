#include "PanoCore.h"

#include <cstring>
#include <iostream>
#include <thread>
#include <vector>

int main(int argc, char **argv) {
    if (std::strcmp(pf_core_version(), "0.1.0") != 0) {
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
