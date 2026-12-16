import Foundation

/// Identifies a Playola sourcetape across servers: the same tape id on two servers is two
/// different tapes.
struct TapeIndexKey: Hashable, Codable, Sendable {
  var environment: PlayolaEnvironment
  var sourceTapeId: String
}

/// One sourcetape's local footprint in `tape-index.json`: where its downloaded audio landed and
/// which `.pie` project was created from it. Review state and names are never stored here — the
/// server is their source of truth.
struct TapeIndexEntry: Codable, Equatable, Sendable {
  var environment: PlayolaEnvironment
  var sourceTapeId: String
  /// Needed to build the status update path without a list round-trip.
  var stationId: String
  /// The downloaded original, relative to the app's Application Support folder; `nil` until a
  /// download completes.
  var audioPath: String?
  /// When the downloaded original was moved into place.
  var downloadedAt: Date?
  /// The absolute path of the `.pie` created from this tape. The user may have moved or deleted
  /// it, so every read re-checks it rather than trusting it.
  var piePath: String?

  var key: TapeIndexKey {
    TapeIndexKey(environment: environment, sourceTapeId: sourceTapeId)
  }
}

/// The on-disk shape of `tape-index.json`.
struct TapeIndexFile: Codable, Equatable, Sendable {
  static let currentSchemaVersion = 1

  var schemaVersion = TapeIndexFile.currentSchemaVersion
  var entries: [TapeIndexEntry] = []
}

/// A tape index entry with its paths checked against the disk at read time. A missing file reads
/// as `nil` here while the entry itself keeps its pointer.
struct ResolvedTapeIndexEntry: Equatable, Sendable {
  var entry: TapeIndexEntry
  /// The downloaded original, when it is still on disk.
  var resolvedAudioURL: URL?
  /// The tape's `.pie` project, when it is still where the index last saw it.
  var resolvedPieURL: URL?
  /// When the `.pie` was last modified, when it exists.
  var pieModifiedAt: Date?

  var key: TapeIndexKey { entry.key }
}
