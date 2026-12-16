import Dependencies
import Foundation
import Observation

/// App-level launch flow, shared by every document window: in the **packaged** app,
/// first-launch model setup must complete before any editor is usable; in **dev**, the
/// engine downloads models on demand, so setup is skipped entirely. Owning the setup
/// model here keeps the decision (and all of it) out of the views.
@MainActor
@Observable
final class AppLaunchModel: ViewModel {

  // MARK: - Dependencies
  @ObservationIgnored @Dependency(\.updater) var updater

  // MARK: - Phase
  enum Phase: Equatable {
    case modelSetup
    case ready
  }

  // MARK: - Properties
  var phase: Phase
  private(set) var modelSetup: ModelSetupModel?

  // MARK: - Initialization
  /// - Parameter requiresManagedModels: `true` for the packaged build (bundled
  ///   engine), which gates on model setup; `false` for dev, which goes straight
  ///   to the editor. Defaults to `LiveEngine.isPackaged`.
  init(requiresManagedModels: Bool = LiveEngine.isPackaged) {
    // Consolidate any pre-rename on-disk folders under the unified name before any
    // store reads them (moves are atomic + instant, so this is safe on the main actor
    // even for a multi-GB cache). No-op once done. See AppDirectories.
    AppDirectories.migrateLegacyFolders()
    // Reap only *stale* canonical audio dirs (leftovers from a crashed run), never a
    // blanket wipe: this launch can overlap a still-running instance (auto-update
    // relaunch, relocation's second instance, a manual double-launch), and wiping the
    // shared cache would strand that instance's export mid-session.
    CanonicalAudioStore.reapStale()
    MasteringStagingStore.reapStale()
    // Same for sourcetape downloads a crash left half-written; the age guard spares any
    // download another running instance has in flight.
    @Dependency(\.tapeDownloader) var tapeDownloader
    tapeDownloader.sweepStaleStaging()
    // Warm the engine-fingerprint memo off the main actor so the first import
    // doesn't stall on hashing the engine (notably the frozen binary in packaged builds).
    Task.detached(priority: .utility) { _ = EngineFingerprint.current() }
    do {
      TranscriptCache.sweepStaleTempDirs(base: try TranscriptCache.baseDirectory())
    } catch {
      AppLog.cache.error(
        "Skipping cache cleanup, no base folder: \(String(describing: error), privacy: .public)")
    }
    self.phase = requiresManagedModels ? .modelSetup : .ready
    if requiresManagedModels {
      let setup = ModelSetupModel()
      self.modelSetup = setup
      super.init()
      // Setup self-skips to `.ready` immediately if the models are already
      // installed (verified), so a returning user never sees the gate.
      setup.onReady = { [weak self] _ in self?.phase = .ready }
    } else {
      self.modelSetup = nil
      super.init()
    }
  }

  // MARK: - Properties
  private var didRunLaunchTasks = false

  // MARK: - View Helpers
  var showsModelSetup: Bool { phase == .modelSetup }

  // MARK: - User Actions
  /// Run once on first appearance. `onAppear` fires per document window (and again on
  /// reopen), so the one-shot guard keeps the relocation prompt from nagging
  /// the user again and again within a single process. Relocation runs first; if it
  /// kicks off a move + relaunch this process is terminating, so we skip starting
  /// the updater here — the relocated copy starts its own on launch.
  func viewAppeared() {
    guard !didRunLaunchTasks else { return }
    didRunLaunchTasks = true
    let relocating = InstallLocation.offerMoveToApplicationsIfNeeded()
    guard !relocating else { return }
    updater.start()
  }
}
