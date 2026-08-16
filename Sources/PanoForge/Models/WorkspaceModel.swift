import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var photos: [SourcePhoto] = []
    @Published var projection: PanoramaProjection = .cylindrical
    @Published var outputFormat: PanoramaOutputFormat = .tiff
    @Published var seamlessTone = true
    @Published var preferSharpRegions = true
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
    private var renderedCropPercent = 0.0
    private var renderedFanPercent = 0.0
    private var renderedCenterBulgePercent = 0.0

    var canStitch: Bool { photos.count >= 2 && !isProcessing }
    var canExport: Bool { panoramaURL != nil && !isProcessing }
    var previewCropDelta: Double { cropPercent - renderedCropPercent }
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
        Task { await engine.cancel() }
    }

    func resetGeometry() {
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
        renderedCropPercent = 0
        renderedFanPercent = 0
        renderedCenterBulgePercent = 0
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
