import AppKit
import CustomDump
import Testing

@testable import PlayolaInterviewEditor

/// `SaveMenuSurgery` hides the plain File ▸ Save (⌘S) command `DocumentGroup` installs, because
/// pressing it deadlocks the main thread against autosave-in-place (HANG REPORT 2026-09-09). These
/// exercise the pure menu edit against a hand-built File menu — no live `NSDocument`/`NSWindow` —
/// mirroring `DocumentWindowBridgeTests`.
@MainActor
struct SaveMenuSurgeryTests {

  private func fileMenu() -> NSMenu {
    let menu = NSMenu(title: "File")
    let items: [NSMenuItem] = [
      NSMenuItem(
        title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
      NSMenuItem(
        title: "Save", action: #selector(NSDocument.save(_:)), keyEquivalent: "s"),
      NSMenuItem(
        title: "Duplicate", action: #selector(NSDocument.duplicate(_:)), keyEquivalent: "S"),
      NSMenuItem(
        title: "Save As…", action: #selector(NSDocument.saveAs(_:)), keyEquivalent: ""),
      NSMenuItem(
        title: "Revert to Saved", action: #selector(NSDocument.revertToSaved(_:)),
        keyEquivalent: ""),
    ]
    for item in items { menu.addItem(item) }
    return menu
  }

  private func visibleTitles(_ menu: NSMenu) -> [String] {
    menu.items.filter { !$0.isHidden }.map(\.title)
  }

  @Test func hidesOnlyPlainSave() {
    let file = fileMenu()

    expectNoDifference(SaveMenuSurgery.hidePlainSave(in: file), 1)

    expectNoDifference(visibleTitles(file), ["Close", "Duplicate", "Save As…", "Revert to Saved"])
  }

  /// SwiftUI owns the File menu and rebuilds it by position when the front window changes scene
  /// (Sourcetapes ↔ project). Removing Save shifted every later item and SwiftUI dropped Save As…
  /// through Revert and the commands after them (QA F7), so the item count must not change.
  @Test func keepsEveryItemInTheMenu() {
    let file = fileMenu()

    SaveMenuSurgery.hidePlainSave(in: file)

    expectNoDifference(file.items.count, 5)
  }

  @Test func recursesIntoSubmenusSoTheMainMenuTreeIsCovered() {
    let main = NSMenu(title: "MainMenu")
    let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    fileItem.submenu = fileMenu()
    main.addItem(fileItem)

    expectNoDifference(SaveMenuSurgery.hidePlainSave(in: main), 1)
    expectNoDifference(
      visibleTitles(fileItem.submenu!), ["Close", "Duplicate", "Save As…", "Revert to Saved"])
  }

  @Test func isIdempotent() {
    let file = fileMenu()
    expectNoDifference(SaveMenuSurgery.hidePlainSave(in: file), 1)
    expectNoDifference(SaveMenuSurgery.hidePlainSave(in: file), 0)
  }

  /// The whole fix rides on matching AppKit's plain-Save action. If `NSDocument.save(_:)` ever
  /// stopped bridging to `saveDocument:`, the surgery would silently match nothing and the hang
  /// would return. Lock the selector identity so that regression fails a test, not a user.
  @Test func plainSaveSelectorIsSaveDocument() {
    expectNoDifference(NSStringFromSelector(#selector(NSDocument.save(_:))), "saveDocument:")
  }
}
