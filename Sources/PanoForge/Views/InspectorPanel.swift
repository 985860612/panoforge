import SwiftUI

struct InspectorPanel: View {
    @ObservedObject var model: WorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("拼接设置")
                .font(.system(size: 13, weight: .semibold))
                .padding(12)
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    sourceSection
                    if !model.panoramaCandidates.isEmpty {
                        Divider()
                        candidateSection
                    }
                    Divider()
                    projectionSection
                    Divider()
                    geometrySection
                    Divider()
                    qualitySection
                    if let error = model.errorText {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.86, green: 0.15, blue: 0.15))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }
            .scrollIndicators(.hidden)

            Divider()
            VStack(spacing: 8) {
                if model.isProcessing {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(panoAccent)
                    Button("取消当前操作") { model.cancelProcessing() }
                        .buttonStyle(FlatButtonStyle())
                        .frame(maxWidth: .infinity)
                    Text(model.statusText)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    if model.panoramaURL != nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("原始画质导出")
                                .font(.system(size: 11, weight: .semibold))
                            HStack(spacing: 5) {
                                ForEach(PanoramaOutputFormat.allCases) { format in
                                    Button(format.title) { model.outputFormat = format }
                                        .buttonStyle(FlatButtonStyle(primary: model.outputFormat == format))
                                }
                                Spacer(minLength: 4)
                                Button("导出") {
                                    model.exportPanorama()
                                }
                                .buttonStyle(FlatButtonStyle(primary: true))
                                .disabled(!model.canExport)
                            }
                            Text(exportDetail)
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(model.statusText)
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(10)
        }
        .frame(width: 340)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var exportDetail: String {
        switch model.outputFormat {
        case .jpeg:
            "原始尺寸 RAW 渲染，写入首张照片信息；JPEG 为 8 位"
        case .png, .tiff:
            "原始尺寸 RAW 渲染，写入首张照片信息；保留 16 位 RGB"
        }
    }

    private var sourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "源照片")
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(model.photos.isEmpty ? "尚未导入照片" : "已导入 \(model.photos.count) 张照片")
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    if !model.photos.isEmpty {
                        Text(sourceFormats)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Text(sourceDetail)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 3))

            VStack(spacing: 7) {
                HStack(spacing: 7) {
                    Button(model.photos.isEmpty ? "导入照片" : "添加照片") {
                        model.importPhotos()
                    }
                    .buttonStyle(FlatButtonStyle(primary: true))
                    .disabled(model.isProcessing)

                    Button("扫描文件夹") { model.scanFolder() }
                        .buttonStyle(FlatButtonStyle())
                        .disabled(model.isProcessing)

                    if !model.photos.isEmpty {
                        Button("清空") { model.removeAll() }
                            .buttonStyle(FlatButtonStyle())
                            .disabled(model.isProcessing)
                    }
                    Spacer(minLength: 0)
                }
                HStack {
                    Text("同名 RAW + HIF 只扫描一次")
                        .font(.system(size: 9))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("生成预览") { model.stitch() }
                        .buttonStyle(FlatButtonStyle(primary: true))
                        .disabled(!model.canStitch)
                }
            }
        }
    }

    private var candidateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    SectionTitle(text: "候选全景集")
                    if let headerText = model.batchPreviewHeaderText {
                        Text(headerText)
                            .font(.system(size: 9))
                            .foregroundStyle(
                                model.batchPreviewHeaderHasError
                                    ? Color(red: 0.86, green: 0.15, blue: 0.15)
                                    : .secondary
                            )
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .help(headerText)
                    }
                }
                Spacer()
                Button("生成全部预览") { model.stitchAllCandidates() }
                    .buttonStyle(FlatButtonStyle(primary: true))
                    .disabled(!model.canGenerateAllPreviews)
            }
            Text("依据画面重叠、单向镜头轨迹和覆盖范围筛选；拍摄时间不作为判定依据。")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(Array(model.panoramaCandidates.enumerated()), id: \.element.id) { index, candidate in
                let selected = candidate.photos == model.photos
                Button {
                    model.useCandidate(candidate)
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("全景 \(index + 1)")
                                .font(.system(size: 11, weight: .semibold))
                            Text("\(candidate.photos.count) 张")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("可信度 \(Int(candidate.confidence * 100))%")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(selected ? panoAccent : .secondary)
                        }
                        Text(candidate.fileRange)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        HStack {
                            Text("视野扩展 \(candidate.coverage, specifier: "%.1f")×")
                                .font(.system(size: 9))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if model.batchPreviewCurrentCandidateID == candidate.id {
                                Text("生成中")
                                    .font(.system(size: 9))
                                    .foregroundStyle(panoAccent)
                            } else if model.candidatePreviewURLs[candidate.id] != nil {
                                Text("预览就绪")
                                    .font(.system(size: 9))
                                    .foregroundStyle(panoAccent)
                            } else if model.candidatePreviewErrors[candidate.id] != nil {
                                Text("生成失败")
                                    .font(.system(size: 9))
                                    .foregroundStyle(Color(red: 0.86, green: 0.15, blue: 0.15))
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(selected ? panoAccent.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
                    .overlay(
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(selected ? panoAccent : Color(nsColor: .separatorColor), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isProcessing)
            }
        }
    }

    private var sourceFormats: String {
        Array(Set(model.photos.map(\.formatLabel))).sorted().joined(separator: " · ")
    }

    private var sourceDetail: String {
        guard let first = model.photos.first else {
            return "支持 ARW、DNG、JPEG、PNG 和 TIFF；相邻照片建议保留 30%–50% 重叠。"
        }
        guard let last = model.photos.last, first != last else { return first.fileName }
        return "\(first.fileName) – \(last.fileName)"
    }

    private var projectionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionTitle(text: "投影")
            ForEach(PanoramaProjection.allCases) { projection in
                Button {
                    model.projection = projection
                    model.markGeometryChanged()
                    if model.panoramaURL != nil {
                        model.statusText = "已选择\(projection.title)投影，重新拼接后更新预览"
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(model.projection == projection ? Color(red: 0.063, green: 0.725, blue: 0.506) : Color.clear)
                            .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(nsColor: .separatorColor), lineWidth: 1))
                            .frame(width: 13, height: 13)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(projection.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(projection.detail)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(5)
                    .contentShape(Rectangle())
                    .background(
                        model.projection == projection
                            ? Color(red: 0.063, green: 0.725, blue: 0.506).opacity(0.08)
                            : Color.clear
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
                .disabled(model.isProcessing)
            }
        }
    }

    private var geometrySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionTitle(text: "几何调整")
                Spacer()
                Button("复位") { model.resetGeometry() }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundStyle(panoAccent)
            }
            FlatCheckRow(
                title: "保留完整画布",
                detail: "关闭自动裁边并停用边缘裁剪，为 Photoshop 后期保留更多调整空间",
                isOn: $model.preserveFullCanvas,
                onChanged: model.preserveFullCanvasChanged
            )
            GeometrySlider(
                title: "边缘裁剪",
                value: $model.cropPercent,
                range: 0...20,
                suffix: "%",
                onChanged: model.markGeometryChanged
            )
            .disabled(model.preserveFullCanvas)
            .opacity(model.preserveFullCanvas ? 0.45 : 1)
            GeometrySlider(
                title: "扇形弧度",
                value: $model.fanPercent,
                range: -100...100,
                suffix: "%",
                onChanged: model.markGeometryChanged
            )
            Text("正值两侧上扬，负值两侧下压")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            GeometrySlider(
                title: "中心突出",
                value: $model.centerBulgePercent,
                range: -100...100,
                suffix: "%",
                onChanged: model.markGeometryChanged
            )
            Text("正值放大中心，负值收缩中心")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            FlatCheckRow(
                title: "边缘锚定",
                detail: "固定四周画布边界，避免变形向内缩进",
                isOn: $model.edgeAnchoring,
                onChanged: model.markGeometryChanged
            )
        }
    }

    private var qualitySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle(text: "融合质量")
            FlatCheckRow(
                title: "无缝色调",
                detail: "在重叠区域分块补偿曝光与色彩差异",
                isOn: $model.seamlessTone
            )
            FlatCheckRow(
                title: "清晰区域优先",
                detail: "优先选择局部对焦清晰且远离镜头边缘的来源",
                isOn: $model.preferSharpRegions
            )
        }
    }

}
