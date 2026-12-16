import AppKit
import ConcurrencyExtras
import Dependencies
import Foundation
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
          environment: .staging, hasLoaded: true, tapeState: .active,
          isUpdating: false)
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
