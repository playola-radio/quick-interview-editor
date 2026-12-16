import SwiftUI

/// What a sourcetape project window asks the sourcetape queue about its tape, and how it toggles
/// the tape's finished state. The queue owns the server state; the bridge reads it without the
/// project window ever touching the queue model's own error surface. `nil` in the environment
/// until the queue provides one.
struct SourcetapeQueueBridge {
  enum TapeState: Equatable, Sendable {
    case active
    case finished
    /// Removed on Playola, or not in the queue's list (yet).
    case unavailable
  }

  struct Snapshot: Equatable, Sendable {
    /// The signed-in account's server, `nil` when signed out.
    var environment: PlayolaEnvironment?
    var tapeState: TapeState
    /// Whether the tape's own status update is in flight.
    var isUpdating: Bool
  }

  enum Outcome: Equatable, Sendable {
    case updated
    case failed
    case removed
    /// The session ended (Playola rejected it, or the user signed out or switched servers); the
    /// sign-out state is the report, so the project window shows no alert.
    case signedOut
  }

  var snapshot: @MainActor (TapeIndexKey) -> Snapshot
  var toggleFinished: @MainActor (TapeIndexKey) async -> Outcome
}

extension EnvironmentValues {
  @Entry var sourcetapeQueueBridge: SourcetapeQueueBridge?
}
