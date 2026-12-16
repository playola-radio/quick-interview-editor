import Observation

/// The window's autosave affordance: "Saving…", "Saved" or "Couldn't save", so the user can see
/// autosave-in-place happening and notice when it fails. The document drives it from the seams it
/// owns — `registerChange` marks an edit, the save pipeline reports completion or failure — and a
/// monotonic generation counter keeps it honest under coalesced autosaves: an edit that lands
/// mid-save advances the edit generation, so the completing save (which captured the older
/// generation) can never clear to "Saved" over it. A failure is recorded with the generation it
/// failed at, and only a successful save of a strictly later generation clears it, so an earlier
/// (or same-generation) completion arriving late can never hide a failed write. "Saved" means no
/// edit is known after the last completed save cycle, not a durable-write guarantee.
@MainActor
@Observable
final class SaveStatus {
  enum State: Equatable {
    case saved
    case saving
    case failed
  }

  private(set) var state: State = .saved
  private var latestEditGeneration = 0
  private var latestSavedGeneration = 0
  private var failedGeneration: Int?

  var isSaving: Bool { state == .saving }
  var hasFailed: Bool { state == .failed }

  static let failedLabel = "Couldn't save"

  var label: String {
    switch state {
    case .saved: "Saved"
    case .saving: "Saving…"
    case .failed: Self.failedLabel
    }
  }

  func markEdited(generation: Int) {
    latestEditGeneration = max(latestEditGeneration, generation)
    guard state != .failed else { return }
    state = .saving
  }

  func markSaved(upToGeneration generation: Int) {
    if let failedGeneration, generation <= failedGeneration { return }
    failedGeneration = nil
    latestSavedGeneration = max(latestSavedGeneration, generation)
    state = latestSavedGeneration >= latestEditGeneration ? .saved : .saving
  }

  /// Records a failed save of `generation` (the latest known edit when omitted).
  func markFailed(generation: Int? = nil) {
    let generation = generation ?? latestEditGeneration
    failedGeneration = max(failedGeneration ?? generation, generation)
    state = .failed
  }
}
