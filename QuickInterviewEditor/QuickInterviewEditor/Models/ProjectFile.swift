import Foundation

/// The serialized payload of a `.pie` project package: everything JSON-encodable
/// about a project except the audio and the engine's own `plan.json` (spec A2/A4).
struct ProjectFile: Codable, Equatable, Sendable {
  /// Every save writes v4. v3 was skipped on purpose: shipped builds already read v3, so a v3
  /// file with new fields would open there and be re-saved without them. v4 makes those builds
  /// refuse the file with the friendly unsupported-format message instead.
  static let currentSchemaVersion = 4
  static let maximumReadableSchemaVersion = 4

  var schemaVersion: Int
  var source: ProjectSource
  var engine: ProjectEngineInfo
  var content: EditorDocumentState
  // swiftlint:disable:next inclusive_language
  var masteringRun: MasteringRun?
  /// The Playola sourcetape this project came from; `nil` for a locally imported project.
  var playolaLink: PlayolaTapeLink?
}

extension ProjectFile {
  enum CodingKeys: String, CodingKey {
    // swiftlint:disable:next inclusive_language
    case schemaVersion, source, engine, content, masteringRun, playolaLink
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
    source = try container.decode(ProjectSource.self, forKey: .source)
    engine = try container.decode(ProjectEngineInfo.self, forKey: .engine)
    content = try container.decode(EditorDocumentState.self, forKey: .content)
    // A damaged mastering manifest must not make the interview unopenable: it reads as `nil`
    // (`ProjectPackage.decode` then flags it as corrupt) and only the cause is logged.
    do {
      masteringRun = try container.decodeIfPresent(MasteringRun.self, forKey: .masteringRun)
    } catch {
      AppLog.document.error(
        """
        Couldn't read the project's mastering manifest: \
        \(ProjectPackage.decodeFailureDetail(error), privacy: .public)
        """)
      masteringRun = nil
    }
    playolaLink = try container.decodeIfPresent(PlayolaTapeLink.self, forKey: .playolaLink)
  }
}

/// Where the imported audio came from and how the bundled canonical AIFF is
/// identified, so a re-transcribe or an integrity check never has to touch the
/// original file (spec A4/A8).
struct ProjectSource: Codable, Equatable, Sendable {
  var originalFileName: String
  var originalPath: String?
  var originalFingerprint: String
  var canonicalFingerprint: String
  var canonicalByteCount: Int
  var importedAt: Date
  var sampleRate: Int
  var channels: Int
  var durationSamples: Int
}

/// Provenance of the engine that produced `plan.json`, recorded for future
/// "produced by an older engine" affordances. Does not gate opening (spec A8).
struct ProjectEngineInfo: Codable, Equatable, Sendable {
  var engineFingerprint: String
}

/// Where the canonical AIFF's bytes currently live: unchanged since the package
/// was read (reuse the existing wrapper on save) or freshly imported/re-transcribed
/// this session (read from the session store on save). Never persisted itself —
/// it is process state, not project content (spec A5).
enum CanonicalAudioSource: Equatable, Sendable {
  /// Unchanged since the package was read. `sessionCopy` is the clone hydration made for the
  /// editor (nil until then); a save that has no on-disk package child to reuse — Save As or
  /// Duplicate of an unsaved copy — writes the audio from it instead.
  case packageChild(sessionCopy: URL?)
  case sessionFile(URL)

  /// The session-owned copy the editor reads from, if one exists yet.
  var sessionURL: URL? {
    switch self {
    case .packageChild(let sessionCopy): return sessionCopy
    case .sessionFile(let url): return url
    }
  }
}
