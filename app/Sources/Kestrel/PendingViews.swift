import SwiftUI
import KestrelCore

struct AreaEditorSheet: View {
    var request: AreaEditRequest
    var body: some View { Text(verbatim: "Area") }
}

struct ProjectOverviewView: View {
    var project: Project
    var workspace: Workspace
    var body: some View { Text(verbatim: "Project") }
}
