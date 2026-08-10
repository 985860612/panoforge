import SwiftUI

struct ContentView: View {
    @StateObject private var model = WorkspaceModel()

    var body: some View {
        HStack(spacing: 0) {
            PanoramaCanvas(model: model)
            Divider()
            InspectorPanel(model: model)
        }
        .frame(minWidth: 1080, minHeight: 720)
    }
}
