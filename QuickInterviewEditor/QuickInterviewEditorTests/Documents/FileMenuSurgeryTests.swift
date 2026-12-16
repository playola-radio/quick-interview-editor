import AppKit
import CustomDump
import Testing

@testable import PlayolaInterviewEditor

/// `FileMenuSurgery` greys out Duplicate, Rename… and Move To… for a sourcetape window and
/// forwards them untouched for a local one. Exercised against a hand-built File menu and a spy
/// document, mirroring `SaveMenuSurgeryTests`.
@MainActor
struct FileMenuSurgeryTests {

  final class SpyDocument: NSDocument {
    var actions: [String] = []
    var validated: [Selector] = []

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
      if let action = menuItem.action { validated.append(action) }
      return true
    }
    override func duplicate(_ sender: Any?) { actions.append("duplicate") }
    override func rename(_ sender: Any?) { actions.append("rename") }
    override func move(_ sender: Any?) { actions.append("move") }
  }

  private func fileMenu() -> NSMenu {
    let menu = NSMenu(title: "File")
    let items: [NSMenuItem] = [
      NSMenuItem(
        title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
      NSMenuItem(
        title: "Duplicate", action: #selector(NSDocument.duplicate(_:)), keyEquivalent: "S"),
      NSMenuItem(title: "Rename…", action: #selector(NSDocument.rename(_:)), keyEquivalent: ""),
      NSMenuItem(title: "Move To…", action: #selector(NSDocument.move(_:)), keyEquivalent: ""),
      NSMenuItem(
        title: "Save As…", action: #selector(NSDocument.saveAs(_:)), keyEquivalent: ""),
    ]
    for item in items { menu.addItem(item) }
    return menu
  }

  private func documentWindow() -> (NSWindow, SpyDocument) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .titled,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let document = SpyDocument()
    document.addWindowController(NSWindowController(window: window))
    return (window, document)
  }

  private func forwarder(window: NSWindow, isSourcetape: Bool) -> FileMenuForwarder {
    let forwarder = FileMenuForwarder()
    forwarder.activeWindow = { window }
    forwarder.isSourcetapeWindow = { _ in isSourcetape }
    return forwarder
  }

  @Test func retargetsOnlyDuplicateRenameAndMove() {
    let menu = fileMenu()
    let forwarder = FileMenuForwarder()

    expectNoDifference(FileMenuSurgery.retarget(menu, to: forwarder), 3)

    let retargeted = menu.items.filter { $0.target === forwarder }.map(\.title)
    expectNoDifference(retargeted, ["Duplicate", "Rename…", "Move To…"])
  }

  @Test func recursesIntoSubmenusAndIsIdempotent() {
    let main = NSMenu(title: "MainMenu")
    let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    fileItem.submenu = fileMenu()
    main.addItem(fileItem)
    let forwarder = FileMenuForwarder()

    expectNoDifference(FileMenuSurgery.retarget(main, to: forwarder), 3)
    expectNoDifference(FileMenuSurgery.retarget(main, to: forwarder), 0)
  }

  @Test func aSourcetapeWindowDisablesTheGuardedItems() {
    let (window, document) = documentWindow()
    let menu = fileMenu()
    let forwarder = forwarder(window: window, isSourcetape: true)
    FileMenuSurgery.retarget(menu, to: forwarder)

    for item in menu.items where item.target === forwarder {
      #expect(!forwarder.validateMenuItem(item), "\(item.title)")
    }
    forwarder.duplicateDocument(nil)
    forwarder.renameDocument(nil)
    forwarder.moveDocument(nil)
    expectNoDifference(document.actions, [])
  }

  @Test func aLocalWindowForwardsValidationAndActionsToItsDocument() {
    let (window, document) = documentWindow()
    let menu = fileMenu()
    let forwarder = forwarder(window: window, isSourcetape: false)
    FileMenuSurgery.retarget(menu, to: forwarder)

    for item in menu.items where item.target === forwarder {
      #expect(forwarder.validateMenuItem(item), "\(item.title)")
    }
    expectNoDifference(
      document.validated,
      [
        #selector(NSDocument.duplicate(_:)), #selector(NSDocument.rename(_:)),
        #selector(NSDocument.move(_:)),
      ])

    forwarder.duplicateDocument(nil)
    forwarder.renameDocument(nil)
    forwarder.moveDocument(nil)
    expectNoDifference(document.actions, ["duplicate", "rename", "move"])
  }

  /// A window with a document-modal sheet up (an off-screen test window can't attach a real one).
  final class SheetedWindow: NSWindow {
    override var attachedSheet: NSWindow? { NSWindow() }
  }

  @Test func aSheetOverALocalWindowDisablesTheGuardedItems() {
    let window = SheetedWindow(
      contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: .titled,
      backing: .buffered, defer: true)
    window.isReleasedWhenClosed = false
    let document = SpyDocument()
    document.addWindowController(NSWindowController(window: window))
    let forwarder = forwarder(window: window, isSourcetape: false)
    let item = NSMenuItem(
      title: "Duplicate", action: #selector(NSDocument.duplicate(_:)), keyEquivalent: "S")

    #expect(!forwarder.validateMenuItem(item))
    forwarder.duplicateDocument(nil)
    expectNoDifference(document.actions, [])
  }

  @Test func noDocumentWindowDisablesTheGuardedItems() {
    let forwarder = FileMenuForwarder()
    forwarder.activeWindow = { nil }
    let item = NSMenuItem(
      title: "Duplicate", action: #selector(NSDocument.duplicate(_:)), keyEquivalent: "S")
    #expect(!forwarder.validateMenuItem(item))
  }

  @Test func cancellingTheInitialImportReenablesTheItems() {
    let registry = SourcetapeWindowRegistry()
    let registration = DocumentWindowBridge.WindowRegistration(registry: registry)
    let (window, _) = documentWindow()
    let forwarder = FileMenuForwarder()
    forwarder.activeWindow = { window }
    forwarder.isSourcetapeWindow = { registry.isSourcetapeWindow($0) }
    let item = NSMenuItem(
      title: "Duplicate", action: #selector(NSDocument.duplicate(_:)), keyEquivalent: "S")
    registration.sync(
      key: TapeIndexKey(environment: .staging, sourceTapeId: "tape-1"), window: window)
    #expect(!forwarder.validateMenuItem(item))

    registration.sync(key: nil, window: window)

    #expect(forwarder.validateMenuItem(item))
  }
}
