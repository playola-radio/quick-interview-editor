import Dependencies
import Foundation
import Observation
import Sharing
import UniformTypeIdentifiers

/// The document-level model for one `.pie` project window (spec A2/A3). It owns the phase state
/// machine, drives transcription through the shared `TranscriptionQueueClient`, builds the
/// `EditorModel` on completion or on open (hydrating the package's audio into a session copy),
/// and pushes every document change into a `ProjectDocumentSink`.
@MainActor
@Observable
final class ProjectModel: ViewModel {

  // MARK: - Dependencies
  @ObservationIgnored @Dependency(\.transcriptionQueue) var transcriptionQueue
  @ObservationIgnored @Dependency(\.canonicalAudioStore) var canonicalAudioStore
  @ObservationIgnored @Dependency(\.engineFingerprint) var engineFingerprint
  @ObservationIgnored @Dependency(\.continuousClock) var clock
  @ObservationIgnored @Dependency(\.date) var date
  @ObservationIgnored @Dependency(\.suggestionRecovery) var suggestionRecovery
  @ObservationIgnored @Dependency(\.uuid) var uuid
  @ObservationIgnored @Dependency(\.tapeIndexStore) var tapeIndexStore

  // MARK: - Initialization
  @ObservationIgnored private let sink: ProjectDocumentSink
  /// The project's serialized values. `nil` for a fresh untitled window (import fills it); a
  /// decoded package supplies it and `viewAppeared` builds the editor from `content`.
  @ObservationIgnored private var file: ProjectFile?
  @ObservationIgnored private var loadedPlan: EditPlan?
  @ObservationIgnored private var loadedAudio: CanonicalAudioSource?
  // swiftlint:disable:next inclusive_language
  @ObservationIgnored private var masteringStaged: [String: StagedMasteringArtifact]
  // swiftlint:disable:next inclusive_language
  private(set) var masteringStagingError: String?
  /// Session copies a re-transcribe has replaced. A save snapshot taken before the replacement
  /// commit may still point at one, so they are only deleted once the window closes.
  @ObservationIgnored private var retiredSessionAudio: [URL] = []
  /// The last transcription this window ran, so Retry re-runs exactly that — including a bundled
  /// re-transcribe of an opened project, which has no `sourceURL` to fall back on.
  @ObservationIgnored private var lastRun: (input: TranscriptionInput, policy: CachePolicy)?
  /// Where the opened package lives on disk; hydration reads `audio/canonical.aiff` from it.
  /// `nil` for an untitled window.
  private(set) var packageURL: URL?
  @ObservationIgnored private var recoveryArchive: Data?
  @ObservationIgnored private let recoveryInstanceID: UUID
  @ObservationIgnored private var recoveryGeneration = 0
  @ObservationIgnored var invalidateSuggestionAttempt: () -> Void = {}
  @ObservationIgnored var cancelSuggestionAttempt: () async -> Void = {}
  private(set) var recoverableSuggestionOwners: [SuggestionRecoveryOwner] = []
  private(set) var recoveryOwner: SuggestionRecoveryOwner?
  private(set) var staleRecovery: SuggestionRecoveryError?
  private(set) var recoveryErrorMessage: String?
  private(set) var recoveryActionsBlocked = false
  /// The window's autosave indicator, written by the document and read by the toolbar. Owned here
  /// so the view reads its display values off the model like everything else.
  let saveStatus: SaveStatus

  init(
    file: ProjectFile?, plan: EditPlan?, audio: CanonicalAudioSource?, packageURL: URL? = nil,
    sink: ProjectDocumentSink, saveStatus: SaveStatus = SaveStatus(), recoveryArchive: Data? = nil,
    recoveryInstanceID: UUID = UUID(),
    // swiftlint:disable:next inclusive_language
    masteringStaged: [String: StagedMasteringArtifact] = [:],
    // swiftlint:disable:next inclusive_language
    masteringStagingError: String? = nil,
    launchRequest: DocumentLaunchRequest? = nil
  ) {
    self.sink = sink
    self.file = file
    self.loadedPlan = plan
    self.loadedAudio = audio
    self.masteringStaged = masteringStaged
    self.masteringStagingError = masteringStagingError
    self.packageURL = packageURL
    self.saveStatus = saveStatus
    self.recoveryArchive = recoveryArchive
    self.recoveryInstanceID = recoveryInstanceID
    self.phase = file == nil ? .empty : .queued
    if file == nil {
      switch launchRequest {
      case .sourcetape(let request):
        pendingSourcetape = request.link
        pendingLaunchAudio = request.audioURL
      case .localAudio(let url):
        pendingLaunchAudio = url
      case nil:
        break
      }
    }
    super.init()
  }

  // MARK: - Phase
  enum Phase: Equatable {
    case empty  // untitled, no audio imported yet
    case queued  // waiting for a transcription slot, or a decoded package waiting to hydrate
    case transcribing(EngineProgress?)  // nil until the engine reports its first phase
    case loaded
    case failed(String)
  }

  // MARK: - Properties
  var phase: Phase
  /// The sourcetape this window was opened for, until its first transcription stamps the link
  /// into the project. Cleared when the user cancels or swaps in other audio, so a sourcetape
  /// link is never stamped onto unrelated audio.
  private(set) var pendingSourcetape: PlayolaTapeLink?
  /// The audio a launch request asked this window to import, until the import starts.
  @ObservationIgnored private var pendingLaunchAudio: URL?
  /// Bridges Mark Finished to the sourcetape queue; `nil` until the queue provides one.
  var sourcetapeBridge: SourcetapeQueueBridge?
  var presentedAlert: PlayolaAlert?
  // swiftlint:disable:next inclusive_language
  var masteringRun: MasteringRun? { file?.masteringRun }

  // swiftlint:disable:next inclusive_language
  func masteringArtifact(_ ref: MasteringArtifactRef) -> StagedMasteringArtifact? {
    guard ref.isWellFormed, let owner = masteringStaged[ref.fileName],
      (try? owner.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == ref.byteCount
    else { return nil }
    return owner
  }

  @discardableResult
  // swiftlint:disable:next inclusive_language
  func commitMastering(
    _ run: MasteringRun, staged: [String: StagedMasteringArtifact],
    expectedRunID: UUID?
  ) -> Result<Void, MasteringCommitFailure> {
    guard var file else { return .failure(.projectNotLoaded) }
    guard file.masteringRun?.id == expectedRunID else { return .failure(.runReplaced) }
    let names = Set(run.referencedArtifacts.map(\.fileName))
    let incoming = staged.filter { names.contains($0.key) }
    if let conflict = incoming.first(where: { name, owner in
      masteringStaged[name].map { $0 !== owner } ?? false
    }) {
      return .failure(.stagedFileReplaced(fileName: conflict.key))
    }
    let retained = masteringStaged.filter { names.contains($0.key) }
      .merging(incoming) { existing, _ in existing }
    var available = retained.compactMapValues {
      try? $0.url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    }
    for ref in file.masteringRun?.referencedArtifacts ?? [] where available[ref.fileName] == nil {
      available[ref.fileName] = ref.byteCount
    }
    guard run.isStructurallyValid else { return .failure(.runMalformed) }
    guard run.healed(available: available) == run else { return .failure(.artifactsMissing) }
    file.masteringRun = run
    file.schemaVersion = ProjectFile.currentSchemaVersion
    self.file = file
    masteringStaged = retained
    if run.referencedArtifacts.allSatisfy({ retained[$0.fileName] != nil }) {
      masteringStagingError = nil
    }
    sink.commitMastering(file, retained)
    sink.registerChange()
    return .success(())
  }
  var editor: EditorModel?
  // swiftlint:disable inclusive_language
  var mastering: MasteringPageModel?
  var isMasteringSheetPresented = false
  let prepareForMasteringLabel = "Prepare for Mastering"
  // swiftlint:enable inclusive_language
  var isImporterPresented = false
  private(set) var importErrorMessage: String?
  var interviewArtistText = ""
  private var maxFraction: Double?
  private var elapsedSeconds: Double = 0
  /// The engine phase identity currently on screen — index plus raw name. A change in either
  /// resets the monotonic clamp (a new phase starts its own 0–100%); the index alone also lets
  /// us ignore a late event from an earlier phase.
  private var currentPhaseIndex: Int?
  private var currentPhaseName: String?
  /// `elapsedSeconds` at the moment the current phase began, so the ETA measures time spent in
  /// THIS phase (transcribe and align run at very different rates).
  private var phaseStartElapsed: Double = 0
  /// The source audio imported in this window during this session; re-import and retry re-run
  /// it. A project opened from disk has none until PR 5 re-transcribes from the bundled AIFF.
  @ObservationIgnored private(set) var sourceURL: URL?
  @ObservationIgnored private(set) var transcriptionTask: Task<Void, Never>?
  /// The first managed save can't be cancelled, so Cancel hides while it writes the package.
  private var isSavingToManagedLocation = false
  @ObservationIgnored private var tickTask: Task<Void, Never>?

  // MARK: - Display Text
  let emptyStateTitle = "Drop an audio clip to transcribe"
  let emptyStateSubtitle = "Drag a file here, or choose one to open."
  let interviewArtistLabel = "Interview Artist (optional)"
  let interviewArtistHelp = "Helps identify the artist when they talk about their own music."
  let importButtonLabel = "Open Audio File…"
  let reimportMenuLabel = "Re-import (Ignore Cache)"
  let cancelButtonLabel = "Cancel"
  let retryButtonLabel = "Retry"
  let startingMessage = "Starting…"
  let queuedMessage = "Waiting to transcribe…"
  let progressNote = "This can take several minutes — longer files take longer."
  let missingCanonicalAudioMessage =
    "Transcription finished but its audio file is missing. Try importing again."
  let missingPackageMessage =
    "This project has no saved location to load its audio from. Reopen it from its .pie file."

  let markFinishedTitle = "Mark Finished"
  let moveBackToActiveTitle = "Move Back to Active"
  let markFinishedFailedTitle = "Couldn't Update Sourcetape"
  let markFinishedFailedMessage =
    "Couldn't update this sourcetape on Playola. Check your connection and try again."
  let markFinishedRemovedMessage = "This sourcetape was removed on Playola."

  // MARK: - View Helpers
  /// The sourcetape this window answers for: the pending launch first, then the saved link.
  var sourcetapeLink: PlayolaTapeLink? { pendingSourcetape ?? file?.playolaLink }
  var sourcetapeKey: TapeIndexKey? { sourcetapeLink?.key }
  var showsMarkFinished: Bool { sourcetapeLink != nil }
  var isSourcetapeFinished: Bool {
    guard let key = sourcetapeKey, let snapshot = sourcetapeBridge?.snapshot(key) else {
      return false
    }
    return snapshot.tapeState == .finished
  }
  var markFinishedButtonTitle: String {
    isSourcetapeFinished ? moveBackToActiveTitle : markFinishedTitle
  }
  var isMarkFinishedDisabled: Bool {
    guard let link = sourcetapeLink, let snapshot = sourcetapeBridge?.snapshot(link.key) else {
      return true
    }
    // Signed out, the snapshot has no environment, so it never matches the link's.
    guard snapshot.environment == link.environment, !snapshot.isUpdating
    else { return true }
    return snapshot.tapeState == .unavailable
  }
  var isPresentingAlert: Bool { presentedAlert != nil }
  var alertTitle: String { presentedAlert?.title ?? "" }
  var alertMessage: String { presentedAlert?.message ?? "" }
  let alertDismissLabel = "OK"
  /// A loaded sourcetape project with no file never reached its managed location; an autosave of
  /// the untitled document only builds it in memory, so it can't clear "Couldn't save".
  private var managedSaveFailed: Bool {
    phase == .loaded && sourcetapeLink != nil && packageURL == nil
  }
  var showsSaveFailure: Bool { saveStatus.hasFailed || managedSaveFailed }
  let saveFailureSymbol = "exclamationmark.triangle.fill"
  var showsEmptyState: Bool { phase == .empty }
  var showsProgress: Bool {
    switch phase {
    case .queued, .transcribing: return true
    case .empty, .loaded, .failed: return false
    }
  }
  var showsEditor: Bool { phase == .loaded }
  /// The autosave indicator only reads once there is a loaded project to save.
  var showsSaveStatus: Bool { phase == .loaded }
  var saveStatusLabel: String { managedSaveFailed ? SaveStatus.failedLabel : saveStatus.label }
  var isSaving: Bool { !managedSaveFailed && saveStatus.isSaving }
  var showsError: Bool { errorMessage != nil }
  /// Only a run started in this window can be cancelled; hydrating an opened package can't.
  var showsCancel: Bool {
    guard showsProgress, !isSavingToManagedLocation, let transcriptionTask else { return false }
    return !transcriptionTask.isCancelled
  }
  var isLoaded: Bool { phase == .loaded }
  /// The name a still-unsaved window should offer the first time it's saved: the imported audio's
  /// name minus its extension (the `.pie` package extension is appended by the document type), so
  /// importing "interview.mp3" defaults the Save dialog to "interview" instead of "Untitled".
  /// `nil` until the import lands (`.loaded` is the first savable moment and where `file` is set),
  /// which — because it reads the observed `phase` — is also when the setter that applies it re-fires.
  var suggestedDocumentName: String? {
    if let link = sourcetapeLink { return link.sourceTapeName }
    guard isLoaded, let name = file?.source.originalFileName else { return nil }
    let stem = (name as NSString).deletingPathExtension
    return stem.isEmpty ? nil : stem
  }
  /// A loaded project can be re-transcribed: a source imported this session re-runs that source;
  /// a project opened from disk re-transcribes its bundled canonical AIFF (spec A8).
  var canReimport: Bool {
    guard isLoaded else { return false }
    return sourceURL != nil || (file != nil && loadedAudio?.sessionURL != nil)
  }
  /// A drop or open replaces nothing: only an empty or failed window takes new audio.
  var acceptsImport: Bool {
    switch phase {
    case .empty, .failed: return true
    case .queued, .transcribing, .loaded: return false
    }
  }
  var errorMessage: String? {
    if case .failed(let message) = phase { return message }
    return nil
  }
  /// The one-line progress headline: "Phase X of N · <label> · NN%". The phase-of-N prefix
  /// appears only when the engine declared it; the percent only when the phase is determinate.
  var progressHeadline: String {
    switch phase {
    case .queued: return queuedMessage
    case .transcribing(let progress):
      guard let progress else { return startingMessage }
      return Self.headline(for: progress, fraction: progressFraction)
    case .empty, .loaded, .failed: return ""
    }
  }
  static func headline(for progress: EngineProgress, fraction: Double?) -> String {
    var parts: [String] = []
    if let phaseOfN = progress.phaseOfNText { parts.append(phaseOfN) }
    parts.append(progress.displayText)
    if let fraction { parts.append("\(Int(fraction * 100))%") }
    return parts.joined(separator: " · ")
  }
  var progressFraction: Double? {
    guard case .transcribing = phase else { return nil }
    return maxFraction  // nil for an indeterminate phase (e.g. Finalizing)
  }
  var isProgressDeterminate: Bool { progressFraction != nil }
  var determinateValue: Double { maxFraction ?? 0 }
  /// A per-phase estimate: time remaining *in this phase*, from time already spent in it and
  /// the phase fraction. Held back until the phase has run a bit so it doesn't jump around.
  static func phaseETAText(phaseElapsedSeconds: Double, fraction: Double) -> String? {
    guard phaseElapsedSeconds >= 30, fraction >= 0.05 else { return nil }
    let remaining = phaseElapsedSeconds * (1 - fraction) / fraction
    if remaining < 60 { return "Less than a minute left in this phase" }
    let minutes = Int((remaining / 60).rounded())
    return "About \(max(minutes, 1)) min left in this phase"
  }
  var etaMessage: String? {
    guard let fraction = progressFraction else { return nil }
    return Self.phaseETAText(
      phaseElapsedSeconds: elapsedSeconds - phaseStartElapsed, fraction: fraction)
  }

  // MARK: - User Actions
  func importButtonTapped() { isImporterPresented = true }

  func filePicked(_ url: URL) {
    guard acceptsImport else { return }
    pendingSourcetape = nil
    beginTranscription(of: .importedSource(url), policy: .useCache)
  }

  /// Surface (don't swallow) an open-panel failure; the window stays empty so the user can
  /// pick again.
  func filePickFailed(_ error: Error) {
    importErrorMessage =
      "Couldn't open the audio file: \(error.localizedDescription) "
      + "Click \(importButtonLabel) to choose it again."
  }

  /// A drop can carry anything; the first audio file wins (one project per window). Returns
  /// whether the drop was taken so the view can report it to the drag session.
  func fileDropped(_ urls: [URL]) -> Bool {
    guard acceptsImport, let url = urls.first(where: Self.isAudioFile) else { return false }
    pendingSourcetape = nil
    beginTranscription(of: .importedSource(url), policy: .useCache)
    return true
  }

  /// Imports a source audio file and waits for the run to finish (the view-facing entry points
  /// above start the same run without waiting).
  func importAudioTapped(_ url: URL) async {
    pendingSourcetape = nil
    await beginTranscription(of: .importedSource(url), policy: .useCache).value
  }

  /// Abandons the running transcription. An untitled window returns to its empty state; a
  /// window that already had a project keeps it and offers Retry.
  func cancelTranscriptionTapped() {
    // The task reference is kept so the next import awaits its unwinding (see
    // `beginTranscription`); only the cancelled flag changes.
    transcriptionTask?.cancel()
    stopTicking()
    pendingSourcetape = nil
    phase = file == nil ? .empty : .failed("Transcription cancelled.")
  }

  /// Re-runs whatever failed: the last transcription this session (a fresh import or a bundled
  /// re-transcribe of an opened project), or the hydration of an opened package.
  func retryTapped() async {
    if let lastRun {
      await beginTranscription(of: lastRun.input, policy: lastRun.policy).value
    } else if file != nil {
      phase = .queued
      await hydrate()
    }
  }

  /// Re-transcribes ignoring any cached result, overwriting the entry: this session's source if
  /// one was imported, otherwise a saved project's bundled canonical AIFF (keyed on its stored
  /// `canonicalFingerprint`, spec A8).
  func reimportIgnoringCacheTapped() async {
    guard canReimport, let input = reimportInput else { return }
    await beginTranscription(of: input, policy: .forceFresh).value
  }

  /// What a re-import re-transcribes. `canReimport` guarantees exactly one is available.
  private var reimportInput: TranscriptionInput? {
    if let sourceURL { return .importedSource(sourceURL) }
    if let file, let canonicalURL = loadedAudio?.sessionURL {
      return .bundledCanonical(canonicalURL, source: file.source)
    }
    return nil
  }

  /// A window opened from a launch request imports its audio once model setup is complete (the
  /// host re-calls this when setup finishes); a window opened from a decoded package hydrates the
  /// audio, builds the editor, and keeps the tape index pointing at it.
  func viewAppeared(isModelSetupComplete: Bool = true) async {
    if phase == .empty, isModelSetupComplete, let audioURL = pendingLaunchAudio {
      pendingLaunchAudio = nil
      await beginTranscription(of: .importedSource(audioURL), policy: .useCache).value
      return
    }
    guard case .queued = phase, file != nil else { return }
    await hydrate()
    await reconcileTapeIndex()
  }

  func markFinishedTapped() async {
    guard !isMarkFinishedDisabled, let key = sourcetapeKey, let sourcetapeBridge else { return }
    switch await sourcetapeBridge.toggleFinished(key) {
    case .updated, .signedOut:
      break
    case .failed:
      presentedAlert = PlayolaAlert(
        title: markFinishedFailedTitle, message: markFinishedFailedMessage)
    case .removed:
      presentedAlert = PlayolaAlert(
        title: markFinishedFailedTitle, message: markFinishedRemovedMessage)
    }
  }

  func alertDismissed() { presentedAlert = nil }

  /// The window is closing: stop any transcription and release the editor's playback, export,
  /// and session audio.
  func viewDisappeared() async {
    transcriptionTask?.cancel()
    stopTicking()
    await transcriptionTask?.value
    await tearDownEditor()
    await suggestionRecovery.releaseOwner(recoveryInstanceID)
    releaseSessionAudio()
  }

  // swiftlint:disable:next inclusive_language
  func prepareForMasteringTapped() { isMasteringSheetPresented = true }

  // MARK: - Private Helpers
  static func isAudioFile(_ url: URL) -> Bool {
    guard url.isFileURL else { return false }
    return UTType(filenameExtension: url.pathExtension)?.conforms(to: .audio) ?? false
  }

  /// What a transcription run reads and how its output is identified.
  private enum TranscriptionInput {
    /// A source audio file imported this session. Its cache keys to the content hash of the file,
    /// and it becomes the window's re-runnable `sourceURL`.
    case importedSource(URL)
    /// A saved project's bundled canonical AIFF, re-transcribed in place. Keyed on the stored
    /// `canonicalFingerprint` (not the original MP3's) so a Versions-restored or copied `.pie`
    /// never collides with the original import's cache entry; the original source identity in
    /// `source` is preserved across the run (spec A8).
    case bundledCanonical(URL, source: ProjectSource)
  }

  /// Starts one transcription run as a stored task so Cancel and window close can stop it. A
  /// run already in flight is cancelled and allowed to unwind first, so teardown never races.
  @discardableResult
  private func beginTranscription(of input: TranscriptionInput, policy: CachePolicy) -> Task<
    Void, Never
  > {
    importErrorMessage = nil
    let previous = transcriptionTask
    previous?.cancel()
    let task = Task { [weak self] in
      await previous?.value
      await self?.transcribe(input, policy: policy)
    }
    transcriptionTask = task
    return task
  }

  private func transcribe(_ input: TranscriptionInput, policy: CachePolicy) async {
    lastRun = (input, policy)
    await tearDownEditor()
    guard !Task.isCancelled else { return }
    resetProgress()
    phase = .queued
    guard let (jobSource, jobFingerprint) = await resolveJob(for: input) else { return }
    let seed = documentSeed(input: input, fingerprint: jobFingerprint)
    let job = TranscriptionJob(source: jobSource, sourceFingerprint: jobFingerprint, policy: policy)
    let events = await transcriptionQueue.enqueue(job)
    guard !Task.isCancelled else { return }
    phase = .transcribing(nil)
    startTicking()
    defer { stopTicking() }
    do {
      for try await event in events {
        // A close or cancel may land with a completion already buffered; never commit it.
        guard !Task.isCancelled else { return }
        switch event {
        case .progress(let progress):
          applyProgress(progress)
        case .completed(let result):
          await loadCompletedTranscription(
            result, input: input, sourceFingerprint: jobFingerprint, seed: seed)
        }
      }
    } catch is CancellationError {
      return  // cancel/close already decided the phase; leave the last progress alone
    } catch {
      phase = .failed(
        "\(error.localizedDescription)\n\nClick Retry to try again, or drop a different audio "
          + "file here.")
    }
  }

  /// Resolves what the engine reads and the fingerprint its cache keys on. An imported source is
  /// content-hashed once (off-main) BEFORE the engine reads it, falling back to the path when
  /// unreadable; a bundled re-transcribe reuses the stored canonical fingerprint verbatim. Returns
  /// nil if the task was cancelled while hashing.
  private func resolveJob(for input: TranscriptionInput) async -> (
    source: URL, fingerprint: String
  )? {
    switch input {
    case .importedSource(let url):
      sourceURL = url
      let fingerprint = await SourceFingerprint.make(for: url)
      guard !Task.isCancelled else { return nil }
      return (url, fingerprint)
    case .bundledCanonical(let canonicalURL, let source):
      return (canonicalURL, source.canonicalFingerprint)
    }
  }

  // swiftlint:disable:next function_body_length
  private func loadCompletedTranscription(
    _ result: TranscriptionResult, input: TranscriptionInput, sourceFingerprint: String,
    seed: DocumentSeed
  ) async {
    // The package records the canonical AIFF's size so a later open can refuse audio that was
    // truncated or swapped (ProjectPackage.verifyAudio). Read it from the file system, never by
    // loading the (potentially multi-GB) file.
    let byteCount: Int
    do {
      guard let size = try result.canonicalAudioURL.resourceValues(forKeys: [.fileSizeKey]).fileSize
      else {
        phase = .failed(missingCanonicalAudioMessage)
        return
      }
      byteCount = size
    } catch {
      phase = .failed(
        "Transcription finished but its audio file couldn't be read: \(error.localizedDescription) "
          + "Try importing again.")
      return
    }
    // Content-hash the bundled canonical AIFF (off-main), so a re-transcribe from a saved copy
    // keys on the audio's own identity rather than the original MP3's (spec A8, Task 5.1). It
    // must be a real content hash — never a per-session path — so an unreadable file fails the
    // run and drops the uncommitted session audio.
    let canonicalFingerprint: String
    do {
      canonicalFingerprint = try await SourceFingerprint.contentHash(for: result.canonicalAudioURL)
    } catch {
      canonicalAudioStore.remove(result.canonicalAudioURL)
      guard !Task.isCancelled else { return }
      phase = .failed(
        "Couldn't read the transcribed audio to fingerprint it: \(error.localizedDescription) "
          + "Try importing again.")
      return
    }
    guard !Task.isCancelled else {
      // Cancelled after the engine produced this AIFF but before it was committed: nothing
      // references it (no commit, no save), so remove the orphaned session copy rather than
      // leak it until the weekly reap — mirrors hydrate()'s clone-on-cancel cleanup.
      canonicalAudioStore.remove(result.canonicalAudioURL)
      return
    }
    let newSource = makeProjectSource(
      input: input, sourceFingerprint: sourceFingerprint, editPlan: result.editPlan,
      canonicalFingerprint: canonicalFingerprint, canonicalByteCount: byteCount)
    // The editor's identity is the source it belongs to: the original file's name (export stems)
    // and fingerprint (the cut-suggester sidecar key), stable across a bundled re-transcribe.
    let editor = buildEditor(
      sourceURL: URL(fileURLWithPath: newSource.originalFileName),
      canonicalAudioURL: result.canonicalAudioURL, editPlan: result.editPlan,
      fingerprint: newSource.originalFingerprint, seed: seed.content(for: result.editPlan))
    var newFile = ProjectFile(
      schemaVersion: ProjectFile.currentSchemaVersion, source: newSource,
      engine: ProjectEngineInfo(engineFingerprint: engineFingerprint.current()),
      content: editor.documentState)
    carryOver(into: &newFile)
    let dropsRun = file?.masteringRun != nil && newFile.masteringRun == nil
    let replacedAudio = loadedAudio
    self.editor = editor
    file = newFile
    pendingSourcetape = nil
    loadedPlan = result.editPlan
    loadedAudio = .sessionFile(result.canonicalAudioURL)
    wireEditor(editor)
    ensureMastering()
    sink.commit(newFile, result.editPlan, .sessionFile(result.canonicalAudioURL))
    if dropsRun {
      masteringStaged = [:]
      masteringStagingError = nil
      sink.commitMastering(newFile, [:])
    }
    // A completed transcription is the first thing worth keeping (spec A7): an untitled window
    // must go dirty here so closing it asks to save and autosave arms.
    sink.registerChange()
    await recoverSuggestions()
    synchronizeRecoveryEditor()
    guard !Task.isCancelled else { return }
    // A sourcetape project saves itself to the managed location the first time (a re-import of
    // an already saved project keeps its file) — before the editor goes live, so no edit or
    // automatic cut-suggestion run can land mid-save or be stopped by the move to the new file.
    if let link = newFile.playolaLink, packageURL == nil {
      isSavingToManagedLocation = true
      await saveToManagedLocation(link)
      isSavingToManagedLocation = false
    }
    phase = .loaded
    // The document no longer references the previous session audio (spec A5: re-transcribe
    // replaces plan + audio in one commit), but a save already snapshotted may. Retire it —
    // deleting it here or earlier would point that save, or a failed or cancelled run's save, at
    // a missing file.
    if let replaced = replacedAudio?.sessionURL, replaced != result.canonicalAudioURL {
      retiredSessionAudio.append(replaced)
    }
  }

  /// A re-transcribe of the same source keeps its mastering run and tape link; a pending
  /// sourcetape stamps its link onto the first import.
  private func carryOver(into newFile: inout ProjectFile) {
    if file?.source.originalFingerprint == newFile.source.originalFingerprint {
      newFile.masteringRun = file?.masteringRun
      newFile.playolaLink = file?.playolaLink
    }
    if let pendingSourcetape { newFile.playolaLink = pendingSourcetape }
  }

  /// Saves an untitled sourcetape project as `Playola Projects/<tape name>.pie` with no save
  /// panel and records it in the tape index. A failed save keeps the editor open, shows
  /// "Couldn't save", records nothing, and frees the reserved filename.
  private func saveToManagedLocation(_ link: PlayolaTapeLink) async {
    let url: URL
    do {
      url = try await tapeIndexStore.managedPieURL(link.sourceTapeName)
    } catch {
      AppLog.document.error(
        "Couldn't pick a managed project path: \(error.localizedDescription, privacy: .public)")
      saveStatus.markFailed()
      return
    }
    do {
      try await sink.saveToManagedURL(url)
    } catch {
      AppLog.document.error(
        "Couldn't save the sourcetape project: \(error.localizedDescription, privacy: .public)")
      saveStatus.markFailed()
      await tapeIndexStore.releaseManagedPieURL(url)
      return
    }
    // Take the new location now, even if the window already reported it, so the editor never
    // goes live while suggestions are still moving to the saved file.
    moveToLocation(url)
    await documentLocationObserved()
  }

  /// Opening or moving a saved sourcetape project re-points the tape index only when its recorded
  /// `.pie` is gone (moved); a Finder-duplicated copy leaves the primary's path alone.
  private func reconcileTapeIndex() async {
    guard let link = file?.playolaLink, let packageURL else { return }
    do {
      let entry = try await tapeIndexStore.entry(link.key)
      guard entry?.resolvedPieURL == nil else { return }
    } catch {
      AppLog.document.error(
        "Couldn't read the tape index: \(error.localizedDescription, privacy: .public)")
      return
    }
    do {
      try await tapeIndexStore.recordPiePath(link.key, link.stationId, packageURL)
    } catch {
      AppLog.document.error(
        "Couldn't record the project in the tape index: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  /// Builds the editor for an opened package. Audio still inside the package is first cloned
  /// into a session dir (the one place the package is read by URL, spec A5) and the clone is
  /// committed so a later Save As can bundle it; a session copy that already exists (retry, or
  /// an import earlier this session) is used as is. Hydration never marks the document dirty.
  private func hydrate() async {
    guard let file, let plan = loadedPlan, let loadedAudio else { return }
    let canonicalAudioURL: URL
    switch loadedAudio {
    case .sessionFile(let url), .packageChild(sessionCopy: let url?):
      canonicalAudioURL = url
    case .packageChild(sessionCopy: nil):
      guard let packageURL else {
        phase = .failed(missingPackageMessage)
        return
      }
      do {
        let clone = try await canonicalAudioStore.clone(
          packageURL.appendingPathComponent("audio/\(CanonicalAudioStore.fileName)"))
        // The window may have closed while the copy ran; the clone is derived data, so drop it
        // rather than leave a multi-GB orphan in the session store.
        guard !Task.isCancelled else {
          canonicalAudioStore.remove(clone)
          return
        }
        // The package was verified at open, but it is read again by path here; refuse a copy
        // whose size no longer matches `project.json` (the package changed in between).
        let cloneSize = try clone.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard cloneSize == file.source.canonicalByteCount else {
          canonicalAudioStore.remove(clone)
          throw ProjectPackageError.audioMismatch(
            expectedByteCount: file.source.canonicalByteCount, actualByteCount: cloneSize,
            readError: nil)
        }
        canonicalAudioURL = clone
        self.loadedAudio = .packageChild(sessionCopy: clone)
        sink.commit(file, nil, .packageChild(sessionCopy: clone))
      } catch {
        phase = .failed(
          "Couldn't load the project's audio: \(error.localizedDescription)\n\nClick Retry to try "
            + "again.")
        return
      }
    }
    await recoverSuggestions()
    guard !Task.isCancelled, let file = self.file else { return }
    let editor = buildEditor(
      sourceURL: URL(fileURLWithPath: file.source.originalFileName),
      canonicalAudioURL: canonicalAudioURL, editPlan: plan,
      fingerprint: file.source.originalFingerprint, seed: file.content)
    self.editor = editor
    wireEditor(editor)
    ensureMastering()
    phase = .loaded
  }

  /// Returns whether the location changed, so the caller knows to run `documentLocationObserved`.
  @discardableResult
  func documentURLChanged(_ url: URL?) -> Bool {
    guard packageURL?.standardizedFileURL != url?.standardizedFileURL else { return false }
    moveToLocation(url)
    return true
  }

  private func moveToLocation(_ url: URL?) {
    recoveryGeneration += 1
    recoveryActionsBlocked = true
    editor?.cutSuggestions.recoveryBlocksSuggestions = true
    invalidateSuggestionAttempt()
    packageURL = url?.standardizedFileURL
  }

  func documentLocationObserved() async {
    await reconcileTapeIndex()
    await cancelSuggestionAttempt()
    await recoverSuggestions()
    synchronizeRecoveryEditor()
    await savedProjectObserved()
  }

  func savedProjectObserved() async {
    guard let owner = recoveryOwner, let runID = file?.content.lastAppliedSuggestionRunID,
      recoveryArchive != nil
    else { return }
    let generation = recoveryGeneration
    do {
      try await suggestionRecovery.confirmSaved(owner, runID)
      guard generation == recoveryGeneration, recoveryOwner == owner,
        file?.content.lastAppliedSuggestionRunID == runID,
        let file
      else { return }
      if let unfinished = file.content.unfinishedSuggestionRun, unfinished.snapshot.runID != runID {
        let capture = try await suggestionRecovery.capture(owner, unfinished.snapshot.runID, nil)
        guard generation == recoveryGeneration, recoveryOwner == owner,
          self.file?.content.lastAppliedSuggestionRunID == runID,
          self.file?.content.unfinishedSuggestionRun == unfinished
        else { return }
        try acceptSuggestionRecovery(capture, owner: owner)
      } else {
        recoveryArchive = nil
        sink.commitRecovery(file, nil)
        sink.registerChange()
      }
    } catch {
      AppLog.suggestions.info(
        "Applied suggestions not confirmed on disk: \(error.localizedDescription, privacy: .public)"
      )
    }
  }

  func prepareSuggestionRecovery(_ preparation: SuggestionRecoveryPreparation) async throws -> URL {
    guard !recoveryActionsBlocked, let file, let plan = loadedPlan else {
      throw SuggestionRecoveryError.invalid("Recovery ownership is not ready.")
    }
    let generation = recoveryGeneration
    var preparation = preparation
    preparation.lastAppliedRunID = file.content.lastAppliedSuggestionRunID
    await savedProjectObserved()
    guard generation == recoveryGeneration else { throw CancellationError() }
    var owner =
      recoveryOwner
      ?? SuggestionRecoveryOwner(
        id: file.content.suggestionRecoveryOwnerID ?? uuid(), documentURL: packageURL,
        sourceFingerprint: file.source.originalFingerprint, transcriptHash: plan.transcriptHash)
    owner = try await suggestionRecovery.claimOwner(owner, recoveryInstanceID)
    guard generation == recoveryGeneration else { throw CancellationError() }
    let directory = try await suggestionRecovery.prepare(owner, preparation)
    let capture = try await suggestionRecovery.capture(owner, preparation.snapshot.runID, nil)
    guard !Task.isCancelled, !recoveryActionsBlocked, generation == recoveryGeneration else {
      throw CancellationError()
    }
    try acceptSuggestionRecovery(capture, owner: owner)
    return directory
  }

  func acceptSuggestionRecovery(
    _ capture: SuggestionRecoveryCapture, owner: SuggestionRecoveryOwner
  ) throws {
    guard !recoveryActionsBlocked, var file, let plan = loadedPlan,
      capture.checkpoint.snapshot.runID != file.content.lastAppliedSuggestionRunID,
      owner.sourceFingerprint == file.source.originalFingerprint,
      owner.transcriptHash == plan.transcriptHash,
      capture.checkpoint.snapshot.sourceFingerprint == owner.sourceFingerprint,
      capture.checkpoint.snapshot.transcriptHash == owner.transcriptHash,
      owner.documentURL?.standardizedFileURL.path == packageURL?.standardizedFileURL.path
    else { throw CancellationError() }
    if let current = file.content.unfinishedSuggestionRun {
      guard current.snapshot.runID == capture.checkpoint.snapshot.runID,
        current.pythonRevision <= capture.checkpoint.pythonRevision,
        current.controlRevision <= capture.checkpoint.controlRevision
      else { throw CancellationError() }
    }
    guard recoveryOwner == nil || recoveryOwner?.id == owner.id else { throw CancellationError() }
    file.schemaVersion = ProjectFile.currentSchemaVersion
    file.content.suggestionRecoveryOwnerID = owner.id
    file.content.unfinishedSuggestionRun = capture.checkpoint
    self.file = file
    recoveryOwner = owner
    recoveryArchive = capture.archive
    sink.commitRecovery(file, capture.archive)
    sink.registerChange()
    synchronizeRecoveryEditor()
  }

  func discardSuggestionRecovery() async throws {
    guard !recoveryActionsBlocked || staleRecovery != nil else {
      throw SuggestionRecoveryError.missingRun
    }
    let owner: SuggestionRecoveryOwner
    let runID: UUID
    if case .staleIdentity(let staleOwner, let staleRunID) = staleRecovery {
      owner = staleOwner
      runID = staleRunID
    } else {
      guard let current = recoveryOwner, let checkpoint = file?.content.unfinishedSuggestionRun
      else { throw SuggestionRecoveryError.missingRun }
      owner = current
      runID = checkpoint.snapshot.runID
    }
    recoveryGeneration += 1
    let generation = recoveryGeneration
    recoveryActionsBlocked = true
    invalidateSuggestionAttempt()
    await cancelSuggestionAttempt()
    guard generation == recoveryGeneration else { throw CancellationError() }
    do { try await suggestionRecovery.discard(owner, runID) } catch {
      recoveryFailed(error)
      throw error
    }
    let remaining = try await loadRecoveryCapture(owner, required: false)
    guard generation == recoveryGeneration, var file else { throw CancellationError() }
    let stale =
      remaining.map {
        $0.checkpoint.snapshot.transcriptHash != loadedPlan?.transcriptHash
          || $0.checkpoint.snapshot.sourceFingerprint != file.source.originalFingerprint
      } ?? false
    file.content.unfinishedSuggestionRun =
      stale || remaining?.checkpoint.snapshot.runID == file.content.lastAppliedSuggestionRunID
      ? nil : remaining?.checkpoint
    recoveryArchive = remaining?.archive
    staleRecovery =
      stale
      ? remaining.map { .staleIdentity(owner: owner, runID: $0.checkpoint.snapshot.runID) } : nil
    recoveryErrorMessage = staleRecovery?.localizedDescription
    recoveryActionsBlocked = stale
    recoveryOwner = SuggestionRecoveryOwner(
      id: owner.id, documentURL: packageURL,
      sourceFingerprint: file.source.originalFingerprint,
      transcriptHash: loadedPlan?.transcriptHash ?? "")
    file.content.suggestionRecoveryOwnerID = owner.id
    self.file = file
    sink.commitRecovery(file, recoveryArchive)
    sink.registerChange()
    synchronizeRecoveryEditor()
  }

  private func recoverSuggestions() async {
    guard let initialFile = file, let plan = loadedPlan else { return }
    let generation = recoveryGeneration
    do {
      let portable = try recoveryArchive.map(SuggestionRecoveryArchive.decode)
      let owner = try await suggestionRecovery.resolveOwner(
        .init(
          persistedID: initialFile.content.suggestionRecoveryOwnerID, documentURL: packageURL,
          sourceFingerprint: initialFile.source.originalFingerprint,
          transcriptHash: plan.transcriptHash,
          archivedOwner: portable?.manifest.owner, instanceID: recoveryInstanceID))
      guard generation == recoveryGeneration else { return }
      guard let owner else {
        let choices = try await suggestionRecovery.recoverableOrphans(
          initialFile.source.originalFingerprint, plan.transcriptHash)
        guard generation == recoveryGeneration, !Task.isCancelled else { return }
        recoverableSuggestionOwners = choices
        recoveryActionsBlocked = false
        return
      }
      recoverableSuggestionOwners = []
      if let recoveryArchive { try await suggestionRecovery.restore(owner, recoveryArchive) }
      let capture = try await loadRecoveryCapture(
        owner, required: initialFile.content.unfinishedSuggestionRun != nil)
      guard
        publishRecovered(
          owner: owner, capture: capture, generation: generation,
          sourceFingerprint: initialFile.source.originalFingerprint,
          transcriptHash: plan.transcriptHash)
      else { return }
      await savedProjectObserved()
    } catch {
      guard generation == recoveryGeneration else { return }
      recoveryFailed(error)
    }
  }

  func cancelOrphanRecoveryTapped() {
    guard !recoverableSuggestionOwners.isEmpty else { return }
    recoveryGeneration += 1
    recoveryActionsBlocked = false
    recoveryErrorMessage = nil
    recoverableSuggestionOwners = []
    synchronizeRecoveryEditor()
  }

  func selectOrphanRecoveryTapped(_ selected: SuggestionRecoveryOwner) async {
    guard recoverableSuggestionOwners.contains(selected), recoveryOwner == nil,
      let file, let plan = loadedPlan, !recoveryActionsBlocked
    else { return }
    let generation = recoveryGeneration
    recoveryActionsBlocked = true
    synchronizeRecoveryEditor()
    do {
      let isolated = SuggestionRecoveryOwner(
        id: uuid(), documentURL: packageURL,
        sourceFingerprint: file.source.originalFingerprint, transcriptHash: plan.transcriptHash)
      try await suggestionRecovery.duplicate(selected, isolated)
      guard generation == recoveryGeneration, !Task.isCancelled else { return }
      let owner = try await suggestionRecovery.claimOwner(isolated, recoveryInstanceID)
      guard generation == recoveryGeneration, !Task.isCancelled else { return }
      let capture = try await loadRecoveryCapture(owner, required: true)
      guard generation == recoveryGeneration, !Task.isCancelled else { return }
      guard
        publishRecovered(
          owner: owner, capture: capture, generation: generation,
          sourceFingerprint: file.source.originalFingerprint, transcriptHash: plan.transcriptHash)
      else { return }
      recoverableSuggestionOwners = []
      synchronizeRecoveryEditor()
    } catch {
      guard generation == recoveryGeneration else { return }
      recoveryErrorMessage = error.localizedDescription
      recoveryActionsBlocked = false
      synchronizeRecoveryEditor()
    }
  }

  private func loadRecoveryCapture(_ owner: SuggestionRecoveryOwner, required: Bool) async throws
    -> SuggestionRecoveryCapture?
  {
    guard let checkpoint = try await suggestionRecovery.load(owner) else {
      if required { throw SuggestionRecoveryError.missingRun }
      return nil
    }
    return try await suggestionRecovery.capture(owner, checkpoint.snapshot.runID, nil)
  }

  private func recoveryFailed(_ error: any Error) {
    recoveryActionsBlocked = true
    recoveryErrorMessage = error.localizedDescription
    if let diagnostic = error as? SuggestionRecoveryError, case .staleIdentity = diagnostic {
      staleRecovery = diagnostic
    }
  }

  private func publishRecovered(
    owner: SuggestionRecoveryOwner, capture: SuggestionRecoveryCapture?,
    generation: Int, sourceFingerprint: String, transcriptHash: String
  ) -> Bool {
    guard !Task.isCancelled, generation == recoveryGeneration, var file = self.file,
      file.source.originalFingerprint == sourceFingerprint,
      loadedPlan?.transcriptHash == transcriptHash
    else { return false }
    let previousFile = file
    file.content.suggestionRecoveryOwnerID = owner.id
    if let capture {
      file.content.unfinishedSuggestionRun =
        capture.checkpoint.snapshot.runID == file.content.lastAppliedSuggestionRunID
        ? nil : capture.checkpoint
      recoveryArchive = capture.archive
    }
    recoveryOwner = owner
    recoveryActionsBlocked = false
    staleRecovery = nil
    recoveryErrorMessage = nil
    self.file = file
    if file != previousFile || recoveryArchive != nil {
      sink.commitRecovery(file, recoveryArchive)
      if file != previousFile { sink.registerChange() }
    }
    return true
  }

  private func synchronizeRecoveryEditor() {
    guard let editor, let file else { return }
    editor.mutateDocument(recordUndo: false) {
      $0.suggestionRecoveryOwnerID = file.content.suggestionRecoveryOwnerID
      $0.unfinishedSuggestionRun = file.content.unfinishedSuggestionRun
      $0.lastAppliedSuggestionRunID = file.content.lastAppliedSuggestionRunID
    }
    editor.cutSuggestions.recoveryBlocksSuggestions =
      recoveryActionsBlocked
    editor.cutSuggestions.automaticSuggestionsEnabled =
      file.schemaVersion != 1
      && file.content.unfinishedSuggestionRun == nil && recoveryArchive == nil
      && !recoveryActionsBlocked
    editor.cutSuggestions.run.staleDiscardAvailable = staleRecovery != nil
    editor.cutSuggestions.actionMessage = recoveryErrorMessage
    editor.cutSuggestions.orphanChoices = recoverableSuggestionOwners
    editor.cutSuggestions.run.synchronizeDocument()
  }

  /// The document a new editor starts from. Re-running the same source (retry, re-import) keeps
  /// the project's current content — the sidecar is stale the moment the document diverges from
  /// it. Only a source this window has never held is seeded from the sidecar.
  /// What a transcription run seeds its editor with, captured before the run starts.
  private struct DocumentSeed {
    var content: EditorDocumentState
    /// The plan `content`'s word-keyed state refers to, when it came from the current document.
    /// nil for a first import, whose sidecar seed carries no clips.
    var plan: EditPlan?

    /// Only the words key the document's content, so a plan that differs elsewhere (silences,
    /// segments, source path) keeps it as-is — re-keying drops cut suggestions.
    func content(for newPlan: EditPlan) -> EditorDocumentState {
      guard let plan, plan.words != newPlan.words else { return content }
      return content.rekeyed(to: newPlan)
    }
  }

  private func documentSeed(input: TranscriptionInput, fingerprint: String) -> DocumentSeed {
    switch input {
    case .bundledCanonical:
      // Re-transcribing the project's own audio always keeps the current document (re-keyed if the
      // new words differ); the legacy sidecar migration never applies to an already-loaded project.
      return DocumentSeed(content: file?.content ?? EditorDocumentState(), plan: loadedPlan)
    case .importedSource:
      if let file, file.source.originalFingerprint == fingerprint {
        return DocumentSeed(content: file.content, plan: loadedPlan)
      }
      return DocumentSeed(content: migrationSeed(fingerprint: fingerprint), plan: nil)
    }
  }

  private var normalizedInterviewArtist: String? {
    let trimmed = interviewArtistText.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
  }

  /// Seeds the editor's document from the legacy per-file `.projectState` sidecar, once, on
  /// import (spec A8 migration). A pure read: the sidecar is never written or deleted from here.
  private func migrationSeed(fingerprint: String) -> EditorDocumentState {
    @Shared(.projectState(fingerprint: fingerprint)) var projectState = ProjectState()
    return EditorDocumentState(
      slices: [],
      timelineRemovals: projectState.timelineRemovals,
      cutSuggestions: projectState.cutSuggestions,
      speakerCountOverride: projectState.speakerCountOverride,
      speakerDisplayNames: projectState.speakerDisplayNames,
      interviewArtist: normalizedInterviewArtist)
  }

  private func buildEditor(
    sourceURL: URL, canonicalAudioURL: URL, editPlan: EditPlan, fingerprint: String,
    seed: EditorDocumentState
  ) -> EditorModel {
    withDependencies(from: self) {
      EditorModel(
        sourceURL: sourceURL, canonicalAudioURL: canonicalAudioURL, editPlan: editPlan,
        sourceFingerprint: fingerprint, initialDocument: seed)
    }
  }

  /// Every document change the editor funnels through `mutateDocument` rewrites the project
  /// file's content and commits it, then registers dirtiness — the one signal the document
  /// autosaves on. The commit carries `nil` plan/audio because a content edit never touches
  /// those. Diffing discipline is the editor's: it only fires for a real post-init change.
  private func wireEditor(_ editor: EditorModel) {
    editor.cutSuggestions.automaticSuggestionsEnabled =
      file?.schemaVersion != 1
      && file?.content.unfinishedSuggestionRun == nil && recoveryArchive == nil
      && !recoveryActionsBlocked
    editor.cutSuggestions.recoveryBlocksSuggestions =
      recoveryActionsBlocked
    editor.cutSuggestions.run.staleDiscardAvailable = staleRecovery != nil
    editor.cutSuggestions.actionMessage = recoveryErrorMessage
    editor.cutSuggestions.orphanChoices = recoverableSuggestionOwners
    editor.cutSuggestions.run.synchronizeDocument()
    wireSuggestionRecovery(editor)
    editor.cutSuggestions.onExplicitSuggest = { [weak self, weak editor] in
      guard let self, let editor, self.editor === editor, var file = self.file,
        file.schemaVersion == 1
      else { return }
      file.schemaVersion = ProjectFile.currentSchemaVersion
      self.file = file
      editor.cutSuggestions.automaticSuggestionsEnabled = true
      self.sink.commit(file, nil, nil)
      self.sink.registerChange()
    }
    editor.onDocumentStateChanged = { [weak self, weak editor] state in
      // A retired editor (its window re-transcribed or closed) can still finish in-flight async
      // work — e.g. a buffered cut-suggestion completion — and fire this callback. Only the
      // model's current editor may drive the document; a stale one would clobber the
      // freshly-transcribed content committed after teardown.
      guard let self, let editor, self.editor === editor, var file = self.file else { return }
      guard file.content != state else { return }
      file.content = state
      file.schemaVersion = ProjectFile.currentSchemaVersion
      editor.cutSuggestions.automaticSuggestionsEnabled = true
      self.file = file
      self.sink.commit(file, nil, nil)
      self.sink.registerChange()
      self.synchronizeRecoveryEditor()
    }
  }

  private func wireSuggestionRecovery(_ editor: EditorModel) {
    editor.cutSuggestions.onOrphanSelected = { [weak self, weak editor] owner in
      guard let self, let editor, self.editor === editor else { return }
      await self.selectOrphanRecoveryTapped(owner)
    }
    editor.cutSuggestions.onOrphanCancelled = { [weak self] in self?.cancelOrphanRecoveryTapped() }
    let run = editor.cutSuggestions.run
    run.currentOwner = { [weak self, weak editor] in
      guard let self, let editor, self.editor === editor else { return nil }
      return self.recoveryOwner
    }
    run.prepare = { [weak self, weak editor] preparation in
      guard let self, let editor, self.editor === editor else { throw CancellationError() }
      return try await self.prepareSuggestionRecovery(preparation)
    }
    run.onCheckpoint = { [weak self, weak editor] capture in
      guard let self, let editor, self.editor === editor, let owner = self.recoveryOwner else {
        throw CancellationError()
      }
      try self.acceptSuggestionRecovery(capture, owner: owner)
    }
    run.onDiscard = { [weak self, weak editor] in
      guard let self, let editor, self.editor === editor else { throw CancellationError() }
      try await self.discardSuggestionRecovery()
    }
    invalidateSuggestionAttempt = { [weak run] in run?.invalidateAttempt() }
    cancelSuggestionAttempt = { [weak run] in await run?.stopForOwnershipTransition() }
  }

  /// The `ProjectSource` for a completed run. A fresh import builds it from the imported file; a
  /// bundled re-transcribe preserves the existing original-source identity and refreshes only the
  /// canonical audio fields and the plan-derived format fields.
  private func makeProjectSource(
    input: TranscriptionInput, sourceFingerprint: String, editPlan: EditPlan,
    canonicalFingerprint: String, canonicalByteCount: Int
  ) -> ProjectSource {
    switch input {
    case .importedSource(let url):
      return ProjectSource(
        originalFileName: url.lastPathComponent,
        originalPath: url.path,
        originalFingerprint: sourceFingerprint,
        canonicalFingerprint: canonicalFingerprint,
        canonicalByteCount: canonicalByteCount,
        // The `.pie` package stores whole seconds only; floor here so the committed
        // in-memory `ProjectFile` matches what reopening the saved package yields
        // (ProjectPackage precision contract).
        importedAt: Date(timeIntervalSince1970: date.now.timeIntervalSince1970.rounded(.down)),
        sampleRate: editPlan.source.sampleRate,
        channels: editPlan.source.channels,
        durationSamples: editPlan.source.durationSamples)
    case .bundledCanonical(_, var source):
      source.canonicalFingerprint = canonicalFingerprint
      source.canonicalByteCount = canonicalByteCount
      source.sampleRate = editPlan.source.sampleRate
      source.channels = editPlan.source.channels
      source.durationSamples = editPlan.source.durationSamples
      return source
    }
  }

  /// Applies one engine progress event to the on-screen state. Resets the monotonic clamp and
  /// the per-phase timer when the phase moves forward, ignores a late event from an earlier
  /// phase, and clamps the fraction so the bar never jumps backward within a phase.
  private func applyProgress(_ progress: EngineProgress) {
    // Normalize first: a malformed index (e.g. 999-of-3) becomes nil so it can never pin the
    // phase high and make every real later phase look stale.
    let incomingIndex = progress.validPhaseIndex
    if let incoming = incomingIndex, let current = currentPhaseIndex, incoming < current {
      return  // stale event from an earlier phase — keep the newer phase on screen
    }
    if incomingIndex != currentPhaseIndex || progress.phase != currentPhaseName {
      currentPhaseIndex = incomingIndex
      currentPhaseName = progress.phase
      maxFraction = nil
      phaseStartElapsed = elapsedSeconds
    }
    if let fraction = progress.fraction {
      maxFraction = max(maxFraction ?? 0, fraction)
    }
    phase = .transcribing(progress)
  }

  private func resetProgress() {
    maxFraction = nil
    currentPhaseIndex = nil
    currentPhaseName = nil
    phaseStartElapsed = 0
    elapsedSeconds = 0
  }

  private func startTicking() {
    tickTask?.cancel()
    tickTask = Task { [weak self] in
      while !Task.isCancelled {
        guard let self else { return }
        try? await self.clock.sleep(for: .seconds(1))
        guard !Task.isCancelled else { return }
        self.elapsedSeconds += 1
      }
    }
  }

  private func stopTicking() {
    tickTask?.cancel()
    tickTask = nil
  }

  /// Cancel export, stop playback, and let the cancelled render unwind — so a re-import or window
  /// close never leaves stale playback or export work running. The session audio is deliberately
  /// not released here: the document keeps referencing it until the window closes.
  private func tearDownEditor() async {
    recoveryGeneration += 1
    await mastering?.teardown()
    guard let previous = editor else { return }
    // Drop the reference before the awaits: a buffered completion on `previous` (e.g. a late
    // cut-suggestion) that fires while playback/export teardown is suspended would otherwise
    // still satisfy the `self.editor === editor` guard in `wireEditor` and commit stale content.
    editor = nil
    invalidateSuggestionAttempt()
    await cancelSuggestionAttempt()
    previous.cancelClipNaming()
    previous.cancelExportTapped()
    await previous.stopPlaybackTapped()
    await previous.awaitExportTeardown()
  }

  // swiftlint:disable inclusive_language
  private func masteringInputs() -> Result<MasteringSnapshot, MasteringBlocker> {
    guard let editor, let file, let loadedPlan, let audioURL = loadedAudio?.sessionURL else {
      return .failure(.notLoaded)
    }
    guard packageURL != nil else { return .failure(.unsaved) }
    guard !editor.hasUncommittedSliceEdit else { return .failure(.pendingEdit) }
    guard editor.editedTimeline.isValid else { return .failure(.invalidTimeline) }
    return MasteringSnapshotBuilder.build(
      document: editor.documentState, plan: loadedPlan, source: file.source,
      canonicalAudioURL: audioURL)
  }

  private func ensureMastering() {
    guard mastering == nil else { return }
    mastering = withDependencies(from: self) {
      MasteringPageModel(
        host: .init(
          finishTitleEdit: { [weak self] in self?.editor?.finishSliceNameEdit() },
          inputs: { [weak self] in self?.masteringInputs() ?? .failure(.notLoaded) },
          eligibility: { [weak self] in
            self?.editor.map { MasteringEligibilityRule.evaluate($0.documentState) }
          },
          run: { [weak self] in self?.masteringRun },
          packageURL: { [weak self] in self?.packageURL },
          artifact: { [weak self] ref in self?.masteringArtifact(ref) },
          commit: { [weak self] run, staged, expectedID in
            self?.commitMastering(run, staged: staged, expectedRunID: expectedID)
              ?? .failure(.projectNotLoaded)
          },
          stagingError: { [weak self] in self?.masteringStagingError },
          dismiss: { [weak self] in self?.isMasteringSheetPresented = false }))
    }
  }
  // swiftlint:enable inclusive_language

  /// Deletes this window's session copies of the canonical AIFF (derived data, rebuildable by
  /// re-transcribing): the one in use plus any a re-transcribe retired. Only safe once no editor
  /// is playing or rendering from them (`tearDownEditor`) and no save can still need them —
  /// i.e. on window close, after the close-save.
  private func releaseSessionAudio() {
    for url in retiredSessionAudio { canonicalAudioStore.remove(url) }
    retiredSessionAudio = []
    if let url = loadedAudio?.sessionURL { canonicalAudioStore.remove(url) }
  }
}
