#include "PanoCore.h"

#include <libraw/libraw.h>
#include <opencv2/core.hpp>
#include <opencv2/core/ocl.hpp>
#include <opencv2/geometry/2d.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/stitching.hpp>
#include <opencv2/stitching/detail/blenders.hpp>
#include <opencv2/stitching/detail/exposure_compensate.hpp>
#include <opencv2/stitching/detail/matchers.hpp>
#include <opencv2/stitching/detail/seam_finders.hpp>
#include <opencv2/stitching/warpers.hpp>

#include <algorithm>
#include <cctype>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace {

void set_error(char *buffer, size_t capacity, const std::string &message) {
    if (buffer == nullptr || capacity == 0) {
        return;
    }
    std::strncpy(buffer, message.c_str(), capacity - 1);
    buffer[capacity - 1] = '\0';
}

std::string lowercase_extension(const std::string &path) {
    std::string extension = std::filesystem::path(path).extension().string();
    std::transform(extension.begin(), extension.end(), extension.begin(), [](unsigned char value) {
        return static_cast<char>(std::tolower(value));
    });
    return extension;
}

bool is_raw_extension(const std::string &path) {
    const std::string extension = lowercase_extension(path);
    return extension == ".arw" || extension == ".dng" || extension == ".cr2" ||
           extension == ".cr3" || extension == ".nef" || extension == ".raf" ||
           extension == ".rw2" || extension == ".orf";
}

cv::Mat decode_raw(const std::string &path, bool half_size) {
    auto processor = std::make_unique<LibRaw>();
    processor->imgdata.params.use_camera_wb = 1;
    processor->imgdata.params.use_auto_wb = 0;
    processor->imgdata.params.no_auto_bright = 1;
    processor->imgdata.params.output_bps = 16;
    processor->imgdata.params.output_color = 1;
    processor->imgdata.params.half_size = half_size ? 1 : 0;

    int result = processor->open_file(path.c_str());
    if (result != LIBRAW_SUCCESS) {
        throw std::runtime_error(std::string("RAW open failed: ") + libraw_strerror(result));
    }
    result = processor->unpack();
    if (result != LIBRAW_SUCCESS) {
        throw std::runtime_error(std::string("RAW unpack failed: ") + libraw_strerror(result));
    }
    result = processor->dcraw_process();
    if (result != LIBRAW_SUCCESS) {
        throw std::runtime_error(std::string("RAW processing failed: ") + libraw_strerror(result));
    }

    libraw_processed_image_t *processed = processor->dcraw_make_mem_image(&result);
    if (processed == nullptr || result != LIBRAW_SUCCESS) {
        throw std::runtime_error(std::string("RAW bitmap creation failed: ") + libraw_strerror(result));
    }
    std::unique_ptr<libraw_processed_image_t, decltype(&LibRaw::dcraw_clear_mem)>
        guard(processed, &LibRaw::dcraw_clear_mem);

    if (processed->type != LIBRAW_IMAGE_BITMAP || processed->colors < 3) {
        throw std::runtime_error("RAW decoder did not return an RGB bitmap");
    }

    const int depth = processed->bits == 16 ? CV_16U : CV_8U;
    const int type = CV_MAKETYPE(depth, processed->colors);
    cv::Mat source(processed->height, processed->width, type, processed->data);
    cv::Mat bgr;
    if (processed->colors == 3) {
        cv::cvtColor(source, bgr, cv::COLOR_RGB2BGR);
    } else {
        cv::cvtColor(source, bgr, cv::COLOR_RGBA2BGR);
    }
    return bgr.clone();
}

cv::Mat decode_image(const std::string &path, bool proxy) {
    cv::Mat image;
    if (is_raw_extension(path)) {
        image = decode_raw(path, proxy);
    } else {
        image = cv::imread(path, cv::IMREAD_UNCHANGED);
        if (image.empty()) {
            throw std::runtime_error("Unsupported or unreadable image: " + path);
        }
        if (image.channels() == 1) {
            cv::cvtColor(image, image, cv::COLOR_GRAY2BGR);
        } else if (image.channels() == 4) {
            cv::cvtColor(image, image, cv::COLOR_BGRA2BGR);
        }
    }

    if (image.depth() == CV_16U) {
        cv::Mat eight_bit;
        image.convertTo(eight_bit, CV_8U, 1.0 / 257.0);
        image = eight_bit;
    } else if (image.depth() != CV_8U) {
        double minimum = 0.0;
        double maximum = 0.0;
        cv::minMaxLoc(image.reshape(1), &minimum, &maximum);
        const double scale = maximum > minimum ? 255.0 / (maximum - minimum) : 1.0;
        image.convertTo(image, CV_8U, scale, -minimum * scale);
    }
    return image;
}

void limit_longest_edge(cv::Mat &image, int maximum_edge) {
    const int longest_edge = std::max(image.cols, image.rows);
    if (maximum_edge <= 0 || longest_edge <= maximum_edge) {
        return;
    }
    const double scale = static_cast<double>(maximum_edge) / longest_edge;
    cv::resize(image, image, cv::Size(), scale, scale, cv::INTER_AREA);
}

cv::Mat local_quality_map(const cv::Mat &source, const cv::Mat &mask) {
    cv::Mat gray;
    cv::cvtColor(source, gray, cv::COLOR_BGR2GRAY);
    gray.convertTo(gray, CV_32F);

    cv::Mat laplacian;
    cv::Laplacian(gray, laplacian, CV_32F, 3);
    laplacian = cv::abs(laplacian);
    cv::GaussianBlur(laplacian, laplacian, cv::Size(0, 0), 7.0);

    cv::Mat distance;
    cv::distanceTransform(mask, distance, cv::DIST_L2, 3);
    double maximum_distance = 0.0;
    cv::minMaxLoc(distance, nullptr, &maximum_distance);
    if (maximum_distance > 0.0) {
        distance /= maximum_distance;
    }
    distance = 0.35 + distance * 0.65;

    cv::Mat quality = laplacian.mul(distance);
    cv::GaussianBlur(quality, quality, cv::Size(0, 0), 4.0);
    return quality;
}

double global_sharpness_score(const cv::Mat &source) {
    cv::Mat gray;
    cv::cvtColor(source, gray, cv::COLOR_BGR2GRAY);
    cv::Mat laplacian;
    cv::Laplacian(gray, laplacian, CV_32F, 3);
    cv::Scalar mean;
    cv::Scalar deviation;
    cv::meanStdDev(laplacian, mean, deviation);
    return deviation[0] * deviation[0];
}

std::vector<cv::Mat> select_sequence_keyframes(
    const std::vector<cv::Mat> &images,
    size_t maximum_count
) {
    if (images.size() <= maximum_count || maximum_count < 2) {
        return images;
    }

    std::vector<cv::Mat> selected;
    selected.reserve(maximum_count);
    for (size_t group = 0; group < maximum_count; ++group) {
        const size_t begin = group * images.size() / maximum_count;
        const size_t end = std::max(begin + 1, (group + 1) * images.size() / maximum_count);
        size_t best_index = begin;
        double best_score = -1.0;
        for (size_t index = begin; index < std::min(end, images.size()); ++index) {
            const double score = global_sharpness_score(images[index]);
            if (score > best_score) {
                best_score = score;
                best_index = index;
            }
        }
        selected.push_back(images[best_index]);
    }
    return selected;
}

void normalize_global_exposure(cv::Mat &panorama) {
    cv::Mat gray;
    cv::cvtColor(panorama, gray, cv::COLOR_BGR2GRAY);
    cv::Mat valid_mask = gray > 0;
    const int valid_pixels = cv::countNonZero(valid_mask);
    if (valid_pixels == 0) {
        return;
    }

    int histogram_size = 256;
    float range_values[] = {0.0f, 256.0f};
    const float *ranges[] = {range_values};
    cv::Mat histogram;
    cv::calcHist(&gray, 1, nullptr, valid_mask, histogram, 1, &histogram_size, ranges);

    const int target_count = static_cast<int>(valid_pixels * 0.985);
    int cumulative = 0;
    int percentile = 255;
    for (int value = 0; value < histogram_size; ++value) {
        cumulative += static_cast<int>(histogram.at<float>(value));
        if (cumulative >= target_count) {
            percentile = value;
            break;
        }
    }
    if (percentile > 0) {
        const double gain = std::clamp(235.0 / percentile, 0.85, 1.8);
        panorama.convertTo(panorama, panorama.type(), gain);
    }
}

cv::Rect largest_valid_rectangle(const cv::Mat &mask) {
    std::vector<int> heights(mask.cols, 0);
    cv::Rect best;
    int best_area = 0;

    for (int y = 0; y < mask.rows; ++y) {
        const unsigned char *row = mask.ptr<unsigned char>(y);
        for (int x = 0; x < mask.cols; ++x) {
            heights[x] = row[x] != 0 ? heights[x] + 1 : 0;
        }

        std::vector<int> stack;
        stack.reserve(mask.cols);
        for (int x = 0; x <= mask.cols; ++x) {
            const int current_height = x == mask.cols ? 0 : heights[x];
            while (!stack.empty() && heights[stack.back()] > current_height) {
                const int index = stack.back();
                stack.pop_back();
                const int left = stack.empty() ? 0 : stack.back() + 1;
                const int width = x - left;
                const int area = heights[index] * width;
                if (area > best_area) {
                    best_area = area;
                    best = cv::Rect(left, y - heights[index] + 1, width, heights[index]);
                }
            }
            if (x < mask.cols) {
                stack.push_back(x);
            }
        }
    }
    return best;
}

void crop_black_borders(cv::Mat &panorama) {
    cv::Mat gray;
    cv::cvtColor(panorama, gray, cv::COLOR_BGR2GRAY);
    cv::Mat valid_mask = gray > 0;
    cv::morphologyEx(valid_mask, valid_mask, cv::MORPH_CLOSE,
                     cv::getStructuringElement(cv::MORPH_RECT, cv::Size(5, 5)));
    cv::erode(valid_mask, valid_mask,
              cv::getStructuringElement(cv::MORPH_RECT, cv::Size(3, 3)));
    const cv::Rect crop = largest_valid_rectangle(valid_mask);
    if (crop.area() > panorama.cols * panorama.rows / 10) {
        panorama = panorama(crop).clone();
    }
}

class SharpnessSeamFinder final : public cv::detail::SeamFinder {
public:
    void find(
        const std::vector<cv::UMat> &sources,
        const std::vector<cv::Point> &corners,
        std::vector<cv::UMat> &masks
    ) override {
        if (sources.empty()) {
            return;
        }

        int left = corners.front().x;
        int top = corners.front().y;
        int right = left + sources.front().cols;
        int bottom = top + sources.front().rows;
        for (size_t index = 1; index < sources.size(); ++index) {
            left = std::min(left, corners[index].x);
            top = std::min(top, corners[index].y);
            right = std::max(right, corners[index].x + sources[index].cols);
            bottom = std::max(bottom, corners[index].y + sources[index].rows);
        }

        cv::Mat best_score(bottom - top, right - left, CV_32F,
                           cv::Scalar(-std::numeric_limits<float>::infinity()));
        cv::Mat owner(bottom - top, right - left, CV_32S, cv::Scalar(-1));

        for (size_t index = 0; index < sources.size(); ++index) {
            cv::Mat source = sources[index].getMat(cv::ACCESS_READ);
            cv::Mat source8;
            if (source.depth() == CV_32F) {
                source.convertTo(source8, CV_8U);
            } else {
                source.convertTo(source8, CV_8U);
            }
            cv::Mat mask = masks[index].getMat(cv::ACCESS_READ);
            cv::Mat quality = local_quality_map(source8, mask);
            const int offset_x = corners[index].x - left;
            const int offset_y = corners[index].y - top;

            for (int y = 0; y < source.rows; ++y) {
                const unsigned char *mask_row = mask.ptr<unsigned char>(y);
                const float *quality_row = quality.ptr<float>(y);
                float *score_row = best_score.ptr<float>(y + offset_y) + offset_x;
                int *owner_row = owner.ptr<int>(y + offset_y) + offset_x;
                for (int x = 0; x < source.cols; ++x) {
                    if (mask_row[x] != 0 && quality_row[x] > score_row[x]) {
                        score_row[x] = quality_row[x];
                        owner_row[x] = static_cast<int>(index);
                    }
                }
            }
        }

        for (size_t index = 0; index < masks.size(); ++index) {
            cv::Mat original = masks[index].getMat(cv::ACCESS_READ);
            cv::Mat selected(original.size(), CV_8U, cv::Scalar(0));
            const int offset_x = corners[index].x - left;
            const int offset_y = corners[index].y - top;
            for (int y = 0; y < selected.rows; ++y) {
                const int *owner_row = owner.ptr<int>(y + offset_y) + offset_x;
                const unsigned char *original_row = original.ptr<unsigned char>(y);
                unsigned char *selected_row = selected.ptr<unsigned char>(y);
                for (int x = 0; x < selected.cols; ++x) {
                    if (original_row[x] != 0 && owner_row[x] == static_cast<int>(index)) {
                        selected_row[x] = 255;
                    }
                }
            }
            cv::morphologyEx(selected, selected, cv::MORPH_CLOSE,
                             cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(5, 5)));
            cv::bitwise_and(selected, original, selected);
            cv::Mat writable_mask = masks[index].getMat(cv::ACCESS_WRITE);
            selected.copyTo(writable_mask);
        }
    }
};

cv::Ptr<cv::WarperCreator> make_warper(PFProjection projection) {
    switch (projection) {
        case PFProjectionRectilinear:
            return cv::makePtr<cv::PlaneWarper>();
        case PFProjectionCylindrical:
            return cv::makePtr<cv::CylindricalWarper>();
        case PFProjectionSpherical:
            return cv::makePtr<cv::SphericalWarper>();
    }
    return cv::makePtr<cv::SphericalWarper>();
}

}  // namespace

extern "C" const char *pf_core_version(void) {
    return "0.1.0";
}

extern "C" int pf_probe_image(
    const char *path,
    PFImageInfo *info,
    char *error,
    size_t error_capacity
) {
    if (path == nullptr || info == nullptr) {
        set_error(error, error_capacity, "Path and output info are required");
        return 1;
    }
    std::memset(info, 0, sizeof(PFImageInfo));
    try {
        if (is_raw_extension(path)) {
            LibRaw processor;
            const int result = processor.open_file(path);
            if (result != LIBRAW_SUCCESS) {
                throw std::runtime_error(libraw_strerror(result));
            }
            info->width = static_cast<int>(processor.imgdata.sizes.width);
            info->height = static_cast<int>(processor.imgdata.sizes.height);
            info->is_raw = 1;
            info->bits_per_channel = static_cast<int>(processor.imgdata.color.maximum > 4095 ? 14 : 12);
            std::strncpy(info->make, processor.imgdata.idata.make, sizeof(info->make) - 1);
            std::strncpy(info->model, processor.imgdata.idata.model, sizeof(info->model) - 1);
        } else {
            cv::Mat image = cv::imread(path, cv::IMREAD_UNCHANGED);
            if (image.empty()) {
                throw std::runtime_error("Unsupported or unreadable image");
            }
            info->width = image.cols;
            info->height = image.rows;
            info->is_raw = 0;
            info->bits_per_channel = image.depth() == CV_16U ? 16 : 8;
        }
        return 0;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}

extern "C" int pf_render_preview(
    const char *input_path,
    const char *output_path,
    int maximum_edge,
    char *error,
    size_t error_capacity
) {
    if (input_path == nullptr || output_path == nullptr) {
        set_error(error, error_capacity, "Input and output paths are required");
        return 1;
    }
    try {
        cv::Mat image = decode_image(input_path, true);
        limit_longest_edge(image, maximum_edge);
        if (!cv::imwrite(output_path, image)) {
            throw std::runtime_error("Failed to write preview image");
        }
        return 0;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}

extern "C" int pf_stitch_files(
    const char *const *input_paths,
    size_t input_count,
    const char *output_path,
    int projection_value,
    int seamless_tone,
    int prefer_sharp_regions,
    char *error,
    size_t error_capacity
) {
    if (input_paths == nullptr || input_count < 2 || output_path == nullptr) {
        set_error(error, error_capacity, "At least two input images and an output path are required");
        return 1;
    }

    try {
        cv::ocl::setUseOpenCL(false);
        std::vector<cv::Mat> images;
        images.reserve(input_count);
        for (size_t index = 0; index < input_count; ++index) {
            cv::Mat image = decode_image(input_paths[index], true);
            limit_longest_edge(image, 2200);
            images.push_back(std::move(image));
        }
        images = select_sequence_keyframes(images, 16);

        cv::Ptr<cv::Stitcher> stitcher = cv::Stitcher::create(cv::Stitcher::PANORAMA);
        stitcher->setFeaturesMatcher(
            cv::makePtr<cv::detail::BestOf2NearestRangeMatcher>(4, false, 0.3f, 6, 6)
        );
        const PFProjection projection = static_cast<PFProjection>(projection_value);
        stitcher->setWarper(make_warper(projection));
        stitcher->setPanoConfidenceThresh(0.45);
        stitcher->setWaveCorrection(true);
        stitcher->setRegistrationResol(0.6);
        stitcher->setSeamEstimationResol(0.15);
        stitcher->setCompositingResol(-1.0);
        stitcher->setBlender(cv::makePtr<cv::detail::MultiBandBlender>(false, 8));

        if (seamless_tone != 0) {
            cv::Ptr<cv::detail::BlocksChannelsCompensator> compensator =
                cv::makePtr<cv::detail::BlocksChannelsCompensator>(96, 96, 3);
            compensator->setNrGainsFilteringIterations(4);
            compensator->setSimilarityThreshold(0.8);
            stitcher->setExposureCompensator(compensator);
        } else {
            stitcher->setExposureCompensator(
                cv::makePtr<cv::detail::NoExposureCompensator>()
            );
        }

        if (prefer_sharp_regions != 0) {
            stitcher->setSeamFinder(cv::makePtr<SharpnessSeamFinder>());
        } else {
            stitcher->setSeamFinder(
                cv::makePtr<cv::detail::GraphCutSeamFinder>(
                    cv::detail::GraphCutSeamFinderBase::COST_COLOR_GRAD
                )
            );
        }

        cv::Mat panorama;
        const cv::Stitcher::Status status = stitcher->stitch(images, panorama);
        if (status != cv::Stitcher::OK) {
            throw std::runtime_error("Stitching failed with OpenCV status " + std::to_string(status));
        }
        if (seamless_tone != 0) {
            normalize_global_exposure(panorama);
        }
        crop_black_borders(panorama);

        const std::string extension = lowercase_extension(output_path);
        if (extension == ".tif" || extension == ".tiff") {
            cv::Mat sixteen_bit;
            panorama.convertTo(sixteen_bit, CV_16U, 257.0);
            if (!cv::imwrite(output_path, sixteen_bit)) {
                throw std::runtime_error("Failed to write TIFF output");
            }
        } else if (!cv::imwrite(output_path, panorama)) {
            throw std::runtime_error(
                "Failed to write panorama output (" + std::to_string(panorama.cols) + "x" +
                std::to_string(panorama.rows) + ")"
            );
        }
        return 0;
    } catch (const cv::Exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 3;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}

extern "C" int pf_stitch_manifest(
    const char *manifest_path,
    const char *output_path,
    int projection,
    int seamless_tone,
    int prefer_sharp_regions,
    char *error,
    size_t error_capacity
) {
    if (manifest_path == nullptr) {
        set_error(error, error_capacity, "Manifest path is required");
        return 1;
    }

    std::ifstream manifest(manifest_path);
    if (!manifest) {
        set_error(error, error_capacity, "Unable to open input manifest");
        return 1;
    }

    std::vector<std::string> paths;
    std::string line;
    while (std::getline(manifest, line)) {
        if (!line.empty()) {
            paths.push_back(line);
        }
    }
    std::vector<const char *> pointers;
    pointers.reserve(paths.size());
    for (const std::string &path : paths) {
        pointers.push_back(path.c_str());
    }
    return pf_stitch_files(
        pointers.data(),
        pointers.size(),
        output_path,
        projection,
        seamless_tone,
        prefer_sharp_regions,
        error,
        error_capacity
    );
}
