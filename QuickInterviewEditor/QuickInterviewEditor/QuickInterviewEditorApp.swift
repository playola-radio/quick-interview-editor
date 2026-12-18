import AppKit
import Sharing
import SwiftUI

var isRunningUnitTests: Bool {
  NSClassFromString("XCTestCase") != nil
    || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
}

/// Hides the plain File ▸ Save (⌘S) command `DocumentGroup` installs, which deadlocks the main
/// thread against autosave-in-place (see `SaveMenuSurgery`). Autosave already persists everything.
///
/// SwiftUI owns the menu and can (re)install the Save item after launch — a new document window, a
/// command-group rebuild — so removing it once is not enough: if it comes back the hang comes back.
/// We hide it in the current menu at launch and then keep hiding it for the app's lifetime by
/// observing `NSMenu.didAddItemNotification`, so any Save item is hidden before ⌘S can reach it.
final class AppDelegate: NSObject, NSApplicationDelegate {
  func applicationDidFinishLaunching(_ notification: Notification) {
    // The global menu observer below hides Save in *any* menu that gains one, which in the unit
    // test host would tear down the hand-built menus `SaveMenuSurgeryTests` asserts against. Menu
    // surgery is real-app behavior; the test host has no business running it.
    guard !isRunningUnitTests else { return }
    // SwiftUI re-shows an existing Save item when it rebuilds the File menu in place, which
    // posts didChangeItem rather than didAddItem.
    for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
      NotificationCenter.default.addObserver(
        self, selector: #selector(menuDidChange(_:)), name: name, object: nil)
    }
    hidePlainSave()
  }

  @objc private func menuDidChange(_ note: Notification) {
    guard let menu = note.object as? NSMenu else { return }
    SaveMenuSurgery.hidePlainSave(in: menu)
    nonisolated(unsafe) let added = menu
    MainActor.assumeIsolated { _ = FileMenuSurgery.retarget(added) }
  }

  /// The Sourcetapes window is the launch window; no untitled document opens beside it.
  func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
    false
  }

  /// Clicking the Dock icon with no window visible brings back the Sourcetapes window rather
  /// than an untitled document.
  func applicationShouldHandleReopen(
    _ sender: NSApplication, hasVisibleWindows flag: Bool
  ) -> Bool {
    guard !flag else { return true }
    let opened = MainActor.assumeIsolated { SourcetapeQueueWindowOpener.shared.open() }
    return !opened
  }

  private func hidePlainSave() {
    // `NSApplicationDelegate` callbacks are nonisolated on the CI SDK (Xcode 16.4), but `NSApp` and
    // `mainMenu` are main-actor-isolated; these callbacks and the menu notification always fire on
    // the main thread, so assert that rather than let strict concurrency reject the build.
    MainActor.assumeIsolated {
      guard let menu = NSApp.mainMenu else { return }
      SaveMenuSurgery.hidePlainSave(in: menu)
      FileMenuSurgery.retarget(menu)
    }
  }
}

@main
struct QuickInterviewEditorApp: App {
  @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
  @State private var launch = AppLaunchModel()
  @State private var settings = SettingsModel()
  @State private var suggestionSettings = SuggestionSettingsModel(isSettingsTab: true)
  @State private var clipSettings = ClipBoundarySettingsModel()
  @State private var playbackLatencySettings = PlaybackLatencySettingsModel()
  @State private var playolaSettings: PlayolaSettingsModel
  @State private var queue: SourcetapeQueueModel

  init() {
    let session = PlayolaSessionModel()
    let queue = SourcetapeQueueModel(session: session)
    _playolaSettings = State(initialValue: PlayolaSettingsModel(session: session))
    _queue = State(initialValue: queue)
    // The first check runs at launch even when the app opens straight into a `.pie`.
    if !isRunningUnitTests {
      Task { await session.appLaunched() }
      Task { await queue.start() }
    }
  }

  var body: some Scene {
    Window(queue.windowTitle, id: SourcetapeQueueWindowOpener.windowID) {
      // The unit-test host launches the real app; the window's lifecycle would start the
      // refresh timer against the test clock.
      if !isRunningUnitTests {
        SourcetapeQueueWindowContent(model: queue)
          .environment(launch)
          .preferredColorScheme(.dark)
      }
    }
    .keyboardShortcut("0", modifiers: [.command, .shift])
    .defaultSize(width: 1100, height: 720)
    .defaultLaunchBehavior(.presented)

    DocumentGroup(
      // A window the sourcetape queue asked for carries its launch request; File ▸ New finds
      // the slot empty and gets none.
      newDocument: {
        ProjectDocument(launchRequest: SourcetapeWindowRegistry.consumeLaunchRequest())
      },
      editor: { configuration in
        ProjectHostView(document: configuration.document, fileURL: configuration.fileURL)
          // One model per document instance: a Revert/Duplicate that swaps the document
          // object rebuilds the host rather than reusing a model bound to the old one.
          .id(ObjectIdentifier(configuration.document))
          .environment(launch)
          .environment(suggestionSettings)
          .environment(\.sourcetapeQueueBridge, queue.projectBridge)
          .preferredColorScheme(.dark)
      }
    )
    .defaultLaunchBehavior(.suppressed)
    .defaultSize(width: 1200, height: 800)
    .commands {
      EditUndoCommands()
      TranscriptionCommands()
      SourcetapeCommands(queue: queue)
      UpdaterCommands()
    }

    Settings {
      SettingsTabs(
        settings: settings, suggestionSettings: suggestionSettings, clipSettings: clipSettings,
        playbackLatencySettings: playbackLatencySettings, playolaSettings: playolaSettings
      )
      .preferredColorScheme(.dark)
    }
  }
}

/// The Settings window's tabs, selected through `.settingsTab` so the Sourcetapes window's
/// Open Settings… lands on Playola.
private struct SettingsTabs: View {
  let settings: SettingsModel
  let suggestionSettings: SuggestionSettingsModel
  let clipSettings: ClipBoundarySettingsModel
  let playbackLatencySettings: PlaybackLatencySettingsModel
  let playolaSettings: PlayolaSettingsModel
  @Shared(.settingsTab) private var tab

  var body: some View {
    TabView(selection: Binding($tab)) {
      SettingsView(model: settings)
        .tabItem { Label("Cut Suggestions", systemImage: "scissors") }
        .tag(SettingsTab.general)
      SuggestionSettingsView(model: suggestionSettings)
        .tabItem { Label(suggestionSettings.title, systemImage: "list.bullet.rectangle") }
        .tag(SettingsTab.suggestions)
      ClipBoundarySettingsView(model: clipSettings)
        .tabItem { Label("Editing", systemImage: "slider.horizontal.3") }
        .tag(SettingsTab.clipBoundaries)
      PlaybackLatencySettingsView(model: playbackLatencySettings)
        .tabItem { Label("Playback Latency", systemImage: "wave.3.right") }
        .tag(SettingsTab.playbackLatency)
      PlayolaSettingsView(model: playolaSettings)
        .tabItem { Label(playolaSettings.tabTitle, systemImage: playolaSettings.tabSystemImage) }
        .tag(SettingsTab.playola)
    }
  }
}
