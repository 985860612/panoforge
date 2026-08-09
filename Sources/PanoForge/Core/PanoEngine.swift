import Foundation
import PanoCore

enum PanoEngineError: LocalizedError, Sendable {
    case invalidInput(String)
    case coreFailure(String)

    var errorDescription: String? {
        switch self {
        case .invalidInput(let message), .coreFailure(let message): message
        }
    }
}

actor PanoEngine {
    func stitch(
        photos: [SourcePhoto],
        projection: PanoramaProjection,
        seamlessTone: Bool,
        preferSharpRegions: Bool,
        format: PanoramaOutputFormat
    ) throws -> URL {
        guard photos.count >= 2 else {
            throw PanoEngineError.invalidInput("至少需要两张具有重叠区域的照片")
        }

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("panoforge-\(UUID().uuidString)")
            .appendingPathExtension(format.fileExtension)
        let manifestURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("panoforge-inputs-\(UUID().uuidString).txt")
        try photos.map(\.url.path).joined(separator: "\n").write(
            to: manifestURL,
            atomically: true,
            encoding: .utf8
        )
        defer { try? FileManager.default.removeItem(at: manifestURL) }

        var errorBuffer = [CChar](repeating: 0, count: 2048)
        let manifestPath = (manifestURL.path as NSString).utf8String
        let outputPath = (outputURL.path as NSString).utf8String
        let result: Int32 = errorBuffer.withUnsafeMutableBufferPointer { error in
            pf_stitch_manifest(
                manifestPath,
                outputPath,
                projection.rawValue,
                seamlessTone ? 1 : 0,
                preferSharpRegions ? 1 : 0,
                error.baseAddress,
                error.count
            )
        }

        guard result == 0 else {
            let message = errorBuffer.withUnsafeBufferPointer { buffer in
                guard let baseAddress = buffer.baseAddress else { return "未知拼接错误" }
                return String(cString: baseAddress)
            }
            throw PanoEngineError.coreFailure(message)
        }
        return outputURL
    }
}
