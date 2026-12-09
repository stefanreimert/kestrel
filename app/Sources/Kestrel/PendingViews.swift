import SwiftUI
import KestrelCore

struct NewProjectSheet: View {
    var body: some View { Text(verbatim: "New project") }
}

struct AreaEditorSheet: View {
    var request: AreaEditRequest
    var body: some View { Text(verbatim: "Area") }
}

struct ProjectOverviewView: View {
    var project: Project
    var workspace: Workspace
    var body: some View { Text(verbatim: "Project") }
}
