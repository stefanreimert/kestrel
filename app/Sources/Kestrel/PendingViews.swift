import SwiftUI
import KestrelCore

struct NewWorkSheet: View {
    var request: NewWorkRequest
    var body: some View { Text(verbatim: "New") }
}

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
