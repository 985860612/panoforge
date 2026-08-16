#include "PanoCore.h"

#include <libraw/libraw.h>
#include <opencv2/core.hpp>
#include <opencv2/core/ocl.hpp>
#include <opencv2/calib3d.hpp>
#include <opencv2/features2d.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <opencv2/stitching.hpp>
#include <opencv2/stitching/detail/blenders.hpp>
#include <opencv2/stitching/detail/exposure_compensate.hpp>
#include <opencv2/stitching/detail/matchers.hpp>
#include <opencv2/stitching/detail/seam_finders.hpp>
#include <opencv2/stitching/warpers.hpp>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <exception>
#include <filesystem>
#include <fstream>
#include <limits>
#include <memory>
#include <mutex>
#include <numeric>
#include <optional>
#include <stdexcept>
#include <string>
#include <thread>
#include <unordered_map>
#include <vector>

namespace {

class CancelledError final : public std::runtime_error {
public:
    CancelledError() : std::runtime_error("Operation cancelled") {}
};

struct ProgressReporter {
    PFProgressCallback progress_callback = nullptr;
    PFCancelCallback cancel_callback = nullptr;
    void *context = nullptr;

    void update(double progress, const std::string &stage) const {
        if (cancel_callback != nullptr && cancel_callback(context) != 0) {
            throw CancelledError();
        }
        if (progress_callback != nullptr) {
            progress_callback(std::clamp(progress, 0.0, 1.0), stage.c_str(), context);
        }
    }
};

struct SourceFrame {
    std::string path;
    cv::Mat proxy;
    cv::Size full_size;
};

struct SourceSignature {
    std::string path;
    std::uintmax_t file_size = 0;
    std::filesystem::file_time_type modified_at;
    bool valid = false;
};

struct CameraAnalysisCache {
    std::vector<SourceSignature> sources;
    int projection = PFProjectionCylindrical;
    std::vector<std::string> selected_paths;
    std::vector<std::string> active_paths;
    std::vector<cv::detail::CameraParams> cameras;
    double work_scale = 1.0;
};

struct ProxyCacheEntry {
    std::uintmax_t file_size = 0;
    std::filesystem::file_time_type modified_at;
    cv::Mat proxy;
    cv::Size full_size;
    size_t memory_bytes = 0;
    std::uint64_t last_access = 0;
};

struct PreviewBaseCache {
    std::vector<SourceSignature> sources;
    int projection = PFProjectionCylindrical;
    int seamless_tone = 0;
    int prefer_sharp_regions = 0;
    cv::Mat panorama;
    cv::Mat coverage_mask;
    int selected_image_count = 0;
};

struct CachedPreviewBase {
    cv::Mat panorama;
    cv::Mat coverage_mask;
    int selected_image_count = 0;
};

struct DiscoveryFrame {
    std::string path;
    unsigned shot_order = 0;
    float focal_length = 0;
    int orientation = 0;
    cv::Size image_size;
    std::vector<cv::KeyPoint> keypoints;
    cv::Mat descriptors;
};

struct DiscoveryEdge {
    bool valid = false;
    cv::Point2d motion;
    int inliers = 0;
    double inlier_ratio = 0;
};

struct DiscoveryCandidate {
    size_t begin = 0;
    size_t end = 0;
    double confidence = 0;
    double coverage = 0;
};

std::mutex camera_cache_mutex;
std::unique_ptr<CameraAnalysisCache> camera_cache;
std::mutex proxy_cache_mutex;
std::unordered_map<std::string, ProxyCacheEntry> proxy_cache;
size_t proxy_cache_bytes = 0;
std::uint64_t proxy_cache_access = 0;
std::mutex preview_base_cache_mutex;
std::unique_ptr<PreviewBaseCache> preview_base_cache;

constexpr size_t maximum_proxy_cache_bytes = 416ULL * 1024ULL * 1024ULL;
constexpr size_t maximum_preview_base_cache_bytes = 96ULL * 1024ULL * 1024ULL;

std::vector<SourceSignature> source_signatures(
    const std::vector<std::string> &paths
) {
    std::vector<SourceSignature> signatures;
    signatures.reserve(paths.size());
    for (const std::string &path : paths) {
        SourceSignature signature;
        signature.path = path;
        std::error_code size_error;
        signature.file_size = std::filesystem::file_size(path, size_error);
        std::error_code time_error;
        signature.modified_at = std::filesystem::last_write_time(path, time_error);
        signature.valid = !size_error && !time_error;
        signatures.push_back(std::move(signature));
    }
    return signatures;
}

bool same_sources(
    const std::vector<SourceSignature> &left,
    const std::vector<SourceSignature> &right
) {
    if (left.size() != right.size()) {
        return false;
    }
    for (size_t index = 0; index < left.size(); ++index) {
        if (!left[index].valid || !right[index].valid ||
            left[index].path != right[index].path ||
            left[index].file_size != right[index].file_size ||
            left[index].modified_at != right[index].modified_at) {
            return false;
        }
    }
    return true;
}

std::optional<CachedPreviewBase> cached_preview_base(
    const std::vector<SourceSignature> &sources,
    const PFStitchOptions &options
) {
    if (options.render_quality != PFRenderQualityPreview) {
        return std::nullopt;
    }
    std::lock_guard<std::mutex> lock(preview_base_cache_mutex);
    if (preview_base_cache == nullptr ||
        !same_sources(preview_base_cache->sources, sources) ||
        preview_base_cache->projection != options.projection ||
        preview_base_cache->seamless_tone != options.seamless_tone ||
        preview_base_cache->prefer_sharp_regions != options.prefer_sharp_regions) {
        return std::nullopt;
    }
    return CachedPreviewBase{
        preview_base_cache->panorama.clone(),
        preview_base_cache->coverage_mask.clone(),
        preview_base_cache->selected_image_count
    };
}

void cache_preview_base(
    const std::vector<SourceSignature> &sources,
    const PFStitchOptions &options,
    const cv::Mat &panorama,
    const cv::Mat &coverage_mask,
    int selected_image_count
) {
    if (options.render_quality != PFRenderQualityPreview || panorama.empty() ||
        coverage_mask.empty() ||
        std::any_of(sources.begin(), sources.end(), [](const SourceSignature &source) {
            return !source.valid;
        })) {
        return;
    }
    const size_t memory_bytes = panorama.total() * panorama.elemSize() +
        coverage_mask.total() * coverage_mask.elemSize();
    if (memory_bytes > maximum_preview_base_cache_bytes) {
        std::lock_guard<std::mutex> lock(preview_base_cache_mutex);
        preview_base_cache.reset();
        return;
    }
    auto updated = std::make_unique<PreviewBaseCache>();
    updated->sources = sources;
    updated->projection = options.projection;
    updated->seamless_tone = options.seamless_tone;
    updated->prefer_sharp_regions = options.prefer_sharp_regions;
    updated->panorama = panorama.clone();
    updated->coverage_mask = coverage_mask.clone();
    updated->selected_image_count = selected_image_count;
    std::lock_guard<std::mutex> lock(preview_base_cache_mutex);
    preview_base_cache = std::move(updated);
}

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

cv::Mat to_eight_bit(const cv::Mat &source);
void limit_longest_edge(cv::Mat &image, int maximum_edge);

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

cv::Mat processed_thumbnail_to_bgr(const libraw_processed_image_t &processed) {
    if (processed.type == LIBRAW_IMAGE_JPEG) {
        const cv::Mat encoded(
            1,
            static_cast<int>(processed.data_size),
            CV_8U,
            const_cast<unsigned char *>(processed.data)
        );
        cv::Mat decoded = cv::imdecode(encoded, cv::IMREAD_COLOR);
        if (decoded.empty()) {
            throw std::runtime_error("RAW embedded JPEG thumbnail could not be decoded");
        }
        return decoded;
    }
    if (processed.type != LIBRAW_IMAGE_BITMAP || processed.colors < 3) {
        throw std::runtime_error("RAW file does not contain a supported embedded thumbnail");
    }

    const int depth = processed.bits == 16 ? CV_16U : CV_8U;
    cv::Mat source(
        processed.height,
        processed.width,
        CV_MAKETYPE(depth, processed.colors),
        const_cast<unsigned char *>(processed.data)
    );
    cv::Mat bgr;
    if (processed.colors == 3) {
        cv::cvtColor(source, bgr, cv::COLOR_RGB2BGR);
    } else {
        cv::cvtColor(source, bgr, cv::COLOR_RGBA2BGR);
    }
    return to_eight_bit(bgr.clone());
}

DiscoveryFrame analyze_discovery_frame(const std::string &path) {
    DiscoveryFrame frame;
    frame.path = path;
    cv::Mat image;
    if (is_raw_extension(path)) {
        auto processor = std::make_unique<LibRaw>();
        int result = processor->open_file(path.c_str());
        if (result != LIBRAW_SUCCESS) {
            throw std::runtime_error(std::string("RAW open failed: ") + libraw_strerror(result));
        }
        frame.shot_order = processor->imgdata.other.shot_order;
        frame.focal_length = processor->imgdata.other.focal_len;
        frame.orientation = processor->imgdata.sizes.flip;
        result = processor->unpack_thumb();
        if (result != LIBRAW_SUCCESS) {
            throw std::runtime_error(
                std::string("RAW thumbnail unpack failed: ") + libraw_strerror(result)
            );
        }
        libraw_processed_image_t *processed = processor->dcraw_make_mem_thumb(&result);
        if (processed == nullptr || result != LIBRAW_SUCCESS) {
            throw std::runtime_error(
                std::string("RAW thumbnail creation failed: ") + libraw_strerror(result)
            );
        }
        std::unique_ptr<libraw_processed_image_t, decltype(&LibRaw::dcraw_clear_mem)>
            guard(processed, &LibRaw::dcraw_clear_mem);
        image = processed_thumbnail_to_bgr(*processed);
    } else {
        image = cv::imread(path, cv::IMREAD_COLOR);
        if (image.empty()) {
            throw std::runtime_error("Unsupported discovery image: " + path);
        }
    }

    limit_longest_edge(image, 720);
    frame.image_size = image.size();
    cv::Mat gray;
    cv::cvtColor(image, gray, cv::COLOR_BGR2GRAY);
    cv::Ptr<cv::ORB> finder = cv::ORB::create(1800, 1.2f, 8, 31, 0, 2, cv::ORB::HARRIS_SCORE, 31, 10);
    finder->detectAndCompute(gray, cv::noArray(), frame.keypoints, frame.descriptors);
    return frame;
}

std::vector<DiscoveryFrame> analyze_discovery_frames(
    const std::vector<std::string> &paths,
    const ProgressReporter &reporter
) {
    std::vector<DiscoveryFrame> frames(paths.size());
    std::atomic<size_t> next_index{0};
    std::atomic<size_t> completed{0};
    std::atomic<bool> stopped{false};
    std::mutex error_mutex;
    std::mutex progress_mutex;
    std::exception_ptr first_error;
    const size_t worker_count = std::min<size_t>(
        paths.size(),
        std::min<size_t>(4, std::max(1U, std::thread::hardware_concurrency()))
    );
    std::vector<std::thread> workers;
    workers.reserve(worker_count);
    for (size_t worker = 0; worker < worker_count; ++worker) {
        workers.emplace_back([&] {
            try {
                while (!stopped.load(std::memory_order_relaxed)) {
                    const size_t index = next_index.fetch_add(1, std::memory_order_relaxed);
                    if (index >= paths.size()) {
                        return;
                    }
                    try {
                        frames[index] = analyze_discovery_frame(paths[index]);
                    } catch (const cv::Exception &) {
                        frames[index].path = paths[index];
                    } catch (const std::runtime_error &) {
                        frames[index].path = paths[index];
                    }
                    std::lock_guard<std::mutex> lock(progress_mutex);
                    const size_t finished = completed.fetch_add(1, std::memory_order_relaxed) + 1;
                    const size_t progress_stride = std::max<size_t>(1, paths.size() / 100);
                    if (finished == paths.size() || finished % progress_stride == 0) {
                        reporter.update(
                            0.04 + 0.52 * static_cast<double>(finished) / paths.size(),
                            "正在读取缩略图与视觉特征"
                        );
                    }
                }
            } catch (...) {
                stopped.store(true, std::memory_order_relaxed);
                std::lock_guard<std::mutex> lock(error_mutex);
                if (first_error == nullptr) {
                    first_error = std::current_exception();
                }
            }
        });
    }
    for (std::thread &worker : workers) {
        worker.join();
    }
    if (first_error != nullptr) {
        std::rethrow_exception(first_error);
    }
    return frames;
}

DiscoveryEdge match_discovery_pair(
    const DiscoveryFrame &left,
    const DiscoveryFrame &right
) {
    DiscoveryEdge edge;
    if (left.descriptors.empty() || right.descriptors.empty()) {
        return edge;
    }
    if (left.orientation != 0 && right.orientation != 0 && left.orientation != right.orientation) {
        return edge;
    }
    if (left.focal_length > 0 && right.focal_length > 0) {
        const double ratio = std::max(left.focal_length, right.focal_length) /
            std::min(left.focal_length, right.focal_length);
        if (ratio > 1.08) {
            return edge;
        }
    }

    std::vector<std::vector<cv::DMatch>> matches;
    cv::BFMatcher(cv::NORM_HAMMING).knnMatch(left.descriptors, right.descriptors, matches, 2);
    std::vector<cv::DMatch> good;
    good.reserve(matches.size());
    for (const auto &pair : matches) {
        if (pair.size() == 2 && pair[0].distance < pair[1].distance * 0.72f) {
            good.push_back(pair[0]);
        }
    }
    if (good.size() < 18) {
        return edge;
    }

    std::vector<cv::Point2f> source_points;
    std::vector<cv::Point2f> target_points;
    source_points.reserve(good.size());
    target_points.reserve(good.size());
    for (const cv::DMatch &match : good) {
        source_points.push_back(left.keypoints[match.queryIdx].pt);
        target_points.push_back(right.keypoints[match.trainIdx].pt);
    }
    cv::Mat inlier_mask;
    const cv::Mat homography = cv::findHomography(
        source_points, target_points, cv::RANSAC, 4.0, inlier_mask
    );
    if (homography.empty()) {
        return edge;
    }
    const int inliers = cv::countNonZero(inlier_mask);
    const double inlier_ratio = static_cast<double>(inliers) / good.size();
    if (inliers < 14 || inlier_ratio < 0.45) {
        return edge;
    }

    std::vector<cv::Point2f> center_source{{
        left.image_size.width * 0.5f,
        left.image_size.height * 0.5f
    }};
    std::vector<cv::Point2f> center_target;
    cv::perspectiveTransform(center_source, center_target, homography);
    if (center_target.empty()) {
        return edge;
    }
    const cv::Point2d motion = center_target.front() - center_source.front();
    const double diagonal = std::hypot(left.image_size.width, left.image_size.height);
    const double magnitude = cv::norm(motion);
    if (!std::isfinite(magnitude) || magnitude > diagonal * 0.9) {
        return edge;
    }

    edge.valid = true;
    edge.motion = motion;
    edge.inliers = inliers;
    edge.inlier_ratio = inlier_ratio;
    return edge;
}

std::vector<DiscoveryCandidate> build_discovery_candidates(
    const std::vector<DiscoveryFrame> &frames,
    const std::vector<DiscoveryEdge> &edges
) {
    std::vector<DiscoveryCandidate> candidates;
    if (frames.size() < 3 || edges.size() + 1 != frames.size()) {
        return candidates;
    }

    const auto finish_segment = [&](size_t begin, size_t end) -> std::optional<DiscoveryCandidate> {
        if (end <= begin + 1) {
            return std::nullopt;
        }
        cv::Point2d net;
        double path_length = 0;
        std::vector<int> inlier_counts;
        for (size_t index = begin; index < end; ++index) {
            if (!edges[index].valid) {
                return std::nullopt;
            }
            net += edges[index].motion;
            path_length += cv::norm(edges[index].motion);
            inlier_counts.push_back(edges[index].inliers);
        }
        const double net_length = cv::norm(net);
        if (path_length <= 0 || net_length <= 0) {
            return std::nullopt;
        }
        const double efficiency = net_length / path_length;
        const cv::Point2d axis = net * (1.0 / net_length);
        const cv::Size size = frames[begin].image_size;
        const double frame_span = std::abs(axis.x) * size.width + std::abs(axis.y) * size.height;
        const double coverage = frame_span > 0 ? net_length / frame_span : 0;
        if (coverage < 0.22 || efficiency < 0.82) {
            return std::nullopt;
        }
        const size_t middle = inlier_counts.size() / 2;
        std::nth_element(
            inlier_counts.begin(), inlier_counts.begin() + middle, inlier_counts.end()
        );
        const double median_inliers = inlier_counts[middle];
        const double confidence = std::clamp(
            0.48 + std::min(0.24, coverage * 0.12) +
                std::min(0.18, median_inliers / 500.0) +
                std::max(0.0, efficiency - 0.82) * 0.55,
            0.0,
            0.99
        );
        return DiscoveryCandidate{begin, end, confidence, coverage};
    };

    size_t segment_begin = 0;
    cv::Point2d dominant_motion;
    for (size_t edge_index = 0; edge_index < edges.size(); ++edge_index) {
        const DiscoveryEdge &edge = edges[edge_index];
        if (!edge.valid) {
            if (auto candidate = finish_segment(segment_begin, edge_index)) {
                candidates.push_back(*candidate);
            }
            segment_begin = edge_index + 1;
            dominant_motion = {};
            continue;
        }

        const double dominant_length = cv::norm(dominant_motion);
        const double motion_length = cv::norm(edge.motion);
        const bool reversed = dominant_length > 12 && motion_length > 3 &&
            dominant_motion.dot(edge.motion) / (dominant_length * motion_length) < 0.35;
        if (reversed) {
            if (auto candidate = finish_segment(segment_begin, edge_index)) {
                candidates.push_back(*candidate);
            }
            segment_begin = edge_index;
            dominant_motion = edge.motion;
        } else {
            dominant_motion += edge.motion;
        }
    }
    if (auto candidate = finish_segment(segment_begin, frames.size() - 1)) {
        candidates.push_back(*candidate);
    }
    return candidates;
}

void discover_panorama_sets(
    const std::vector<std::string> &paths,
    PFPanoramaCandidateCallback candidate_callback,
    const ProgressReporter &reporter
) {
    reporter.update(0.0, "正在准备照片扫描");
    std::vector<DiscoveryFrame> frames = analyze_discovery_frames(paths, reporter);
    frames.erase(
        std::remove_if(frames.begin(), frames.end(), [](const auto &frame) {
            return frame.descriptors.empty();
        }),
        frames.end()
    );
    if (frames.size() < 3) {
        throw std::runtime_error("Fewer than three readable photos remain after thumbnail analysis");
    }
    const bool has_complete_shot_order = std::all_of(
        frames.begin(), frames.end(), [](const auto &frame) { return frame.shot_order != 0; }
    );
    std::stable_sort(frames.begin(), frames.end(), [has_complete_shot_order](const auto &left, const auto &right) {
        if (has_complete_shot_order && left.shot_order != right.shot_order) {
            return left.shot_order < right.shot_order;
        }
        return left.path < right.path;
    });

    std::vector<DiscoveryEdge> edges;
    edges.reserve(frames.size() - 1);
    const size_t progress_stride = std::max<size_t>(1, (frames.size() - 1) / 100);
    for (size_t index = 0; index + 1 < frames.size(); ++index) {
        edges.push_back(match_discovery_pair(frames[index], frames[index + 1]));
        if (index + 2 == frames.size() || (index + 1) % progress_stride == 0) {
            reporter.update(
                0.58 + 0.30 * static_cast<double>(index + 1) / (frames.size() - 1),
                "正在验证画面重叠与镜头运动"
            );
        }
    }

    reporter.update(0.92, "正在整理候选全景集");
    std::vector<DiscoveryCandidate> candidates = build_discovery_candidates(frames, edges);
    candidates.erase(
        std::remove_if(candidates.begin(), candidates.end(), [](const auto &candidate) {
            return candidate.confidence < 0.88;
        }),
        candidates.end()
    );
    for (size_t candidate_index = 0; candidate_index < candidates.size(); ++candidate_index) {
        const DiscoveryCandidate &candidate = candidates[candidate_index];
        const int photo_count = static_cast<int>(candidate.end - candidate.begin + 1);
        for (size_t frame_index = candidate.begin; frame_index <= candidate.end; ++frame_index) {
            candidate_callback(
                static_cast<int>(candidate_index),
                static_cast<int>(candidates.size()),
                static_cast<int>(frame_index - candidate.begin),
                photo_count,
                frames[frame_index].path.c_str(),
                candidate.confidence,
                candidate.coverage,
                reporter.context
            );
        }
    }
    reporter.update(1.0, "全景集扫描完成");
}

cv::Mat decode_image_preserve(const std::string &path, bool proxy) {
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

    return image;
}

cv::Mat to_eight_bit(const cv::Mat &source) {
    cv::Mat image = source;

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

cv::Mat decode_image(const std::string &path, bool proxy) {
    return to_eight_bit(decode_image_preserve(path, proxy));
}

void limit_longest_edge(cv::Mat &image, int maximum_edge) {
    const int longest_edge = std::max(image.cols, image.rows);
    if (maximum_edge <= 0 || longest_edge <= maximum_edge) {
        return;
    }
    const double scale = static_cast<double>(maximum_edge) / longest_edge;
    cv::resize(image, image, cv::Size(), scale, scale, cv::INTER_AREA);
}

std::optional<SourceFrame> cached_proxy_frame(const std::string &path) {
    std::error_code size_error;
    const std::uintmax_t file_size = std::filesystem::file_size(path, size_error);
    std::error_code time_error;
    const auto modified_at = std::filesystem::last_write_time(path, time_error);
    if (size_error || time_error) {
        return std::nullopt;
    }

    std::lock_guard<std::mutex> lock(proxy_cache_mutex);
    const auto match = proxy_cache.find(path);
    if (match == proxy_cache.end()) {
        return std::nullopt;
    }
    ProxyCacheEntry &entry = match->second;
    if (entry.file_size != file_size || entry.modified_at != modified_at) {
        proxy_cache_bytes -= entry.memory_bytes;
        proxy_cache.erase(match);
        return std::nullopt;
    }
    entry.last_access = ++proxy_cache_access;
    return SourceFrame{path, entry.proxy, entry.full_size};
}

void cache_proxy_frame(const SourceFrame &frame) {
    std::error_code size_error;
    const std::uintmax_t file_size = std::filesystem::file_size(frame.path, size_error);
    std::error_code time_error;
    const auto modified_at = std::filesystem::last_write_time(frame.path, time_error);
    if (size_error || time_error) {
        return;
    }

    const size_t memory_bytes = frame.proxy.total() * frame.proxy.elemSize();
    if (memory_bytes == 0 || memory_bytes > maximum_proxy_cache_bytes) {
        return;
    }

    std::lock_guard<std::mutex> lock(proxy_cache_mutex);
    const auto existing = proxy_cache.find(frame.path);
    if (existing != proxy_cache.end()) {
        proxy_cache_bytes -= existing->second.memory_bytes;
        proxy_cache.erase(existing);
    }
    ProxyCacheEntry entry;
    entry.file_size = file_size;
    entry.modified_at = modified_at;
    entry.proxy = frame.proxy;
    entry.full_size = frame.full_size;
    entry.memory_bytes = memory_bytes;
    entry.last_access = ++proxy_cache_access;
    proxy_cache_bytes += memory_bytes;
    proxy_cache.emplace(frame.path, std::move(entry));

    while (proxy_cache_bytes > maximum_proxy_cache_bytes && !proxy_cache.empty()) {
        auto oldest = std::min_element(
            proxy_cache.begin(),
            proxy_cache.end(),
            [](const auto &left, const auto &right) {
                return left.second.last_access < right.second.last_access;
            }
        );
        proxy_cache_bytes -= oldest->second.memory_bytes;
        proxy_cache.erase(oldest);
    }
}

SourceFrame decode_proxy_frame(const std::string &path, bool &cache_hit) {
    if (auto cached = cached_proxy_frame(path)) {
        cache_hit = true;
        return std::move(*cached);
    }

    cache_hit = false;
    cv::Mat proxy = decode_image(path, true);
    const cv::Size decoded_size = proxy.size();
    const cv::Size full_size = is_raw_extension(path)
        ? cv::Size(decoded_size.width * 2, decoded_size.height * 2)
        : decoded_size;
    limit_longest_edge(proxy, 2200);
    SourceFrame frame{path, std::move(proxy), full_size};
    cache_proxy_frame(frame);
    return frame;
}

std::vector<SourceFrame> decode_proxy_frames(
    const std::vector<std::string> &paths,
    const ProgressReporter &reporter
) {
    std::vector<SourceFrame> frames(paths.size());
    std::atomic<size_t> next_index{0};
    std::atomic<size_t> completed{0};
    std::atomic<size_t> cache_hits{0};
    std::atomic<bool> stopped{false};
    std::mutex error_mutex;
    std::mutex progress_mutex;
    std::exception_ptr first_error;

    const unsigned int available_threads = std::max(1U, std::thread::hardware_concurrency());
    const bool contains_raw = std::any_of(paths.begin(), paths.end(), [](const auto &path) {
        return is_raw_extension(path);
    });
    // Homebrew LibRaw uses OpenMP internally. Running several LibRaw processors at once
    // makes their copy_bayer critical sections contend and can leave every worker spinning.
    // Keep one outer RAW decoder and let LibRaw use the available cores itself.
    const size_t worker_count = contains_raw
        ? 1
        : std::min<size_t>(paths.size(), std::min<size_t>(4, available_threads));
    std::vector<std::thread> workers;
    workers.reserve(worker_count);
    for (size_t worker = 0; worker < worker_count; ++worker) {
        workers.emplace_back([&] {
            try {
                while (!stopped.load(std::memory_order_relaxed)) {
                    const size_t index = next_index.fetch_add(1, std::memory_order_relaxed);
                    if (index >= paths.size()) {
                        return;
                    }
                    bool cache_hit = false;
                    frames[index] = decode_proxy_frame(paths[index], cache_hit);
                    if (cache_hit) {
                        cache_hits.fetch_add(1, std::memory_order_relaxed);
                    }
                    std::lock_guard<std::mutex> report_lock(progress_mutex);
                    const size_t finished =
                        completed.fetch_add(1, std::memory_order_relaxed) + 1;
                    const std::string count_detail = " · " + std::to_string(finished) +
                        " / " + std::to_string(paths.size());
                    reporter.update(
                        0.02 + 0.20 * static_cast<double>(finished) / paths.size(),
                        (cache_hit
                            ? "正在读取代理缓存"
                            : contains_raw ? "正在解码 RAW 代理图" : "正在并行解码代理图") +
                            count_detail
                    );
                }
            } catch (...) {
                stopped.store(true, std::memory_order_relaxed);
                std::lock_guard<std::mutex> error_lock(error_mutex);
                if (first_error == nullptr) {
                    first_error = std::current_exception();
                }
            }
        });
    }
    for (std::thread &worker : workers) {
        worker.join();
    }
    if (first_error != nullptr) {
        std::rethrow_exception(first_error);
    }
    if (cache_hits.load(std::memory_order_relaxed) > 0) {
        reporter.update(
            0.22,
            "已复用 " + std::to_string(cache_hits.load(std::memory_order_relaxed)) +
                " 张代理图"
        );
    }
    return frames;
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

std::vector<size_t> select_sequence_keyframe_indices(
    const std::vector<SourceFrame> &frames,
    size_t maximum_count
) {
    std::vector<size_t> selected;
    if (frames.size() <= maximum_count || maximum_count < 2) {
        selected.resize(frames.size());
        std::iota(selected.begin(), selected.end(), 0);
        return selected;
    }

    selected.reserve(maximum_count);
    for (size_t group = 0; group < maximum_count; ++group) {
        const size_t begin = group * frames.size() / maximum_count;
        const size_t end = std::max(begin + 1, (group + 1) * frames.size() / maximum_count);
        size_t best_index = begin;
        double best_score = -1.0;
        for (size_t index = begin; index < std::min(end, frames.size()); ++index) {
            const double score = global_sharpness_score(frames[index].proxy);
            if (score > best_score) {
                best_score = score;
                best_index = index;
            }
        }
        selected.push_back(best_index);
    }
    // Sharpness selection must not trim the ends of the photographed sweep.
    selected.front() = 0;
    selected.back() = frames.size() - 1;
    return selected;
}

std::vector<size_t> select_uniform_sequence_keyframe_indices(
    const std::vector<SourceFrame> &frames,
    size_t maximum_count
) {
    std::vector<size_t> selected;
    if (frames.size() <= maximum_count || maximum_count < 2) {
        selected.resize(frames.size());
        std::iota(selected.begin(), selected.end(), 0);
        return selected;
    }

    selected.reserve(maximum_count);
    for (size_t index = 0; index + 1 < maximum_count; ++index) {
        selected.push_back(index * frames.size() / maximum_count);
    }
    selected.push_back(frames.size() - 1);
    return selected;
}

std::optional<std::vector<SourceFrame>> frames_for_paths(
    const std::vector<SourceFrame> &frames,
    const std::vector<std::string> &paths
) {
    std::vector<SourceFrame> matches;
    matches.reserve(paths.size());
    for (const std::string &path : paths) {
        const auto match = std::find_if(
            frames.begin(), frames.end(),
            [&path](const SourceFrame &frame) { return frame.path == path; }
        );
        if (match == frames.end()) {
            return std::nullopt;
        }
        matches.push_back(*match);
    }
    return matches;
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

void crop_to_valid_coverage(cv::Mat &panorama, cv::Mat valid_mask) {
    if (valid_mask.empty() || valid_mask.size() != panorama.size()) {
        throw std::runtime_error("Panorama coverage mask does not match the rendered canvas");
    }
    if (valid_mask.channels() != 1) {
        cv::cvtColor(valid_mask, valid_mask, cv::COLOR_BGR2GRAY);
    }
    if (valid_mask.depth() != CV_8U) {
        cv::compare(valid_mask, 0, valid_mask, cv::CMP_GT);
    } else {
        valid_mask = valid_mask > 0;
    }
    cv::morphologyEx(valid_mask, valid_mask, cv::MORPH_CLOSE,
                     cv::getStructuringElement(cv::MORPH_RECT, cv::Size(5, 5)));
    cv::erode(valid_mask, valid_mask,
              cv::getStructuringElement(cv::MORPH_RECT, cv::Size(3, 3)));
    const cv::Rect crop = largest_valid_rectangle(valid_mask);
    if (crop.area() > panorama.cols * panorama.rows / 10) {
        panorama = panorama(crop).clone();
    }
}

void crop_black_borders(cv::Mat &panorama) {
    cv::Mat gray;
    cv::cvtColor(panorama, gray, cv::COLOR_BGR2GRAY);
    crop_to_valid_coverage(panorama, gray > 0);
}

void apply_center_bulge(
    cv::Mat &panorama,
    cv::Mat &coverage_mask,
    double percent,
    bool edge_anchoring
) {
    const double strength = std::clamp(percent, -100.0, 100.0) / 100.0;
    if (std::abs(strength) < 0.0001) {
        return;
    }
    if (coverage_mask.empty() || coverage_mask.size() != panorama.size()) {
        throw std::runtime_error(
            "Center bulge coverage mask does not match the panorama"
        );
    }

    cv::Mat bulged(panorama.size(), panorama.type(), cv::Scalar::all(0));
    cv::Mat bulged_mask(coverage_mask.size(), coverage_mask.type(), cv::Scalar::all(0));
    const double center_x = (panorama.cols - 1) * 0.5;
    const double center_y = (panorama.rows - 1) * 0.5;
    const double radius_x = std::max(center_x, 1.0);
    const double radius_y = std::max(center_y, 1.0);

    constexpr int tile_width = 384;
    constexpr double maximum_scale_change = 0.42;
    for (int left = 0; left < panorama.cols; left += tile_width) {
        const int width = std::min(tile_width, panorama.cols - left);
        cv::Mat map_x(panorama.rows, width, CV_32F);
        cv::Mat map_y(panorama.rows, width, CV_32F);
        for (int local_x = 0; local_x < width; ++local_x) {
            const int output_x = left + local_x;
            const double normalized_x = (output_x - center_x) / radius_x;
            for (int output_y = 0; output_y < panorama.rows; ++output_y) {
                const double normalized_y = (output_y - center_y) / radius_y;
                const double radius_squared = edge_anchoring
                    ? normalized_x * normalized_x + normalized_y * normalized_y
                    : normalized_x * normalized_x;
                const double edge_distance = std::max(0.0, 1.0 - radius_squared);
                const double influence = edge_distance * edge_distance;
                const double source_scale =
                    1.0 - strength * maximum_scale_change * influence;
                map_x.at<float>(output_y, local_x) = static_cast<float>(
                    center_x + (output_x - center_x) * source_scale
                );
                map_y.at<float>(output_y, local_x) = static_cast<float>(
                    center_y + (output_y - center_y) * source_scale
                );
            }
        }

        const cv::Rect tile_region(left, 0, width, panorama.rows);
        cv::Mat image_tile;
        cv::remap(
            panorama,
            image_tile,
            map_x,
            map_y,
            cv::INTER_LINEAR,
            cv::BORDER_CONSTANT,
            cv::Scalar::all(0)
        );
        image_tile.copyTo(bulged(tile_region));

        cv::Mat mask_tile;
        cv::remap(
            coverage_mask,
            mask_tile,
            map_x,
            map_y,
            cv::INTER_NEAREST,
            cv::BORDER_CONSTANT,
            cv::Scalar::all(0)
        );
        mask_tile.copyTo(bulged_mask(tile_region));
    }

    panorama = std::move(bulged);
    coverage_mask = std::move(bulged_mask);
}

void apply_fan_curve(
    cv::Mat &panorama,
    cv::Mat &coverage_mask,
    double percent,
    bool edge_anchoring
) {
    const double strength = std::clamp(percent, -100.0, 100.0) / 100.0;
    if (std::abs(strength) < 0.0001) {
        return;
    }
    if (coverage_mask.empty() || coverage_mask.size() != panorama.size()) {
        throw std::runtime_error("Fan deformation coverage mask does not match the panorama");
    }

    const int amplitude = std::max(
        1,
        static_cast<int>(std::round(std::abs(strength) * panorama.rows * 0.22))
    );
    if (edge_anchoring) {
        cv::Mat anchored(panorama.size(), panorama.type(), cv::Scalar::all(0));
        cv::Mat anchored_mask(
            coverage_mask.size(),
            coverage_mask.type(),
            cv::Scalar::all(0)
        );
        constexpr int tile_width = 384;
        for (int left = 0; left < panorama.cols; left += tile_width) {
            const int width = std::min(tile_width, panorama.cols - left);
            cv::Mat map_x(panorama.rows, width, CV_32F);
            cv::Mat map_y(panorama.rows, width, CV_32F);
            for (int local_x = 0; local_x < width; ++local_x) {
                const int output_x = left + local_x;
                const double normalized_x = panorama.cols > 1
                    ? (2.0 * output_x / (panorama.cols - 1)) - 1.0
                    : 0.0;
                const double column_shift = strength * panorama.rows * 0.22 *
                    (1.0 - normalized_x * normalized_x);
                for (int output_y = 0; output_y < panorama.rows; ++output_y) {
                    const double normalized_y = panorama.rows > 1
                        ? static_cast<double>(output_y) / (panorama.rows - 1)
                        : 0.5;
                    const double edge_fade = std::sin(CV_PI * normalized_y);
                    map_x.at<float>(output_y, local_x) =
                        static_cast<float>(output_x);
                    map_y.at<float>(output_y, local_x) = static_cast<float>(
                        output_y - column_shift * edge_fade
                    );
                }
            }

            const cv::Rect tile_region(left, 0, width, panorama.rows);
            cv::Mat image_tile;
            cv::remap(
                panorama,
                image_tile,
                map_x,
                map_y,
                cv::INTER_LINEAR,
                cv::BORDER_REPLICATE
            );
            image_tile.copyTo(anchored(tile_region));

            cv::Mat mask_tile;
            cv::remap(
                coverage_mask,
                mask_tile,
                map_x,
                map_y,
                cv::INTER_NEAREST,
                cv::BORDER_REPLICATE
            );
            mask_tile.copyTo(anchored_mask(tile_region));
        }
        panorama = std::move(anchored);
        coverage_mask = std::move(anchored_mask);
        return;
    }

    const int output_height = panorama.rows + amplitude;
    const double base_offset = strength > 0 ? amplitude : 0;
    cv::Mat curved(output_height, panorama.cols, panorama.type(), cv::Scalar::all(0));
    cv::Mat curved_mask(output_height, panorama.cols, CV_8U, cv::Scalar(0));

    constexpr int tile_width = 384;
    for (int left = 0; left < panorama.cols; left += tile_width) {
        const int width = std::min(tile_width, panorama.cols - left);
        cv::Mat map_x(output_height, width, CV_32F);
        cv::Mat map_y(output_height, width, CV_32F);
        for (int local_x = 0; local_x < width; ++local_x) {
            const int source_x = left + local_x;
            const double normalized_x = panorama.cols > 1
                ? (2.0 * source_x / (panorama.cols - 1)) - 1.0
                : 0.0;
            const double shift = base_offset -
                strength * panorama.rows * 0.22 * normalized_x * normalized_x;
            for (int y = 0; y < output_height; ++y) {
                map_x.at<float>(y, local_x) = static_cast<float>(source_x);
                map_y.at<float>(y, local_x) = static_cast<float>(y - shift);
            }
        }

        cv::Mat curved_tile;
        cv::remap(
            panorama,
            curved_tile,
            map_x,
            map_y,
            cv::INTER_LINEAR,
            cv::BORDER_CONSTANT,
            cv::Scalar::all(0)
        );
        curved_tile.copyTo(curved(cv::Rect(left, 0, width, output_height)));

        cv::Mat mask_tile;
        cv::remap(
            coverage_mask,
            mask_tile,
            map_x,
            map_y,
            cv::INTER_NEAREST,
            cv::BORDER_CONSTANT,
            cv::Scalar(0)
        );
        mask_tile.copyTo(curved_mask(cv::Rect(left, 0, width, output_height)));
    }

    panorama = std::move(curved);
    coverage_mask = std::move(curved_mask);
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

        cv::Mat best_score(bottom - top, right - left, CV_32F, cv::Scalar(0));
        std::vector<cv::Mat> quality_maps;
        quality_maps.reserve(sources.size());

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
            quality_maps.push_back(quality);
            const int offset_x = corners[index].x - left;
            const int offset_y = corners[index].y - top;

            for (int y = 0; y < source.rows; ++y) {
                const unsigned char *mask_row = mask.ptr<unsigned char>(y);
                const float *quality_row = quality.ptr<float>(y);
                float *score_row = best_score.ptr<float>(y + offset_y) + offset_x;
                for (int x = 0; x < source.cols; ++x) {
                    if (mask_row[x] != 0) {
                        score_row[x] = std::max(score_row[x], quality_row[x]);
                    }
                }
            }
        }

        for (size_t index = 0; index < masks.size(); ++index) {
            cv::Mat original = masks[index].getMat(cv::ACCESS_READ);
            cv::Mat selected = original.clone();
            const int offset_x = corners[index].x - left;
            const int offset_y = corners[index].y - top;
            for (int y = 0; y < selected.rows; ++y) {
                const float *best_row = best_score.ptr<float>(y + offset_y) + offset_x;
                const float *quality_row = quality_maps[index].ptr<float>(y);
                const unsigned char *original_row = original.ptr<unsigned char>(y);
                unsigned char *selected_row = selected.ptr<unsigned char>(y);
                for (int x = 0; x < selected.cols; ++x) {
                    if (original_row[x] != 0 && best_row[x] > 0 &&
                        quality_row[x] < best_row[x] * 0.58f) {
                        selected_row[x] = 0;
                    }
                }
            }
            cv::morphologyEx(selected, selected, cv::MORPH_CLOSE,
                             cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(9, 9)));
            cv::bitwise_and(selected, original, selected);
            cv::Mat writable_mask = masks[index].getMat(cv::ACCESS_WRITE);
            selected.copyTo(writable_mask);
        }

        cv::detail::GraphCutSeamFinder(
            cv::detail::GraphCutSeamFinderBase::COST_COLOR_GRAD
        ).find(sources, corners, masks);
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
        case PFProjectionFisheye:
            return cv::makePtr<cv::FisheyeWarper>();
    }
    return cv::makePtr<cv::SphericalWarper>();
}

PFStitchOptions default_stitch_options(
    int projection,
    int seamless_tone,
    int prefer_sharp_regions
) {
    PFStitchOptions options{};
    options.projection = projection;
    options.seamless_tone = seamless_tone;
    options.prefer_sharp_regions = prefer_sharp_regions;
    options.render_quality = PFRenderQualityPreview;
    return options;
}

std::vector<std::string> read_manifest(const std::string &path) {
    std::ifstream manifest(path);
    if (!manifest) {
        throw std::runtime_error("Unable to open input manifest");
    }
    std::vector<std::string> paths;
    std::string line;
    while (std::getline(manifest, line)) {
        if (!line.empty()) {
            paths.push_back(line);
        }
    }
    return paths;
}

cv::Ptr<cv::Stitcher> make_configured_stitcher(const PFStitchOptions &options) {
    cv::Ptr<cv::Stitcher> stitcher = cv::Stitcher::create(cv::Stitcher::PANORAMA);
    stitcher->setFeaturesMatcher(
        cv::makePtr<cv::detail::BestOf2NearestRangeMatcher>(1, false, 0.3f, 6, 6)
    );
    stitcher->setWarper(make_warper(static_cast<PFProjection>(options.projection)));
    stitcher->setPanoConfidenceThresh(0.45);
    stitcher->setWaveCorrection(true);
    stitcher->setRegistrationResol(0.6);
    stitcher->setSeamEstimationResol(0.15);
    stitcher->setCompositingResol(-1.0);
    return stitcher;
}

struct CameraEstimate {
    cv::Stitcher::Status status = cv::Stitcher::ERR_NEED_MORE_IMGS;
    std::vector<int> component;
    std::vector<cv::detail::CameraParams> cameras;
    double work_scale = 1.0;
};

CameraEstimate estimate_camera_component(
    const std::vector<cv::Mat> &proxies,
    const PFStitchOptions &options
) {
    cv::Ptr<cv::Stitcher> stitcher = make_configured_stitcher(options);
    CameraEstimate estimate;
    estimate.status = stitcher->estimateTransform(proxies);
    if (estimate.status != cv::Stitcher::OK) {
        return estimate;
    }
    estimate.component = stitcher->component();
    estimate.cameras = stitcher->cameras();
    estimate.work_scale = stitcher->workScale();
    if (estimate.component.size() != estimate.cameras.size()) {
        throw std::runtime_error("Camera estimator returned inconsistent component data");
    }
    return estimate;
}

cv::Mat scaled_camera_matrix(const cv::detail::CameraParams &camera, double aspect) {
    cv::Mat matrix = camera.K();
    matrix.at<double>(0, 0) *= aspect;
    matrix.at<double>(0, 2) *= aspect;
    matrix.at<double>(1, 1) *= aspect;
    matrix.at<double>(1, 2) *= aspect;
    matrix.convertTo(matrix, CV_32F);
    return matrix;
}

double median_value(std::vector<double> values) {
    if (values.empty()) {
        return 1.0;
    }
    const size_t middle = values.size() / 2;
    std::nth_element(values.begin(), values.begin() + middle, values.end());
    return values[middle];
}

struct WarpPlan {
    cv::Ptr<cv::detail::RotationWarper> warper;
    std::vector<cv::Mat> matrices;
    std::vector<cv::Mat> rotations;
    std::vector<cv::Point> corners;
    std::vector<cv::Size> sizes;
};

WarpPlan make_warp_plan(
    const std::vector<cv::Size> &source_sizes,
    const std::vector<cv::detail::CameraParams> &cameras,
    const std::vector<double> &aspects,
    const PFStitchOptions &options
) {
    if (source_sizes.size() != cameras.size() || cameras.size() != aspects.size()) {
        throw std::runtime_error("Internal camera and image counts do not match");
    }

    std::vector<double> focal_scales;
    focal_scales.reserve(cameras.size());
    for (size_t index = 0; index < cameras.size(); ++index) {
        focal_scales.push_back(cameras[index].focal * aspects[index]);
    }

    WarpPlan plan;
    plan.warper = make_warper(static_cast<PFProjection>(options.projection))
        ->create(static_cast<float>(median_value(focal_scales)));
    plan.matrices.reserve(cameras.size());
    plan.rotations.reserve(cameras.size());
    plan.corners.reserve(cameras.size());
    plan.sizes.reserve(cameras.size());
    for (size_t index = 0; index < cameras.size(); ++index) {
        cv::Mat matrix = scaled_camera_matrix(cameras[index], aspects[index]);
        cv::Mat adjusted;
        cameras[index].R.convertTo(adjusted, CV_32F);
        const cv::Rect region = plan.warper->warpRoi(
            source_sizes[index], matrix, adjusted
        );
        plan.matrices.push_back(std::move(matrix));
        plan.rotations.push_back(std::move(adjusted));
        plan.corners.push_back(region.tl());
        plan.sizes.push_back(region.size());
    }
    return plan;
}

void validate_camera_topology(
    const std::vector<SourceFrame> &frames,
    const std::vector<cv::detail::CameraParams> &cameras,
    double work_scale,
    const PFStitchOptions &options
) {
    if (frames.size() != cameras.size() || cameras.size() < 2) {
        throw std::runtime_error("Camera topology does not match the selected images");
    }

    constexpr double maximum_adjacent_angle = 55.0 * CV_PI / 180.0;
    for (size_t index = 1; index < cameras.size(); ++index) {
        cv::Mat previous;
        cv::Mat current;
        cameras[index - 1].R.convertTo(previous, CV_64F);
        cameras[index].R.convertTo(current, CV_64F);
        const cv::Mat relative = current * previous.t();
        const double cosine = std::clamp(
            (cv::trace(relative)[0] - 1.0) * 0.5,
            -1.0,
            1.0
        );
        const double angle = std::acos(cosine);
        if (!std::isfinite(angle) || angle > maximum_adjacent_angle) {
            throw std::runtime_error(
                "Camera estimation is unstable: adjacent photos produced an implausible rotation"
            );
        }
    }

    const double safe_work_scale = work_scale > 0 ? work_scale : 1.0;
    std::vector<cv::Size> source_sizes;
    std::vector<double> aspects;
    source_sizes.reserve(frames.size());
    aspects.reserve(frames.size());
    for (const SourceFrame &frame : frames) {
        source_sizes.push_back(frame.proxy.size());
        aspects.push_back(1.0 / safe_work_scale);
    }

    const WarpPlan plan = make_warp_plan(source_sizes, cameras, aspects, options);

    cv::Rect canvas;
    long double total_warped_area = 0;
    size_t weak_adjacent_overlaps = 0;
    for (size_t index = 0; index < plan.sizes.size(); ++index) {
        const cv::Size size = plan.sizes[index];
        if (size.width <= 0 || size.height <= 0) {
            throw std::runtime_error("Camera estimation produced an empty warped image");
        }
        const cv::Rect region(plan.corners[index], size);
        canvas = index == 0 ? region : canvas | region;
        total_warped_area += static_cast<long double>(size.area());

        if (index == 0) {
            continue;
        }
        const cv::Rect previous(plan.corners[index - 1], plan.sizes[index - 1]);
        const cv::Rect overlap = previous & region;
        const double smaller_area = static_cast<double>(std::min(previous.area(), region.area()));
        const double overlap_ratio = smaller_area > 0 ? overlap.area() / smaller_area : 0;
        if (overlap_ratio < 0.0025) {
            ++weak_adjacent_overlaps;
        }
    }

    const size_t allowed_weak_overlaps = std::max<size_t>(1, (frames.size() - 1) / 5);
    if (weak_adjacent_overlaps > allowed_weak_overlaps) {
        throw std::runtime_error(
            "Camera estimation is discontinuous: adjacent photos do not overlap after projection"
        );
    }

    const long double canvas_area =
        static_cast<long double>(canvas.width) * static_cast<long double>(canvas.height);
    if (canvas.width <= 0 || canvas.height <= 0 || !std::isfinite(static_cast<double>(canvas_area)) ||
        total_warped_area <= 0 || canvas_area / total_warped_area > 12.0L) {
        throw std::runtime_error(
            "Camera estimation produced a sparse panorama canvas; check photo order and overlap"
        );
    }
}

void apply_gain_map(cv::Mat &image, const cv::Mat &gain_map) {
    if (gain_map.empty()) {
        return;
    }
    std::vector<cv::Mat> image_channels;
    std::vector<cv::Mat> gain_channels;
    cv::split(image, image_channels);
    cv::split(gain_map, gain_channels);
    if (gain_channels.empty()) {
        return;
    }

    for (size_t channel = 0; channel < image_channels.size(); ++channel) {
        cv::Mat resized_gain;
        const cv::Mat &source_gain = gain_channels[std::min(channel, gain_channels.size() - 1)];
        cv::resize(source_gain, resized_gain, image.size(), 0, 0, cv::INTER_LINEAR);
        resized_gain.convertTo(resized_gain, CV_32F);
        cv::Mat values;
        image_channels[channel].convertTo(values, CV_32F);
        cv::multiply(values, resized_gain, values);
        values.convertTo(image_channels[channel], image.depth());
    }
    cv::merge(image_channels, image);
}

void crop_by_percent(cv::Mat &image, double percent) {
    const double safe_percent = std::clamp(percent, 0.0, 40.0) / 100.0;
    const int horizontal = static_cast<int>(image.cols * safe_percent);
    const int vertical = static_cast<int>(image.rows * safe_percent);
    const cv::Rect crop(
        horizontal,
        vertical,
        image.cols - horizontal * 2,
        image.rows - vertical * 2
    );
    if (crop.width > 0 && crop.height > 0) {
        image = image(crop).clone();
    }
}

void normalize_global_exposure_any_depth(cv::Mat &panorama) {
    if (panorama.depth() == CV_8U) {
        normalize_global_exposure(panorama);
        return;
    }
    cv::Mat preview;
    panorama.convertTo(preview, CV_8U, 1.0 / 257.0);
    cv::Mat normalized = preview.clone();
    normalize_global_exposure(normalized);
    cv::Mat gray_before;
    cv::Mat gray_after;
    cv::cvtColor(preview, gray_before, cv::COLOR_BGR2GRAY);
    cv::cvtColor(normalized, gray_after, cv::COLOR_BGR2GRAY);
    const double before = cv::mean(gray_before, gray_before > 0)[0];
    const double after = cv::mean(gray_after, gray_after > 0)[0];
    if (before > 0 && after > 0) {
        panorama.convertTo(panorama, panorama.type(), after / before);
    }
}

void write_panorama(const std::string &path, const cv::Mat &panorama, bool original_quality) {
    const std::string extension = lowercase_extension(path);
    if (extension == ".jpg" || extension == ".jpeg") {
        cv::Mat output = panorama;
        if (output.depth() == CV_16U) {
            output.convertTo(output, CV_8U, 1.0 / 257.0);
        }
        if (!cv::imwrite(path, output, {cv::IMWRITE_JPEG_QUALITY, original_quality ? 96 : 92})) {
            throw std::runtime_error("Failed to write JPEG output");
        }
        return;
    }
    if (extension == ".png") {
        if (!cv::imwrite(path, panorama, {cv::IMWRITE_PNG_COMPRESSION, 3})) {
            throw std::runtime_error("Failed to write PNG output");
        }
        return;
    }
    if (extension == ".tif" || extension == ".tiff") {
        if (!cv::imwrite(path, panorama, {cv::IMWRITE_TIFF_COMPRESSION, 5})) {
            throw std::runtime_error("Failed to write TIFF output");
        }
        return;
    }
    throw std::runtime_error("Unsupported panorama output extension: " + extension);
}

void apply_output_geometry(
    cv::Mat &panorama,
    cv::Mat &coverage_mask,
    const PFStitchOptions &options
) {
    const bool edge_anchoring = options.edge_anchoring != 0;
    apply_center_bulge(
        panorama,
        coverage_mask,
        options.center_bulge_percent,
        edge_anchoring
    );
    apply_fan_curve(panorama, coverage_mask, options.fan_percent, edge_anchoring);
    if (options.preserve_full_canvas == 0) {
        crop_to_valid_coverage(panorama, coverage_mask);
        crop_by_percent(panorama, options.crop_percent);
    }
}

void fill_render_info(
    PFRenderInfo *render_info,
    const cv::Mat &panorama,
    const std::string &output_path,
    int selected_image_count
) {
    if (render_info == nullptr) {
        return;
    }
    render_info->width = panorama.cols;
    render_info->height = panorama.rows;
    const std::string extension = lowercase_extension(output_path);
    render_info->bits_per_channel =
        panorama.depth() == CV_16U && extension != ".jpg" && extension != ".jpeg" ? 16 : 8;
    render_info->selected_image_count = selected_image_count;
}

int stitch_paths_advanced(
    const std::vector<std::string> &input_paths,
    const std::string &output_path,
    const PFStitchOptions &options,
    PFRenderInfo *render_info,
    const ProgressReporter &reporter
) {
    if (input_paths.size() < 2) {
        throw std::runtime_error("At least two input images are required");
    }
    cv::ocl::setUseOpenCL(false);
    reporter.update(0.01, "正在解码代理图");

    const std::vector<SourceSignature> input_signatures = source_signatures(input_paths);
    if (auto cached = cached_preview_base(input_signatures, options)) {
        reporter.update(0.90, "正在复用预览融合结果");
        apply_output_geometry(cached->panorama, cached->coverage_mask, options);
        write_panorama(output_path, cached->panorama, false);
        fill_render_info(
            render_info,
            cached->panorama,
            output_path,
            cached->selected_image_count
        );
        reporter.update(1.0, "渲染完成");
        return 0;
    }

    std::vector<SourceFrame> frames = decode_proxy_frames(input_paths, reporter);

    const std::vector<size_t> selected_indices = select_sequence_keyframe_indices(frames, 16);
    std::vector<SourceFrame> selected;
    std::vector<cv::Mat> selected_proxies;
    std::vector<std::string> selected_paths;
    const auto select_indices = [&](const std::vector<size_t> &indices) {
        selected.clear();
        selected_proxies.clear();
        selected_paths.clear();
        selected.reserve(indices.size());
        selected_proxies.reserve(indices.size());
        selected_paths.reserve(indices.size());
        for (size_t index : indices) {
            selected.push_back(frames[index]);
            selected_proxies.push_back(frames[index].proxy);
            selected_paths.push_back(frames[index].path);
        }
    };
    select_indices(selected_indices);

    std::vector<SourceFrame> active;
    std::vector<cv::detail::CameraParams> cameras;
    double work_scale = 1.0;
    bool reused_camera_cache = false;
    {
        std::lock_guard<std::mutex> lock(camera_cache_mutex);
        if (camera_cache != nullptr &&
            camera_cache->projection == options.projection &&
            same_sources(camera_cache->sources, input_signatures)) {
            const auto cached_selected = frames_for_paths(frames, camera_cache->selected_paths);
            const auto cached_active = frames_for_paths(frames, camera_cache->active_paths);
            if (cached_selected.has_value() && cached_active.has_value()) {
                selected = *cached_selected;
                selected_proxies.clear();
                selected_paths = camera_cache->selected_paths;
                selected_proxies.reserve(selected.size());
                for (const SourceFrame &frame : selected) {
                    selected_proxies.push_back(frame.proxy);
                }
                active = *cached_active;
                cameras = camera_cache->cameras;
                work_scale = camera_cache->work_scale;
            }
            reused_camera_cache = active.size() == cameras.size() && cameras.size() >= 2;
        }
    }

    if (reused_camera_cache) {
        reporter.update(0.38, "正在复用预览相机参数");
    } else {
        reporter.update(0.24, "正在匹配重叠区域");
        CameraEstimate estimate = estimate_camera_component(selected_proxies, options);
        const bool primary_complete = estimate.status == cv::Stitcher::OK &&
            estimate.component.size() == selected.size();
        if (!primary_complete) {
            reporter.update(0.30, "关键帧匹配不完整，正在均匀重试");
            select_indices(select_uniform_sequence_keyframe_indices(frames, 12));
            estimate = estimate_camera_component(selected_proxies, options);
        }
        if (estimate.status != cv::Stitcher::OK) {
            throw std::runtime_error(
                "Camera estimation could not connect the full photo sequence after uniform retry "
                "(OpenCV status " + std::to_string(estimate.status) + ")"
            );
        }
        if (estimate.component.size() != selected.size()) {
            throw std::runtime_error(
                "Only " + std::to_string(estimate.component.size()) + " of " +
                std::to_string(selected.size()) +
                " keyframes matched after uniform retry; no partial panorama was written"
            );
        }
        cameras = std::move(estimate.cameras);
        active.clear();
        active.reserve(estimate.component.size());
        for (int source_index : estimate.component) {
            if (source_index < 0 || static_cast<size_t>(source_index) >= selected.size()) {
                throw std::runtime_error("Invalid image component returned by camera estimator");
            }
            active.push_back(selected[static_cast<size_t>(source_index)]);
        }
        work_scale = estimate.work_scale;
    }

    frames.clear();

    validate_camera_topology(active, cameras, work_scale, options);
    if (!reused_camera_cache) {
        auto updated_cache = std::make_unique<CameraAnalysisCache>();
        updated_cache->sources = input_signatures;
        updated_cache->projection = options.projection;
        updated_cache->selected_paths = selected_paths;
        updated_cache->cameras = cameras;
        updated_cache->work_scale = work_scale;
        for (const SourceFrame &frame : active) {
            updated_cache->active_paths.push_back(frame.path);
        }
        std::lock_guard<std::mutex> lock(camera_cache_mutex);
        camera_cache = std::move(updated_cache);
    }

    reporter.update(0.40, "正在计算曝光与清晰接缝");
    const double safe_work_scale = work_scale > 0 ? work_scale : 1.0;
    std::vector<cv::Mat> seam_sources;
    std::vector<cv::Size> seam_sizes;
    std::vector<double> seam_aspects;
    seam_sources.reserve(active.size());
    seam_sizes.reserve(active.size());
    seam_aspects.reserve(active.size());
    for (const SourceFrame &frame : active) {
        cv::Mat seam_source = frame.proxy;
        limit_longest_edge(seam_source, 720);
        const double x_scale = static_cast<double>(seam_source.cols) / frame.proxy.cols;
        const double y_scale = static_cast<double>(seam_source.rows) / frame.proxy.rows;
        seam_aspects.push_back((x_scale + y_scale) * 0.5 / safe_work_scale);
        seam_sizes.push_back(seam_source.size());
        seam_sources.push_back(std::move(seam_source));
    }
    WarpPlan seam_plan = make_warp_plan(seam_sizes, cameras, seam_aspects, options);

    std::vector<cv::UMat> seam_images;
    std::vector<cv::UMat> seam_images_float;
    std::vector<cv::UMat> seam_masks;
    seam_images.reserve(active.size());
    seam_images_float.reserve(active.size());
    seam_masks.reserve(active.size());
    for (size_t index = 0; index < active.size(); ++index) {
        cv::UMat warped;
        cv::UMat mask(seam_sources[index].size(), CV_8U, cv::Scalar(255));
        cv::UMat warped_mask;
        seam_plan.corners[index] = seam_plan.warper->warp(
            seam_sources[index],
            seam_plan.matrices[index],
            seam_plan.rotations[index],
            cv::INTER_LINEAR,
            cv::BORDER_REFLECT,
            warped
        );
        seam_plan.warper->warp(
            mask,
            seam_plan.matrices[index],
            seam_plan.rotations[index],
            cv::INTER_NEAREST,
            cv::BORDER_CONSTANT,
            warped_mask
        );
        seam_plan.sizes[index] = warped.size();
        cv::UMat warped_float;
        warped.convertTo(warped_float, CV_32F);
        seam_images.push_back(std::move(warped));
        seam_images_float.push_back(std::move(warped_float));
        seam_masks.push_back(std::move(warped_mask));
    }

    std::vector<cv::Mat> gain_maps(active.size());
    if (options.seamless_tone != 0) {
        std::vector<std::pair<cv::UMat, unsigned char>> masks_with_values;
        masks_with_values.reserve(seam_masks.size());
        for (const cv::UMat &mask : seam_masks) {
            masks_with_values.emplace_back(mask, 255);
        }
        cv::detail::BlocksChannelsCompensator compensator(96, 96, 3);
        compensator.setNrGainsFilteringIterations(4);
        compensator.setSimilarityThreshold(0.8);
        compensator.feed(seam_plan.corners, seam_images, masks_with_values);
        compensator.getMatGains(gain_maps);
    }

    if (options.prefer_sharp_regions != 0) {
        SharpnessSeamFinder().find(seam_images_float, seam_plan.corners, seam_masks);
    } else {
        cv::detail::GraphCutSeamFinder(
            cv::detail::GraphCutSeamFinderBase::COST_COLOR_GRAD
        ).find(seam_images_float, seam_plan.corners, seam_masks);
    }
    seam_images.clear();
    seam_images_float.clear();

    const bool original_quality = options.render_quality == PFRenderQualityOriginal;
    std::vector<cv::Size> target_sizes;
    std::vector<double> target_aspects;
    target_sizes.reserve(active.size());
    target_aspects.reserve(active.size());
    for (const SourceFrame &frame : active) {
        if (original_quality) {
            target_sizes.push_back(frame.full_size);
            const double x_scale = static_cast<double>(frame.full_size.width) / frame.proxy.cols;
            const double y_scale = static_cast<double>(frame.full_size.height) / frame.proxy.rows;
            target_aspects.push_back((x_scale + y_scale) * 0.5 / safe_work_scale);
        } else {
            target_sizes.push_back(frame.proxy.size());
            target_aspects.push_back(1.0 / safe_work_scale);
        }
    }
    WarpPlan target_plan = make_warp_plan(target_sizes, cameras, target_aspects, options);
    cv::Ptr<cv::detail::Blender> blender =
        cv::makePtr<cv::detail::MultiBandBlender>(false, original_quality ? 6 : 8, CV_32F);
    blender->prepare(target_plan.corners, target_plan.sizes);

    reporter.update(0.52, original_quality ? "正在按原尺寸渲染" : "正在融合预览图");
    for (size_t index = 0; index < active.size(); ++index) {
        reporter.update(
            0.52 + 0.38 * static_cast<double>(index) / active.size(),
            original_quality ? "正在按原尺寸渲染" : "正在融合预览图"
        );
        cv::Mat source = original_quality
            ? decode_image_preserve(active[index].path, false)
            : active[index].proxy;
        if (original_quality && source.depth() != CV_16U) {
            cv::Mat sixteen_bit;
            source.convertTo(sixteen_bit, CV_16U, source.depth() == CV_8U ? 257.0 : 1.0);
            source = std::move(sixteen_bit);
        }

        cv::Mat warped;
        cv::Mat source_mask(source.size(), CV_8U, cv::Scalar(255));
        cv::Mat warped_mask;
        target_plan.corners[index] = target_plan.warper->warp(
            source,
            target_plan.matrices[index],
            target_plan.rotations[index],
            cv::INTER_LINEAR,
            cv::BORDER_REFLECT,
            warped
        );
        target_plan.warper->warp(
            source_mask,
            target_plan.matrices[index],
            target_plan.rotations[index],
            cv::INTER_NEAREST,
            cv::BORDER_CONSTANT,
            warped_mask
        );
        if (options.seamless_tone != 0 && index < gain_maps.size()) {
            apply_gain_map(warped, gain_maps[index]);
        }
        cv::Mat expanded_seam;
        cv::dilate(
            seam_masks[index].getMat(cv::ACCESS_READ),
            expanded_seam,
            cv::getStructuringElement(cv::MORPH_ELLIPSE, cv::Size(5, 5))
        );
        cv::Mat resized_seam;
        cv::resize(
            expanded_seam,
            resized_seam,
            warped_mask.size(),
            0,
            0,
            cv::INTER_NEAREST
        );
        cv::bitwise_and(warped_mask, resized_seam, warped_mask);

        cv::Mat signed_image;
        warped.convertTo(
            signed_image,
            CV_16S,
            // Multi-band Laplacian levels can amplify local contrast beyond
            // the source range. Keep three signed-integer headroom bits so
            // saturated RAW highlights cannot wrap into dark halos.
            original_quality ? 0.125 : 1.0
        );
        blender->feed(signed_image, warped_mask, target_plan.corners[index]);
    }

    reporter.update(0.92, "正在生成最终画布");
    cv::Mat blended;
    cv::Mat blended_mask;
    blender->blend(blended, blended_mask);
    cv::Mat panorama;
    blended.convertTo(
        panorama,
        original_quality ? CV_16U : CV_8U,
        original_quality ? 8.0 : 1.0
    );
    if (options.seamless_tone != 0) {
        normalize_global_exposure_any_depth(panorama);
    }
    if (options.projection == PFProjectionFisheye) {
        cv::rotate(panorama, panorama, cv::ROTATE_90_CLOCKWISE);
        cv::rotate(blended_mask, blended_mask, cv::ROTATE_90_CLOCKWISE);
    }
    cache_preview_base(
        input_signatures,
        options,
        panorama,
        blended_mask,
        static_cast<int>(active.size())
    );
    apply_output_geometry(panorama, blended_mask, options);
    write_panorama(output_path, panorama, original_quality);
    fill_render_info(render_info, panorama, output_path, static_cast<int>(active.size()));
    reporter.update(1.0, "渲染完成");
    return 0;
}

}  // namespace

extern "C" const char *pf_core_version(void) {
    return "0.6.0";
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
            auto processor = std::make_unique<LibRaw>();
            const int result = processor->open_file(path);
            if (result != LIBRAW_SUCCESS) {
                throw std::runtime_error(libraw_strerror(result));
            }
            info->width = static_cast<int>(processor->imgdata.sizes.width);
            info->height = static_cast<int>(processor->imgdata.sizes.height);
            info->is_raw = 1;
            info->bits_per_channel = static_cast<int>(processor->imgdata.color.maximum > 4095 ? 14 : 12);
            std::strncpy(info->make, processor->imgdata.idata.make, sizeof(info->make) - 1);
            std::strncpy(info->model, processor->imgdata.idata.model, sizeof(info->model) - 1);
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
            cv::makePtr<cv::detail::BestOf2NearestRangeMatcher>(1, false, 0.3f, 6, 6)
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

extern "C" int pf_stitch_manifest_ex(
    const char *manifest_path,
    const char *output_path,
    const PFStitchOptions *options,
    PFRenderInfo *render_info,
    PFProgressCallback progress_callback,
    PFCancelCallback cancel_callback,
    void *callback_context,
    char *error,
    size_t error_capacity
) {
    if (manifest_path == nullptr || output_path == nullptr || options == nullptr) {
        set_error(error, error_capacity, "Manifest, output path, and options are required");
        return 1;
    }
    if (render_info != nullptr) {
        std::memset(render_info, 0, sizeof(PFRenderInfo));
    }

    try {
        const std::vector<std::string> paths = read_manifest(manifest_path);
        return stitch_paths_advanced(
            paths,
            output_path,
            *options,
            render_info,
            {progress_callback, cancel_callback, callback_context}
        );
    } catch (const CancelledError &exception) {
        set_error(error, error_capacity, exception.what());
        return 4;
    } catch (const cv::Exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 3;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}

extern "C" int pf_stitch_files_ex(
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
) {
    if (input_paths == nullptr || input_count < 2 || output_path == nullptr || options == nullptr) {
        set_error(error, error_capacity, "Input paths, output path, and options are required");
        return 1;
    }
    if (render_info != nullptr) {
        std::memset(render_info, 0, sizeof(PFRenderInfo));
    }

    try {
        std::vector<std::string> paths;
        paths.reserve(input_count);
        for (size_t index = 0; index < input_count; ++index) {
            if (input_paths[index] == nullptr) {
                throw std::runtime_error("An input image path is null");
            }
            paths.emplace_back(input_paths[index]);
        }
        return stitch_paths_advanced(
            paths,
            output_path,
            *options,
            render_info,
            {progress_callback, cancel_callback, callback_context}
        );
    } catch (const CancelledError &exception) {
        set_error(error, error_capacity, exception.what());
        return 4;
    } catch (const cv::Exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 3;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}

extern "C" int pf_discover_panorama_sets(
    const char *const *input_paths,
    size_t input_count,
    PFPanoramaCandidateCallback candidate_callback,
    PFProgressCallback progress_callback,
    PFCancelCallback cancel_callback,
    void *callback_context,
    char *error,
    size_t error_capacity
) {
    if (input_paths == nullptr || input_count < 3 || candidate_callback == nullptr) {
        set_error(error, error_capacity, "At least three input paths and a candidate callback are required");
        return 1;
    }

    try {
        std::vector<std::string> paths;
        paths.reserve(input_count);
        for (size_t index = 0; index < input_count; ++index) {
            if (input_paths[index] == nullptr) {
                throw std::runtime_error("An input image path is null");
            }
            paths.emplace_back(input_paths[index]);
        }
        discover_panorama_sets(
            paths,
            candidate_callback,
            {progress_callback, cancel_callback, callback_context}
        );
        return 0;
    } catch (const CancelledError &exception) {
        set_error(error, error_capacity, exception.what());
        return 4;
    } catch (const cv::Exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 3;
    } catch (const std::exception &exception) {
        set_error(error, error_capacity, exception.what());
        return 2;
    }
}
