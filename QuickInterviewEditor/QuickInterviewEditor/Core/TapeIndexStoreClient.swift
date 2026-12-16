import Dependencies
import Foundation
import Synchronization

/// Reads and writes `tape-index.json` in the app's Application Support folder, which maps Playola
/// sourcetapes to their downloaded audio and their `.pie` project, so the queue can tell "not
/// downloaded / downloaded / project created" without opening every project.
struct TapeIndexStoreClient: Sendable {
  /// Every entry, with its paths re-checked on disk.
  var loadAll: @Sendable () async throws -> [ResolvedTapeIndexEntry]
  /// One tape's entry, with its paths re-checked on disk; `nil` when the tape isn't indexed.
  var entry: @Sendable (TapeIndexKey) async throws -> ResolvedTapeIndexEntry?
  /// Records a finished download at `audioURL` (which must be under the store, e.g. from
  /// `audioDestination`), keeping any project path already recorded for the tape.
  var recordDownload:
    @Sendable (_ key: TapeIndexKey, _ stationId: String, _ audioURL: URL, _ downloadedAt: Date)
      async throws -> Void
  /// Records where the tape's `.pie` was saved and frees its reserved managed path.
  var recordPiePath:
    @Sendable (_ key: TapeIndexKey, _ stationId: String, _ pieURL: URL) async throws -> Void
  /// Where a tape's downloaded original belongs:
  /// `Playola Sourcetapes/<environment>/<sourceTapeId>.<ext>`.
  var audioDestination: @Sendable (_ key: TapeIndexKey, _ fileExtension: String) -> URL
  /// A free `Playola Projects/<tape name>.pie` path, reserved in memory (never persisted) until
  /// `recordPiePath` or `releaseManagedPieURL` is called for it.
  var managedPieURL: @Sendable (_ tapeName: String) async throws -> URL
  /// Frees a path from `managedPieURL` whose save failed.
  var releaseManagedPieURL: @Sendable (URL) async -> Void
  /// The Playola link saved in a `.pie`; `nil` when it has none or can't be read.
  var readPlayolaLink: @Sendable (URL) async -> PlayolaTapeLink?
}

extension TapeIndexStoreClient {
  static func store(_ store: TapeIndexStore) -> TapeIndexStoreClient {
    TapeIndexStoreClient(
      loadAll: { try await store.loadAll() },
      entry: { try await store.entry(for: $0) },
      recordDownload: { key, stationId, audioURL, downloadedAt in
        try await store.recordDownload(
          key, stationId: stationId, audioURL: audioURL, downloadedAt: downloadedAt)
      },
      recordPiePath: { key, stationId, pieURL in
        try await store.recordPiePath(key, stationId: stationId, pieURL: pieURL)
      },
      audioDestination: { store.audioDestination(for: $0, fileExtension: $1) },
      managedPieURL: { try await store.managedPieURL(tapeName: $0) },
      releaseManagedPieURL: { await store.releaseManagedPieURL($0) },
      readPlayolaLink: { try? ProjectPackage.readPlayolaLink(at: $0) }
    )
  }

  /// A store whose index lives in memory instead of `tape-index.json`. Audio and project paths
  /// still resolve against the real disk under `root`.
  static func inMemory(
    root: URL = URL.temporaryDirectory.appending(
      component: "TapeIndexStore-\(UUID().uuidString)", directoryHint: .isDirectory),
    _ initial: [TapeIndexEntry] = []
  ) -> TapeIndexStoreClient {
    .store(.inMemory(root: root, initial))
  }
}

extension TapeIndexStoreClient: DependencyKey {
  static var liveValue: TapeIndexStoreClient {
    .store(
      .live(
        root: URL.applicationSupportDirectory
          .appending(component: AppDirectories.folderName, directoryHint: .isDirectory)))
  }

  /// Tests and previews default to an in-memory index, so a forgotten override never touches
  /// the developer's real `tape-index.json`.
  static var testValue: TapeIndexStoreClient { .inMemory() }
  static var previewValue: TapeIndexStoreClient { .inMemory() }
}

extension DependencyValues {
  var tapeIndexStore: TapeIndexStoreClient {
    get { self[TapeIndexStoreClient.self] }
    set { self[TapeIndexStoreClient.self] = newValue }
  }
}

// MARK: - TapeIndexStore

enum TapeIndexError: Error, Equatable, LocalizedError {
  case unreadableIndex(String)
  case unsupportedIndexVersion(Int)
  case audioOutsideStore(String)

  var errorDescription: String? {
    switch self {
    case .unreadableIndex(let detail):
      return "The sourcetape index couldn't be read: \(detail)."
    case .unsupportedIndexVersion(let version):
      return "The sourcetape index (format \(version)) was saved by a newer version of the app."
    case .audioOutsideStore(let path):
      return "The downloaded sourcetape \(path) isn't in the app's sourcetape folder."
    }
  }
}

/// The actor behind ``TapeIndexStoreClient``. Every read-modify-write runs as one
/// actor-isolated, suspension-free call, so concurrent updates never clobber each other.
actor TapeIndexStore {
  /// How the index's bytes are read and written: `tape-index.json` for the live store, memory
  /// for tests and previews.
  struct Persistence: Sendable {
    /// The stored index, or `nil` when none has been written yet.
    var read: @Sendable () throws -> Data?
    var write: @Sendable (Data) throws -> Void
  }

  static let indexFileName = "tape-index.json"
  static let audioFolderName = "Playola Sourcetapes"
  static let projectsFolderName = "Playola Projects"
  static let untitledTapeName = "Untitled Sourcetape"
  private static let maximumStemLength = 120

  /// The app's Application Support folder; audio paths in the index are relative to it.
  nonisolated let root: URL
  private let persistence: Persistence
  /// Managed `.pie` paths handed out but not yet saved (normalised for comparison).
  private var reservedPiePaths: Set<String> = []

  init(root: URL, persistence: Persistence) {
    self.root = root.standardizedFileURL
    self.persistence = persistence
  }

  /// The store over `<root>/tape-index.json`, written atomically.
  static func live(root: URL) -> TapeIndexStore {
    let indexURL = root.appending(component: indexFileName, directoryHint: .notDirectory)
    return TapeIndexStore(
      root: root,
      persistence: Persistence(
        read: {
          guard FileManager.default.fileExists(atPath: indexURL.path) else { return nil }
          return try Data(contentsOf: indexURL)
        },
        write: { data in
          try FileManager.default.createDirectory(
            at: indexURL.deletingLastPathComponent(), withIntermediateDirectories: true)
          try data.write(to: indexURL, options: .atomic)
        }
      ))
  }

  static func inMemory(root: URL, _ initial: [TapeIndexEntry] = []) -> TapeIndexStore {
    let initialData = initial.isEmpty ? nil : try? encoder().encode(TapeIndexFile(entries: initial))
    let storage = Mutex<Data?>(initialData)
    return TapeIndexStore(
      root: root,
      persistence: Persistence(
        read: { storage.withLock { $0 } },
        write: { data in storage.withLock { $0 = data } }
      ))
  }

  // MARK: Reads

  func loadAll() throws -> [ResolvedTapeIndexEntry] {
    try readIndex().entries.map(resolve)
  }

  func entry(for key: TapeIndexKey) throws -> ResolvedTapeIndexEntry? {
    try readIndex().entries.first { $0.key == key }.map(resolve)
  }

  /// The managed paths currently reserved and not yet saved, for tests.
  var reservedPaths: Set<String> { reservedPiePaths }

  // MARK: Writes

  func recordDownload(
    _ key: TapeIndexKey, stationId: String, audioURL: URL, downloadedAt: Date
  ) throws {
    let audioPath = try relativePath(of: audioURL)
    try update(key, stationId: stationId) {
      $0.audioPath = audioPath
      $0.downloadedAt = downloadedAt
    }
  }

  func recordPiePath(_ key: TapeIndexKey, stationId: String, pieURL: URL) throws {
    try update(key, stationId: stationId) { $0.piePath = pieURL.standardizedFileURL.path }
    reservedPiePaths.remove(Self.comparablePath(pieURL))
  }

  func releaseManagedPieURL(_ url: URL) {
    reservedPiePaths.remove(Self.comparablePath(url))
  }

  // MARK: Paths

  nonisolated func audioDestination(for key: TapeIndexKey, fileExtension: String) -> URL {
    let ext = Self.sanitizedComponent(fileExtension)
    let stem = Self.sanitizedComponent(key.sourceTapeId)
    return
      root
      .appending(component: Self.audioFolderName, directoryHint: .isDirectory)
      .appending(component: key.environment.rawValue, directoryHint: .isDirectory)
      .appending(component: ext.isEmpty ? stem : "\(stem).\(ext)", directoryHint: .notDirectory)
  }

  /// Picks `Playola Projects/<tape name>.pie`, or `<tape name> 2.pie`, `… 3.pie` and so on when
  /// that path is already on disk, recorded in the index, or reserved by another unsaved tape,
  /// and reserves it. Persists nothing.
  func managedPieURL(tapeName: String) throws -> URL {
    let folder = root.appending(component: Self.projectsFolderName, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let indexed = Set(try readIndex().entries.compactMap(\.piePath).map(Self.comparablePath))
    let stem = Self.managedFileStem(for: tapeName)
    var number = 1
    while true {
      let name = number == 1 ? "\(stem).pie" : "\(stem) \(number).pie"
      let candidate = folder.appending(component: name, directoryHint: .notDirectory)
      let key = Self.comparablePath(candidate)
      if !FileManager.default.fileExists(atPath: candidate.path), !indexed.contains(key),
        !reservedPiePaths.contains(key)
      {
        reservedPiePaths.insert(key)
        return candidate
      }
      number += 1
    }
  }

  /// A tape name made safe as a single file name: no path separators or control characters, no
  /// leading dot (which would hide the file), trimmed, and never empty.
  static func managedFileStem(for tapeName: String) -> String {
    var stem = sanitizedComponent(tapeName)
    while stem.hasPrefix(".") { stem.removeFirst() }
    stem = String(stem.prefix(maximumStemLength)).trimmingCharacters(in: .whitespaces)
    return stem.isEmpty ? untitledTapeName : stem
  }

  // MARK: Private helpers

  private static func sanitizedComponent(_ text: String) -> String {
    let replaced = text.unicodeScalars.map { scalar -> String in
      if scalar == "/" || scalar == ":" { return "-" }
      if CharacterSet.controlCharacters.contains(scalar) { return "" }
      return String(scalar)
    }
    return replaced.joined().trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// APFS is case-insensitive and normalisation-insensitive by default, so two paths that differ
  /// only in case or Unicode form are the same file.
  private static func comparablePath(_ url: URL) -> String {
    comparablePath(url.standardizedFileURL.path)
  }

  private static func comparablePath(_ path: String) -> String {
    path.precomposedStringWithCanonicalMapping.lowercased()
  }

  private func relativePath(of url: URL) throws -> String {
    let path = url.standardizedFileURL.path
    let prefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
    guard path.hasPrefix(prefix), path.count > prefix.count else {
      throw TapeIndexError.audioOutsideStore(url.lastPathComponent)
    }
    return String(path.dropFirst(prefix.count))
  }

  private func update(
    _ key: TapeIndexKey, stationId: String, _ change: (inout TapeIndexEntry) -> Void
  ) throws {
    var index = try readIndex()
    if let position = index.entries.firstIndex(where: { $0.key == key }) {
      index.entries[position].stationId = stationId
      change(&index.entries[position])
    } else {
      var entry = TapeIndexEntry(
        environment: key.environment, sourceTapeId: key.sourceTapeId, stationId: stationId)
      change(&entry)
      index.entries.append(entry)
    }
    try persistence.write(try Self.encoder().encode(index))
  }

  private func readIndex() throws -> TapeIndexFile {
    guard let data = try persistence.read() else { return TapeIndexFile() }
    let index: TapeIndexFile
    do {
      index = try Self.decoder().decode(TapeIndexFile.self, from: data)
    } catch {
      throw TapeIndexError.unreadableIndex(ProjectPackage.decodeFailureDetail(error))
    }
    guard index.schemaVersion <= TapeIndexFile.currentSchemaVersion else {
      throw TapeIndexError.unsupportedIndexVersion(index.schemaVersion)
    }
    return index
  }

  private func resolve(_ entry: TapeIndexEntry) -> ResolvedTapeIndexEntry {
    let fileManager = FileManager.default
    var resolved = ResolvedTapeIndexEntry(entry: entry)
    if let audioPath = entry.audioPath {
      let url = root.appending(path: audioPath, directoryHint: .notDirectory)
      var isDirectory: ObjCBool = false
      if fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory),
        !isDirectory.boolValue
      {
        resolved.resolvedAudioURL = url
      }
    }
    if let piePath = entry.piePath {
      let url = URL(filePath: piePath, directoryHint: .isDirectory)
      if fileManager.fileExists(atPath: url.path) {
        resolved.resolvedPieURL = url
        resolved.pieModifiedAt =
          try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
      }
    }
    return resolved
  }

  // MARK: Coding

  /// `downloadedAt` is written as ISO-8601 with milliseconds (`2026-12-14T21:04:00.000Z`); both
  /// that and whole-second ISO-8601 read back.
  static func encoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .custom { date, encoder in
      var container = encoder.singleValueContainer()
      try container.encode(date.formatted(fractionalSeconds))
    }
    return encoder
  }

  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      let text = try container.decode(String.self)
      if let date = try? fractionalSeconds.parse(text) { return date }
      if let date = try? Date.ISO8601FormatStyle().parse(text) { return date }
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Expected an ISO-8601 date.")
    }
    return decoder
  }

  private static let fractionalSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
}
