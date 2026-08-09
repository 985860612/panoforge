import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var photos: [SourcePhoto] = []
    @Published var projection: PanoramaProjection = .cylindrical
    @Published var outputFormat: PanoramaOutputFormat = .tiff
    @Published var renderQuality: PanoramaRenderQuality = .original
    @Published var seamlessTone = true
    @Published var preferSharpRegions = true
    @Published var yawDegrees = 0.0
    @Published var pitchDegrees = 0.0
    @Published var rollDegrees = 0.0
    @Published var cropPercent = 0.0
    @Published var fanPercent = 0.0
    @Published var centerBulgePercent = 0.0
    @Published var edgeAnchoring = true
    @Published var panoramaURL: URL?
    @Published var panoramaInfo: PanoramaRenderResult?
    @Published private(set) var isGeometryPreviewDirty = false
    @Published var isProcessing = false
    @Published var isExporting = false
    @Published var progress = 0.0
    @Published var statusText = "导入两张以上具有重叠区域的照片"
    @Published var errorText: String?

    private let engine = PanoEngine()
    private var processingTask: Task<Void, Never>?
    private var renderedYawDegrees = 0.0
    private var renderedPitchDegrees = 0.0
    private var renderedRollDegrees = 0.0
    private var renderedCropPercent = 0.0
    private var renderedFanPercent = 0.0
    private var renderedCenterBulgePercent = 0.0

    var canStitch: Bool { photos.count >= 2 && !isProcessing }
    var canExport: Bool {
        panoramaURL != nil && !isProcessing &&
            (renderQuality == .original || !isGeometryPreviewDirty)
    }
    var previewYawDelta: Double { yawDegrees - renderedYawDegrees }
    var previewPitchDelta: Double { pitchDegrees - renderedPitchDegrees }
    var previewRollDelta: Double { rollDegrees - renderedRollDegrees }
    var previewCropDelta: Double { cropPercent - renderedCropPercent }
    var previewFanDelta: Double { fanPercent - renderedFanPercent }
    var previewCenterBulgeDelta: Double {
        centerBulgePercent - renderedCenterBulgePercent
    }

    var panoramaDescription: String? {
        guard let panoramaInfo else { return nil }
        let megapixels = Double(panoramaInfo.width * panoramaInfo.height) / 1_000_000
        return "\(panoramaInfo.width) × \(panoramaInfo.height) · \(String(format: "%.1f", megapixels)) MP · \(panoramaInfo.bitsPerChannel) 位"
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
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片，可以生成预览" : "还需要至少一张照片"
    }

    func remove(_ photo: SourcePhoto) {
        photos.removeAll { $0 == photo }
        clearPanorama()
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片" : "导入两张以上具有重叠区域的照片"
    }

    func removeAll() {
        photos.removeAll()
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
                renderedYawDegrees = request.yawDegrees
                renderedPitchDegrees = request.pitchDegrees
                renderedRollDegrees = request.rollDegrees
                renderedCropPercent = request.cropPercent
                renderedFanPercent = request.fanPercent
                renderedCenterBulgePercent = request.centerBulgePercent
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

    func exportPanorama() {
        guard canExport else { return }
        let effectiveFormat: PanoramaOutputFormat = renderQuality == .preview ? .jpeg : outputFormat
        let panel = NSSavePanel()
        panel.title = renderQuality == .original ? "导出原始画质全景图" : "导出快速预览"
        panel.nameFieldStringValue = "panorama.\(effectiveFormat.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: effectiveFormat.fileExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        if renderQuality == .preview {
            exportPreview(to: destination)
            return
        }
        guard hasEnoughDiskSpace(for: destination) else {
            errorText = "原始画质导出至少需要 3GB 可用磁盘空间"
            return
        }

        beginProcessing(exporting: true, status: "正在准备原尺寸 RAW 渲染")
        let request = makeRequest(quality: .original, format: effectiveFormat)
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
        Task { await engine.cancel() }
    }

    func adjustGeometry(yawDelta: Double, pitchDelta: Double) {
        yawDegrees = min(max(yawDegrees + yawDelta, -45), 45)
        pitchDegrees = min(max(pitchDegrees + pitchDelta, -30), 30)
        markGeometryChanged()
    }

    func resetGeometry() {
        yawDegrees = 0
        pitchDegrees = 0
        rollDegrees = 0
        cropPercent = 0
        fanPercent = 0
        centerBulgePercent = 0
        edgeAnchoring = true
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
        format: PanoramaOutputFormat
    ) -> PanoRenderRequest {
        PanoRenderRequest(
            photos: photos,
            projection: projection,
            seamlessTone: seamlessTone,
            preferSharpRegions: preferSharpRegions,
            quality: quality,
            format: format,
            yawDegrees: yawDegrees,
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            cropPercent: cropPercent,
            fanPercent: fanPercent,
            centerBulgePercent: centerBulgePercent,
            edgeAnchoring: edgeAnchoring
        )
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
        processingTask = nil
    }

    private func clearPanorama() {
        panoramaURL = nil
        panoramaInfo = nil
        isGeometryPreviewDirty = false
        renderedYawDegrees = 0
        renderedPitchDegrees = 0
        renderedRollDegrees = 0
        renderedCropPercent = 0
        renderedFanPercent = 0
        renderedCenterBulgePercent = 0
    }

    private func exportPreview(to destination: URL) {
        guard let panoramaURL else { return }
        do {
            let data = try Data(contentsOf: panoramaURL)
            try data.write(to: destination, options: .atomic)
            statusText = "已导出快速预览到 \(destination.lastPathComponent)"
        } catch {
            errorText = "导出失败：\(error.localizedDescription)"
        }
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
