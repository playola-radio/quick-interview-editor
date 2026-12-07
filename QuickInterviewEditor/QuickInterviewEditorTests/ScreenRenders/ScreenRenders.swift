import AppKit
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
