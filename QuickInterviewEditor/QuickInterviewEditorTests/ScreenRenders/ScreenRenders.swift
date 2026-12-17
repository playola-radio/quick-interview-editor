import AppKit
import ConcurrencyExtras
import Dependencies
import Foundation
import Sharing
import SwiftUI
import Testing

@testable import PlayolaInterviewEditor

private let screensDirectory = ProcessInfo.processInfo.environment["QIE_SCREENS_DIR"]
  .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }

@MainActor
@Suite(.enabled(if: screensDirectory != nil))
struct ScreenRenders {
  @Test func editorLoaded() async throws {
    let model = await editor()
    try render(EditorView(model: model), named: "editor--loaded")
  }

  @Test func editorWithClips() async throws {
    let model = await editor()
    markClip(model, words: 0...12)
    markClip(model, words: 20...40)
    try render(EditorView(model: model), named: "editor--with-clips")
  }

  @Test func projectSourcetapeOpen() async throws {
    let model = await sourcetapeProject()
    try await renderWindow(
      ProjectView(model: model), title: model.suggestedDocumentName ?? "",
      named: "project--sourcetape-open")
  }

  @Test func projectCouldntSave() async throws {
    let model = await sourcetapeProject()
    model.saveStatus.markEdited(generation: 1)
    model.saveStatus.markFailed(generation: 1)
    try await renderWindow(
      ProjectView(model: model), title: model.suggestedDocumentName ?? "",
      named: "project--couldnt-save")
  }

  // MARK: - Sourcetapes window

  @Test func queuePopulated() async throws {
    let harness = Harness()
    try await withQueue(harness, active: populatedActive) { model in
      model.finishedSectionToggled()
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--populated")
    }
  }

  @Test func queueSignedOut() async throws {
    let harness = Harness()
    harness.tokens.setValue([:])
    try await withQueue(harness, active: []) { model in
      try await renderQueue(model, named: "queue--signed-out")
    }
  }

  @Test func queueLoading() async throws {
    let harness = Harness()
    let gate = QueueGate()
    harness.listGate.setValue(gate)
    try await withDependencies {
      harness.install(&$0)
    } operation: {
      let session = PlayolaSessionModel(allowsServerSwitching: true)
      await session.appLaunched()
      let model = SourcetapeQueueModel(session: session)
      let start = Task { await model.start() }
      await gate.waitUntilStarted()
      try await renderQueue(model, named: "queue--loading")
      gate.open()
      await start.value
    }
  }

  @Test func queueEmpty() async throws {
    let harness = Harness()
    try await withQueue(harness, active: []) { model in
      try await renderQueue(model, named: "queue--empty")
    }
  }

  @Test func queueOffline() async throws {
    let harness = Harness()
    let active = [
      SourcetapeFixtures.wildflowers, SourcetapeFixtures.shakeyGraves, SourcetapeFixtures.waylon,
    ]
    harness.setAutoDownload(false)
    try await withQueue(harness, active: active) { model in
      harness.listError.setValue(URLError(.notConnectedToInternet))
      await model.refreshTapped()
      setAutoDownload(true)
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--offline")
    }
  }

  @Test func queueAutoDownloadOff() async throws {
    let harness = Harness()
    let active = [
      SourcetapeFixtures.wildflowers, SourcetapeFixtures.kaceyMusgraves, SourcetapeFixtures.waylon,
    ]
    harness.setAutoDownload(false)
    harness.plan(SourcetapeFixtures.waylon.downloadUrl!, .hold)
    let entries = [try harness.localTape(SourcetapeFixtures.kaceyMusgraves.id)]
    try await withQueue(harness, active: active, finished: [], entries: entries) { model in
      model.downloadTapped(SourcetapeFixtures.waylon.id)
      await Task.megaYield()
      harness.progress(SourcetapeFixtures.waylon.id, received: 63, expected: 100)
      await Task.megaYield()
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--auto-download-off")
      harness.completeHeld(SourcetapeFixtures.waylon.id)
    }
  }

  @Test func queueFinishedExpanded() async throws {
    let harness = Harness()
    let active = [SourcetapeFixtures.wildflowers, SourcetapeFixtures.shakeyGraves]
    try await withQueue(harness, active: active) { model in
      model.activeSectionToggled()
      model.finishedSectionToggled()
      model.rowTapped("margo")
      try await renderQueue(model, named: "queue--finished-expanded")
    }
  }

  @Test func queueRowContextMenu() async throws {
    let harness = Harness()
    try await withQueue(harness, active: populatedActive) { model in
      model.finishedSectionToggled()
      let id = SourcetapeFixtures.wildflowers.id
      model.rowTapped(id)
      let menu = ContextMenuRender(items: Self.contextMenuItems(model.contextMenu(for: id)))
      try await renderQueue(
        model, named: "queue--row-context-menu",
        overlay: menu.frame(width: 230).padding(.leading, 430).padding(.top, 197))
    }
  }

  @Test func queueLowDiskPaused() async throws {
    let harness = Harness()
    harness.freeBytes.setValue(2_100_000_000)
    let active = [
      SourcetapeFixtures.wildflowers, SourcetapeFixtures.shakeyGraves, SourcetapeFixtures.waylon,
    ]
    try await withQueue(harness, active: active) { model in
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--low-disk-paused")
    }
  }

  @Test func queueTapeRemoved() async throws {
    let harness = Harness()
    let active = populatedActive.map {
      $0.id == SourcetapeFixtures.shakeyGraves.id ? SourcetapeFixtures.robertEarlKeen : $0
    }
    try await withQueue(harness, active: active) { model in
      model.finishedSectionToggled()
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--tape-removed")
    }
  }

  /// The removed row after a relaunch: Playola no longer lists the tape, so its details come
  /// from the project's saved link alone.
  @Test func queueTapeRemovedAfterRelaunch() async throws {
    let harness = Harness()
    let removed = SourcetapeFixtures.robertEarlKeen
    let active = populatedActive.filter { $0.id != SourcetapeFixtures.shakeyGraves.id }
    let entries =
      try Self.localEntries(harness, ids: Set(active.map(\.id)))
      + [try harness.localTape(removed.id, pie: true)]
    harness.playolaLinks.setValue([
      harness.pieURL(removed.id).path: PlayolaTapeLink(
        environment: .production, stationId: removed.stationId, sourceTapeId: removed.id,
        stationName: removed.station?.name ?? "", sourceTapeName: removed.name,
        durationMS: removed.durationMS, createdAt: removed.createdAt)
    ])
    try await withQueue(harness, active: active, entries: entries) { model in
      model.finishedSectionToggled()
      model.rowTapped(SourcetapeFixtures.wildflowers.id)
      try await renderQueue(model, named: "queue--tape-removed-after-relaunch")
    }
  }

  @Test func queueFirstCheckFails() async throws {
    let harness = Harness()
    harness.listError.setValue(URLError(.notConnectedToInternet))
    try await withDependencies {
      harness.install(&$0)
    } operation: {
      let model = await harness.startedModel()
      try await renderQueue(model, named: "queue--first-check-fails")
    }
  }

  @Test func menusFileWindowContext() async throws {
    let harness = Harness()
    try await withQueue(harness, active: populatedActive) { queue in
      let project = Self.sourcetapeProject(SourcetapeFixtures.wildflowers, queue: queue)
      let commands = SourcetapeCommandsModel(queue: queue, project: project)
      let forwarder = FileMenuForwarder()
      let window = NSWindow()
      forwarder.activeWindow = { window }
      forwarder.isSourcetapeWindow = { _ in true }
      @MainActor func guarded(_ title: String, _ action: Selector, _ shortcut: String = "")
        -> MenuItem
      {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        return MenuItem(
          title, shortcut: shortcut, isDisabled: !forwarder.validateMenuItem(item))
      }
      let file: [MenuItem] = [
        MenuItem("New", shortcut: "⌘N"),
        MenuItem("Open…", shortcut: "⌘O"),
        MenuItem("Open Recent", shortcut: "›"),
        MenuItem("Re-import (Ignore Cache)", shortcut: "⇧⌘R"),
        MenuItem(
          commands.refreshMenuLabel, isDisabled: commands.isRefreshDisabled, isNew: true,
          separatorAbove: true),
        MenuItem("Close", shortcut: "⌘W", separatorAbove: true),
        guarded("Duplicate", #selector(NSDocument.duplicate(_:)), "⇧⌘S"),
        guarded("Rename…", #selector(NSDocument.rename(_:))),
        guarded("Move To…", #selector(NSDocument.move(_:))),
        MenuItem("Revert To", shortcut: "›"),
        MenuItem(
          commands.markMenuLabel, isDisabled: commands.isMarkDisabled, isNew: true,
          separatorAbove: true),
      ]
      let windowMenu = Self.windowMenuItems(queue: queue, project: project)
      let context = Self.contextMenuItems(queue.contextMenu(for: SourcetapeFixtures.wildflowers.id))
      let view = HStack(alignment: .top, spacing: 40) {
        MenuColumn(title: "File", items: file)
        MenuColumn(title: "Window", items: windowMenu)
        MenuColumn(title: "Sourcetapes window (right-click a row)", items: context)
      }
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .background(Color(white: 0.12))
      try render(view, named: "menus--file-window-context", size: CGSize(width: 1100, height: 560))
    }
  }

  @Test func settingsAutoDownloadToggle() async throws {
    let harness = Harness()
    try await withDependencies {
      harness.install(&$0)
    } operation: {
      let session = PlayolaSessionModel(allowsServerSwitching: true)
      await session.appLaunched()
      let model = PlayolaSettingsModel(session: session)
      try await renderWindow(
        PlayolaSettingsView(model: model), title: model.tabTitle,
        named: "settings--auto-download-toggle", size: CGSize(width: 580, height: 400))
    }
  }

  private typealias Harness = SourcetapeQueueHarness

  /// Wildflowers downloaded, Shakey Graves in progress, Kacey Musgraves downloading, Waylon
  /// waiting for a slot and Gruene Hall failed — the design's ACTIVE section.
  private var populatedActive: [SourceTape] {
    [
      SourcetapeFixtures.wildflowers, SourcetapeFixtures.shakeyGraves,
      SourcetapeFixtures.kaceyMusgraves, SourcetapeFixtures.waylon, SourcetapeFixtures.grueneHall,
    ]
  }

  /// Signs in, loads `active` and `finished` from a stand-in Playola, then hands over the started
  /// queue. The populated ACTIVE section's downloads are staged with auto-download off, so the
  /// failure lands first and the second slot is held by a finished tape's re-download further
  /// down the list, leaving Waylon waiting; auto-download is then turned back on.
  private func withQueue(
    _ harness: Harness, active: [SourceTape], finished: [SourceTape] = SourcetapeFixtures.finished,
    entries: [TapeIndexEntry]? = nil,
    _ body: (SourcetapeQueueModel) async throws -> Void
  ) async throws {
    let ids = Set(active.map(\.id))
    let staged = ids.contains(SourcetapeFixtures.grueneHall.id)
    let removedID = SourcetapeFixtures.robertEarlKeen.id
    var localEntries = try entries ?? Self.localEntries(harness, ids: ids)
    if ids.contains(removedID) {
      localEntries.append(try harness.localTape(removedID, pie: true))
    }
    harness.serverTapes.setValue(active + finished)
    let filler = finished.last?.id ?? ""
    if staged {
      harness.setAutoDownload(false)
      harness.plan(SourcetapeFixtures.kaceyMusgraves.downloadUrl!, .hold)
      harness.plan(Harness.downloadURL(filler), .hold)
      harness.plan(
        SourcetapeFixtures.grueneHall.downloadUrl!, .fail(URLError(.networkConnectionLost)))
    }
    try await withDependencies {
      harness.install(&$0, entries: localEntries)
    } operation: {
      let model = await harness.startedModel()
      if ids.contains(removedID) {
        harness.serverTapes.withValue { $0.removeAll { $0.id == removedID } }
        await model.refreshTapped()
      }
      if staged {
        model.downloadTapped(SourcetapeFixtures.grueneHall.id)
        await model.backgroundWorkFinished()
        model.downloadTapped(filler)
        model.downloadTapped(SourcetapeFixtures.kaceyMusgraves.id)
        model.downloadTapped(SourcetapeFixtures.waylon.id)
        await Task.megaYield()
        harness.progress(SourcetapeFixtures.kaceyMusgraves.id, received: 42, expected: 100)
        await Task.megaYield()
        setAutoDownload(true)
      }
      try await body(model)
      if staged {
        harness.completeHeld(SourcetapeFixtures.kaceyMusgraves.id)
        harness.completeHeld(filler)
      }
    }
  }

  /// Wildflowers and Kacey Musgraves are only downloaded; Shakey Graves also has a project
  /// edited yesterday.
  private static func localEntries(_ harness: Harness, ids: Set<String>) throws -> [TapeIndexEntry]
  {
    var entries: [TapeIndexEntry] = []
    if ids.contains(SourcetapeFixtures.wildflowers.id) {
      entries.append(try harness.localTape(SourcetapeFixtures.wildflowers.id))
    }
    if ids.contains(SourcetapeFixtures.shakeyGraves.id) {
      entries.append(
        try harness.localTape(
          SourcetapeFixtures.shakeyGraves.id, pie: true, pieModifiedAt: Harness.yesterday))
    }
    return entries
  }

  /// Settings ▸ Playola ▸ Download automatically, written through the shared key.
  private func setAutoDownload(_ enabled: Bool) {
    @Shared(.autoDownloadNewSourcetapes) var autoDownload
    $autoDownload.withLock { $0 = enabled }
  }

  private static func sourcetapeProject(
    _ tape: SourceTape, queue: SourcetapeQueueModel
  ) -> ProjectModel {
    let (sink, _) = ProjectDocumentSink.recorder()
    var file = Fixtures.projectFile()
    file.playolaLink = PlayolaTapeLink(
      environment: .production, stationId: tape.stationId, sourceTapeId: tape.id,
      stationName: tape.station?.name ?? "", sourceTapeName: tape.name)
    let model = ProjectModel(
      file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
      sink: sink)
    model.sourcetapeBridge = queue.projectBridge
    return model
  }

  private static func windowMenuItems(
    queue: SourcetapeQueueModel, project: ProjectModel
  ) -> [MenuItem] {
    [
      MenuItem("Minimize", shortcut: "⌘M"),
      MenuItem("Zoom"),
      MenuItem(queue.windowTitle, shortcut: "⇧⌘0", isNew: true, separatorAbove: true),
      MenuItem("Bring All to Front", separatorAbove: true),
      MenuItem(queue.windowTitle, separatorAbove: true),
      MenuItem("✓ " + (project.suggestedDocumentName ?? "")),
    ]
  }

  private static func contextMenuItems(_ menu: SourcetapeQueueModel.ContextMenu) -> [MenuItem] {
    [
      MenuItem(menu.openTitle),
      MenuItem(menu.markTitle, isDisabled: menu.isMarkDisabled),
      MenuItem(menu.retryTitle, isDisabled: menu.isRetryDisabled, separatorAbove: true),
      MenuItem(menu.redownloadTitle, isDisabled: menu.isRedownloadDisabled),
    ]
  }

  private func renderQueue(
    _ model: SourcetapeQueueModel, named name: String, overlay: some View = EmptyView()
  ) async throws {
    try await renderWindow(
      SourcetapeQueueView(model: model)
        .overlay(alignment: .topLeading) { overlay },
      title: model.windowTitle, named: name, size: CGSize(width: 1100, height: 720))
  }

  /// A loaded project opened from a sourcetape, with three clips (the fixture's own plus two),
  /// signed in and with the queue loaded so Mark Finished is live.
  private func sourcetapeProject() async -> ProjectModel {
    var file = Fixtures.projectFile()
    file.playolaLink = Fixtures.playolaTapeLink(
      sourceTapeName: "Wildflowers Interview — Tom Petty tribute")
    let (sink, _) = ProjectDocumentSink.recorder()
    let model = withDependencies {
      $0.waveform = .previewValue
    } operation: {
      ProjectModel(
        file: file, plan: Fixtures.editPlan(), audio: .sessionFile(Fixtures.canonicalAudioURL),
        packageURL: URL(fileURLWithPath: "/tmp/Playola Projects/Wildflowers Interview.pie"),
        sink: sink)
    }
    model.sourcetapeBridge = SourcetapeQueueBridge(
      snapshot: { _ in
        SourcetapeQueueBridge.Snapshot(
          environment: .staging, tapeState: .active, isUpdating: false)
      },
      toggleFinished: { _ in .updated })
    await withDependencies {
      $0.waveform = .previewValue
    } operation: {
      await model.viewAppeared()
      await model.editor?.loadWaveform()
    }
    if let editor = model.editor {
      markClip(editor, words: 0...12)
      markClip(editor, words: 20...40)
    }
    return model
  }

  private func editor() async -> EditorModel {
    let model = withDependencies {
      $0.waveform = .previewValue
    } operation: {
      EditorModel(
        sourceURL: URL(fileURLWithPath: "/clip.m4a"),
        canonicalAudioURL: Fixtures.canonicalAudioURL, editPlan: Fixtures.editPlan())
    }
    await model.loadWaveform()
    return model
  }

  private func markClip(_ model: EditorModel, words: ClosedRange<Int>) {
    let ranges = model.transcript.document.wordRanges
    model.transcript.transcriptDragBegan(atUTF16Offset: ranges[words.lowerBound].range.location)
    model.transcript.transcriptDragged(toUTF16Offset: ranges[words.upperBound].range.location)
    model.addSliceTapped()
  }

  /// Renders `view` as a window's content with its title bar and SwiftUI toolbar attached, and
  /// captures the whole window frame, chrome included.
  private func renderWindow(
    _ view: some View, title: String, named name: String,
    size: CGSize = CGSize(width: 1280, height: 800)
  ) async throws {
    let directory = try #require(screensDirectory)
    let hosting = NSHostingView(
      rootView: view.frame(width: size.width, height: size.height)
        .preferredColorScheme(.dark))
    hosting.sceneBridgingOptions = [.toolbars, .title]
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered,
      defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: .darkAqua)
    window.title = title
    window.toolbarStyle = .unified
    window.contentView = hosting
    window.orderFront(nil)
    defer { window.close() }
    for _ in 0..<5 {
      await Task.megaYield()
      hosting.layoutSubtreeIfNeeded()
    }
    window.title = title
    let frame = try #require(window.contentView?.superview)
    frame.layoutSubtreeIfNeeded()
    let bitmap = try #require(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
    frame.cacheDisplay(in: frame.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appendingPathComponent("\(name).png"))
  }

  private func render(
    _ view: some View, named name: String, size: CGSize = CGSize(width: 1280, height: 800)
  ) throws {
    let directory = try #require(screensDirectory)
    let hosting = NSHostingView(rootView: view.frame(width: size.width, height: size.height))
    let window = NSWindow(
      contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: .darkAqua)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let png = try #require(bitmap.representation(using: .png, properties: [:]))
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try png.write(to: directory.appendingPathComponent("\(name).png"))
  }
}

// MARK: - Menus drawn as lists

/// One row of a menu drawn as a plain list. AppKit menus and context menus are popups that
/// offscreen rendering can't capture, so the renders draw their items instead.
private struct MenuItem: Identifiable {
  let id = UUID()
  var title: String
  var shortcut = ""
  var isDisabled = false
  /// Added by this feature; drawn highlighted.
  var isNew = false
  var separatorAbove = false

  init(
    _ title: String, shortcut: String = "", isDisabled: Bool = false, isNew: Bool = false,
    separatorAbove: Bool = false
  ) {
    self.title = title
    self.shortcut = shortcut
    self.isDisabled = isDisabled
    self.isNew = isNew
    self.separatorAbove = separatorAbove
  }
}

private struct MenuItemsList: View {
  let items: [MenuItem]
  var highlightsFirst = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
        if item.separatorAbove {
          Divider().padding(.vertical, 2)
        }
        HStack {
          Text(item.title)
            .foregroundStyle(item.isDisabled ? Color.white.opacity(0.35) : .white)
          Spacer(minLength: 24)
          if item.isNew {
            Text("new").font(.system(size: 10, weight: .semibold)).foregroundStyle(.blue)
          }
          Text(item.shortcut).foregroundStyle(Color.white.opacity(0.45))
        }
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
          RoundedRectangle(cornerRadius: 4).fill(
            highlightsFirst && index == 0
              ? Color.accentColor : item.isNew ? Color.blue.opacity(0.25) : .clear))
      }
    }
    .padding(5)
    .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.17)))
    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.white.opacity(0.12)))
  }
}

private struct MenuColumn: View {
  let title: String
  let items: [MenuItem]

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(title)
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.12)))
      MenuItemsList(items: items)
    }
    .frame(width: 320, alignment: .leading)
    .foregroundStyle(.white)
  }
}

private struct ContextMenuRender: View {
  let items: [MenuItem]

  var body: some View {
    MenuItemsList(items: items, highlightsFirst: true)
      .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
  }
}
