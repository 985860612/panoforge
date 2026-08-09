import SwiftUI

struct PanoramaCanvas: View {
    @ObservedObject var model: WorkspaceModel
    @State private var zoom: CGFloat = 1
    @State private var resetToken = 0

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Color(red: 0.105, green: 0.115, blue: 0.125)

            if let url = model.panoramaURL {
                InteractivePanoramaView(
                    url: url,
                    zoom: $zoom,
                    resetToken: resetToken,
                    yawDegrees: model.previewYawDelta,
                    pitchDegrees: model.previewPitchDelta,
                    rollDegrees: model.previewRollDelta,
                    cropPercent: model.previewCropDelta,
                    fanPercent: model.previewFanDelta,
                    centerBulgePercent: model.previewCenterBulgeDelta,
                    edgeAnchoring: model.edgeAnchoring,
                    onGeometryChange: model.adjustGeometry
                )

                if model.isGeometryPreviewDirty {
                    VStack {
                        HStack {
                            Spacer()
                            Text("几何草图 · 重新生成后精确")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.white.opacity(0.82))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(Color.black.opacity(0.58))
                                .clipShape(RoundedRectangle(cornerRadius: 3))
                        }
                        Spacer()
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                }

                HStack(spacing: 8) {
                    Text("\(Int(zoom * 100))%")
                    Text("拖动平移 · 滚轮缩放 · Command 拖动调整视角")
                        .foregroundStyle(.white.opacity(0.58))
                    Button("适合窗口") { resetToken += 1 }
                        .buttonStyle(FlatButtonStyle())
                }
                .font(.system(size: 10))
                .foregroundStyle(.white.opacity(0.88))
                .padding(7)
                .background(Color.black.opacity(0.58))
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .padding(10)
            } else if model.isProcessing {
                VStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color(red: 0.063, green: 0.725, blue: 0.506))
                    Text(model.statusText)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.75))
                }
            } else {
                VStack(spacing: 7) {
                    Text("全景预览")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(.white.opacity(0.88))
                    Text("导入照片并开始拼接后，结果会显示在这里")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
