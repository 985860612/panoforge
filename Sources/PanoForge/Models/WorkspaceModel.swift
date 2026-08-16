import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var photos: [SourcePhoto] = []
    @Published var panoramaCandidates: [PanoramaCandidate] = []
    @Published var projection: PanoramaProjection = .cylindrical
    @Published var outputFormat: PanoramaOutputFormat = .tiff
    @Published var seamlessTone = true
    @Published var preferSharpRegions = true
    @Published var cropPercent = 0.0
    @Published var fanPercent = 0.0
    @Published var centerBulgePercent = 0.0
    @Published var edgeAnchoring = true
    @Published var preserveFullCanvas = false
    @Published var panoramaURL: URL?
    @Published var panoramaInfo: PanoramaRenderResult?
    @Published private(set) var isGeometryPreviewDirty = false
    @Published var isProcessing = false
    @Published var isExporting = false
    @Published private(set) var isDiscovering = false
    @Published var progress = 0.0
    @Published var statusText = "导入两张以上具有重叠区域的照片"
    @Published var errorText: String?

    private let engine = PanoEngine()
    private let discovery = PanoramaDiscoveryService()
    private var processingTask: Task<Void, Never>?
    private var lastScannedDirectory: URL?
    private var renderedCropPercent = 0.0
    private var renderedFanPercent = 0.0
    private var renderedCenterBulgePercent = 0.0
    private var renderedPreserveFullCanvas = false

    var canStitch: Bool { photos.count >= 2 && !isProcessing }
    var canGenerateAllPreviews: Bool { !panoramaCandidates.isEmpty && !isProcessing }
    var canExport: Bool { panoramaURL != nil && !isProcessing }
    var previewCropDelta: Double {
        guard !preserveFullCanvas,
              preserveFullCanvas == renderedPreserveFullCanvas else { return 0 }
        return cropPercent - renderedCropPercent
    }
    var previewFanDelta: Double { fanPercent - renderedFanPercent }
    var previewCenterBulgeDelta: Double {
        centerBulgePercent - renderedCenterBulgePercent
    }

    var panoramaDescription: String? {
        guard let panoramaInfo else { return nil }
        let megapixels = Double(panoramaInfo.width * panoramaInfo.height) / 1_000_000
        return "\(panoramaInfo.width) × \(panoramaInfo.height) · \(String(format: "%.1f", megapixels)) MP · \(panoramaInfo.bitsPerChannel) 位 · \(panoramaInfo.selectedImageCount) 张关键帧 / \(photos.count) 张源片"
    }

    func importPhotos() {
        let panel = NSOpenPanel()
        panel.title = "导入全景源照片"
        panel.prompt = "导入"
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = SourcePhoto.supportedExtensions.compactMap {
            UTType(filenameExtension: $0)
        }

        guard panel.runModal() == .OK else { return }
        let existing = Set(photos.map(\.url))
        let additions = panel.urls
            .filter { SourcePhoto.supportedExtensions.contains($0.pathExtension.lowercased()) }
            .filter { !existing.contains($0) }
            .map(SourcePhoto.init(url:))
        photos.append(contentsOf: additions)
        photos.sort {
            $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
        }
        clearPanorama()
        panoramaCandidates = []
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片，可以生成预览" : "还需要至少一张照片"
    }

    func scanFolder() {
        let panel = NSOpenPanel()
        panel.title = "扫描文件夹中的全景集"
        panel.prompt = "开始扫描"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        lastScannedDirectory = directory

        let scanPhotos = discoverablePhotos(in: directory)
        guard scanPhotos.count >= 3 else {
            errorText = "该文件夹中没有足够的 RAW、JPEG、PNG 或 TIFF 照片"
            return
        }

        panoramaCandidates = []
        beginProcessing(exporting: false, status: "正在扫描 \(scanPhotos.count) 张照片")
        isDiscovering = true
        processingTask = Task {
            do {
                panoramaCandidates = try await discovery.discover(
                    photos: scanPhotos
                ) { [weak self] value, stage in
                    self?.progress = value
                    self?.statusText = stage
                }
                if panoramaCandidates.isEmpty {
                    statusText = "扫描完成，未发现画面连续且运动方向稳定的全景集"
                } else {
                    statusText = "发现 \(panoramaCandidates.count) 组候选全景，可选择一组或生成全部预览"
                }
            } catch PanoEngineError.cancelled {
                statusText = "扫描已取消"
            } catch {
                errorText = error.localizedDescription
                statusText = "扫描失败"
            }
            finishProcessing()
        }
    }

    func useCandidate(_ candidate: PanoramaCandidate) {
        guard !isProcessing else { return }
        photos = candidate.photos
        clearPanorama()
        errorText = nil
        statusText = "已选择 \(photos.count) 张照片，可以生成预览"
    }

    func remove(_ photo: SourcePhoto) {
        photos.removeAll { $0 == photo }
        clearPanorama()
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片" : "导入两张以上具有重叠区域的照片"
    }

    func removeAll() {
        photos.removeAll()
        panoramaCandidates = []
        clearPanorama()
        errorText = nil
        statusText = "导入两张以上具有重叠区域的照片"
    }

    func stitch() {
        guard canStitch else { return }
        beginProcessing(exporting: false, status: "正在准备快速预览")
        let request = makeRequest(quality: .preview, format: .jpeg)
        processingTask = Task {
            do {
                let result = try await engine.render(request: request) { [weak self] value, stage in
                    self?.progress = value
                    self?.statusText = stage
                }
                panoramaURL = result.url
                panoramaInfo = result
                renderedCropPercent = request.cropPercent
                renderedFanPercent = request.fanPercent
                renderedCenterBulgePercent = request.centerBulgePercent
                renderedPreserveFullCanvas = request.preserveFullCanvas
                isGeometryPreviewDirty = false
                statusText = "预览完成；调整参数后可重新生成，或导出原始画质"
            } catch PanoEngineError.cancelled {
                statusText = "操作已取消"
            } catch {
                errorText = error.localizedDescription
                statusText = "拼接失败"
            }
            finishProcessing()
        }
    }

    func stitchAllCandidates() {
        guard canGenerateAllPreviews else { return }
        let panel = NSOpenPanel()
        panel.title = "选择全部预览图的保存文件夹"
        panel.prompt = "生成全部预览"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = lastScannedDirectory
        guard panel.runModal() == .OK, let directory = panel.url else { return }

        let candidates = panoramaCandidates
        let requests = candidates.map {
            makeRequest(quality: .preview, format: .jpeg, photos: $0.photos)
        }
        let destinations = candidates.enumerated().map { index, candidate in
            uniquePreviewURL(in: directory, candidate: candidate, index: index)
        }
        let total = candidates.count
        beginProcessing(exporting: false, status: "正在生成第 1 / \(total) 组预览")
        processingTask = Task {
            var generated: [URL] = []
            var failures: [String] = []
            var wasCancelled = false

            for index in candidates.indices {
                if Task.isCancelled {
                    wasCancelled = true
                    break
                }
                do {
                    let result = try await engine.render(
                        request: requests[index],
                        destination: destinations[index]
                    ) { [weak self] value, stage in
                        self?.progress = (Double(index) + value) / Double(total)
                        self?.statusText = "第 \(index + 1) / \(total) 组 · \(stage)"
                    }
                    generated.append(result.url)
                } catch PanoEngineError.cancelled {
                    wasCancelled = true
                    break
                } catch {
                    failures.append("全景 \(index + 1)：\(error.localizedDescription)")
                }
            }

            if wasCancelled {
                statusText = "批量预览已取消，已生成 \(generated.count) / \(total) 组"
            } else if failures.isEmpty {
                statusText = "已生成全部 \(generated.count) 组预览到 \(directory.lastPathComponent)"
            } else {
                statusText = "已生成 \(generated.count) / \(total) 组预览到 \(directory.lastPathComponent)"
                errorText = "有 \(failures.count) 组生成失败：\(failures.prefix(3).joined(separator: "；"))"
            }
            finishProcessing()
        }
    }

    func exportPanorama() {
        guard canExport else { return }
        let panel = NSSavePanel()
        panel.title = "导出全景图"
        panel.nameFieldStringValue = "panorama.\(outputFormat.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: outputFormat.fileExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        guard hasEnoughDiskSpace(for: destination) else {
            errorText = "原始画质导出至少需要 3GB 可用磁盘空间"
            return
        }

        beginProcessing(exporting: true, status: "正在准备原尺寸 RAW 渲染")
        let request = makeRequest(quality: .original, format: outputFormat)
        processingTask = Task {
            do {
                let result = try await engine.render(
                    request: request,
                    destination: destination
                ) { [weak self] value, stage in
                    self?.progress = value
                    self?.statusText = stage
                }
                panoramaInfo = result
                statusText = "已导出 \(result.width) × \(result.height) 到 \(destination.lastPathComponent)"
            } catch PanoEngineError.cancelled {
                statusText = "导出已取消"
            } catch {
                errorText = error.localizedDescription
                statusText = "导出失败"
            }
            finishProcessing()
        }
    }

    func cancelProcessing() {
        guard isProcessing else { return }
        statusText = "正在取消…"
        processingTask?.cancel()
        if isDiscovering {
            Task { await discovery.cancel() }
        } else {
            Task { await engine.cancel() }
        }
    }

    func resetGeometry() {
        cropPercent = 0
        fanPercent = 0
        centerBulgePercent = 0
        edgeAnchoring = true
        preserveFullCanvas = false
        markGeometryChanged()
    }

    func preserveFullCanvasChanged() {
        if preserveFullCanvas {
            cropPercent = 0
        }
        markGeometryChanged()
    }

    func markGeometryChanged() {
        if panoramaURL != nil {
            isGeometryPreviewDirty = true
            statusText = "正在显示几何草图；重新生成预览后获得准确结果"
        }
    }

    private func makeRequest(
        quality: PanoramaRenderQuality,
        format: PanoramaOutputFormat,
        photos requestPhotos: [SourcePhoto]? = nil
    ) -> PanoRenderRequest {
        PanoRenderRequest(
            photos: requestPhotos ?? photos,
            projection: projection,
            seamlessTone: seamlessTone,
            preferSharpRegions: preferSharpRegions,
            quality: quality,
            format: format,
            cropPercent: cropPercent,
            fanPercent: fanPercent,
            centerBulgePercent: centerBulgePercent,
            edgeAnchoring: edgeAnchoring,
            preserveFullCanvas: preserveFullCanvas
        )
    }

    private func uniquePreviewURL(
        in directory: URL,
        candidate: PanoramaCandidate,
        index: Int
    ) -> URL {
        let first = candidate.photos.first?.url.deletingPathExtension().lastPathComponent ?? "start"
        let last = candidate.photos.last?.url.deletingPathExtension().lastPathComponent ?? "end"
        let baseName = String(format: "panorama-%02d-%@-%@", index + 1, first, last)
        var destination = directory.appendingPathComponent(baseName).appendingPathExtension("jpg")
        var copyIndex = 2
        while FileManager.default.fileExists(atPath: destination.path) {
            destination = directory
                .appendingPathComponent("\(baseName)-\(copyIndex)")
                .appendingPathExtension("jpg")
            copyIndex += 1
        }
        return destination
    }

    private func beginProcessing(exporting: Bool, status: String) {
        isProcessing = true
        isExporting = exporting
        progress = 0
        errorText = nil
        statusText = status
    }

    private func finishProcessing() {
        progress = 0
        isProcessing = false
        isExporting = false
        isDiscovering = false
        processingTask = nil
    }

    private func discoverablePhotos(in directory: URL) -> [SourcePhoto] {
        let resourceKeys: [URLResourceKey] = [.isRegularFileKey]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: resourceKeys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        let allExtensions = SourcePhoto.supportedExtensions.union(["hif", "heif"])
        var variants: [String: [URL]] = [:]
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: Set(resourceKeys))
            guard values?.isRegularFile == true else { continue }
            let fileExtension = url.pathExtension.lowercased()
            guard allExtensions.contains(fileExtension) else { continue }
            let key = url.deletingPathExtension().path.lowercased()
            variants[key, default: []].append(url)
        }

        let rawPriority = ["arw", "dng", "cr3", "cr2", "nef", "raf", "rw2", "orf"]
        let renderedPriority = ["tiff", "tif", "png", "jpeg", "jpg"]
        let priorities = rawPriority + renderedPriority
        return variants.values.compactMap { urls in
            for fileExtension in priorities {
                if let url = urls.first(where: { $0.pathExtension.lowercased() == fileExtension }) {
                    return SourcePhoto(url: url)
                }
            }
            return nil
        }.sorted {
            $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    private func clearPanorama() {
        panoramaURL = nil
        panoramaInfo = nil
        isGeometryPreviewDirty = false
        renderedCropPercent = 0
        renderedFanPercent = 0
        renderedCenterBulgePercent = 0
        renderedPreserveFullCanvas = false
    }

    private func hasEnoughDiskSpace(for destination: URL) -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfFileSystem(
                forPath: destination.deletingLastPathComponent().path
            )
            let freeBytes = (attributes[.systemFreeSize] as? NSNumber)?.int64Value ?? 0
            return freeBytes >= 3 * 1024 * 1024 * 1024
        } catch {
            errorText = "无法读取目标磁盘空间：\(error.localizedDescription)"
            return false
        }
    }
}
