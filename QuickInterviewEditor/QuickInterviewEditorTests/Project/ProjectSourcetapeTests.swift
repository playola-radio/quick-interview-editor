import ConcurrencyExtras
import CustomDump
import Dependencies
import Foundation
import Testing

@testable import PlayolaInterviewEditor

/// A project window opened for a sourcetape: it imports the downloaded audio, stamps the tape
/// link, saves itself to the managed location, keeps the tape index honest, and offers Mark
/// Finished through the queue bridge.
@MainActor
struct ProjectSourcetapeTests {
  let link = Fixtures.playolaTapeLink()
  let audioURL = URL(fileURLWithPath: "/tmp/Playola Sourcetapes/staging/tape.wav")
  let importedAt = Date(timeIntervalSince1970: 1_800_000_000)

  var request: DocumentLaunchRequest {
    .sourcetape(SourcetapeLaunchRequest(link: link, audioURL: audioURL))
  }

  // MARK: - Auto-start

  @Test func aPendingSourcetapeWaitsForModelSetupThenStarts() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, _) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    let transcribed = LockIsolated<[URL]>([])

    await withDependencies {
      completing(&$0, canonical: canonical, transcribed: transcribed)
    } operation: {
      await model.viewAppeared(isModelSetupComplete: false)
      expectNoDifference(transcribed.value, [])
      expectNoDifference(model.phase, .empty)

      await model.viewAppeared(isModelSetupComplete: true)
    }

    expectNoDifference(transcribed.value, [audioURL])
    expectNoDifference(model.phase, .loaded)
  }

  @Test func aPendingLocalAudioRequestImportsWithNoLink() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let local = URL(fileURLWithPath: "/tmp/local-interview.wav")
    let model = ProjectModel(
      file: nil, plan: nil, audio: nil, sink: sink, launchRequest: .localAudio(local))
    let transcribed = LockIsolated<[URL]>([])

    await withDependencies {
      completing(&$0, canonical: canonical, transcribed: transcribed)
    } operation: {
      await model.viewAppeared()
    }

    expectNoDifference(transcribed.value, [local])
    expectNoDifference(record.commits.last?.file.playolaLink, nil)
    expectNoDifference(record.managedSaves, [])
    expectNoDifference(model.sourcetapeKey, nil)
    expectNoDifference(model.showsMarkFinished, false)
  }

  // MARK: - Managed save

  @Test func completedTranscriptionSavesToTheManagedLocationAndRecordsThePath() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    let store = TapeIndexStoreClient.inMemory()

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    let saved = try #require(record.managedSaves.first)
    expectNoDifference(record.managedSaves.count, 1)
    expectNoDifference(saved.lastPathComponent, "Wildflowers Interview.pie")
    expectNoDifference(record.commits.last?.file.schemaVersion, ProjectFile.currentSchemaVersion)
    expectNoDifference(record.commits.last?.file.playolaLink, link)
    let entry = try await store.entry(link.key)
    expectNoDifference(entry?.entry.piePath, saved.standardizedFileURL.path)
    expectNoDifference(entry?.entry.stationId, link.stationId)
    expectNoDifference(model.saveStatus.hasFailed, false)
  }

  @Test func aFailedManagedSaveKeepsTheEditorAndReleasesTheReservedName() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    record.managedSaveError = CocoaError(.fileWriteNoPermission)
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    let store = TapeIndexStoreClient.inMemory()

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    let attempted = try #require(record.managedSaves.first)
    expectNoDifference(model.phase, .loaded)
    expectNoDifference(model.showsEditor, true)
    expectNoDifference(model.saveStatus.state, .failed)
    expectNoDifference(model.saveStatusLabel, "Couldn't save")
    expectNoDifference(model.showsSaveFailure, true)
    let entry = try await store.entry(link.key)
    expectNoDifference(entry, nil)
    // The reserved name was freed, so the next pick reuses it.
    let repicked = try await store.managedPieURL(link.sourceTapeName)
    expectNoDifference(repicked, attempted)
  }

  @Test func theEditorGoesLiveOnlyAfterTheManagedSaveTakesItsLocation() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    @MainActor final class Probe {
      weak var model: ProjectModel?
      var phaseDuringSave: ProjectModel.Phase?
    }
    let probe = Probe()
    var (sink, _) = ProjectDocumentSink.recorder()
    sink.saveToManagedURL = { _ in probe.phaseDuringSave = probe.model?.phase }
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    probe.model = model
    let store = TapeIndexStoreClient.inMemory()

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    #expect(probe.phaseDuringSave != nil)
    #expect(probe.phaseDuringSave != .loaded)
    let saved = try #require(model.packageURL)
    expectNoDifference(saved.lastPathComponent, "Wildflowers Interview.pie")
    // The window reporting the same location afterwards is not a second move.
    expectNoDifference(model.documentURLChanged(saved), false)
    expectNoDifference(model.phase, .loaded)
  }

  @Test func theWindowReportingTheManagedLocationFirstStillUnblocksSuggestions() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    @MainActor final class Probe {
      weak var model: ProjectModel?
    }
    let probe = Probe()
    var (sink, _) = ProjectDocumentSink.recorder()
    sink.saveToManagedURL = { url in _ = probe.model?.documentURLChanged(url) }
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    probe.model = model
    let store = TapeIndexStoreClient.inMemory()

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    expectNoDifference(model.phase, .loaded)
    expectNoDifference(model.recoveryActionsBlocked, false)
    expectNoDifference(model.editor?.cutSuggestions.recoveryBlocksSuggestions, false)
    let entry = try await store.entry(link.key)
    expectNoDifference(entry?.entry.piePath, model.packageURL?.path)
  }

  @Test func cancelIsHiddenWhileTheManagedSaveWrites() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    @MainActor final class Probe {
      weak var model: ProjectModel?
      var showsCancelDuringSave: Bool?
    }
    let probe = Probe()
    var (sink, _) = ProjectDocumentSink.recorder()
    sink.saveToManagedURL = { _ in probe.showsCancelDuringSave = probe.model?.showsCancel }
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    probe.model = model

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = TapeIndexStoreClient.inMemory()
    } operation: {
      await model.viewAppeared()
    }

    expectNoDifference(probe.showsCancelDuringSave, false)
    expectNoDifference(model.phase, .loaded)
  }

  @Test func aLaterAutosaveOfTheUntitledDocumentKeepsCouldntSave() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    record.managedSaveError = CocoaError(.fileWriteOutOfSpace)
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = TapeIndexStoreClient.inMemory()
    } operation: {
      await model.viewAppeared()
    }
    // An edit, then an untitled autosave that only builds the package in memory.
    model.saveStatus.markEdited(generation: 2)
    model.saveStatus.markSaved(upToGeneration: 2)

    expectNoDifference(model.saveStatusLabel, "Couldn't save")
    expectNoDifference(model.showsSaveFailure, true)
    expectNoDifference(model.isSaving, false)
  }

  @Test func aFailedTranscriptionCreatesNoProjectAndRetryKeepsTheSourcetape() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    let store = TapeIndexStoreClient.inMemory()

    await withDependencies {
      $0.continuousClock = TestClock()
      $0.date = .constant(importedAt)
      $0.tapeIndexStore = store
      $0.transcription.transcribe = { _, _, _ in
        engineEvents([], throwing: EngineClientError.engineFailed("no models"))
      }
    } operation: {
      await model.viewAppeared()
    }

    expectNoDifference(model.showsError, true)
    expectNoDifference(record.managedSaves, [])
    let entries = try await store.loadAll()
    expectNoDifference(entries, [])
    expectNoDifference(model.sourcetapeKey, link.key)

    await withDependencies {
      completing(&$0, canonical: canonical)
      $0.tapeIndexStore = store
    } operation: {
      await model.retryTapped()
    }

    expectNoDifference(record.commits.last?.file.playolaLink, link)
    expectNoDifference(record.managedSaves.count, 1)
  }

  @Test func cancellingClearsThePendingSourcetape() {
    let (sink, _) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    expectNoDifference(model.sourcetapeKey, link.key)

    model.cancelTranscriptionTapped()

    expectNoDifference(model.sourcetapeKey, nil)
    expectNoDifference(model.phase, .empty)
  }

  @Test func pickingADifferentFileClearsThePendingSourcetape() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)

    await withDependencies {
      completing(&$0, canonical: canonical)
    } operation: {
      model.filePicked(URL(fileURLWithPath: "/tmp/other.wav"))
      expectNoDifference(model.sourcetapeKey, nil)
      await model.transcriptionTask?.value
    }

    expectNoDifference(record.commits.last?.file.playolaLink, nil)
    expectNoDifference(record.managedSaves, [])
  }

  @Test func droppingAFileClearsThePendingSourcetape() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)

    await withDependencies {
      completing(&$0, canonical: canonical)
    } operation: {
      #expect(model.fileDropped([URL(fileURLWithPath: "/tmp/other.wav")]))
      expectNoDifference(model.sourcetapeKey, nil)
      await model.transcriptionTask?.value
    }

    expectNoDifference(record.commits.last?.file.playolaLink, nil)
  }

  @Test func reimportOnASavedLinkedProjectKeepsTheLinkAndSkipsTheManagedSave() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, record) = ProjectDocumentSink.recorder()
    let session = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: session) }
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(session),
      packageURL: URL(fileURLWithPath: "/tmp/Playola Projects/Wildflowers Interview.pie"),
      sink: sink)
    model.phase = .loaded

    await withDependencies {
      completing(&$0, canonical: canonical)
    } operation: {
      await model.reimportIgnoringCacheTapped()
    }

    expectNoDifference(record.commits.last?.file.playolaLink, link)
    expectNoDifference(record.managedSaves, [])
  }

  // MARK: - Tape index reconciliation

  @Test func aDocumentURLChangeUpdatesTheTapeIndex() async throws {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let store = TapeIndexStoreClient.inMemory()
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      packageURL: URL(fileURLWithPath: "/tmp/old/Tape.pie"), sink: sink)
    let moved = URL(fileURLWithPath: "/tmp/new/Tape.pie")

    await withDependencies {
      $0.tapeIndexStore = store
    } operation: {
      model.documentURLChanged(moved)
      await model.documentLocationObserved()
    }

    let recorded = try await store.entry(link.key)?.entry.piePath
    expectNoDifference(recorded, moved.path)
  }

  @Test func openingReconcilesAPathThatWentStaleWhileClosed() async throws {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let opened = URL(fileURLWithPath: "/tmp/moved/Tape.pie")
    let store = TapeIndexStoreClient.inMemory()
    try await store.recordPiePath(
      link.key, link.stationId, URL(fileURLWithPath: "/tmp/gone-\(UUID().uuidString)/Tape.pie"))
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      packageURL: opened, sink: sink)

    await withDependencies {
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    let recorded = try await store.entry(link.key)?.entry.piePath
    expectNoDifference(recorded, opened.path)
  }

  @Test func openingADuplicatedCopyLeavesTheIndexOnThePrimary() async throws {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let primary = folder.appending(component: "Tape.pie")
    try Data().write(to: primary)
    let store = TapeIndexStoreClient.inMemory()
    try await store.recordPiePath(link.key, link.stationId, primary)
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      packageURL: folder.appending(component: "Tape copy.pie"), sink: sink)

    await withDependencies {
      $0.tapeIndexStore = store
    } operation: {
      await model.viewAppeared()
    }

    let recorded = try await store.entry(link.key)?.entry.piePath
    expectNoDifference(recorded, primary.standardizedFileURL.path)
  }

  @Test func movingAnOpenDuplicatedCopyLeavesTheIndexOnThePrimary() async throws {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let primary = folder.appending(component: "Tape.pie")
    try Data().write(to: primary)
    let store = TapeIndexStoreClient.inMemory()
    try await store.recordPiePath(link.key, link.stationId, primary)
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      packageURL: folder.appending(component: "Tape copy.pie"), sink: sink)

    await withDependencies {
      $0.tapeIndexStore = store
    } operation: {
      model.documentURLChanged(folder.appending(component: "Moved copy.pie"))
      await model.documentLocationObserved()
    }

    let recorded = try await store.entry(link.key)?.entry.piePath
    expectNoDifference(recorded, primary.standardizedFileURL.path)
  }

  // MARK: - Naming

  @Test func theDocumentNameIsTheTapeNameBeforeAndAfterLoading() async throws {
    let canonical = try temporaryCanonicalAudio(bytes: 64)
    defer { try? FileManager.default.removeItem(at: canonical) }
    let (sink, _) = ProjectDocumentSink.recorder()
    let model = ProjectModel(file: nil, plan: nil, audio: nil, sink: sink, launchRequest: request)
    expectNoDifference(model.suggestedDocumentName, "Wildflowers Interview")

    await withDependencies {
      completing(&$0, canonical: canonical)
    } operation: {
      await model.viewAppeared()
    }

    expectNoDifference(model.suggestedDocumentName, "Wildflowers Interview")
  }

  // MARK: - Mark Finished

  @Test func markFinishedIsHiddenForLocalProjects() {
    let (sink, _) = ProjectDocumentSink.recorder()
    let model = ProjectModel(
      file: Fixtures.projectFile(), plan: Fixtures.editPlan(),
      audio: .sessionFile(Fixtures.canonicalAudioURL), sink: sink)
    model.sourcetapeBridge = bridge(.active)
    expectNoDifference(model.showsMarkFinished, false)
  }

  @Test func markFinishedIsEnabledForAnActiveSourcetape() {
    let model = linkedModel(bridge: bridge(.active))
    expectNoDifference(model.showsMarkFinished, true)
    expectNoDifference(model.markFinishedButtonTitle, "Mark Finished")
    expectNoDifference(model.isMarkFinishedDisabled, false)
  }

  @Test func aFinishedSourcetapeOffersMoveBackToActive() {
    let model = linkedModel(bridge: bridge(.finished))
    expectNoDifference(model.markFinishedButtonTitle, "Move Back to Active")
    expectNoDifference(model.isMarkFinishedDisabled, false)
  }

  @Test(
    arguments: [
      ("removed", SourcetapeQueueBridge.Snapshot.fixture(tapeState: .unavailable)),
      ("signed out", .fixture(environment: nil)),
      ("other environment", .fixture(environment: .production)),
      ("updating", .fixture(isUpdating: true)),
    ])
  func markFinishedIsDisabled(_ reason: String, _ snapshot: SourcetapeQueueBridge.Snapshot) {
    let model = linkedModel(
      bridge: SourcetapeQueueBridge(snapshot: { _ in snapshot }, toggleFinished: { _ in .updated }))
    #expect(model.isMarkFinishedDisabled, "\(reason)")
  }

  @Test func markFinishedIsDisabledWithNoBridge() {
    let model = linkedModel(bridge: nil)
    expectNoDifference(model.showsMarkFinished, true)
    expectNoDifference(model.isMarkFinishedDisabled, true)
  }

  @Test func markFinishedTogglesThroughTheBridge() async {
    let toggled = LockIsolated<[TapeIndexKey]>([])
    let model = linkedModel(
      bridge: SourcetapeQueueBridge(
        snapshot: { _ in .fixture() },
        toggleFinished: { key in
          toggled.withValue { $0.append(key) }
          return .updated
        }))

    await model.markFinishedTapped()

    expectNoDifference(toggled.value, [link.key])
    expectNoDifference(model.presentedAlert, nil)
  }

  @Test func aFailedUpdatePresentsTheAlertInTheProjectWindow() async {
    let model = linkedModel(
      bridge: SourcetapeQueueBridge(snapshot: { _ in .fixture() }, toggleFinished: { _ in .failed })
    )

    await model.markFinishedTapped()

    expectNoDifference(
      model.presentedAlert,
      PlayolaAlert(
        title: "Couldn't Update Sourcetape",
        message: "Couldn't update this sourcetape on Playola. Check your connection and try again.")
    )
    expectNoDifference(model.isPresentingAlert, true)
    model.alertDismissed()
    expectNoDifference(model.presentedAlert, nil)
  }

  @Test func aSignedOutUpdatePresentsNoAlert() async {
    let model = linkedModel(
      bridge: SourcetapeQueueBridge(
        snapshot: { _ in .fixture() }, toggleFinished: { _ in .signedOut }))

    await model.markFinishedTapped()

    expectNoDifference(model.presentedAlert, nil)
  }

  @Test func aRemovedTapePresentsTheRemovedAlert() async {
    let model = linkedModel(
      bridge: SourcetapeQueueBridge(
        snapshot: { _ in .fixture() }, toggleFinished: { _ in .removed }))

    await model.markFinishedTapped()

    expectNoDifference(model.alertMessage, "This sourcetape was removed on Playola.")
  }

  // MARK: - Helpers

  private func completing(
    _ values: inout DependencyValues, canonical: URL,
    transcribed: LockIsolated<[URL]> = LockIsolated([])
  ) {
    values.continuousClock = TestClock()
    values.date = .constant(importedAt)
    values.transcription.transcribe = { url, _, _ in
      transcribed.withValue { $0.append(url) }
      return engineEvents([.completed(Fixtures.transcriptionResult(canonicalAudioURL: canonical))])
    }
  }

  private func linkedModel(bridge: SourcetapeQueueBridge?) -> ProjectModel {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = link
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      sink: sink)
    model.sourcetapeBridge = bridge
    return model
  }

  private func bridge(_ state: SourcetapeQueueBridge.TapeState) -> SourcetapeQueueBridge {
    SourcetapeQueueBridge(
      snapshot: { _ in .fixture(tapeState: state) }, toggleFinished: { _ in .updated })
  }
}

extension SourcetapeQueueBridge.Snapshot {
  static func fixture(
    environment: PlayolaEnvironment? = .staging,
    tapeState: SourcetapeQueueBridge.TapeState = .active, isUpdating: Bool = false
  ) -> Self {
    Self(environment: environment, tapeState: tapeState, isUpdating: isUpdating)
  }
}
