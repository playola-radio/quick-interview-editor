import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Connects a project window's SwiftUI content to the AppKit objects `DocumentGroup` hides: the
/// window and its backing `NSDocument`. It
/// - gives a still-unsaved window a default save name (SwiftUI offers no hook, so it sets the
///   document's `displayName`; the `.pie` extension comes from the document type), and keeps a
///   sourcetape window titled with the tape's name even after it is saved,
/// - keeps the window's `SourcetapeWindowRegistry` entry in step with the model's sourcetape key,
/// - performs the managed Save As (`ProjectDocument.managedSaver`) on the backing document.
struct DocumentWindowBridge: NSViewRepresentable {
  let suggestedName: String?
  /// A sourcetape window keeps its tape name as its title even once it has a file.
  let sourcetapeKey: TapeIndexKey?
  /// Observed only so the title is re-applied when the file URL changes: completing a Save As
  /// makes AppKit reset the display name to the on-disk filename.
  let fileURL: URL?
  let document: ProjectDocument

  func makeNSView(context: Context) -> BridgeView {
    let view = BridgeView()
    view.document = document
    view.update(suggestedName: suggestedName, sourcetapeKey: sourcetapeKey)
    return view
  }

  func updateNSView(_ view: BridgeView, context: Context) {
    view.update(suggestedName: suggestedName, sourcetapeKey: sourcetapeKey)
  }

  static func dismantleNSView(_ view: BridgeView, coordinator: ()) {
    view.tearDown()
  }

  final class BridgeView: NSView {
    weak var document: ProjectDocument?
    private var suggestedName: String?
    private var sourcetapeKey: TapeIndexKey?
    private let registration = WindowRegistration()
    private var closeObserver: (any NSObjectProtocol)?

    func update(suggestedName: String?, sourcetapeKey: TapeIndexKey?) {
      self.suggestedName = suggestedName
      self.sourcetapeKey = sourcetapeKey
      refresh()
    }

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      observeClose()
      installSaver()
      refresh()
    }

    func tearDown() {
      registration.sync(key: nil, window: nil)
      if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
      closeObserver = nil
    }

    private func refresh() {
      applyName()
      registration.sync(key: sourcetapeKey, window: window)
    }

    private var backingDocument: NSDocument? {
      window?.windowController?.document as? NSDocument
    }

    private func applyName() {
      guard let backingDocument,
        let name = Self.nameToApply(
          suggested: suggestedName, currentDisplayName: backingDocument.displayName,
          isSaved: backingDocument.fileURL != nil, isSourcetape: sourcetapeKey != nil)
      else { return }
      backingDocument.displayName = name
      for controller in backingDocument.windowControllers {
        controller.synchronizeWindowTitleWithDocumentName()
      }
    }

    private func observeClose() {
      if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
      closeObserver = nil
      guard let window else { return }
      closeObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated { self?.registration.sync(key: nil, window: nil) }
      }
    }

    /// A programmatic Save As on the backing document: binds the file URL, clears the dirty
    /// state and arms autosave-in-place. The save's completion — the disk write included —
    /// drives the save indicator.
    private func installSaver() {
      guard let document, window != nil else { return }
      document.managedSaver = { [weak self, weak document] url in
        guard let self, let document, let backing = self.backingDocument else {
          throw ProjectDocumentError.windowNotReady
        }
        try FileManager.default.createDirectory(
          at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let generation = document.beginManagedSave()
        let error: (any Error)? = await withCheckedContinuation { continuation in
          backing.save(
            to: url, ofType: backing.fileType ?? UTType.pieProject.identifier,
            for: .saveAsOperation
          ) { continuation.resume(returning: $0) }
        }
        document.finishManagedSave(generation: generation, error: error)
        if let error { throw error }
        self.applyName()
      }
    }

    /// The display name to write, or `nil` to leave the document alone. A local project gets
    /// its suggestion only while unsaved, so its real filename is never overwritten; a
    /// sourcetape project always shows the tape's name, even when its file name was sanitised or
    /// disambiguated.
    static func nameToApply(
      suggested: String?, currentDisplayName: String, isSaved: Bool, isSourcetape: Bool
    ) -> String? {
      guard let suggested, !suggested.isEmpty, !isSaved || isSourcetape,
        currentDisplayName != suggested
      else { return nil }
      return suggested
    }
  }

  /// One window's claim in the `SourcetapeWindowRegistry`, kept in step with the sourcetape key:
  /// it registers when a key and window are present, re-registers when either changes, and
  /// unregisters its own token when the key clears or the window goes away — so closing a
  /// duplicated copy never evicts the primary's registration.
  @MainActor
  final class WindowRegistration {
    let registry: SourcetapeWindowRegistry
    private(set) var current: SourcetapeWindowRegistry.Registration?

    init(registry: SourcetapeWindowRegistry = .shared) {
      self.registry = registry
    }

    func sync(key: TapeIndexKey?, window: NSWindow?) {
      if let current, current.key == key, current.window === window, window != nil { return }
      if let current { registry.unregister(current) }
      current = nil
      guard let key, let window else { return }
      current = registry.register(key: key, window: window)
    }
  }
}
