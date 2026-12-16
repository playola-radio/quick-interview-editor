import SwiftUI

/// The `DocumentGroup` content for one `.pie` window. Builds the window's `ProjectModel` from
/// the document's decoded content, wires the model's document sink to the document, hands the
/// document its environment `UndoManager` (the dirtiness/autosave bridge, spec A7), and exposes
/// the model to menu commands as the focused project. Visuals live in `ProjectView`.
struct ProjectHostView: View {
  let document: ProjectDocument
  let fileURL: URL?
  @State private var model: ProjectModel
  @State private var welcome: WelcomePageModel
  @Environment(\.undoManager) private var undoManager
  @Environment(AppLaunchModel.self) private var launch
  @Environment(SuggestionSettingsModel.self) private var suggestionSettings
  @Environment(\.appearsActive) private var appearsActive
  @Environment(\.sourcetapeQueueBridge) private var sourcetapeBridge

  init(document: ProjectDocument, fileURL: URL?, session: PlayolaSessionModel) {
    self.document = document
    self.fileURL = fileURL
    let content = document.content
    let project = ProjectModel(
      file: content?.file, plan: content?.plan, audio: content?.audio, packageURL: fileURL,
      sink: document.sink, recoveryArchive: content?.recoveryArchive,
      masteringStaged: content?.masteringStaged ?? [:],
      masteringStagingError: content?.masteringStagingError,
      launchRequest: document.launchRequest)
    _model = State(initialValue: project)
    _welcome = State(initialValue: WelcomePageModel(session: session, project: project))
  }

  var body: some View {
    content
      .background(
        DocumentWindowBridge(
          suggestedName: model.suggestedDocumentName, sourcetapeKey: model.sourcetapeKey,
          fileURL: fileURL, document: document)
      )
      .focusedSceneValue(\.projectModel, model)
      .onChange(of: appearsActive, initial: true) { _, active in
        suggestionSettings.projectActivityChanged(model, appearsActive: active)
      }
      .onChange(of: model.editor) { _, _ in suggestionSettings.projectUpdated(model) }
      .onChange(of: undoManager, initial: true) { _, manager in document.undoManager = manager }
      // Wire the document's weak indicator to the RETAINED model's own SaveStatus (never a
      // fresh one made in init — SwiftUI reuses the @State model across view re-inits, so a
      // per-init SaveStatus would orphan the visible indicator). Idempotent across re-appears.
      .onAppear {
        document.saveStatus = model.saveStatus
        model.sourcetapeBridge = sourcetapeBridge
        launch.viewAppeared()
      }
      .onChange(of: fileURL) { _, url in
        let moved = model.documentURLChanged(url)
        suggestionSettings.projectUpdated(model)
        // A managed save already took its new location itself.
        guard moved else { return }
        Task { await model.documentLocationObserved() }
      }
      .onChange(of: model.saveStatus.isSaving) { _, _ in
        Task { await model.savedProjectObserved() }
      }
      // Keyed on model setup so a window opened for a sourcetape before the models were ready
      // starts its import once setup finishes.
      .task(id: launch.showsModelSetup) {
        await model.viewAppeared(isModelSetupComplete: !launch.showsModelSetup)
      }
      .onDisappear {
        suggestionSettings.projectClosed(model)
        Task { await model.viewDisappeared() }
      }
  }

  @ViewBuilder private var content: some View {
    switch welcome.gate {
    case .waitingForRestore:
      Color.clear
    case .welcome:
      WelcomePageView(model: welcome, modelSetupRequired: launch.showsModelSetup)
    case .passThrough:
      if launch.showsModelSetup, let setup = launch.modelSetup {
        ModelSetupView(model: setup)
      } else {
        ProjectView(model: model)
      }
    }
  }
}
