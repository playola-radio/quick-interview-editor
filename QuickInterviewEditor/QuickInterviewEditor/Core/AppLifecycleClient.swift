import AppKit
import Dependencies
import Foundation
import IssueReporting

/// The app's lifecycle moments that trigger work, e.g. refreshing the sourcetape queue when
/// the app comes to the foreground.
struct AppLifecycleClient: Sendable {
  /// Yields each time the app becomes active; ends when the iteration stops.
  var didBecomeActive: @Sendable () -> AsyncStream<Void>
}

extension AppLifecycleClient: DependencyKey {
  static var liveValue: AppLifecycleClient { .live() }

  static func live(center: NotificationCenter = .default) -> AppLifecycleClient {
    AppLifecycleClient(
      didBecomeActive: {
        AsyncStream { continuation in
          let observer = center.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: nil
          ) { _ in
            continuation.yield()
          }
          nonisolated(unsafe) let token = observer
          continuation.onTermination = { _ in center.removeObserver(token) }
        }
      }
    )
  }
}

extension AppLifecycleClient: TestDependencyKey {
  static var testValue: AppLifecycleClient {
    AppLifecycleClient(
      didBecomeActive: {
        reportIssue("AppLifecycleClient.didBecomeActive called without a test override")
        return AsyncStream { $0.finish() }
      }
    )
  }
}

extension DependencyValues {
  var appLifecycle: AppLifecycleClient {
    get { self[AppLifecycleClient.self] }
    set { self[AppLifecycleClient.self] = newValue }
  }
}
