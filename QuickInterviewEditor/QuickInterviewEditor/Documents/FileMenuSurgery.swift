import AppKit

/// Greys out File ▸ Duplicate (⇧⌘S), Rename… and Move To… while a sourcetape project window is
/// in front, so the managed `.pie` the tape index points at can't be renamed, moved or copied
/// out from under it. Local-project windows behave exactly as before.
///
/// The File menu auto-enables these items against the front `NSDocument`, so they can't simply
/// be removed (as `SaveMenuSurgery` does with Save). Instead each item is retargeted at a
/// forwarder whose validation answers "no" for a sourcetape window and otherwise defers — both
/// validation and the action itself — to that window's document.
enum FileMenuSurgery {
  /// The `NSDocument` actions the forwarder guards: `duplicateDocument:`, `renameDocument:` and
  /// `moveDocument:`.
  static let guardedActions: Set<Selector> = [
    #selector(NSDocument.duplicate(_:)),
    #selector(NSDocument.rename(_:)),
    #selector(NSDocument.move(_:)),
  ]

  /// Points every guarded item in `menu` and its submenus at `forwarder`. Returns how many items
  /// were retargeted; idempotent.
  @MainActor
  @discardableResult
  static func retarget(_ menu: NSMenu, to forwarder: FileMenuForwarder = .shared) -> Int {
    var retargeted = 0
    for item in menu.items {
      if let action = item.action, guardedActions.contains(action) {
        if item.target !== forwarder {
          item.target = forwarder
          retargeted += 1
        }
      } else if let submenu = item.submenu {
        retargeted += retarget(submenu, to: forwarder)
      }
    }
    return retargeted
  }
}

/// The target of the guarded File menu items. See `FileMenuSurgery`.
@MainActor
final class FileMenuForwarder: NSObject, NSMenuItemValidation {
  static let shared = FileMenuForwarder()

  /// The window the File menu acts on.
  var activeWindow: () -> NSWindow? = { FileMenuForwarder.activeDocumentWindow() }
  var isSourcetapeWindow: (NSWindow) -> Bool = {
    SourcetapeWindowRegistry.shared.isSourcetapeWindow($0)
  }

  /// The key window when it owns a document, else the main window — so a key sheet or popover
  /// over a document window doesn't change the answer.
  static func activeDocumentWindow() -> NSWindow? {
    if let key = NSApp.keyWindow, key.windowController?.document != nil { return key }
    return NSApp.mainWindow
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let window = activeWindow(), !isSourcetapeWindow(window),
      let document = Self.document(of: window)
    else { return false }
    return document.validateMenuItem(menuItem)
  }

  @objc func duplicateDocument(_ sender: Any?) {
    forwardedDocument()?.duplicate(sender)
  }

  @objc func renameDocument(_ sender: Any?) {
    forwardedDocument()?.rename(sender)
  }

  @objc func moveDocument(_ sender: Any?) {
    forwardedDocument()?.move(sender)
  }

  private func forwardedDocument() -> NSDocument? {
    guard let window = activeWindow(), !isSourcetapeWindow(window) else { return nil }
    return Self.document(of: window)
  }

  private static func document(of window: NSWindow) -> NSDocument? {
    window.windowController?.document as? NSDocument
  }
}
