import SwiftUI

/// What a sourcetape project window asks the sourcetape queue about its tape, and how it toggles
/// the tape's finished state. The queue owns the server state; the bridge reads it without the
/// project window ever touching the queue model's own error surface. `nil` in the environment
/// until the queue provides one.
struct SourcetapeQueueBridge {
  enum TapeState: Equatable, Sendable {
    case active
    case finished
    case removed
    /// The queue's list doesn't include the tape (yet).
    case unknown
  }

  struct Snapshot: Equatable, Sendable {
    var isSignedIn: Bool
    /// The signed-in account's server, `nil` when signed out.
    var environment: PlayolaEnvironment?
    /// Whether the queue has completed a first load since sign-in.
    var hasLoaded: Bool
    var tapeState: TapeState
    /// Whether the tape's own status update is in flight.
    var isUpdating: Bool
  }

  enum Outcome: Equatable, Sendable {
    case updated
    case failed
    case removed
  }

  var snapshot: @MainActor (TapeIndexKey) -> Snapshot
  var toggleFinished: @MainActor (TapeIndexKey) async -> Outcome
}

extension EnvironmentValues {
  @Entry var sourcetapeQueueBridge: SourcetapeQueueBridge?
}
