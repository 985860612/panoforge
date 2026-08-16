import Foundation
import os
import PanoCore

private final class DiscoveryControl: @unchecked Sendable {
    struct Builder {
        var paths: [String]
        let confidence: Double
        let coverage: Double
    }

    private let cancellation = OSAllocatedUnfairLock(initialState: false)
    private let builders = OSAllocatedUnfairLock(initialState: [Int: Builder]())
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

    func append(
        candidateIndex: Int,
        photoIndex: Int,
        photoCount: Int,
        path: String,
        confidence: Double,
        coverage: Double
    ) {
        builders.withLock { storage in
            var builder = storage[candidateIndex] ?? Builder(
                paths: Array(repeating: "", count: photoCount),
                confidence: confidence,
                coverage: coverage
            )
            if builder.paths.indices.contains(photoIndex) {
                builder.paths[photoIndex] = path
            }
            storage[candidateIndex] = builder
        }
    }

    func candidates() -> [PanoramaCandidate] {
        builders.withLock { storage in
            storage.keys.sorted().compactMap { index in
                guard let builder = storage[index],
                      !builder.paths.contains(where: \.isEmpty) else { return nil }
                let photos = builder.paths.map { SourcePhoto(url: URL(fileURLWithPath: $0)) }
                return PanoramaCandidate(
                    id: photos.map(\.url.path).joined(separator: "\u{1F}"),
                    photos: photos,
                    confidence: builder.confidence,
                    coverage: builder.coverage
                )
            }
        }
    }
}

private func discoveryProgressBridge(
    _ progress: Double,
    _ stage: UnsafePointer<CChar>?,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context else { return }
    let control = Unmanaged<DiscoveryControl>.fromOpaque(context).takeUnretainedValue()
    let message = stage.map(String.init(cString:)) ?? "正在扫描"
    Task { @MainActor in control.progress(progress, message) }
}

private func discoveryCancelBridge(_ context: UnsafeMutableRawPointer?) -> Int32 {
    guard let context else { return 0 }
    let control = Unmanaged<DiscoveryControl>.fromOpaque(context).takeUnretainedValue()
    return control.isCancelled() ? 1 : 0
}

private func discoveryCandidateBridge(
    _ candidateIndex: Int32,
    _: Int32,
    _ photoIndex: Int32,
    _ photoCount: Int32,
    _ path: UnsafePointer<CChar>?,
    _ confidence: Double,
    _ coverage: Double,
    _ context: UnsafeMutableRawPointer?
) {
    guard let context, let path else { return }
    let control = Unmanaged<DiscoveryControl>.fromOpaque(context).takeUnretainedValue()
    control.append(
        candidateIndex: Int(candidateIndex),
        photoIndex: Int(photoIndex),
        photoCount: Int(photoCount),
        path: String(cString: path),
        confidence: confidence,
        coverage: coverage
    )
}

actor PanoramaDiscoveryService {
    private var activeControl: DiscoveryControl?

    func cancel() {
        activeControl?.cancel()
    }

    func discover(
        photos: [SourcePhoto],
        progress: @escaping @MainActor @Sendable (Double, String) -> Void
    ) async throws -> [PanoramaCandidate] {
        guard photos.count >= 3 else {
            throw PanoEngineError.invalidInput("扫描文件夹至少需要三张可读取照片")
        }

        let control = DiscoveryControl(progress: progress)
        activeControl = control
        defer { activeControl = nil }

        return try await Task.detached(priority: .userInitiated) {
            let pointers: [UnsafeMutablePointer<CChar>] = photos.map { photo in
                let bytes = photo.url.path.utf8CString
                let pointer = UnsafeMutablePointer<CChar>.allocate(capacity: bytes.count)
                bytes.withUnsafeBufferPointer { buffer in
                    if let baseAddress = buffer.baseAddress {
                        pointer.initialize(from: baseAddress, count: buffer.count)
                    }
                }
                return pointer
            }
            defer { pointers.forEach { $0.deallocate() } }
            let immutablePointers: [UnsafePointer<CChar>?] = pointers.map { UnsafePointer($0) }
            var errorBuffer = [CChar](repeating: 0, count: 2048)
            let context = Unmanaged.passUnretained(control).toOpaque()
            let result = immutablePointers.withUnsafeBufferPointer { paths in
                errorBuffer.withUnsafeMutableBufferPointer { error in
                    pf_discover_panorama_sets(
                        paths.baseAddress,
                        paths.count,
                        discoveryCandidateBridge,
                        discoveryProgressBridge,
                        discoveryCancelBridge,
                        context,
                        error.baseAddress,
                        error.count
                    )
                }
            }

            if result == 4 || control.isCancelled() {
                throw PanoEngineError.cancelled
            }
            guard result == 0 else {
                let message = errorBuffer.withUnsafeBufferPointer { buffer in
                    guard let baseAddress = buffer.baseAddress else { return "未知扫描错误" }
                    return String(cString: baseAddress)
                }
                throw PanoEngineError.coreFailure(message)
            }
            return control.candidates()
        }.value
    }
}
