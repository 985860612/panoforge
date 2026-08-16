import Foundation
import ImageIO
import os
import PanoCore

enum PanoEngineError: LocalizedError, Sendable {
    case invalidInput(String)
    case coreFailure(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message), .coreFailure(let message): message
        case .cancelled: "操作已取消"
        }
    }
}

struct PanoRenderRequest: Sendable {
    let photos: [SourcePhoto]
    let projection: PanoramaProjection
    let seamlessTone: Bool
    let preferSharpRegions: Bool
    let quality: PanoramaRenderQuality
    let format: PanoramaOutputFormat
    let cropPercent: Double
    let fanPercent: Double
    let centerBulgePercent: Double
    let edgeAnchoring: Bool
    let preserveFullCanvas: Bool
}

private final class RenderControl: @unchecked Sendable {
    private let cancellation = OSAllocatedUnfairLock(initialState: false)
    let progress: @MainActor @Sendable (Double, String) -> Void

    init(progress: @escaping @MainActor @Sendable (Double, String) -> Void) {
        self.progress = progress
    }

    func cancel() {
        cancellation.withLock { $0 = true }
    }

    func isCancelled() -> Bool {
        cancellation.withLock { $0 }
    }
}

private func progressBridge(
    _ progress: Double,
    _ stage: UnsafePointer<CChar>?,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let control = Unmanaged<RenderControl>.fromOpaque(context).takeUnretainedValue()
    let message = stage.map(String.init(cString:)) ?? "正在处理"
    Task { @MainActor in
        control.progress(progress, message)
    }
}

private func cancelBridge(_ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let context else { return 0 }
    let control = Unmanaged<RenderControl>.fromOpaque(context).takeUnretainedValue()
    return control.isCancelled() ? 1 : 0
}

private func embedFirstPhotoMetadata(from sourceURL: URL, into outputURL: URL) throws {
    guard let photoSource = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
          let photoProperties = CGImageSourceCopyPropertiesAtIndex(
              photoSource, 0, nil
          ) as? [CFString: Any] else {
        throw PanoEngineError.coreFailure("无法读取第一张照片的拍摄信息")
    }
    guard let panoramaSource = CGImageSourceCreateWithURL(outputURL as CFURL, nil),
          let panoramaType = CGImageSourceGetType(panoramaSource),
          var mergedProperties = CGImageSourceCopyPropertiesAtIndex(
              panoramaSource, 0, nil
          ) as? [CFString: Any] else {
        throw PanoEngineError.coreFailure("无法打开全景图以写入照片信息")
    }

    let metadataGroups: [CFString] = [
        kCGImagePropertyTIFFDictionary,
        kCGImagePropertyExifDictionary,
        kCGImagePropertyExifAuxDictionary,
        kCGImagePropertyGPSDictionary,
        kCGImagePropertyIPTCDictionary
    ]
    for groupKey in metadataGroups {
        guard var sourceGroup = photoProperties[groupKey] as? [CFString: Any] else {
            continue
        }
        if groupKey == kCGImagePropertyTIFFDictionary {
            sourceGroup.removeValue(forKey: kCGImagePropertyTIFFOrientation)
        } else if groupKey == kCGImagePropertyExifDictionary {
            sourceGroup.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            sourceGroup.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
        }
        if let outputGroup = mergedProperties[groupKey] as? [CFString: Any] {
            sourceGroup.merge(outputGroup) { _, outputValue in outputValue }
        }
        mergedProperties[groupKey] = sourceGroup
    }

    // The panorama keeps its own geometry regardless of orientation metadata in the source RAW.
    mergedProperties[kCGImagePropertyOrientation] = 1

    let temporaryURL = outputURL.deletingLastPathComponent()
        .appendingPathComponent(".panoforge-metadata-\(UUID().uuidString)")
        .appendingPathExtension(outputURL.pathExtension)
    var replaced = false
    defer {
        if !replaced {
            try? FileManager.default.removeItem(at: temporaryURL)
        }
    }
    guard let destination = CGImageDestinationCreateWithURL(
        temporaryURL as CFURL, panoramaType, 1, nil
    ) else {
        throw PanoEngineError.coreFailure("无法创建带照片信息的导出文件")
    }
    CGImageDestinationAddImageFromSource(
        destination, panoramaSource, 0, mergedProperties as CFDictionary
    )
    guard CGImageDestinationFinalize(destination) else {
        throw PanoEngineError.coreFailure("写入第一张照片的拍摄信息失败")
    }
    _ = try FileManager.default.replaceItemAt(outputURL, withItemAt: temporaryURL)
    replaced = true
}

actor PanoEngine {
    private var activeControl: RenderControl?

    func cancel() {
        activeControl?.cancel()
    }

    func render(
        request: PanoRenderRequest,
        destination: URL? = nil,
        progress: @escaping @MainActor @Sendable (Double, String) -> Void
    ) async throws -> PanoramaRenderResult {
        guard request.photos.count >= 2 else {
            throw PanoEngineError.invalidInput("至少需要两张具有重叠区域的照片")
        }

        let outputURL = destination ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("panoforge-\(UUID().uuidString)")
            .appendingPathExtension(request.format.fileExtension)
        let manifestURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("panoforge-inputs-\(UUID().uuidString).txt")
        try request.photos.map(\.url.path).joined(separator: "\n").write(
            to: manifestURL,
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: manifestURL) }

        let control = RenderControl(progress: progress)
        activeControl = control
        defer { activeControl = nil }

        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                var options = PFStitchOptions(
                    projection: request.projection.rawValue,
                    seamless_tone: request.seamlessTone ? 1 : 0,
                    prefer_sharp_regions: request.preferSharpRegions ? 1 : 0,
                    render_quality: request.quality.rawValue,
                    crop_percent: request.cropPercent,
                    fan_percent: request.fanPercent,
                    center_bulge_percent: request.centerBulgePercent,
                    edge_anchoring: request.edgeAnchoring ? 1 : 0,
                    preserve_full_canvas: request.preserveFullCanvas ? 1 : 0
                )
                var info = PFRenderInfo()
                var errorBuffer = [CChar](repeating: 0, count: 2048)
                let context = Unmanaged.passUnretained(control).toOpaque()
                let result: Int32 = manifestURL.path.withCString { manifestPath in
                    outputURL.path.withCString { outputPath in
                        errorBuffer.withUnsafeMutableBufferPointer { error in
                            pf_stitch_manifest_ex(
                                manifestPath,
                                outputPath,
                                &options,
                                &info,
                                progressBridge,
                                cancelBridge,
                                context,
                                error.baseAddress,
                                error.count
                            )
                        }
                    }
                }

                if result == 4 || control.isCancelled() {
                    try? FileManager.default.removeItem(at: outputURL)
                    throw PanoEngineError.cancelled
                }
                guard result == 0 else {
                    let message = errorBuffer.withUnsafeBufferPointer { buffer in
                        guard let baseAddress = buffer.baseAddress else { return "未知拼接错误" }
                        return String(cString: baseAddress)
                    }
                    try? FileManager.default.removeItem(at: outputURL)
                    throw PanoEngineError.coreFailure(message)
                }
                if request.quality == .original, let firstPhoto = request.photos.first {
                    Task { @MainActor in
                        control.progress(0.995, "正在写入第一张照片的拍摄信息")
                    }
                    do {
                        try embedFirstPhotoMetadata(from: firstPhoto.url, into: outputURL)
                    } catch {
                        try? FileManager.default.removeItem(at: outputURL)
                        throw error
                    }
                }
                return PanoramaRenderResult(
                    url: outputURL,
                    width: Int(info.width),
                    height: Int(info.height),
                    bitsPerChannel: Int(info.bits_per_channel),
                    selectedImageCount: Int(info.selected_image_count)
                )
            }.value
        } onCancel: {
            control.cancel()
        }
    }
}
