import SwiftUI

struct ContentView: View {
    @StateObject private var model = WorkspaceModel()

    var body: some View {
        HStack(spacing: 0) {
            SourceSidebar(model: model)
            Divider()
            PanoramaCanvas(model: model)
            Divider()
            InspectorPanel(model: model)
        }
        .frame(minWidth: 1040, minHeight: 660)
    }
}

