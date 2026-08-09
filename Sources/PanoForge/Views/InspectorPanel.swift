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
                    projectionSection
                    Divider()
                    geometrySection
                    Divider()
                    qualitySection
                    Divider()
                    outputSection
                    if let error = model.errorText {
                        Text(error)
                            .font(.system(size: 11))
                            .foregroundStyle(Color(red: 0.86, green: 0.15, blue: 0.15))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(12)
            }

            Divider()
            VStack(spacing: 8) {
                if model.isProcessing {
                    ProgressView(value: model.progress)
                        .progressViewStyle(.linear)
                        .tint(panoAccent)
                    Button("取消当前操作") { model.cancelProcessing() }
                        .buttonStyle(FlatButtonStyle())
                        .frame(maxWidth: .infinity)
                } else {
                    Button("生成预览") { model.stitch() }
                        .buttonStyle(FlatButtonStyle(primary: true))
                        .disabled(!model.canStitch)
                        .frame(maxWidth: .infinity)
                    if model.panoramaURL != nil {
                        Button(model.renderQuality == .original ? "导出原始画质" : "导出快速预览") {
                            model.exportPanorama()
                        }
                        .buttonStyle(FlatButtonStyle())
                        .disabled(!model.canExport)
                        .frame(maxWidth: .infinity)
                    }
                }
                if let description = model.panoramaDescription {
                    Text(description)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(model.statusText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
        }
        .frame(width: 300)
        .background(Color(nsColor: .windowBackgroundColor))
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
            GeometrySlider(
                title: "水平视角",
                value: $model.yawDegrees,
                range: -45...45,
                suffix: "°",
                onChanged: model.markGeometryChanged
            )
            GeometrySlider(
                title: "垂直视角",
                value: $model.pitchDegrees,
                range: -30...30,
                suffix: "°",
                onChanged: model.markGeometryChanged
            )
            GeometrySlider(
                title: "地平线旋转",
                value: $model.rollDegrees,
                range: -15...15,
                suffix: "°",
                onChanged: model.markGeometryChanged
            )
            GeometrySlider(
                title: "边缘裁剪",
                value: $model.cropPercent,
                range: 0...20,
                suffix: "%",
                onChanged: model.markGeometryChanged
            )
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
            Text("按住 Command 在预览中拖动，可调整水平与垂直视角")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "导出画质")
            ForEach(PanoramaRenderQuality.allCases) { quality in
                Button {
                    model.renderQuality = quality
                    if quality == .original && model.outputFormat == .jpeg {
                        model.outputFormat = .tiff
                    }
                } label: {
                    HStack(alignment: .top, spacing: 8) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(model.renderQuality == quality ? panoAccent : Color.clear)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3)
                                    .stroke(Color(nsColor: .separatorColor), lineWidth: 1)
                            )
                            .frame(width: 13, height: 13)
                            .padding(.top, 1)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(quality.title)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.primary)
                            Text(quality.detail)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(5)
                    .contentShape(Rectangle())
                    .background(model.renderQuality == quality ? panoAccent.opacity(0.08) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                .buttonStyle(.plain)
            }

            SectionTitle(text: "输出格式")
            if model.renderQuality == .preview {
                Text("快速预览固定导出为 JPEG（8 位）")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } else {
                HStack(spacing: 5) {
                    ForEach(PanoramaOutputFormat.allCases) { format in
                        Button(format.title) { model.outputFormat = format }
                            .buttonStyle(FlatButtonStyle(primary: model.outputFormat == format))
                    }
                }
                Text(model.outputFormat == .jpeg ? "JPEG 最终为 8 位；TIFF 与 PNG 可保留 16 位" : "原始画质模式将保留 16 位 RGB")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
