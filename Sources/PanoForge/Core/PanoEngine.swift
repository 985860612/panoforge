import Foundation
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
    let yawDegrees: Double
    let pitchDegrees: Double
    let rollDegrees: Double
    let cropPercent: Double
    let fanPercent: Double
    let centerBulgePercent: Double
    let edgeAnchoring: Bool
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

        return try await Task.detached(priority: .userInitiated) {
            var options = PFStitchOptions(
                projection: request.projection.rawValue,
                seamless_tone: request.seamlessTone ? 1 : 0,
                prefer_sharp_regions: request.preferSharpRegions ? 1 : 0,
                render_quality: request.quality.rawValue,
                yaw_degrees: request.yawDegrees,
                pitch_degrees: request.pitchDegrees,
                roll_degrees: request.rollDegrees,
                crop_percent: request.cropPercent,
                fan_percent: request.fanPercent,
                center_bulge_percent: request.centerBulgePercent,
                edge_anchoring: request.edgeAnchoring ? 1 : 0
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
            return PanoramaRenderResult(
                url: outputURL,
                width: Int(info.width),
                height: Int(info.height),
                bitsPerChannel: Int(info.bits_per_channel),
                selectedImageCount: Int(info.selected_image_count)
            )
        }.value
    }
}
