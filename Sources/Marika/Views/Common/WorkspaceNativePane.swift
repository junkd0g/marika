import MarikaCore
import SwiftUI

/// Browser and Terminal keep their native views alive between tab switches. A native view
/// belongs to one window at a time, even when two windows show the same project.
struct WorkspaceNativePane<Content: View>: View {
    @Environment(AppModel.self) private var model
    let panel: ProjectPanel
    let projectID: UUID
    @ViewBuilder var content: () -> Content

    var body: some View {
        let owner = model.windows.owner(of: panel, in: projectID)
        Group {
            if owner == model.windowID { content() }
            else if let owner {
                ContentUnavailableView {
                    Label("\(panel.title) is open in another window", systemImage: "macwindow")
                } actions: {
                    Button("Show Window") { model.windows.show(owner) }
                }
            } else { Color.clear }
        }
        .onChange(of: model.windows.canClaim(panel, in: projectID, for: model.windowID), initial: true) { _, available in
            if available { model.windows.claim(panel, in: projectID, for: model.windowID) }
        }
        .onDisappear { model.windows.release(panel, in: projectID, for: model.windowID) }
    }
}
