import AppKit
import Foundation
import IssueReporting
import ObjectiveC
import SwiftUI
import Synchronization
import UniformTypeIdentifiers

// swiftlint:disable:next inclusive_language
private final class MasteringWrapperLeaseKey: Sendable {}
// swiftlint:disable:next inclusive_language
private let masteringWrapperLeaseKey = MasteringWrapperLeaseKey()

// swiftlint:disable:next inclusive_language
private final class MasteringWrapperLease: Sendable {
  let sources: [StagedMasteringArtifact]
  init(sources: [StagedMasteringArtifact]) { self.sources = sources }
}

// swiftlint:disable:next inclusive_language
private func retainMasteringSources(_ sources: [StagedMasteringArtifact], on wrapper: FileWrapper) {
  let key = Unmanaged.passUnretained(masteringWrapperLeaseKey).toOpaque()
  // `rewriteMetadata` mutates and returns the same `existingFile` it was given, so two saves
  // that land on the same wrapper (an in-flight autosave's disk write racing a later save)
  // attach to the SAME associated-object slot. Whether an earlier save's now-unreferenced
  // source is safe to drop can't be decided here — that depends on whether its disk write has
  // actually finished, which this in-memory tree can't observe — so every source ever leased on
  // this wrapper is kept alive for as long as the wrapper itself is, via `objc_setAssociatedObject`.
  // This is deliberately conservative: it can hold a superseded source a little longer than
  // strictly needed, but it can never drop one an in-flight write still needs (Greptile PR #105:
  // "overlapping saves can lose media"). Only a wrapper that is itself allowed to deallocate
  // (its save durably finished) releases its leased sources.
  let previous =
    (objc_getAssociatedObject(wrapper, key) as? MasteringWrapperLease)?.sources ?? []
  let carried = previous + sources.filter { !previous.contains($0) }
  objc_setAssociatedObject(
    wrapper, key, MasteringWrapperLease(sources: carried),
    .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
}

extension UTType {
  /// The `.pie` project package, exported from Info.plist (spec A2).
  static let pieProject = UTType(exportedAs: "fm.playola.interview-editor.project")
}

enum ProjectDocumentError: Error, Equatable, LocalizedError {
  case nothingToSave
  case missingPackageAudio(cause: String)
  case windowNotReady

  var errorDescription: String? {
    switch self {
    case .nothingToSave: return "Import an audio file before saving the project."
    case .missingPackageAudio(let cause):
      return
        "The project's audio (audio/canonical.aiff) could not be found: \(cause), and the editor "
        + "hasn't loaded its own copy yet. Reopen the project and try again."
    case .windowNotReady: return "The project's window isn't ready to save yet."
    }
  }
}

/// The `ReferenceFileDocument` behind every `.pie` window (spec A2/A3). Deliberately thin: it
/// holds the decoded values, hands them to a `ProjectModel` through a `ProjectDocumentSink`, and
/// turns the model's commits back into a package on save. The document system calls
/// `init(configuration:)`, `snapshot(contentType:)` and `fileWrapper(snapshot:configuration:)`
/// off the main thread (NSDocument saves asynchronously), so the saved values live behind a
/// lock rather than on the main actor.
@MainActor
final class ProjectDocument: ReferenceFileDocument {

  /// Everything a save needs, captured on the main actor and handed to the background write.
  struct Content: Equatable, Sendable {
    var file: ProjectFile
    var plan: EditPlan
    var audio: CanonicalAudioSource
    var recoveryArchive: Data?
    // swiftlint:disable:next inclusive_language
    var masteringStaged: [String: StagedMasteringArtifact] = [:]
    // swiftlint:disable:next inclusive_language
    var masteringStagingError: String?
    // swiftlint:disable inclusive_language
    /// Set when this project was opened with a schema-3 mastering manifest that failed to
    /// decode. Ordinary saves must leave any `mastering/` package directory untouched rather
    /// than reconciling it against the resulting `nil` run and deleting it.
    var masteringManifestCorrupt = false
    /// The on-disk `mastering/` file names found at open when `masteringManifestCorrupt` is set.
    /// A corrupt manifest has no decoded `run` to check `masteringStaged` against, so this is the
    /// only record of what must survive a fresh-tree save — `encode`'s `strictMissing` check
    /// compares `masteringStaged`'s keys against this set rather than silently writing through
    /// whatever happened to stage successfully.
    var masteringCorruptExpectedNames: Set<String> = []
    /// Why staging an artifact failed, by file name, so a save that later finds it missing can
    /// say why instead of only that it is missing.
    var masteringStagingFailures: [String: String] = [:]
    // swiftlint:enable inclusive_language
  }

  /// The value `snapshot` hands to `fileWrapper`: the content to write plus the edit
  /// generation it reflects. Carrying the generation on the snapshot (rather than through
  /// shared document state) keeps overlapping save pipelines honest — a completing save can
  /// only ever clear the indicator up to the generation it actually wrote.
  struct Snapshot: Sendable {
    var content: Content
    var editGeneration: Int
  }

  nonisolated static var readableContentTypes: [UTType] { [.pieProject] }

  /// `nil` for an untitled window until its first transcription commits. Written by main-actor
  /// commits, read by the document system's background save; the lock keeps both honest.
  nonisolated var content: Content? {
    get { latest.withLock { $0 } }
    set { latest.withLock { $0 = newValue } }
  }
  private nonisolated let latest = Mutex<Content?>(nil)
  /// The window's undo manager, supplied by `ProjectHostView` from the SwiftUI environment. It is
  /// the document system's own manager, so one registered action marks the document edited and
  /// schedules autosave (spec A7).
  weak var undoManager: UndoManager?

  /// The window's autosave indicator, supplied by `ProjectHostView`. `registerChange` marks it
  /// edited and the completed save pipeline clears it; `nil` outside a live window (e.g. codec
  /// tests) leaves the seams as no-ops.
  weak var saveStatus: SaveStatus?
  /// Bumped on the main actor for every dirtying change and read off the main actor by the save
  /// pipeline, so the generation a save captures is comparable to the latest edit.
  private nonisolated let editGeneration = Mutex(0)
  // swiftlint:disable:next inclusive_language
  private nonisolated static let masteringWriteLock = NSLock()

  /// What a window opened from the sourcetape queue (or its Import Local Audio File…) starts
  /// with. `nil` for File ▸ New and for every opened package.
  nonisolated let launchRequest: DocumentLaunchRequest?
  /// Set while a programmatic managed Save As is in flight: that save's completion handler, not
  /// the wrapper build, reports saved/failed, because the disk write can fail after the wrapper
  /// is built.
  private nonisolated let managedSaveInFlight = Mutex(false)

  nonisolated convenience init() {
    self.init(launchRequest: nil)
  }

  nonisolated init(launchRequest: DocumentLaunchRequest?) {
    self.launchRequest = launchRequest
  }

  nonisolated convenience init(configuration: ReadConfiguration) throws {
    try self.init(reading: configuration.file)
  }

  /// Decodes a package tree and checks the bundled audio's byte count against `project.json`
  /// (spec A4). A mismatch fails the open with the document system's alert (spec A9).
  ///
  /// Every referenced mastering artifact gets its own owned session copy here, on the same
  /// `FileManager.copyItem` path `CanonicalAudioStore` already relies on — APFS clones rather
  /// than duplicates the bytes, so this costs no real disk space. Without a stable session owner
  /// from the moment of open, a later Save As / Duplicate that never touches the mastering sheet
  /// (so `commitMastering` never runs) would have no source to copy from once `existingFile` is
  /// nil — e.g. the source package was moved/deleted, or the document system's write
  /// configuration otherwise carries no existing file (Greptile PR #105: "fresh-tree saves lack
  /// mastering media"). `decode` only keeps refs already `healed` against on-disk children, so
  /// staging here can never manufacture an owner for media that isn't actually present and
  /// byte-correct. A per-artifact staging failure is left for `reconcileMastering`'s own
  /// `strictMissing` check to report; it never fails the open itself (missing/corrupt derived
  /// media must not make the underlying interview unopenable).
  nonisolated convenience init(reading root: FileWrapper) throws {
    let decoded = try ProjectPackage.decode(root)
    try ProjectPackage.verifyAudio(decoded.audioWrapper, against: decoded.file.source)
    var stagingFailures: [String: String] = [:]
    let (staged, corruptExpectedNames) = Self.stageReferencedMasteringMedia(
      for: decoded.file.masteringRun, manifestCorrupt: decoded.masteringManifestCorrupt, from: root,
      failures: &stagingFailures)
    self.init(
      file: decoded.file, plan: decoded.plan, recoveryArchive: decoded.recoveryArchive,
      masteringStaged: staged, masteringManifestCorrupt: decoded.masteringManifestCorrupt,
      masteringCorruptExpectedNames: corruptExpectedNames,
      masteringStagingFailures: stagingFailures)
  }

  private nonisolated init(
    file: ProjectFile, plan: EditPlan, recoveryArchive: Data?,
    // swiftlint:disable:next inclusive_language
    masteringStaged: [String: StagedMasteringArtifact],
    // swiftlint:disable:next inclusive_language
    masteringManifestCorrupt: Bool,
    // swiftlint:disable:next inclusive_language
    masteringCorruptExpectedNames: Set<String>,
    // swiftlint:disable:next inclusive_language
    masteringStagingFailures: [String: String]
  ) {
    launchRequest = nil
    content = Content(
      file: file, plan: plan, audio: .packageChild(sessionCopy: nil),
      recoveryArchive: recoveryArchive, masteringStaged: masteringStaged,
      masteringManifestCorrupt: masteringManifestCorrupt,
      masteringCorruptExpectedNames: masteringCorruptExpectedNames,
      masteringStagingFailures: masteringStagingFailures)
  }

  // swiftlint:disable inclusive_language
  /// Stages the referenced media at open so a later fresh-tree save always has a source, even
  /// with no `existingFile` to self-heal from (Greptile PR #105: "fresh-tree saves lack
  /// mastering media"). A corrupt manifest has no `run` to enumerate referenced artifacts from,
  /// so every file actually present in `mastering/` is staged instead — otherwise a Save As /
  /// Duplicate of a corrupt-manifest project would have no source and silently drop its still
  /// intact media (CodeRabbit PR #105: "fresh-tree save loses corrupt-manifest media"). The
  /// returned expected-name set records every on-disk file found in the corrupt case, so a save
  /// can tell a dropped staging attempt (Codex PR #105 follow-up) from "there was only ever one
  /// file" — `staged`'s keys alone can't distinguish those.
  private nonisolated static func stageReferencedMasteringMedia(
    for run: MasteringRun?, manifestCorrupt: Bool, from root: FileWrapper,
    failures: inout [String: String]
  ) -> (staged: [String: StagedMasteringArtifact], corruptExpectedNames: Set<String>) {
    // swiftlint:enable inclusive_language
    // swiftlint:disable:next inclusive_language
    let masteringChildren = root.fileWrappers?["mastering"]?.fileWrappers ?? [:]
    var staged: [String: StagedMasteringArtifact] = [:]
    if manifestCorrupt {
      var expected: Set<String> = []
      for (name, wrapper) in masteringChildren where wrapper.isRegularFile {
        expected.insert(name)
        staged[name] = stageRecordingFailure(wrapper, name, failures: &failures)
      }
      return (staged, expected)
    }
    for ref in run?.referencedArtifacts ?? [] {
      guard let wrapper = masteringChildren[ref.fileName] else { continue }
      staged[ref.fileName] = stageRecordingFailure(wrapper, ref.fileName, failures: &failures)
    }
    return (staged, [])
  }

  // swiftlint:disable inclusive_language
  /// Fills in any referenced artifact `staged` is missing, using `existingFile`'s own package
  /// children as the source — the self-heal for a fresh-tree save (Save As / Duplicate, or a
  /// re-transcribe that can't reuse the existing audio child) whose mastering media was never
  /// staged because it was intact and untouched since open. Best-effort: a staging failure here
  /// is left for `reconcileMastering`'s own `strictMissing` check to report.
  private nonisolated static func stagingMasteringMedia(
    _ staged: [String: StagedMasteringArtifact], for run: MasteringRun?,
    from existingFile: FileWrapper?, failures: inout [String: String]
  ) throws -> [String: StagedMasteringArtifact] {
    // swiftlint:enable inclusive_language
    guard let existingFile else { return staged }
    var staged = staged
    // swiftlint:disable:next inclusive_language
    let masteringChildren = existingFile.fileWrappers?["mastering"]?.fileWrappers ?? [:]
    for ref in run?.referencedArtifacts ?? [] where staged[ref.fileName] == nil {
      guard let wrapper = masteringChildren[ref.fileName] else { continue }
      staged[ref.fileName] = stageRecordingFailure(wrapper, ref.fileName, failures: &failures)
    }
    return staged
  }

  /// Best-effort staging: a failure leaves the artifact unstaged, exactly as before, but its
  /// cause is logged and kept so a save that then can't find the file reports why.
  private nonisolated static func stageRecordingFailure(
    _ wrapper: FileWrapper, _ name: String, failures: inout [String: String]
  ) -> StagedMasteringArtifact? {
    do {
      return try stageMasteringWrapper(wrapper, name)
    } catch {
      AppLog.document.error(
        """
        Couldn't stage mastering file \(name, privacy: .public): \
        \(error.localizedDescription, privacy: .public)
        """)
      failures[name] = error.localizedDescription
      return nil
    }
  }

  // swiftlint:disable:next inclusive_language
  private nonisolated static func stageMasteringWrapper(_ wrapper: FileWrapper, _ name: String)
    throws -> StagedMasteringArtifact
  {
    let work = try MasteringStagingStore.makeWorkDirectory()
    defer { MasteringStagingStore.removeDirectory(work) }
    let target = work.appendingPathComponent(name)
    try wrapper.write(to: target, options: [], originalContentsURL: nil)
    return try MasteringStagingStore.adopt(target, as: name)
  }

  nonisolated func snapshot(contentType: UTType) throws -> Snapshot {
    // Read the generation BEFORE the content (they live behind separate locks). This keeps the
    // captured generation older-or-equal to the content actually written, so a completing save
    // can never report a generation newer than what it wrote — the indicator errs toward
    // "Saving…" and never falsely clears to "Saved" if an edit lands mid-snapshot.
    let generation = editGeneration.withLock { $0 }
    guard let content else { throw ProjectDocumentError.nothingToSave }
    return Snapshot(content: content, editGeneration: generation)
  }

  nonisolated func fileWrapper(snapshot: Snapshot, configuration: WriteConfiguration) throws
    -> FileWrapper
  {
    try buildSaveWrapper(snapshot: snapshot, existingFile: configuration.existingFile)
  }

  /// Builds the package for one save and reports the outcome to the indicator: a successfully
  /// built package clears it up to the generation this save wrote; a thrown error marks it
  /// failed before rethrowing. During a managed Save As the save's own completion reports
  /// instead (`finishManagedSave`).
  nonisolated func buildSaveWrapper(snapshot: Snapshot, existingFile: FileWrapper?) throws
    -> FileWrapper
  {
    let generation = snapshot.editGeneration
    let reportsOutcome = !managedSaveInFlight.withLock { $0 }
    do {
      let wrapper = try Self.makeFileWrapper(snapshot: snapshot.content, existingFile: existingFile)
      if reportsOutcome {
        Task { @MainActor [weak self] in self?.saveStatus?.markSaved(upToGeneration: generation) }
      }
      return wrapper
    } catch {
      AppLog.document.error(
        "Couldn't build the project package: \(error.localizedDescription, privacy: .public)")
      if reportsOutcome {
        Task { @MainActor [weak self] in self?.saveStatus?.markFailed(generation: generation) }
      }
      throw error
    }
  }

  // MARK: - Managed save

  /// Starts a managed Save As: from now until `finishManagedSave`, the wrapper build leaves the
  /// indicator alone. Returns the edit generation the save covers.
  func beginManagedSave() -> Int {
    managedSaveInFlight.withLock { $0 = true }
    return editGeneration.withLock { $0 }
  }

  /// Reports a managed Save As's real outcome — the disk write included.
  func finishManagedSave(generation: Int, error: (any Error)?) {
    managedSaveInFlight.withLock { $0 = false }
    if error == nil {
      saveStatus?.markSaved(upToGeneration: generation)
    } else {
      saveStatus?.markFailed(generation: generation)
    }
  }

  /// Performs the programmatic Save As to the managed location. Installed by the window's
  /// `DocumentWindowBridge`, which owns the backing `NSDocument`; `nil` until the window exists.
  var managedSaver: (@MainActor (URL) async throws -> Void)?

  /// Builds the package to write. Audio unchanged since the read reuses the on-disk package's
  /// own child wrapper so the AIFF is never re-serialized (spec A5); a save with nothing to reuse
  /// (Save As / Duplicate) falls back to the hydrated session copy, and freshly transcribed audio
  /// is wrapped lazily from the session store. Every path is refused when the audio's size no
  /// longer matches the recorded byte count, so a package can never be written whose
  /// `project.json` disagrees with its audio.
  nonisolated static func makeFileWrapper(snapshot: Content, existingFile: FileWrapper?) throws
    -> FileWrapper
  {
    masteringWriteLock.lock()
    defer { masteringWriteLock.unlock() }
    let audio: FileWrapper
    switch snapshot.audio {
    case .packageChild(let sessionCopy):
      if let existingFile,
        let existing = existingFile.fileWrappers?["audio"]?.fileWrappers?["canonical.aiff"],
        existing.isRegularFile
      {
        try ProjectPackage.verifyAudio(existing, against: snapshot.file.source)
        let wrapper = try ProjectPackage.rewriteMetadata(
          in: existingFile, file: snapshot.file, plan: snapshot.plan,
          recoveryArchive: snapshot.recoveryArchive, masteringStaged: snapshot.masteringStaged,
          strictMissing: true, preserveMasteringWhenAbsent: snapshot.masteringManifestCorrupt,
          stagingFailures: snapshot.masteringStagingFailures)
        retainMasteringSources(Array(snapshot.masteringStaged.values), on: wrapper)
        return wrapper
      }
      guard let sessionCopy else {
        throw ProjectDocumentError.missingPackageAudio(
          cause: missingPackageAudioCause(in: existingFile))
      }
      audio = try sessionAudioWrapper(at: sessionCopy, source: snapshot.file.source)
    case .sessionFile(let url):
      audio = try sessionAudioWrapper(at: url, source: snapshot.file.source)
      if let existingFile {
        let wrapper = try ProjectPackage.rewriteMetadata(
          in: existingFile, file: snapshot.file, plan: snapshot.plan,
          recoveryArchive: snapshot.recoveryArchive, masteringStaged: snapshot.masteringStaged,
          strictMissing: true, preserveMasteringWhenAbsent: snapshot.masteringManifestCorrupt,
          stagingFailures: snapshot.masteringStagingFailures)
        ProjectPackage.replaceAudio(in: wrapper, with: audio)
        retainMasteringSources(Array(snapshot.masteringStaged.values), on: wrapper)
        return wrapper
      }
    }
    // `encode` always builds a fresh tree (no `existing` children to reuse), so every referenced
    // artifact must come from the staged cache here. `masteringStaged` is only populated lazily
    // (spec/plan: opening a project must not eagerly duplicate intact on-disk media into Caches),
    // so a Save As / Duplicate of a project whose mastering media was never touched this session
    // self-heals by staging on demand from `existingFile`'s own package children.
    var stagingFailures = snapshot.masteringStagingFailures
    // swiftlint:disable:next inclusive_language
    let masteringStaged = try Self.stagingMasteringMedia(
      snapshot.masteringStaged, for: snapshot.file.masteringRun, from: existingFile,
      failures: &stagingFailures)
    let wrapper = try ProjectPackage.encode(
      file: snapshot.file, plan: snapshot.plan, audio: audio,
      recoveryArchive: snapshot.recoveryArchive, masteringStaged: masteringStaged,
      strictMissing: true, preserveMasteringWhenAbsent: snapshot.masteringManifestCorrupt,
      corruptExpectedNames: snapshot.masteringCorruptExpectedNames,
      stagingFailures: stagingFailures)
    retainMasteringSources(Array(masteringStaged.values), on: wrapper)
    return wrapper
  }

  private nonisolated static func missingPackageAudioCause(in existingFile: FileWrapper?) -> String
  {
    guard let existingFile else { return "there is no saved copy of the project to read it from" }
    guard existingFile.fileWrappers?["audio"]?.fileWrappers?["canonical.aiff"] != nil else {
      return "the saved project has no audio file"
    }
    return "the saved project's audio is not a regular file"
  }

  private nonisolated static func sessionAudioWrapper(at url: URL, source: ProjectSource) throws
    -> FileWrapper
  {
    let size: Int?
    do {
      size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    } catch {
      throw ProjectPackageError.audioMismatch(
        expectedByteCount: source.canonicalByteCount, actualByteCount: nil,
        readError: error.localizedDescription)
    }
    guard let size, size == source.canonicalByteCount else {
      throw ProjectPackageError.audioMismatch(
        expectedByteCount: source.canonicalByteCount, actualByteCount: size, readError: nil)
    }
    return try FileWrapper(url: url, options: [])
  }

  // MARK: - Model seam

  /// The sink a `ProjectModel` writes through: commits update the stored values; a registered
  /// change becomes one `UndoManager` action so NSDocument goes dirty and autosaves. The editor's
  /// own value-snapshot `UndoStack` stays the real undo history; this action is only the
  /// dirtiness signal (spec A7).
  var sink: ProjectDocumentSink {
    ProjectDocumentSink(
      commit: { [weak self] file, plan, audio in self?.commit(file, plan: plan, audio: audio) },
      commitRecovery: { [weak self] file, archive in self?.commitRecovery(file, archive: archive) },
      commitMastering: { [weak self] file, staged in self?.commitMastering(file, staged: staged) },
      registerChange: { [weak self] in self?.registerChange() },
      saveToManagedURL: { [weak self] url in
        guard let saver = self?.managedSaver else { throw ProjectDocumentError.windowNotReady }
        try await saver(url)
      })
  }

  func registerChange() {
    let generation = editGeneration.withLock {
      $0 += 1
      return $0
    }
    saveStatus?.markEdited(generation: generation)
    guard let undoManager else { return }
    undoManager.levelsOfUndo = 1
    undoManager.registerUndo(withTarget: self) { _ in }
    // NSUndoManager closes the implicit per-event group (which is what marks the document
    // edited) only when AppKit finishes dispatching an event. A change committed from a task
    // continuation would otherwise stay in an open group, and the window clean, until the next
    // mouse or key event; a no-op event closes it now.
    if let nudge = NSEvent.otherEvent(
      with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
      context: nil, subtype: 0, data1: 0, data2: 0)
    {
      NSApp?.postEvent(nudge, atStart: false)
    }
  }

  private func commitRecovery(_ file: ProjectFile, archive: Data?) {
    latest.withLock { content in
      guard content != nil else { return }
      content?.file = file
      content?.recoveryArchive = archive
    }
  }

  // swiftlint:disable:next inclusive_language
  private func commitMastering(_ file: ProjectFile, staged: [String: StagedMasteringArtifact]) {
    latest.withLock { content in
      guard content != nil else { return }
      content?.file = file
      content?.masteringStaged = staged
      if file.masteringRun?.referencedArtifacts.allSatisfy({ staged[$0.fileName] != nil }) ?? true {
        content?.masteringStagingError = nil
      }
    }
  }

  private func commit(_ file: ProjectFile, plan: EditPlan?, audio: CanonicalAudioSource?) {
    if var content {
      content.file = file
      if let plan { content.plan = plan }
      if let audio { content.audio = audio }
      self.content = content
    } else {
      guard let plan, let audio else {
        reportIssue("First commit to an empty project must carry a plan and audio")
        return
      }
      content = Content(file: file, plan: plan, audio: audio)
    }
  }
}
