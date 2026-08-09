import AppKit
import SwiftUI

struct PanoramaCanvas: View {
    @ObservedObject var model: WorkspaceModel

    var body: some View {
        ZStack {
            Color(red: 0.105, green: 0.115, blue: 0.125)

            if let url = model.panoramaURL, let image = NSImage(contentsOf: url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(22)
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

