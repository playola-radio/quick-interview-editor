import SwiftUI

/// File ▸ Refresh Sourcetapes and File ▸ Mark Sourcetape Finished. Reads and acts through
/// `SourcetapeCommandsModel`; no logic lives here. No shortcut on Mark: ⌘D is Mark as Clip.
struct SourcetapeCommands: Commands {
  let queue: SourcetapeQueueModel
  @FocusedValue(\.projectModel) private var project

  var body: some Commands {
    let model = SourcetapeCommandsModel(queue: queue, project: project)
    CommandGroup(after: .newItem) {
      Button(model.refreshMenuLabel) { Task { await model.refreshTapped() } }
        .disabled(model.isRefreshDisabled)
    }
    CommandGroup(after: .saveItem) {
      Button(model.markMenuLabel) { Task { await model.markTapped() } }
        .disabled(model.isMarkDisabled)
    }
  }
}

@MainActor
struct SourcetapeCommandsModel {
  let queue: SourcetapeQueueModel
  /// The front project window's model; `nil` when the front window isn't a project.
  let project: ProjectModel?

  let refreshMenuLabel = "Refresh Sourcetapes"
  var isRefreshDisabled: Bool { !queue.shouldShowRefreshButton || queue.isRefreshButtonDisabled }

  var markMenuLabel: String {
    project?.isSourcetapeFinished == true
      ? "Move Sourcetape Back to Active" : "Mark Sourcetape Finished"
  }
  var isMarkDisabled: Bool { project?.isMarkFinishedDisabled ?? true }

  func refreshTapped() async { await queue.refreshTapped() }
  func markTapped() async { await project?.markFinishedTapped() }
}
