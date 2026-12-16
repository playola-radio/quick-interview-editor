import AppKit
import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

@MainActor
@Suite(.serialized)
struct SourcetapeDocumentClientTests {
  static let tapeA = TapeIndexKey(environment: .production, sourceTapeId: "a")
  static let tapeB = TapeIndexKey(environment: .production, sourceTapeId: "b")
  static let request = SourcetapeLaunchRequest(
    link: PlayolaTapeLink(
      environment: .production, stationId: "s1", sourceTapeId: "a", stationName: "Station",
      sourceTapeName: "Tape A"),
    audioURL: URL(fileURLWithPath: "/tmp/a.wav"))

  static func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }

  @Test func windowForKeyReturnsFirstMatchingRegistration() {
    let registry = SourcetapeWindowRegistry()
    let first = Self.makeWindow()
    let duplicate = Self.makeWindow()
    let other = Self.makeWindow()
    registry.register(key: Self.tapeB, window: other)
    registry.register(key: Self.tapeA, window: first)
    registry.register(key: Self.tapeA, window: duplicate)

    #expect(registry.window(for: Self.tapeA) === first)
    #expect(registry.window(for: Self.tapeB) === other)
    #expect(registry.window(for: TapeIndexKey(environment: .staging, sourceTapeId: "a")) == nil)
  }

  @Test func unregisterRemovesOnlyTheCallersOwnRegistration() {
    let registry = SourcetapeWindowRegistry()
    let first = Self.makeWindow()
    let duplicate = Self.makeWindow()
    let firstRegistration = registry.register(key: Self.tapeA, window: first)
    registry.register(key: Self.tapeA, window: duplicate)

    registry.unregister(firstRegistration)

    #expect(registry.window(for: Self.tapeA) === duplicate)
    #expect(!registry.isSourcetapeWindow(first))
    #expect(registry.isSourcetapeWindow(duplicate))
  }

  @Test func closedWindowsNoLongerMatch() {
    let registry = SourcetapeWindowRegistry()
    autoreleasepool {
      let window = Self.makeWindow()
      registry.register(key: Self.tapeA, window: window)
      #expect(registry.window(for: Self.tapeA) === window)
    }

    #expect(registry.window(for: Self.tapeA) == nil)
    #expect(!registry.focus(key: Self.tapeA))
  }

  @Test func launchRequestIsConsumedOnce() {
    expectNoDifference(SourcetapeWindowRegistry.consumeLaunchRequest(), nil)

    SourcetapeWindowRegistry.setLaunchRequest(.sourcetape(Self.request))

    expectNoDifference(SourcetapeWindowRegistry.consumeLaunchRequest(), .sourcetape(Self.request))
    expectNoDifference(SourcetapeWindowRegistry.consumeLaunchRequest(), nil)
  }

  @Test func laterLaunchRequestReplacesAnUnconsumedOne() {
    let audio = URL(fileURLWithPath: "/tmp/local.m4a")
    SourcetapeWindowRegistry.setLaunchRequest(.sourcetape(Self.request))
    SourcetapeWindowRegistry.setLaunchRequest(.localAudio(audio))

    expectNoDifference(SourcetapeWindowRegistry.consumeLaunchRequest(), .localAudio(audio))
  }
}
