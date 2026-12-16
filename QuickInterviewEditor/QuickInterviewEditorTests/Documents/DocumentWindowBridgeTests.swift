import AppKit
import CustomDump
import Testing

@testable import PlayolaInterviewEditor

/// The decisions behind `DocumentWindowBridge`: what name, if any, gets written to the backing
/// `NSDocument.displayName`, and how a window's registry entry follows its sourcetape key —
/// without a live `NSDocument` hierarchy.
@MainActor
struct DocumentWindowBridgeTests {

  private typealias View = DocumentWindowBridge.BridgeView

  @Test func appliesSuggestionToUnsavedUntitledDocument() {
    expectNoDifference(
      View.nameToApply(
        suggested: "my interview", currentDisplayName: "Untitled", isSaved: false,
        isSourcetape: false),
      "my interview")
  }

  @Test func doesNotTouchSavedLocalDocument() {
    expectNoDifference(
      View.nameToApply(
        suggested: "my interview", currentDisplayName: "Untitled", isSaved: true,
        isSourcetape: false),
      nil)
  }

  @Test func noOpWhenNameAlreadyApplied() {
    expectNoDifference(
      View.nameToApply(
        suggested: "my interview", currentDisplayName: "my interview", isSaved: false,
        isSourcetape: false),
      nil)
  }

  @Test func noOpWhenSuggestionIsNilOrEmpty() {
    expectNoDifference(
      View.nameToApply(
        suggested: nil, currentDisplayName: "Untitled", isSaved: false, isSourcetape: false), nil)
    expectNoDifference(
      View.nameToApply(
        suggested: "", currentDisplayName: "Untitled", isSaved: false, isSourcetape: false), nil)
  }

  @Test func aTranscribingSourcetapeWindowIsTitledWithTheTapeName() {
    expectNoDifference(
      View.nameToApply(
        suggested: "Wildflowers Interview", currentDisplayName: "Untitled", isSaved: false,
        isSourcetape: true),
      "Wildflowers Interview")
  }

  @Test func aSavedSourcetapeWindowKeepsTheTapeNameOverADisambiguatedFilename() {
    expectNoDifference(
      View.nameToApply(
        suggested: "Wildflowers: Interview", currentDisplayName: "Wildflowers- Interview 2",
        isSaved: true, isSourcetape: true),
      "Wildflowers: Interview")
  }

  // MARK: - Registry

  private let key = TapeIndexKey(environment: .staging, sourceTapeId: "tape-1")

  @Test func registersTheWindowForItsKey() {
    let registry = SourcetapeWindowRegistry()
    let registration = DocumentWindowBridge.WindowRegistration(registry: registry)
    let window = makeWindow()

    registration.sync(key: key, window: window)

    #expect(registry.window(for: key) === window)
    #expect(registry.isSourcetapeWindow(window))
  }

  @Test func clearingTheKeyUnregistersTheWindow() {
    let registry = SourcetapeWindowRegistry()
    let registration = DocumentWindowBridge.WindowRegistration(registry: registry)
    let window = makeWindow()
    registration.sync(key: key, window: window)

    registration.sync(key: nil, window: window)

    #expect(registry.window(for: key) == nil)
    #expect(!registry.isSourcetapeWindow(window))
  }

  @Test func closingADuplicatedCopyLeavesThePrimaryRegistered() {
    let registry = SourcetapeWindowRegistry()
    let primary = DocumentWindowBridge.WindowRegistration(registry: registry)
    let copy = DocumentWindowBridge.WindowRegistration(registry: registry)
    let primaryWindow = makeWindow()
    let copyWindow = makeWindow()
    primary.sync(key: key, window: primaryWindow)
    copy.sync(key: key, window: copyWindow)

    copy.sync(key: nil, window: nil)

    #expect(registry.window(for: key) === primaryWindow)
    #expect(!registry.isSourcetapeWindow(copyWindow))
  }

  @Test func repeatedSyncsKeepOneRegistration() {
    let registry = SourcetapeWindowRegistry()
    let registration = DocumentWindowBridge.WindowRegistration(registry: registry)
    let window = makeWindow()
    registration.sync(key: key, window: window)
    let first = registration.current

    registration.sync(key: key, window: window)

    #expect(registration.current === first)
    registration.sync(key: nil, window: nil)
    #expect(registry.window(for: key) == nil)
  }

  private func makeWindow() -> NSWindow {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .titled,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    return window
  }
}
