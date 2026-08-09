import SwiftUI

struct SourceSidebar: View {
    @ObservedObject var model: WorkspaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("源照片")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("\(model.photos.count)")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(12)

            Divider()

            if model.photos.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("尚未导入照片")
                        .font(.system(size: 12, weight: .medium))
                    Text("支持 ARW、DNG、JPEG、PNG 和 TIFF。建议相邻照片保留 30%–50% 重叠。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                Spacer()
            } else {
                List {
                    ForEach(model.photos) { photo in
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(photo.fileName)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                                HStack(spacing: 5) {
                                    Text(photo.formatLabel)
                                    if photo.isRaw { Text("RAW") }
                                }
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Button("移除") { model.remove(photo) }
                                .buttonStyle(.plain)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 3)
                    }
                }
                .listStyle(.inset)
            }

            Divider()
            HStack(spacing: 8) {
                Button("导入照片") { model.importPhotos() }
                    .buttonStyle(FlatButtonStyle(primary: true))
                if !model.photos.isEmpty {
                    Button("清空") { model.removeAll() }
                        .buttonStyle(FlatButtonStyle())
                }
            }
            .padding(10)
        }
        .frame(width: 250)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

