import Foundation

/// The Playola sourcetape a `.pie` project was created from (schema v4). Set once when the
/// project is created from the sourcetape queue and never edited afterwards; `nil` for every
/// locally imported project. The names, duration and date are an offline display fallback
/// only — the server's list response wins whenever it is available.
struct PlayolaTapeLink: Codable, Equatable, Sendable {
  /// The server the tape was listed from, so the same id on two servers never collides.
  var environment: PlayolaEnvironment
  var stationId: String
  var sourceTapeId: String
  var stationName: String
  var sourceTapeName: String
  /// `nil` in projects created before these were recorded.
  var durationMS: Int?
  var createdAt: Date?
}

extension PlayolaTapeLink {
  /// The tape's identity in the tape index and the window registry.
  var key: TapeIndexKey {
    TapeIndexKey(environment: environment, sourceTapeId: sourceTapeId)
  }
}
