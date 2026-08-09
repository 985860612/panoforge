import AppKit
import Foundation
import UniformTypeIdentifiers

@MainActor
final class WorkspaceModel: ObservableObject {
    @Published var photos: [SourcePhoto] = []
    @Published var projection: PanoramaProjection = .cylindrical
    @Published var outputFormat: PanoramaOutputFormat = .jpeg
    @Published var seamlessTone = true
    @Published var preferSharpRegions = true
    @Published var panoramaURL: URL?
    @Published var isProcessing = false
    @Published var statusText = "导入两张以上具有重叠区域的照片"
    @Published var errorText: String?

    private let engine = PanoEngine()

    var canStitch: Bool { photos.count >= 2 && !isProcessing }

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
        panoramaURL = nil
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片，可以开始拼接" : "还需要至少一张照片"
    }

    func remove(_ photo: SourcePhoto) {
        photos.removeAll { $0 == photo }
        panoramaURL = nil
        statusText = photos.count >= 2 ? "已导入 \(photos.count) 张照片" : "导入两张以上具有重叠区域的照片"
    }

    func removeAll() {
        photos.removeAll()
        panoramaURL = nil
        errorText = nil
        statusText = "导入两张以上具有重叠区域的照片"
    }

    func stitch() {
        guard canStitch else { return }
        isProcessing = true
        errorText = nil
        statusText = "正在解码 RAW、匹配重叠区域并融合色调…"

        Task {
            do {
                let result = try await engine.stitch(
                    photos: photos,
                    projection: projection,
                    seamlessTone: seamlessTone,
                    preferSharpRegions: preferSharpRegions,
                    format: outputFormat
                )
                panoramaURL = result
                statusText = "拼接完成，可以检查并导出"
            } catch {
                errorText = error.localizedDescription
                statusText = "拼接失败"
            }
            isProcessing = false
        }
    }

    func exportPanorama() {
        guard let panoramaURL else { return }
        let panel = NSSavePanel()
        panel.title = "导出全景图"
        panel.nameFieldStringValue = "panorama.\(outputFormat.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: outputFormat.fileExtension)].compactMap { $0 }
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        do {
            let data = try Data(contentsOf: panoramaURL)
            try data.write(to: destination, options: .atomic)
            statusText = "已导出到 \(destination.lastPathComponent)"
        } catch {
            errorText = "导出失败：\(error.localizedDescription)"
        }
    }
}
