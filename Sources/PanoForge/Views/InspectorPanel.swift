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
                Button(model.isProcessing ? "正在拼接" : "开始拼接") { model.stitch() }
                    .buttonStyle(FlatButtonStyle(primary: true))
                    .disabled(!model.canStitch)
                    .frame(maxWidth: .infinity)
                if model.panoramaURL != nil {
                    Button("导出全景图") { model.exportPanorama() }
                        .buttonStyle(FlatButtonStyle())
                        .frame(maxWidth: .infinity)
                }
                Text(model.statusText)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
        }
        .frame(width: 280)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var projectionSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            SectionTitle(text: "投影")
            ForEach(PanoramaProjection.allCases) { projection in
                Button {
                    model.projection = projection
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
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(text: "输出格式")
            Text("当前导出为快速预览质量（8 位），不是原尺寸 RAW 成片")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 5) {
                ForEach(PanoramaOutputFormat.allCases) { format in
                    Button(format.title) { model.outputFormat = format }
                        .buttonStyle(FlatButtonStyle(primary: model.outputFormat == format))
                }
            }
        }
    }
}
