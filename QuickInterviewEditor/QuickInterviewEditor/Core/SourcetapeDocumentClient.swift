import AppKit
import Dependencies
import Foundation
import IssueReporting
import Synchronization
import UniformTypeIdentifiers

// MARK: - Launch requests

/// What a new document window opened from the queue starts with: the sourcetape's link and its
/// downloaded audio. The managed `.pie` path is chosen (and claimed in the tape index) only when
/// the window first saves, so it is not part of the request.
struct SourcetapeLaunchRequest: Equatable, Sendable {
  var link: PlayolaTapeLink
  var audioURL: URL

  var key: TapeIndexKey {
    TapeIndexKey(environment: link.environment, sourceTapeId: link.sourceTapeId)
  }
}

/// The one-shot handoff from the queue window to the next new document window.
enum DocumentLaunchRequest: Equatable, Sendable {
  /// A sourcetape opened from the queue for the first time.
  case sourcetape(SourcetapeLaunchRequest)
  /// A local audio file picked with Import Local Audio File….
  case localAudio(URL)
}

// MARK: - SourcetapeDocumentClient

/// Opens document windows for the sourcetape queue: brings an open tape's window forward, opens
/// a saved `.pie`, or opens a new window that imports a tape's (or a picked file's) audio.
struct SourcetapeDocumentClient: Sendable {
  /// Brings forward a window already showing the tape; `false` when none is open.
  var focusOpenWindow: @MainActor @Sendable (TapeIndexKey) -> Bool
  /// Opens a saved `.pie` project.
  var openProject: @MainActor @Sendable (URL) async throws -> Void
  /// Opens a new document window that imports the tape's downloaded audio.
  var openNewSourcetape: @MainActor @Sendable (SourcetapeLaunchRequest) -> Void
  /// Asks for a local audio file, then opens a new document window that imports it.
  var importLocalAudio: @MainActor @Sendable () async -> Void
  /// Opens a new document window that imports the given local audio file (a drop).
  var openLocalAudio: @MainActor @Sendable (URL) -> Void
  /// Asks for a `.pie` project file, then opens it.
  var openLocalProject: @MainActor @Sendable () async -> Void
}

extension SourcetapeDocumentClient: DependencyKey {
  @MainActor private static func openLocalAudio(_ url: URL) {
    SourcetapeWindowRegistry.setLaunchRequest(.localAudio(url))
    NSDocumentController.shared.newDocument(nil)
  }

  static var liveValue: SourcetapeDocumentClient {
    SourcetapeDocumentClient(
      focusOpenWindow: { SourcetapeWindowRegistry.shared.focus(key: $0) },
      openProject: { url in
        _ = try await NSDocumentController.shared.openDocument(
          withContentsOf: url, display: true)
      },
      openNewSourcetape: { request in
        SourcetapeWindowRegistry.setLaunchRequest(.sourcetape(request))
        NSDocumentController.shared.newDocument(nil)
      },
      importLocalAudio: {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openLocalAudio(url)
      },
      openLocalAudio: openLocalAudio,
      openLocalProject: {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.pieProject]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
          _ = try await NSDocumentController.shared.openDocument(
            withContentsOf: url, display: true)
        } catch {
          NSApp.presentError(error)
        }
      }
    )
  }
}

extension SourcetapeDocumentClient: TestDependencyKey {
  static var testValue: SourcetapeDocumentClient {
    SourcetapeDocumentClient(
      focusOpenWindow: { _ in
        reportIssue("SourcetapeDocumentClient.focusOpenWindow called without a test override")
        return false
      },
      openProject: { _ in
        reportIssue("SourcetapeDocumentClient.openProject called without a test override")
      },
      openNewSourcetape: { _ in
        reportIssue("SourcetapeDocumentClient.openNewSourcetape called without a test override")
      },
      importLocalAudio: {
        reportIssue("SourcetapeDocumentClient.importLocalAudio called without a test override")
      },
      openLocalAudio: { _ in
        reportIssue("SourcetapeDocumentClient.openLocalAudio called without a test override")
      },
      openLocalProject: {
        reportIssue("SourcetapeDocumentClient.openLocalProject called without a test override")
      }
    )
  }
}

extension DependencyValues {
  var sourcetapeDocuments: SourcetapeDocumentClient {
    get { self[SourcetapeDocumentClient.self] }
    set { self[SourcetapeDocumentClient.self] = newValue }
  }
}

// MARK: - SourcetapeWindowRegistry

/// Tracks which document windows show which sourcetape, so the queue never opens the same tape
/// twice — even while its first window is still transcribing and has no file on disk for the
/// system's by-URL dedup to find. Each hosting view holds its own registration, so a duplicate
/// copy open beside the primary is two live registrations, and unregistering removes only the
/// caller's own token.
@MainActor
final class SourcetapeWindowRegistry {
  static let shared = SourcetapeWindowRegistry()

  /// One hosting view's claim on a window.
  final class Registration {
    let key: TapeIndexKey
    weak var window: NSWindow?

    init(key: TapeIndexKey, window: NSWindow?) {
      self.key = key
      self.window = window
    }
  }

  private var registrations: [Registration] = []

  init() {}

  @discardableResult
  func register(key: TapeIndexKey, window: NSWindow?) -> Registration {
    let registration = Registration(key: key, window: window)
    registrations.append(registration)
    return registration
  }

  func unregister(_ registration: Registration) {
    registrations.removeAll { $0 === registration }
  }

  /// The first live registration's window for the tape.
  func window(for key: TapeIndexKey) -> NSWindow? {
    pruneClosedWindows()
    return registrations.first { $0.key == key }?.window
  }

  /// Whether any live registration shows a sourcetape in `window`.
  func isSourcetapeWindow(_ window: NSWindow) -> Bool {
    pruneClosedWindows()
    return registrations.contains { $0.window === window }
  }

  func focus(key: TapeIndexKey) -> Bool {
    guard let window = window(for: key) else { return false }
    if window.isMiniaturized { window.deminiaturize(nil) }
    window.makeKeyAndOrderFront(nil)
    return true
  }

  private func pruneClosedWindows() {
    registrations.removeAll { $0.window == nil }
  }

  // MARK: Launch handoff

  /// The document scene's new-document closure is nonisolated, so the handoff slot lives behind
  /// a lock rather than on the main actor.
  private nonisolated static let pendingLaunch = Mutex<DocumentLaunchRequest?>(nil)

  nonisolated static func setLaunchRequest(_ request: DocumentLaunchRequest) {
    pendingLaunch.withLock { $0 = request }
  }

  /// Takes the waiting launch request, leaving the slot empty.
  nonisolated static func consumeLaunchRequest() -> DocumentLaunchRequest? {
    pendingLaunch.withLock { slot in
      defer { slot = nil }
      return slot
    }
  }
}
