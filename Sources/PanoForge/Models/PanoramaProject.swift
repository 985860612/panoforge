import Foundation

enum PanoramaProjection: Int32, CaseIterable, Identifiable, Sendable {
    case rectilinear = 0
    case cylindrical = 1
    case spherical = 2
    case fisheye = 3

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .rectilinear: "平面"
        case .cylindrical: "圆柱"
        case .spherical: "球面"
        case .fisheye: "鱼眼"
        }
    }

    var detail: String {
        switch self {
        case .rectilinear: "保持直线，适合建筑与窄幅全景"
        case .cylindrical: "减少两侧拉伸，适合横向宽幅"
        case .spherical: "适合多排照片和超广视角"
        case .fisheye: "强化中心视角，适合创意超广全景"
        }
    }
}

enum PanoramaOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg
    case png
    case tiff

    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
    var fileExtension: String { self == .tiff ? "tif" : rawValue == "jpeg" ? "jpg" : rawValue }
}

enum PanoramaRenderQuality: Int32, CaseIterable, Identifiable, Sendable {
    case preview = 0
    case original = 1

    var id: Int32 { rawValue }

    var title: String {
        switch self {
        case .preview: "快速预览"
        case .original: "原始画质"
        }
    }

    var detail: String {
        switch self {
        case .preview: "代理图快速合成，适合检查构图"
        case .original: "原尺寸 RAW 逐张渲染，TIFF/PNG 保留 16 位"
        }
    }
}

struct PanoramaRenderResult: Sendable {
    let url: URL
    let width: Int
    let height: Int
    let bitsPerChannel: Int
    let selectedImageCount: Int
}

struct SourcePhoto: Identifiable, Hashable, Sendable {
    let url: URL
    var id: URL { url }

    var fileName: String { url.lastPathComponent }
    var formatLabel: String { url.pathExtension.uppercased() }
    var isRaw: Bool { Self.rawExtensions.contains(url.pathExtension.lowercased()) }

    static let rawExtensions: Set<String> = ["arw", "dng", "cr2", "cr3", "nef", "raf", "rw2", "orf"]
    static let supportedExtensions: Set<String> = rawExtensions.union(["jpg", "jpeg", "png", "tif", "tiff"])
}

struct PanoramaCandidate: Identifiable, Sendable {
    let id: String
    let photos: [SourcePhoto]
    let confidence: Double
    let coverage: Double

    var fileRange: String {
        guard let first = photos.first else { return "" }
        guard let last = photos.last, last != first else { return first.fileName }
        return "\(first.fileName) – \(last.fileName)"
    }
}
