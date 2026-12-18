import Foundation

/// Errors decoding or validating a `.pie` package's `FileWrapper` tree (spec A2). The
/// descriptions are what the document system's open/save alert shows (spec A9).
enum ProjectPackageError: Error, Equatable, LocalizedError {
  case missingProjectJSON
  case missingPlanJSON
  case missingAudio
  case unsupportedSchema(Int)
  case unreadableFile(name: String, detail: String)
  case audioMismatch(expectedByteCount: Int, actualByteCount: Int?, readError: String?)
  case malformedRecoveryArchive

  var errorDescription: String? {
    switch self {
    case .missingProjectJSON: return "The project is missing its project.json."
    case .missingPlanJSON: return "The project is missing its plan.json."
    case .missingAudio: return "The project is missing its bundled audio (audio/canonical.aiff)."
    case .unsupportedSchema(let version):
      if version > ProjectFile.maximumReadableSchemaVersion {
        return "This project (format \(version)) was saved by a newer version of the app."
      }
      return "This project uses an unsupported format version (\(version))."
    case .unreadableFile(let name, let detail):
      return "The project's \(name) couldn't be read: \(detail)."
    case .audioMismatch(let expected, let actual?, _):
      return
        "The project's bundled audio does not match the project: it is \(actual) bytes, but the "
        + "project expects \(expected)."
    case .audioMismatch(_, nil, let readError?):
      return
        "The project's bundled audio does not match the project: its size couldn't be read. "
        + readError
    case .audioMismatch(_, nil, nil):
      return "The project's bundled audio does not match the project: its size couldn't be read."
    case .malformedRecoveryArchive:
      return "The project's suggestion recovery archive is not a regular file."
    }
  }

  /// NSDocument supplies its own “could not be opened” headline. Put the actual
  /// package error in the failure reason so AppKit preserves it in the alert body.
  var failureReason: String? { errorDescription }

  var recoverySuggestion: String? {
    switch self {
    case .unsupportedSchema(let version) where version > ProjectFile.maximumReadableSchemaVersion:
      return
        "Open this project with the version of the app that last saved it, or a newer version."
    case .unreadableFile:
      return
        "The project may have been changed or damaged outside the app. Restore it from a backup, "
        + "or import the original audio into a new project."
    default:
      return nil
    }
  }

}

/// The three pieces decoded from a `.pie` package: the small project file, the
/// engine's plan verbatim, and the still-wrapped canonical audio (never re-serialized).
struct DecodedPackage {
  var file: ProjectFile
  var plan: EditPlan
  var audioWrapper: FileWrapper
  var recoveryArchive: Data?
  // swiftlint:disable inclusive_language
  /// True when the project recorded a mastering run but its JSON failed to decode — distinct
  /// from a project that never had a run. Any `mastering/` media on disk may still be
  /// intact; a save must leave it alone rather than reconciling against a `nil` run and
  /// deleting it (spec: never silently drop the manifest while orphaning media).
  var masteringManifestCorrupt = false
  // swiftlint:enable inclusive_language
}

/// Encodes and decodes a `.pie` package's directory `FileWrapper` tree
/// (`project.json`, `plan.json`, `audio/canonical.aiff`) without touching real
/// disk, so both the document type and its tests can operate on the same codec
/// (spec A2).
enum ProjectPackage {
  /// The coder for `project.json`. An explicit ISO-8601 `Date` strategy keeps
  /// `importedAt` unambiguous and human-legible on disk — Foundation's default
  /// `Date` coding is seconds-since-2001, which silently misreads a Unix-looking
  /// timestamp by decades. `plan.json` keeps its own engine-defined coding and is
  /// never routed through here (spec A2/A4).
  ///
  /// Precision contract: this format carries **whole seconds only** (no fractional
  /// seconds). `importedAt` is import-provenance metadata where sub-second precision
  /// is meaningless, so an in-memory `Date()`'s fractional part is dropped on encode
  /// and does not survive a round trip. `verifyAudio`'s test suite pins this
  /// normalization. Whoever constructs `ProjectSource` at import time should floor
  /// `importedAt` to whole seconds so the in-memory value matches what reopening the
  /// package yields.
  static func projectEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    return encoder
  }

  static func projectDecoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }

  /// Just enough of `project.json` to gate on the schema version before decoding the
  /// full, version-specific payload, plus whether a mastering manifest was written at all —
  /// `ProjectFile`'s decoder turns an undecodable manifest into `nil`, so only the raw key
  /// tells a corrupt manifest apart from a project that never had one.
  private struct SchemaProbe: Decodable {
    let schemaVersion: Int
    let hasRunManifest: Bool

    private enum CodingKeys: String, CodingKey {
      // swiftlint:disable:next inclusive_language
      case schemaVersion, masteringRun
    }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
      hasRunManifest =
        try container.contains(.masteringRun) && !container.decodeNil(forKey: .masteringRun)
    }
  }

  /// The lightest read of a `project.json`: the schema gate and the Playola link only.
  private struct PlayolaLinkProbe: Decodable {
    let playolaLink: PlayolaTapeLink?
  }

  /// Reads the Playola sourcetape link from the `.pie` package at `url` without loading its
  /// audio or plan. `nil` when the project was imported locally. Throws when the package has no
  /// readable `project.json` or was saved in a format this build can't read.
  static func readPlayolaLink(at url: URL) throws -> PlayolaTapeLink? {
    let projectURL = url.appending(component: "project.json", directoryHint: .notDirectory)
    let data: Data
    do {
      data = try Data(contentsOf: projectURL)
    } catch {
      throw ProjectPackageError.missingProjectJSON
    }
    let probe = try decodeJSON(SchemaProbe.self, from: data, file: "project.json")
    guard (1...ProjectFile.maximumReadableSchemaVersion).contains(probe.schemaVersion) else {
      throw ProjectPackageError.unsupportedSchema(probe.schemaVersion)
    }
    return try decodeJSON(
      PlayolaLinkProbe.self, from: data, file: "project.json", using: projectDecoder()
    ).playolaLink
  }

  static func decode(_ root: FileWrapper) throws -> DecodedPackage {
    guard let projectData = root.fileWrappers?["project.json"]?.regularFileContents else {
      throw ProjectPackageError.missingProjectJSON
    }
    // Gate on the schema version first, so a newer or malformed file whose fields no
    // longer match the v1 shape fails with a clear `unsupportedSchema` instead of an
    // opaque `DecodingError`. Only versions in `1...current` are accepted; 0, negative,
    // and future versions are all refused (spec A8).
    let probe = try decodeJSON(SchemaProbe.self, from: projectData, file: "project.json")
    guard (1...ProjectFile.maximumReadableSchemaVersion).contains(probe.schemaVersion) else {
      throw ProjectPackageError.unsupportedSchema(probe.schemaVersion)
    }
    var file = try decodeJSON(
      ProjectFile.self, from: projectData, file: "project.json", using: projectDecoder())
    var manifestCorrupt = false
    if probe.schemaVersion < 3 {
      file.masteringRun = nil
    } else if let run = file.masteringRun {
      let children = root.fileWrappers?["mastering"]?.fileWrappers ?? [:]
      file.masteringRun = run.healed(available: children.compactMapValues(masteringSize))
    } else {
      manifestCorrupt = isRunManifestCorrupt(
        schemaVersion: probe.schemaVersion, hasManifest: probe.hasRunManifest, in: root)
    }

    guard let planData = root.fileWrappers?["plan.json"]?.regularFileContents else {
      throw ProjectPackageError.missingPlanJSON
    }
    let plan = try decodeJSON(EditPlan.self, from: planData, file: "plan.json")

    guard let audioWrapper = root.fileWrappers?["audio"]?.fileWrappers?["canonical.aiff"],
      audioWrapper.isRegularFile
    else {
      throw ProjectPackageError.missingAudio
    }

    if let archive = root.fileWrappers?["suggestion-recovery.json"], !archive.isRegularFile {
      throw ProjectPackageError.malformedRecoveryArchive
    }
    return DecodedPackage(
      file: file, plan: plan, audioWrapper: audioWrapper,
      recoveryArchive: root.fileWrappers?["suggestion-recovery.json"]?.regularFileContents,
      masteringManifestCorrupt: manifestCorrupt)
  }

  /// Whether a project whose mastering run decoded as `nil` actually lost a manifest, so a save
  /// must leave its `mastering/` media alone. True when the manifest was written but failed to
  /// decode; when schema 3 has no run (v3 only ever saved with one); or when a v4+ project with
  /// no run still carries `mastering/` media — what a save after a corrupt-manifest open leaves
  /// behind, since it preserves the media but can't re-write the manifest. A v4 project with no
  /// run and no media is clean: with nothing to preserve, the flag has nothing left to protect.
  private static func isRunManifestCorrupt(
    schemaVersion: Int, hasManifest: Bool, in root: FileWrapper
  ) -> Bool {
    if hasManifest || schemaVersion == 3 { return true }
    guard let directory = root.fileWrappers?["mastering"], directory.isDirectory else {
      return false
    }
    return (directory.fileWrappers ?? [:]).values.contains { $0.isRegularFile }
  }

  private static func decodeJSON<T: Decodable>(
    _ type: T.Type, from data: Data, file name: String, using decoder: JSONDecoder = JSONDecoder()
  ) throws -> T {
    do {
      return try decoder.decode(type, from: data)
    } catch {
      throw ProjectPackageError.unreadableFile(name: name, detail: decodeFailureDetail(error))
    }
  }

  /// Where and how a JSON decode failed — the coding path and the kind of problem — without
  /// echoing any decoded value, since those can carry transcript text.
  static func decodeFailureDetail(_ error: any Error) -> String {
    guard let error = error as? DecodingError else { return error.localizedDescription }
    switch error {
    case .keyNotFound(let key, let context):
      return "missing \"\(key.stringValue)\"" + location(context.codingPath)
    case .valueNotFound(_, let context):
      return "missing value" + location(context.codingPath)
    case .typeMismatch(let type, let context):
      return "expected \(type)" + location(context.codingPath)
    case .dataCorrupted(let context) where context.codingPath.isEmpty:
      return "not valid JSON"
    case .dataCorrupted(let context):
      return "invalid value" + location(context.codingPath)
    @unknown default:
      return "unreadable data"
    }
  }

  private static func location(_ path: [any CodingKey]) -> String {
    guard !path.isEmpty else { return "" }
    var text = ""
    for key in path {
      if let index = key.intValue {
        text += "[\(index)]"
      } else {
        text += text.isEmpty ? key.stringValue : ".\(key.stringValue)"
      }
    }
    return " at \(text)"
  }

  static func encode(
    file: ProjectFile, plan: EditPlan, audio: FileWrapper, recoveryArchive: Data? = nil,
    // swiftlint:disable:next inclusive_language
    masteringStaged: [String: StagedMasteringArtifact] = [:], strictMissing: Bool = false,
    // swiftlint:disable:next inclusive_language
    preserveMasteringWhenAbsent: Bool = false, corruptExpectedNames: Set<String> = [],
    stagingFailures: [String: String] = [:]
  ) throws -> FileWrapper {
    audio.preferredFilename = "canonical.aiff"
    let audioDirWrapper = FileWrapper(directoryWithFileWrappers: ["canonical.aiff": audio])
    audioDirWrapper.preferredFilename = "audio"

    var children: [String: FileWrapper] = [
      "plan.json": try metadataWrapper(plan),
      "audio": audioDirWrapper,
    ]
    if let recoveryArchive {
      children["suggestion-recovery.json"] = FileWrapper(regularFileWithContents: recoveryArchive)
    }
    let root = FileWrapper(directoryWithFileWrappers: children)
    var file = file
    file.masteringRun = try reconcileMastering(
      in: root, run: file.masteringRun,
      staged: masteringStaged, strictMissing: strictMissing,
      preserveExistingWhenAbsent: preserveMasteringWhenAbsent,
      corruptExpectedNames: corruptExpectedNames, stagingFailures: stagingFailures)
    // Every save writes the current schema. A corrupt-manifest save carries its `mastering/`
    // media over with no run, and `decode` re-derives the corrupt flag from exactly that
    // (a v4 project with no run but `mastering/` media), so the media stays protected.
    file.schemaVersion = ProjectFile.currentSchemaVersion
    let metadata = try metadataWrapper(file)
    metadata.preferredFilename = "project.json"
    root.addFileWrapper(metadata)
    return root
  }

  static func replaceAudio(in root: FileWrapper, with audio: FileWrapper) {
    audio.preferredFilename = "canonical.aiff"
    if let directory = root.fileWrappers?["audio"], directory.isDirectory {
      if let old = directory.fileWrappers?["canonical.aiff"] { directory.removeFileWrapper(old) }
      directory.addFileWrapper(audio)
    } else {
      if let old = root.fileWrappers?["audio"] { root.removeFileWrapper(old) }
      let directory = FileWrapper(directoryWithFileWrappers: ["canonical.aiff": audio])
      directory.preferredFilename = "audio"
      root.addFileWrapper(directory)
    }
  }

  /// Rewrites `project.json` and `plan.json` inside an on-disk package's root wrapper and
  /// returns that same root. The `audio` child is left untouched — it stays parented to the
  /// existing tree (moving a read-from-disk child into a new tree trips `FileWrapper`'s
  /// parent bookkeeping), and NSDocument sees it as unchanged so a save never re-copies the
  /// AIFF.
  static func rewriteMetadata(
    in root: FileWrapper, file: ProjectFile, plan: EditPlan, recoveryArchive: Data? = nil,
    // swiftlint:disable:next inclusive_language
    masteringStaged: [String: StagedMasteringArtifact] = [:], strictMissing: Bool = false,
    // swiftlint:disable:next inclusive_language
    preserveMasteringWhenAbsent: Bool = false, stagingFailures: [String: String] = [:]
  ) throws
    -> FileWrapper
  {
    var file = file
    file.masteringRun = try reconcileMastering(
      in: root, run: file.masteringRun,
      staged: masteringStaged, strictMissing: strictMissing,
      preserveExistingWhenAbsent: preserveMasteringWhenAbsent, stagingFailures: stagingFailures)
    // Every save writes the current schema. A corrupt-manifest save carries its `mastering/`
    // media over with no run, and `decode` re-derives the corrupt flag from exactly that
    // (a v4 project with no run but `mastering/` media), so the media stays protected.
    file.schemaVersion = ProjectFile.currentSchemaVersion
    let project = try metadataWrapper(file)
    let planWrapper = try metadataWrapper(plan)
    for name in ["project.json", "plan.json", "suggestion-recovery.json"] {
      if let stale = root.fileWrappers?[name] { root.removeFileWrapper(stale) }
    }
    project.preferredFilename = "project.json"
    planWrapper.preferredFilename = "plan.json"
    root.addFileWrapper(project)
    root.addFileWrapper(planWrapper)
    if let recoveryArchive {
      let archive = FileWrapper(regularFileWithContents: recoveryArchive)
      archive.preferredFilename = "suggestion-recovery.json"
      root.addFileWrapper(archive)
    }
    return root
  }

  // swiftlint:disable:next inclusive_language
  enum MasteringReconcileError: Error, Equatable, LocalizedError {
    case missingArtifact(String, cause: String)

    var errorDescription: String? {
      switch self {
      case .missingArtifact(let name, let cause):
        let cause = cause.hasSuffix(".") ? cause : cause + "."
        return
          "Couldn't copy the mastering file \(name) into this project. \(cause) The original "
          + "project is unchanged. Reopen the project or prepare that part again."
      }
    }
  }

  // swiftlint:disable:next inclusive_language
  static func reconcileMastering(
    in root: FileWrapper, run: MasteringRun?, staged: [String: StagedMasteringArtifact],
    strictMissing: Bool = false,
    preserveExistingWhenAbsent: Bool = false, corruptExpectedNames: Set<String> = [],
    stagingFailures: [String: String] = [:]
  ) throws -> MasteringRun? {
    // A corrupt manifest decodes as `run == nil` indistinguishably from "never had a run."
    // When the caller knows this save follows a corrupt-manifest open, leave any on-disk
    // `mastering/` directory untouched rather than reconciling it away as orphaned.
    if run == nil, preserveExistingWhenAbsent {
      if root.fileWrappers?["mastering"] == nil {
        try addStagedMasteringDirectory(
          staged, to: root, expectedNames: strictMissing ? corruptExpectedNames : [],
          stagingFailures: stagingFailures)
      }
      return nil
    }
    let existingDirectory = root.fileWrappers?["mastering"]
    let existing =
      existingDirectory?.isDirectory == true ? existingDirectory?.fileWrappers ?? [:] : [:]
    let available = try availableMasteringArtifacts(
      for: run, existing: existing, staged: staged, strictMissing: strictMissing,
      stagingFailures: stagingFailures)
    let healed = run?.healed(available: available.compactMapValues(masteringSize))
    let retainedNames = Set(healed?.referencedArtifacts.map(\.fileName) ?? [])
    if retainedNames.isEmpty {
      if let existingDirectory { root.removeFileWrapper(existingDirectory) }
    } else if let existingDirectory, existingDirectory.isDirectory {
      for (name, child) in existing
      where !retainedNames.contains(name)
        || available[name] !== child
      {
        existingDirectory.removeFileWrapper(child)
      }
      for (name, child) in available
      where retainedNames.contains(name)
        && existingDirectory.fileWrappers?[name] == nil
      {
        child.preferredFilename = name
        existingDirectory.addFileWrapper(child)
      }
    } else {
      if let existingDirectory { root.removeFileWrapper(existingDirectory) }
      let wrappers = available.filter { retainedNames.contains($0.key) }
      let directory = FileWrapper(directoryWithFileWrappers: wrappers)
      directory.preferredFilename = "mastering"
      root.addFileWrapper(directory)
    }
    return healed
  }

  // swiftlint:disable inclusive_language
  /// Writes every `staged` file into a fresh `mastering/` child of `root`. Used only for a
  /// corrupt-manifest save whose `root` has no `mastering/` directory of its own to leave alone
  /// (`encode`'s Save As / Duplicate path) — there is no `run` to enumerate referenced artifacts
  /// from, so whatever was staged (see `stageReferencedMasteringMedia`) is what opening the
  /// corrupt manifest already found on disk, and gets written through wholesale. `expectedNames`
  /// (non-empty only when the caller passed `strictMissing`) is the file set actually seen on
  /// disk at open — checked against `staged`'s keys and against each file's own readability, so
  /// neither a dropped open-time staging attempt nor a file damaged/deleted after staging can
  /// make this save silently write through fewer files than the original had (Codex PR #105
  /// follow-up: both gaps bypassed `strictMissing` entirely).
  private static func addStagedMasteringDirectory(
    _ staged: [String: StagedMasteringArtifact], to root: FileWrapper, expectedNames: Set<String>,
    stagingFailures: [String: String]
  ) throws {
    // swiftlint:enable inclusive_language
    var wrappers: [String: FileWrapper] = [:]
    for name in expectedNames.union(staged.keys) {
      guard let artifact = staged[name] else {
        throw MasteringReconcileError.missingArtifact(
          name, cause: unstagedCause(stagingFailures[name], existing: nil, expectedByteCount: nil))
      }
      let wrapper: FileWrapper
      do {
        wrapper = try FileWrapper(url: artifact.url, options: [])
      } catch {
        throw MasteringReconcileError.missingArtifact(name, cause: readFailureCause(error))
      }
      wrapper.preferredFilename = name
      wrappers[name] = wrapper
    }
    guard !wrappers.isEmpty else { return }
    let directory = FileWrapper(directoryWithFileWrappers: wrappers)
    directory.preferredFilename = "mastering"
    root.addFileWrapper(directory)
  }

  // swiftlint:disable:next inclusive_language
  private static func availableMasteringArtifacts(
    for run: MasteringRun?, existing: [String: FileWrapper],
    staged: [String: StagedMasteringArtifact], strictMissing: Bool,
    stagingFailures: [String: String]
  ) throws -> [String: FileWrapper] {
    var available: [String: FileWrapper] = [:]
    for ref in run?.referencedArtifacts ?? [] where ref.isWellFormed {
      if let child = existing[ref.fileName], masteringSize(child) == ref.byteCount {
        available[ref.fileName] = child
      } else if let owner = staged[ref.fileName],
        (try? owner.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == ref.byteCount
      {
        let wrapper = try FileWrapper(url: owner.url, options: [])
        wrapper.preferredFilename = ref.fileName
        available[ref.fileName] = wrapper
      } else if strictMissing {
        throw MasteringReconcileError.missingArtifact(
          ref.fileName,
          cause: missingArtifactCause(
            ref, existing: existing[ref.fileName], staged: staged[ref.fileName],
            stagingFailure: stagingFailures[ref.fileName]))
      }
    }
    return available
  }

  private static func missingArtifactCause(
    _ ref: MasteringArtifactRef, existing: FileWrapper?, staged: StagedMasteringArtifact?,
    stagingFailure: String?
  ) -> String {
    guard let staged else {
      return unstagedCause(stagingFailure, existing: existing, expectedByteCount: ref.byteCount)
    }
    do {
      guard let size = try staged.url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
        return "Its size couldn't be read."
      }
      return "Its copy is \(size) bytes, but \(ref.byteCount) were expected."
    } catch {
      return readFailureCause(error)
    }
  }

  private static func unstagedCause(
    _ stagingFailure: String?, existing: FileWrapper?, expectedByteCount: Int?
  ) -> String {
    if let stagingFailure { return "It couldn't be prepared for saving: \(stagingFailure)" }
    if let existing, let expectedByteCount, let size = masteringSize(existing) {
      return "The project's copy is \(size) bytes, but \(expectedByteCount) were expected."
    }
    return "No copy of it was available to save from."
  }

  /// Tells a missing file apart from a permission problem or other I/O failure, keeping the
  /// system's own description.
  private static func readFailureCause(_ error: any Error) -> String {
    let description = error.localizedDescription
    switch (error as? CocoaError)?.code {
    case .fileReadNoSuchFile?, .fileNoSuchFile?:
      return "Its copy no longer exists. \(description)"
    case .fileReadNoPermission?:
      return "The app doesn't have permission to read it. \(description)"
    default:
      return "It couldn't be read. \(description)"
    }
  }

  // swiftlint:disable:next inclusive_language
  static func masteringSize(_ wrapper: FileWrapper) -> Int? {
    guard wrapper.isRegularFile, !wrapper.isSymbolicLink else { return nil }
    return (wrapper.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber)?.intValue
      ?? wrapper.regularFileContents?.count
  }

  private static func metadataWrapper(_ file: ProjectFile) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: try projectEncoder().encode(file))
  }

  private static func metadataWrapper(_ plan: EditPlan) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: try JSONEncoder().encode(plan))
  }

  /// Confirms the bundled canonical AIFF hasn't been truncated or swapped since
  /// `project.json` was written. Only checks byte count — header sample-rate/channel
  /// checks are deferred to the hydration step in PR 5, where an `AVAudioFile` is
  /// opened anyway (spec A5/A8).
  ///
  /// Prefers the wrapper's file-system size attribute (present on a wrapper read from disk)
  /// so a multi-GB AIFF is never pulled into memory just to count it; an in-memory wrapper
  /// has no such attribute and falls back to its contents.
  static func verifyAudio(_ wrapper: FileWrapper, against source: ProjectSource) throws {
    let byteCount =
      (wrapper.fileAttributes[FileAttributeKey.size.rawValue] as? NSNumber)?.intValue
      ?? wrapper.regularFileContents?.count
    guard byteCount == source.canonicalByteCount else {
      throw ProjectPackageError.audioMismatch(
        expectedByteCount: source.canonicalByteCount, actualByteCount: byteCount, readError: nil)
    }
  }
}
