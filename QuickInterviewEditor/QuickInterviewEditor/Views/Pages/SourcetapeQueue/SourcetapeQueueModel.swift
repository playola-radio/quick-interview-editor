import Combine
import Dependencies
import Foundation
import IdentifiedCollections
import Observation
import Sharing

/// The Sourcetapes queue: the signed-in user's Playola sourcetapes split into ACTIVE and
/// FINISHED, kept fresh by refreshing on launch, foreground, Refresh and a 60-second tick while
/// the window is open, with every `new` tape downloaded in the background (two at a time).
///
/// The model lives for the whole app run: `start()` once at launch, `windowOpened()` /
/// `windowClosed()` only start and stop the timer. Downloads belong to the model, so closing the
/// window never stops one. Every async step captures `generation` before it awaits and drops its
/// result when a sign-out or server switch bumped it.
@MainActor
@Observable
final class SourcetapeQueueModel: ViewModel {
  // MARK: - Dependencies
  @ObservationIgnored @Dependency(\.playolaAPI) var api
  @ObservationIgnored @Dependency(\.playolaTokenStore) var tokenStore
  @ObservationIgnored @Dependency(\.tapeDownloader) var downloader
  @ObservationIgnored @Dependency(\.tapeIndexStore) var tapeIndexStore
  @ObservationIgnored @Dependency(\.sourcetapeDocuments) var documents
  @ObservationIgnored @Dependency(\.appLifecycle) var appLifecycle
  @ObservationIgnored @Dependency(\.continuousClock) var clock
  @ObservationIgnored @Dependency(\.date.now) var now
  @ObservationIgnored @Dependency(\.calendar) var calendar
  @ObservationIgnored @Dependency(\.locale) var locale
  @ObservationIgnored @Dependency(\.timeZone) var timeZone

  // MARK: - Shared State
  @ObservationIgnored @Shared(.playolaAccount) var account
  @ObservationIgnored @Shared(.autoDownloadNewSourcetapes) var autoDownload
  @ObservationIgnored @Shared(.settingsTab) var settingsTab

  // MARK: - Initialization
  init(session: PlayolaSessionModel) {
    self.session = session
    super.init()
  }

  // MARK: - Types
  enum Screen: Equatable {
    case signIn, loading, list
  }

  enum StatusTone: Equatable {
    case new, inProgress, downloading, neutral, failed, removed
  }

  struct Row: Equatable, Identifiable {
    var id: SourceTape.ID
    var title: String
    var detail: String
    var statusText: String
    var statusTone: StatusTone
    var errorText: String?
    var progress: Double?
    var inlineButtonTitle: String?
  }

  struct ContextMenu: Equatable {
    var openTitle: String
    var markTitle: String
    var isMarkDisabled: Bool
    var retryTitle: String
    var isRetryDisabled: Bool
    var redownloadTitle: String
    var isRedownloadDisabled: Bool
  }

  struct Banner: Equatable {
    enum Kind: Equatable {
      case offline, lowDisk, autoDownloadOff
    }
    var kind: Kind
    var message: String
    var buttonTitle: String
  }

  private enum DownloadState: Equatable {
    case waiting
    case downloading(TapeDownloadProgress?)
    /// Why the download failed, as the row words it.
    case failed(String)
  }

  /// A tape with a local `.pie` that Playola no longer lists (or rejected with a 409).
  private struct RemovedTape: Equatable, Identifiable {
    var id: SourceTape.ID
    var lastKnown: SourceTape?
    var link: PlayolaTapeLink?
  }

  private struct QueuedDownload: Equatable {
    var id: SourceTape.ID
    var userRequested: Bool
  }

  private struct ActiveDownload {
    var token: UUID
    var task: Task<Void, Never>
  }

  private static let lowDiskThresholdBytes: Int64 = 5_000_000_000
  private static let refreshInterval: Duration = .seconds(60)
  private static let maxConcurrentDownloads = 2

  // MARK: - Properties
  @ObservationIgnored private let session: PlayolaSessionModel

  private(set) var tapes: IdentifiedArrayOf<SourceTape> = [] {
    didSet { clearHiddenSelection() }
  }
  private var removedTapes: IdentifiedArrayOf<RemovedTape> = [] {
    didSet { clearHiddenSelection() }
  }
  private var indexEntries: [SourceTape.ID: ResolvedTapeIndexEntry] = [:]
  private var downloadStates: [SourceTape.ID: DownloadState] = [:]
  private var fetchFailed = false
  private var isRefreshing = false
  private(set) var lastCheckedAt: Date?
  private var lowDiskFreeBytes: Int64?
  @ObservationIgnored private var pendingOpen: Set<SourceTape.ID> = []
  var selectedTapeID: SourceTape.ID? {
    didSet { clearHiddenSelection() }
  }
  var isActiveExpanded = true {
    didSet { clearHiddenSelection() }
  }
  var isFinishedExpanded = false {
    didSet { clearHiddenSelection() }
  }
  var finishedSearchText = "" {
    didSet { clearHiddenSelection() }
  }
  var errorMessage: String?

  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var didStart = false
  @ObservationIgnored private var hasOpenedWindow = false
  @ObservationIgnored private var lastAccount: PlayolaAccount?
  @ObservationIgnored private var refreshTask: Task<Void, Never>?
  @ObservationIgnored private var timerTask: Task<Void, Never>?
  @ObservationIgnored private var cancellables: Set<AnyCancellable> = []
  @ObservationIgnored private var waitingDownloads: [QueuedDownload] = []
  @ObservationIgnored private var activeDownloads: [SourceTape.ID: ActiveDownload] = [:]
  private var pendingStatus: [SourceTape.ID: SourceTapeStatus] = [:]
  /// Statuses Playola confirmed while a list fetch was in flight, which may predate them.
  @ObservationIgnored private var settledStatus: [SourceTape.ID: SourceTapeStatus] = [:]
  @ObservationIgnored private var conflicted: Set<SourceTape.ID> = []

  // MARK: - View Helpers
  let windowTitle = "Sourcetapes"
  let headerTitle = "Your Playola sourcetapes"
  let refreshButtonTitle = "Refresh"
  let loadingMessage = "Looking for your sourcetapes…"
  let activeSectionTitle = "ACTIVE"
  let finishedSectionTitle = "FINISHED"
  let finishedSearchPlaceholder = "Search finished sourcetapes"
  let importLocalAudioButtonTitle = "Import Local Audio File…"
  let openProjectFileButtonTitle = "Open Project File…"
  let openButtonTitle = "Open"
  let signInTitle = "Sign in to get your Playola sourcetapes"
  let cancelSignInButtonTitle = "Cancel"

  var screen: Screen {
    switch account.status {
    case .signedOut: .signIn
    case .restoring: .loading
    case .signedIn: hasFetched || fetchFailed ? .list : .loading
    }
  }

  var headerSubtitle: String? {
    switch account.status {
    case .signedOut: return nil
    case .restoring: return "Checking Playola…"
    case .signedIn:
      if isRefreshing || screen == .loading { return "Checking Playola…" }
      if fetchFailed {
        guard let lastCheckedAt else { return "Not checked yet" }
        return "Last checked \(dayText(lastCheckedAt)) at \(timeText(lastCheckedAt))"
      }
      return "Checked just now · refreshes every minute"
    }
  }

  var shouldShowRefreshButton: Bool { isSignedIn }
  var isRefreshButtonDisabled: Bool { isRefreshing || screen != .list }

  var signInMessage: String {
    session.attempt == .waiting
      ? "Finish signing in in your browser. This window continues on its own when you're done."
      : "Sourcetapes assigned to you on Playola download here on their own."
  }

  var signInWarning: String? {
    switch session.attempt {
    case .failed: return "Couldn't sign in to Playola. Check your connection and try again."
    case .waiting: return nil
    case .idle:
      return account.status == .signedOut(.rejectedByPlayola)
        ? "You were signed out of Playola. Sign in again to continue." : nil
    }
  }

  var signInButtonTitle: String {
    switch session.attempt {
    case .idle: "Sign In with Playola…"
    case .waiting: "Waiting for Playola…"
    case .failed: "Try Again"
    }
  }

  var isSignInButtonDisabled: Bool { session.attempt == .waiting }
  var shouldShowCancelSignIn: Bool { session.attempt == .waiting }

  var banner: Banner? {
    guard screen == .list else { return nil }
    if fetchFailed {
      return Banner(
        kind: .offline,
        message: hasFetched
          ? "Couldn't reach Playola. Showing your sourcetapes from the last check. Trying again in 1 minute."
          : "Couldn't reach Playola. Trying again in 1 minute.",
        buttonTitle: "Try Again")
    }
    if let lowDiskFreeBytes {
      return Banner(
        kind: .lowDisk,
        message:
          "Downloads are paused. Free up at least \(Self.gigabytes(Self.lowDiskThresholdBytes, decimals: 0)) "
          + "of disk space, then try again (\(Self.gigabytes(lowDiskFreeBytes, decimals: 1)) free now).",
        buttonTitle: "Try Again")
    }
    if !autoDownload {
      return Banner(
        kind: .autoDownloadOff,
        message: "Auto-download is off. New sourcetapes download only when you choose Download.",
        buttonTitle: "Open Settings…")
    }
    return nil
  }

  var presentedAlert: PlayolaAlert? {
    errorMessage.map {
      let isOpenFailure = $0 == Self.openFailedMessage || $0 == Self.audioMissingMessage
      return PlayolaAlert(
        title: isOpenFailure ? Self.openFailedTitle : Self.statusUpdateFailedTitle, message: $0)
    }
  }
  var isPresentingAlert: Bool { errorMessage != nil }
  let alertDismissLabel = "OK"

  var activeRows: [Row] {
    activeIDs.compactMap(row(for:))
  }

  var finishedRows: [Row] {
    let query = finishedSearchText.trimmingCharacters(in: .whitespaces)
    let rows = finishedIDs.compactMap(row(for:))
    guard !query.isEmpty else { return rows }
    return rows.filter {
      $0.title.localizedStandardContains(query) || $0.detail.localizedStandardContains(query)
    }
  }

  var activeCountText: String { "\(activeIDs.count)" }
  var finishedCountText: String { "\(finishedIDs.count)" }
  var shouldShowFinishedSearch: Bool { isFinishedExpanded }

  var shouldShowEmptyState: Bool { screen == .list && activeIDs.isEmpty }

  var emptyStateTitle: String {
    hasFetched ? "Nothing to do" : "Not checked yet"
  }

  var emptyStateMessage: String? {
    hasFetched ? "New sourcetapes appear here when Playola assigns them to you." : nil
  }

  var shouldShowBottomBarTapeActions: Bool { screen == .list }

  var markButtonTitle: String {
    markTitle(for: selectedTapeID)
  }

  var isMarkButtonDisabled: Bool {
    guard let selectedTapeID else { return true }
    return isMarkDisabled(selectedTapeID)
  }

  var isOpenButtonDisabled: Bool { selectedTapeID == nil }

  func isRowSelected(_ id: SourceTape.ID) -> Bool { selectedTapeID == id }

  func contextMenu(for id: SourceTape.ID) -> ContextMenu {
    ContextMenu(
      openTitle: "Open",
      markTitle: markTitle(for: id),
      isMarkDisabled: isMarkDisabled(id),
      retryTitle: "Retry Download",
      isRetryDisabled: !isFailed(id),
      redownloadTitle: "Re-download From Playola…",
      isRedownloadDisabled: fetchFailed || isDownloadingOrQueued(id) || tapes[id: id] == nil
    )
  }

  // MARK: - User Actions
  /// Runs once at app launch: follows the account and the auto-download setting, refreshes
  /// whenever the app comes to the foreground, and makes the first check.
  func start() async {
    guard !didStart else { return }
    didStart = true
    let foreground = appLifecycle.didBecomeActive()
    Task { [weak self] in
      for await _ in foreground {
        await self?.refresh()
      }
    }
    $autoDownload.publisher
      .dropFirst()
      .removeDuplicates()
      .sink { [weak self] enabled in
        Self.onMain { self?.autoDownloadChanged(enabled) }
      }
      .store(in: &cancellables)
    $account.publisher
      .sink { [weak self] account in
        Self.onMain { self?.accountChanged(account) }
      }
      .store(in: &cancellables)
    await refreshTask?.value
  }

  func windowOpened() async {
    timerTask?.cancel()
    timerTask = Task { [weak self, clock] in
      while true {
        do {
          try await clock.sleep(for: Self.refreshInterval)
        } catch {
          return
        }
        await self?.refresh()
      }
    }
    let isReopen = hasOpenedWindow
    hasOpenedWindow = true
    if isReopen || !isListFresh { await refresh() }
  }

  func windowClosed() {
    timerTask?.cancel()
    timerTask = nil
  }

  func refreshTapped() async {
    await refresh()
  }

  /// Returns whether the view should open the Settings window, decided before any recovery
  /// changes which banner shows.
  @discardableResult
  func bannerButtonTapped() async -> Bool {
    switch banner?.kind {
    case .offline: await refresh()
    case .lowDisk:
      lowDiskFreeBytes = nil
      pumpDownloads()
    case .autoDownloadOff:
      $settingsTab.withLock { $0 = .playola }
      return true
    case nil: break
    }
    return false
  }

  func signInTapped() async {
    await session.signInTapped()
  }

  func cancelSignInTapped() {
    session.cancelSignInTapped()
  }

  func activeSectionToggled() {
    isActiveExpanded.toggle()
  }

  func finishedSectionToggled() {
    isFinishedExpanded.toggle()
  }

  func rowTapped(_ id: SourceTape.ID?) {
    selectedTapeID = id
  }

  /// Up Arrow selects the visible row above the selection (the last row when none is selected).
  func upArrowPressed() {
    moveSelection(by: -1)
  }

  /// Down Arrow selects the visible row below the selection (the first row when none is
  /// selected).
  func downArrowPressed() {
    moveSelection(by: 1)
  }

  func errorDismissed() {
    errorMessage = nil
  }

  func importLocalAudioTapped() async {
    await documents.importLocalAudio()
  }

  /// A drop can carry anything; the first audio file opens in a new project window (which waits
  /// for model setup before importing). Returns whether the drop was taken.
  func filesDropped(_ urls: [URL]) -> Bool {
    guard let url = urls.first(where: ProjectModel.isAudioFile) else { return false }
    documents.openLocalAudio(url)
    return true
  }

  func openProjectFileTapped() async {
    await documents.openLocalProject()
  }

  func openButtonTapped() async {
    guard let selectedTapeID else { return }
    await openTapped(selectedTapeID)
  }

  func markButtonTapped() async {
    guard let selectedTapeID else { return }
    await markTapped(selectedTapeID)
  }

  /// Open from a row (double-click or context menu): brings forward the tape's window if one is
  /// open, else opens its `.pie`, else imports its downloaded audio — downloading it first.
  func openTapped(_ id: SourceTape.ID) async {
    if pendingOpen.contains(id) {
      // Opening again while paused for disk space re-checks it, like Download does.
      if downloadStates[id] == .waiting { enqueueDownload(id, userRequested: true) }
      return
    }
    guard let key = key(for: id) else { return }
    if documents.focusOpenWindow(key) { return }
    pendingOpen.insert(id)
    await openWhenReady(id)
  }

  /// Mark Finished on an active tape, Move Back to Active on a finished one.
  func markTapped(_ id: SourceTape.ID) async {
    await toggleFinished(id, reportsErrors: true)
  }

  /// How a sourcetape project window reads and toggles its tape. It never sets `errorMessage`:
  /// the project window shows its own alert from the returned outcome.
  var projectBridge: SourcetapeQueueBridge {
    SourcetapeQueueBridge(
      snapshot: { [weak self] key in
        self?.bridgeSnapshot(for: key)
          ?? SourcetapeQueueBridge.Snapshot(
            environment: nil, tapeState: .unavailable, isUpdating: false)
      },
      toggleFinished: { [weak self] key in
        guard let self, self.isSignedIn, key.environment == self.account.environment else {
          return .failed
        }
        guard self.tapes[id: key.sourceTapeId] != nil else { return .removed }
        return await self.toggleFinished(key.sourceTapeId, reportsErrors: false)
      })
  }

  func bridgeSnapshot(for key: TapeIndexKey) -> SourcetapeQueueBridge.Snapshot {
    let environment = isSignedIn ? account.environment : nil
    let id = key.sourceTapeId
    guard isSignedIn, key.environment == account.environment, let tape = tapes[id: id] else {
      return SourcetapeQueueBridge.Snapshot(
        environment: environment, tapeState: .unavailable, isUpdating: false)
    }
    return SourcetapeQueueBridge.Snapshot(
      environment: environment,
      tapeState: tape.status == .processingCompleted ? .finished : .active,
      isUpdating: pendingStatus[id] != nil)
  }

  /// The row's inline Download or Retry button, and the context menu's Retry Download.
  func downloadTapped(_ id: SourceTape.ID) {
    guard tapes[id: id] != nil else { return }
    enqueueDownload(id, userRequested: true)
  }

  /// Re-download From Playola…: fetches a fresh link, then replaces the downloaded audio in place
  /// (the `.pie` is never touched).
  func redownloadTapped(_ id: SourceTape.ID) async {
    guard !contextMenu(for: id).isRedownloadDisabled else { return }
    await refresh()
    guard tapes[id: id] != nil, !isDownloadingOrQueued(id) else { return }
    enqueueDownload(id, userRequested: true)
  }

  // MARK: - Private Helpers
  private var isSignedIn: Bool { Self.isSignedIn(account) }
  private var hasFetched: Bool { lastCheckedAt != nil }

  private var isListFresh: Bool {
    guard let lastCheckedAt else { return false }
    return now.timeIntervalSince(lastCheckedAt) < Self.refreshInterval / .seconds(1)
  }

  private static func onMain(_ work: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
      MainActor.assumeIsolated { work() }
    } else {
      Task { @MainActor in work() }
    }
  }

  /// `@Shared` publishes before it stores, so this reads only `newAccount`, never `account`.
  private func accountChanged(_ newAccount: PlayolaAccount) {
    let previous = lastAccount
    lastAccount = newAccount
    let isNowSignedIn = Self.isSignedIn(newAccount)
    if let previous,
      previous.environment != newAccount.environment
        || (Self.isSignedIn(previous) && !isNowSignedIn)
    {
      reset()
    }
    if isNowSignedIn { startRefresh(signedIn: true) }
  }

  private static func isSignedIn(_ account: PlayolaAccount) -> Bool {
    if case .signedIn = account.status { return true }
    return false
  }

  private func autoDownloadChanged(_ enabled: Bool) {
    if enabled {
      enqueueNewTapes(autoDownloadEnabled: true)
    } else {
      for item in waitingDownloads where !item.userRequested { dropQueuedDownload(item.id) }
    }
  }

  /// Forgets everything from the previous sign-in or server and cancels its work.
  private func reset() {
    generation += 1
    refreshTask?.cancel()
    refreshTask = nil
    isRefreshing = false
    for download in activeDownloads.values { download.task.cancel() }
    activeDownloads = [:]
    waitingDownloads = []
    downloadStates = [:]
    pendingOpen = []
    pendingStatus = [:]
    settledStatus = [:]
    conflicted = []
    tapes = []
    removedTapes = []
    indexEntries = [:]
    fetchFailed = false
    lastCheckedAt = nil
    lowDiskFreeBytes = nil
    selectedTapeID = nil
    errorMessage = nil
  }

  /// Refreshes the list, joining a refresh already in flight.
  private func refresh() async {
    await startRefresh()?.value
  }

  @discardableResult
  private func startRefresh(signedIn: Bool? = nil) -> Task<Void, Never>? {
    if let refreshTask { return refreshTask }
    guard signedIn ?? isSignedIn else { return nil }
    let generation = generation
    isRefreshing = true
    let task = Task { [weak self] in
      guard let self else { return }
      await performRefresh(generation: generation)
      guard generation == self.generation else { return }
      refreshTask = nil
      isRefreshing = false
      settledStatus = [:]
      conflicted = []
    }
    refreshTask = task
    return task
  }

  private func performRefresh(generation: Int) async {
    let environment = account.environment
    guard let user = await userForRefresh(generation: generation),
      let token = await tokenForRefresh(environment: environment, generation: generation)
    else { return }
    let fetched: [SourceTape]
    do {
      fetched = try await api.allUserSourceTapes(
        environment: environment, token: token, userId: user.id)
    } catch PlayolaAPIError.unauthorized {
      guard isCurrent(generation) else { return }
      await session.handleUnauthorized(token: token, environment: environment)
      return
    } catch {
      if isCurrent(generation) { fetchFailed = true }
      return
    }
    guard isCurrent(generation) else { return }
    let entriesBefore = indexEntries
    let loaded = try? await tapeIndexStore.loadAll()
    guard isCurrent(generation) else { return }
    // An unreadable index keeps the last known entries rather than reading as empty, which would
    // hide saved projects and download tapes that are already on disk.
    var entriesByID = loaded == nil ? entriesBefore : [:]
    for entry in loaded ?? [] where entry.entry.environment == environment {
      entriesByID[entry.entry.sourceTapeId] = entry
    }
    await apply(
      fetched: fetched, entries: entriesByID, entriesBefore: entriesBefore,
      indexKnown: loaded != nil, generation: generation)
  }

  /// The signed-in user, loading it first when launch couldn't reach Playola. `nil` (with the
  /// offline banner when Playola is unreachable) when the list can't be fetched.
  private func userForRefresh(generation: Int) async -> PlayolaUser? {
    guard case .signedIn(let loaded) = account.status else { return nil }
    if let loaded { return loaded }
    do {
      let user = try await session.retryLoadCurrentUserIfNeeded()
      return isCurrent(generation) ? user : nil
    } catch {
      if isCurrent(generation) { fetchFailed = true }
      return nil
    }
  }

  private func tokenForRefresh(environment: PlayolaEnvironment, generation: Int) async -> String? {
    let token = try? await tokenStore.load(environment)
    guard isCurrent(generation) else { return nil }
    if token == nil { fetchFailed = true }
    return token
  }

  private func apply(
    fetched: [SourceTape], entries: [SourceTape.ID: ResolvedTapeIndexEntry],
    entriesBefore: [SourceTape.ID: ResolvedTapeIndexEntry], indexKnown: Bool, generation: Int
  ) async {
    var fresh = IdentifiedArray(uniqueElements: fetched)
    let missing = Set(tapes.ids).union(removedTapes.ids).union(entries.keys)
      .subtracting(fresh.ids).union(conflicted)
    var removed: IdentifiedArrayOf<RemovedTape> = []
    for id in missing.sorted() {
      guard let pieURL = entries[id]?.resolvedPieURL else { continue }
      let lastKnown = tapes[id: id] ?? removedTapes[id: id]?.lastKnown ?? fresh[id: id]
      let link = await tapeIndexStore.readPlayolaLink(pieURL)
      guard isCurrent(generation) else { return }
      removed.append(RemovedTape(id: id, lastKnown: lastKnown, link: link))
    }
    // A 409 can land while the links above are read; its row is already built.
    for id in conflicted where removed[id: id] == nil { removed[id: id] = removedTapes[id: id] }
    for id in missing.union(conflicted) {
      fresh.remove(id: id)
      dropLocalWork(id)
    }
    for (id, status) in settledStatus.merging(pendingStatus, uniquingKeysWith: { $1 })
    where fresh[id: id] != nil {
      fresh[id: id]?.status = status
    }
    var entries = entries
    for (id, entry) in indexEntries where entry != entriesBefore[id] { entries[id] = entry }
    indexEntries = entries
    for tape in fresh
    where tape.status == .processingCompleted && tapes[id: tape.id]?.status != .processingCompleted
      && downloadStates[tape.id] != nil && activeDownloads[tape.id] == nil
    {
      dropQueuedDownload(tape.id)
    }
    let selected = selectedTapeID
    tapes = fresh
    removedTapes = removed
    selectedTapeID = selected
    lastCheckedAt = now
    fetchFailed = false
    if indexKnown { enqueueNewTapes() }
    pumpDownloads()
  }

  /// Cancels a vanished tape's download and forgets its waiting Open.
  private func dropLocalWork(_ id: SourceTape.ID) {
    activeDownloads[id]?.task.cancel()
    activeDownloads[id] = nil
    dropQueuedDownload(id)
  }

  /// Forgets a tape's waiting or failed download and its waiting Open; lifts the low-disk pause
  /// once nothing is left waiting.
  private func dropQueuedDownload(_ id: SourceTape.ID) {
    waitingDownloads.removeAll { $0.id == id }
    downloadStates[id] = nil
    pendingOpen.remove(id)
    if waitingDownloads.isEmpty { lowDiskFreeBytes = nil }
  }

  /// `autoDownloadEnabled` overrides the setting while its publisher is still delivering a change.
  private func enqueueNewTapes(autoDownloadEnabled: Bool? = nil) {
    guard autoDownloadEnabled ?? autoDownload else { return }
    for tape in tapes
    where tape.status == .new && !isDownloaded(tape.id) && downloadStates[tape.id] == nil {
      enqueueDownload(tape.id, userRequested: false)
    }
  }

  /// A user's request re-checks disk space rather than waiting behind a low-disk pause.
  private func enqueueDownload(_ id: SourceTape.ID, userRequested: Bool) {
    guard activeDownloads[id] == nil else { return }
    let item = QueuedDownload(id: id, userRequested: userRequested)
    waitingDownloads.removeAll { $0.id == id }
    if userRequested {
      let firstAutomatic = waitingDownloads.firstIndex { !$0.userRequested }
      waitingDownloads.insert(item, at: firstAutomatic ?? waitingDownloads.endIndex)
    } else {
      waitingDownloads.append(item)
    }
    downloadStates[id] = .waiting
    if userRequested { lowDiskFreeBytes = nil }
    pumpDownloads()
  }

  /// Starts waiting downloads up to the cap, unless offline or paused for disk space.
  private func pumpDownloads() {
    guard !fetchFailed, lowDiskFreeBytes == nil else { return }
    while activeDownloads.count < Self.maxConcurrentDownloads, let next = waitingDownloads.first {
      if let free = freeBytes(for: next.id), free < Self.lowDiskThresholdBytes {
        lowDiskFreeBytes = free
        return
      }
      waitingDownloads.removeFirst()
      startDownload(next.id)
    }
  }

  private func freeBytes(for id: SourceTape.ID) -> Int64? {
    let destination = tapeIndexStore.audioDestination(
      TapeIndexKey(environment: account.environment, sourceTapeId: id), "")
    return try? downloader.availableCapacity(destination)
  }

  private func startDownload(_ id: SourceTape.ID) {
    let token = UUID()
    let generation = generation
    downloadStates[id] = .downloading(nil)
    let task = Task { [weak self] in
      guard let self else { return }
      await runDownload(id, token: token, generation: generation)
    }
    activeDownloads[id] = ActiveDownload(token: token, task: task)
  }

  private func isCurrentDownload(_ id: SourceTape.ID, _ token: UUID, _ generation: Int) -> Bool {
    isCurrent(generation) && activeDownloads[id]?.token == token && !Task.isCancelled
  }

  private func runDownload(_ id: SourceTape.ID, token: UUID, generation: Int) async {
    let key = TapeIndexKey(environment: account.environment, sourceTapeId: id)
    var hasRetriedExpiredLink = false
    while true {
      guard let tape = tapes[id: id], let source = tape.downloadUrl else {
        finishDownload(id, failure: "Playola didn't provide the audio")
        return
      }
      let destination = tapeIndexStore.audioDestination(key, source.pathExtension)
      do {
        let completed = try await streamDownload(
          id, from: source, to: destination, token: token, generation: generation)
        guard isCurrentDownload(id, token, generation) else {
          await discardUncommitted(destination, key: key)
          return
        }
        guard let completed else {
          finishDownload(id, failure: Self.connectionLost)
          return
        }
        do {
          try await tapeIndexStore.recordDownload(key, tape.stationId, completed, now)
        } catch {
          await discardUncommitted(completed, key: key)
          throw error
        }
        await downloadCommitted(id, key: key, token: token, generation: generation)
        return
      } catch TapeDownloadError.expiredURL where !hasRetriedExpiredLink {
        hasRetriedExpiredLink = true
        await refresh()
        guard isCurrentDownload(id, token, generation) else { return }
      } catch {
        guard isCurrentDownload(id, token, generation) else { return }
        finishDownload(id, failure: Self.failure(for: error))
        return
      }
    }
  }

  /// Streams one download attempt into the row's progress; the moved-into-place file, or `nil`
  /// when the attempt was superseded or cancelled.
  private func streamDownload(
    _ id: SourceTape.ID, from source: URL, to destination: URL, token: UUID, generation: Int
  ) async throws -> URL? {
    var completed: URL?
    for try await event in downloader.download(source, destination) {
      guard isCurrentDownload(id, token, generation) else { return completed }
      switch event {
      case .progress(let progress): downloadStates[id] = .downloading(progress)
      case .completed(let url): completed = url
      }
    }
    return completed
  }

  private func downloadCommitted(
    _ id: SourceTape.ID, key: TapeIndexKey, token: UUID, generation: Int
  ) async {
    let entry = try? await tapeIndexStore.entry(key)
    guard isCurrentDownload(id, token, generation) else { return }
    indexEntries[id] = entry
    activeDownloads[id] = nil
    downloadStates[id] = nil
    pumpDownloads()
    if pendingOpen.contains(id) { await openWhenReady(id) }
  }

  private func finishDownload(_ id: SourceTape.ID, failure: String) {
    activeDownloads[id] = nil
    downloadStates[id] = .failed(failure)
    pendingOpen.remove(id)
    pumpDownloads()
  }

  /// A download cancelled, or whose index write failed, after its file was moved into place is
  /// never indexed, so the file is removed unless the index already points at it (a re-download
  /// over the same path).
  private func discardUncommitted(_ destination: URL, key: TapeIndexKey) async {
    let indexed = (try? await tapeIndexStore.entry(key))?.resolvedAudioURL
    guard indexed?.standardizedFileURL != destination.standardizedFileURL else { return }
    try? FileManager.default.removeItem(at: destination)
  }

  private static let connectionLost = "connection lost"

  private static func failure(for error: any Error) -> String {
    switch error {
    case is URLError: connectionLost
    case TapeDownloadError.incomplete: connectionLost
    case TapeDownloadError.expiredURL: "the download link expired"
    case TapeDownloadError.couldNotStore, is TapeIndexError, is CocoaError:
      "couldn't save the audio"
    default: "Playola returned an error"
    }
  }

  private func openWhenReady(_ id: SourceTape.ID) async {
    guard let key = key(for: id) else {
      pendingOpen.remove(id)
      return
    }
    let generation = generation
    let entry = try? await tapeIndexStore.entry(key)
    guard isCurrent(generation), pendingOpen.contains(id) else { return }
    if let entry { indexEntries[id] = entry }
    if let pieURL = entry?.resolvedPieURL {
      pendingOpen.remove(id)
      do {
        try await documents.openProject(pieURL)
      } catch {
        errorMessage = Self.openFailedMessage
        return
      }
      await tapeOpened(id, generation: generation)
    } else if let audioURL = entry?.resolvedAudioURL, let link = link(for: id) {
      pendingOpen.remove(id)
      documents.openNewSourcetape(SourcetapeLaunchRequest(link: link, audioURL: audioURL))
      await tapeOpened(id, generation: generation)
    } else if tapes[id: id] != nil {
      enqueueDownload(id, userRequested: true)
    } else {
      pendingOpen.remove(id)
      errorMessage = Self.audioMissingMessage
    }
  }

  private func tapeOpened(_ id: SourceTape.ID, generation: Int) async {
    guard isCurrent(generation), tapes[id: id]?.status == .new else { return }
    await updateStatus(id, to: .inProgress)
  }

  @discardableResult
  private func toggleFinished(_ id: SourceTape.ID, reportsErrors: Bool) async
    -> SourcetapeQueueBridge.Outcome
  {
    guard let tape = tapes[id: id] else { return .failed }
    let status: SourceTapeStatus =
      tape.status == .processingCompleted ? .inProgress : .processingCompleted
    let result = await updateStatus(id, to: status, reportsErrors: reportsErrors)
    guard result == .updated else { return result }
    if status == .processingCompleted, downloadStates[id] != nil, activeDownloads[id] == nil {
      dropQueuedDownload(id)
    }
    return result
  }

  /// Ignored while the tape's previous status update is still in flight. With `reportsErrors`
  /// off, a failure leaves `errorMessage` alone for the caller to report.
  @discardableResult
  private func updateStatus(
    _ id: SourceTape.ID, to status: SourceTapeStatus, reportsErrors: Bool = true
  ) async -> SourcetapeQueueBridge.Outcome {
    guard let tape = tapes[id: id], pendingStatus[id] == nil else { return .failed }
    let environment = account.environment
    let generation = generation
    let previous = tape.status
    tapes[id: id]?.status = status
    pendingStatus[id] = status
    let token = try? await tokenStore.load(environment)
    guard isCurrent(generation) else { return .signedOut }
    guard let token else {
      rollBackStatus(id, previous: previous)
      if reportsErrors { errorMessage = Self.statusUpdateFailedMessage }
      return .failed
    }
    let result: Result<SourceTape, any Error>
    do {
      result = .success(
        try await api.updateSourceTapeStatus(environment, token, tape.stationId, id, status))
    } catch {
      result = .failure(error)
    }
    guard isCurrent(generation) else { return .signedOut }
    let request = StatusRequest(
      id: id, previous: previous, token: token, environment: environment,
      generation: generation, reportsErrors: reportsErrors)
    return await statusUpdateAnswered(request, result: result)
  }

  private struct StatusRequest {
    let id: SourceTape.ID
    let previous: SourceTapeStatus
    let token: String
    let environment: PlayolaEnvironment
    let generation: Int
    let reportsErrors: Bool
  }

  private func statusUpdateAnswered(
    _ request: StatusRequest, result: Result<SourceTape, any Error>
  ) async -> SourcetapeQueueBridge.Outcome {
    let id = request.id
    let previous = request.previous
    let reportsErrors = request.reportsErrors
    switch result {
    case .success(let updated):
      pendingStatus[id] = nil
      if refreshTask != nil { settledStatus[id] = updated.status }
      merge(updated)
      return .updated
    case .failure(PlayolaAPIError.unauthorized):
      rollBackStatus(id, previous: previous)
      await session.handleUnauthorized(token: request.token, environment: request.environment)
      return .signedOut
    case .failure(PlayolaAPIError.conflict):
      await tapeConflicted(
        id, previous: previous, generation: request.generation, reportsErrors: reportsErrors)
      return .removed
    case .failure:
      rollBackStatus(id, previous: previous)
      if reportsErrors { errorMessage = Self.statusUpdateFailedMessage }
      return .failed
    }
  }

  /// The PUT answers without the station or counts, so those stay from the list.
  private func merge(_ updated: SourceTape) {
    guard let current = tapes[id: updated.id] else { return }
    var merged = updated
    merged.station = updated.station ?? current.station
    merged.submissionCounts = updated.submissionCounts ?? current.submissionCounts
    merged.downloadUrl = updated.downloadUrl ?? current.downloadUrl
    merged.previewUrl = updated.previewUrl ?? current.previewUrl
    tapes[id: updated.id] = merged
  }

  private static let statusUpdateFailedTitle = "Couldn't Update Sourcetape"
  private static let openFailedTitle = "Couldn't Open Sourcetape"
  private static let openFailedMessage = "Couldn't open the project for this sourcetape."
  private static let audioMissingMessage = "This sourcetape's audio isn't on this Mac."
  private static let statusUpdateFailedMessage =
    "Couldn't update this sourcetape on Playola. Check your connection and try again."
  static let removedOnPlayolaMessage = "This sourcetape was removed on Playola."

  private func rollBackStatus(_ id: SourceTape.ID, previous: SourceTapeStatus) {
    pendingStatus[id] = nil
    tapes[id: id]?.status = previous
  }

  /// A 409: Playola rejected the tape. With a local `.pie` the row turns into a removed row;
  /// without one it drops with an error. Either way the list is re-fetched.
  private func tapeConflicted(
    _ id: SourceTape.ID, previous: SourceTapeStatus, generation: Int, reportsErrors: Bool
  ) async {
    pendingStatus[id] = nil
    conflicted.insert(id)
    guard var lastKnown = tapes[id: id], let key = key(for: id) else { return }
    lastKnown.status = previous
    let entry = try? await tapeIndexStore.entry(key)
    guard isCurrent(generation) else { return }
    if let pieURL = entry?.resolvedPieURL {
      let link = await tapeIndexStore.readPlayolaLink(pieURL)
      guard isCurrent(generation) else { return }
      removedTapes[id: id] = RemovedTape(id: id, lastKnown: lastKnown, link: link)
    } else if reportsErrors {
      errorMessage = Self.removedOnPlayolaMessage
    }
    tapes.remove(id: id)
    dropLocalWork(id)
    await refresh()
  }

  /// Waits until no refresh or download is running (tests await this instead of sleeping).
  func backgroundWorkFinished() async {
    while true {
      let running = [refreshTask].compactMap { $0 } + activeDownloads.values.map(\.task)
      guard !running.isEmpty else { return }
      for task in running { await task.value }
    }
  }

  private func isCurrent(_ generation: Int) -> Bool {
    generation == self.generation
  }

  private func key(for id: SourceTape.ID) -> TapeIndexKey? {
    guard tapes[id: id] != nil || removedTapes[id: id] != nil else { return nil }
    return TapeIndexKey(environment: account.environment, sourceTapeId: id)
  }

  private func link(for id: SourceTape.ID) -> PlayolaTapeLink? {
    if let tape = tapes[id: id] {
      return PlayolaTapeLink(
        environment: account.environment, stationId: tape.stationId, sourceTapeId: tape.id,
        stationName: tape.station?.name ?? "", sourceTapeName: tape.name,
        durationMS: tape.durationMS, createdAt: tape.createdAt)
    }
    return removedTapes[id: id]?.link
  }

  private func isDownloaded(_ id: SourceTape.ID) -> Bool {
    guard let entry = indexEntries[id] else { return false }
    return entry.resolvedAudioURL != nil || entry.resolvedPieURL != nil
  }

  private func isFailed(_ id: SourceTape.ID) -> Bool {
    if case .failed = downloadStates[id] { return true }
    return false
  }

  private func isDownloadingOrQueued(_ id: SourceTape.ID) -> Bool {
    switch downloadStates[id] {
    case .waiting, .downloading: true
    case .failed, nil: false
    }
  }

  private func status(of id: SourceTape.ID) -> SourceTapeStatus? {
    tapes[id: id]?.status ?? removedTapes[id: id].map { $0.lastKnown?.status ?? .inProgress }
  }

  private func markTitle(for id: SourceTape.ID?) -> String {
    guard let id, status(of: id) == .processingCompleted else { return "Mark Finished" }
    return "Move Back to Active"
  }

  private func isMarkDisabled(_ id: SourceTape.ID) -> Bool {
    tapes[id: id] == nil || pendingStatus[id] != nil
  }

  private var activeIDs: [SourceTape.ID] {
    allIDs.filter { status(of: $0) != .processingCompleted }
  }

  private var finishedIDs: [SourceTape.ID] {
    allIDs.filter { status(of: $0) == .processingCompleted }
  }

  private var allIDs: [SourceTape.ID] {
    Array(tapes.ids) + removedTapes.ids
  }

  private var visibleIDs: Set<SourceTape.ID> {
    var ids: Set<SourceTape.ID> = []
    if isActiveExpanded { ids.formUnion(activeRows.map(\.id)) }
    if isFinishedExpanded { ids.formUnion(finishedRows.map(\.id)) }
    return ids
  }

  private func moveSelection(by offset: Int) {
    var ids: [SourceTape.ID] = []
    if isActiveExpanded { ids += activeRows.map(\.id) }
    if isFinishedExpanded { ids += finishedRows.map(\.id) }
    guard !ids.isEmpty else { return }
    guard let selectedTapeID, let index = ids.firstIndex(of: selectedTapeID) else {
      self.selectedTapeID = offset > 0 ? ids.first : ids.last
      return
    }
    self.selectedTapeID = ids[min(max(index + offset, 0), ids.count - 1)]
  }

  private func clearHiddenSelection() {
    guard let selectedTapeID, !visibleIDs.contains(selectedTapeID) else { return }
    self.selectedTapeID = nil
  }

  private func row(for id: SourceTape.ID) -> Row? {
    if let tape = tapes[id: id] { return tapeRow(tape) }
    if let removed = removedTapes[id: id] { return removedRow(removed) }
    return nil
  }

  private func removedRow(_ removed: RemovedTape) -> Row {
    Row(
      id: removed.id,
      title: removed.lastKnown?.name ?? removed.link?.sourceTapeName ?? "",
      detail: detailText(
        durationMS: removed.lastKnown?.durationMS ?? removed.link?.durationMS,
        stationName: removed.lastKnown?.station?.name ?? removed.link?.stationName,
        createdAt: removed.lastKnown?.createdAt ?? removed.link?.createdAt),
      statusText: "Removed from Playola · your edits are kept",
      statusTone: .removed)
  }

  private func tapeRow(_ tape: SourceTape) -> Row {
    var row = Row(
      id: tape.id,
      title: tape.name,
      detail: detailText(
        durationMS: tape.durationMS, stationName: tape.station?.name, createdAt: tape.createdAt),
      statusText: "", statusTone: .neutral)
    switch downloadStates[tape.id] {
    case .downloading(let progress):
      let fraction = progress?.fractionCompleted ?? 0
      row.statusText = "Downloading · \(Int((fraction * 100).rounded(.down)))%"
      row.statusTone = .downloading
      row.progress = fraction
    case .waiting:
      if fetchFailed {
        row.statusText = "Waiting for a connection"
      } else if lowDiskFreeBytes != nil {
        row.statusText = "Paused · not enough disk space"
      } else {
        row.statusText = "Waiting to download"
      }
    case .failed(let failure):
      row.statusText = "Download failed"
      row.statusTone = .failed
      row.errorText = "Couldn't download — \(failure)"
      row.inlineButtonTitle = "Retry"
    case nil:
      applyStatus(of: tape, to: &row)
    }
    return row
  }

  private func applyStatus(of tape: SourceTape, to row: inout Row) {
    switch tape.status {
    case .processingCompleted:
      row.statusText = "Finished · \(dayText(tape.updatedAt))"
    case .inProgress:
      let edited = indexEntries[tape.id]?.pieModifiedAt ?? tape.updatedAt
      row.statusText = "In progress · edited \(dayText(edited))"
      row.statusTone = .inProgress
    case .new where isDownloaded(tape.id):
      row.statusText = "New · ready to open"
      row.statusTone = .new
    case .new:
      row.statusText = "New · not downloaded"
      row.inlineButtonTitle = "Download"
    }
  }

  private func detailText(durationMS: Int?, stationName: String?, createdAt: Date?) -> String {
    [
      durationMS.flatMap { $0 > 0 ? Self.durationText(milliseconds: $0) : nil },
      stationName.flatMap { $0.isEmpty ? nil : $0 },
      createdAt.map { "Added \(dayText($0))" },
    ].compactMap { $0 }.joined(separator: " · ")
  }

  private static func durationText(milliseconds: Int) -> String {
    let totalSeconds = milliseconds / 1000
    let hours = totalSeconds / 3600
    let minutes = (totalSeconds % 3600) / 60
    let seconds = totalSeconds % 60
    if hours > 0 {
      return "\(hours):\(Self.twoDigits(minutes)):\(Self.twoDigits(seconds))"
    }
    return "\(minutes):\(Self.twoDigits(seconds))"
  }

  private static func twoDigits(_ value: Int) -> String {
    value < 10 ? "0\(value)" : "\(value)"
  }

  private static func gigabytes(_ bytes: Int64, decimals: Int) -> String {
    String(format: "%.\(decimals)f GB", Double(bytes) / 1_000_000_000)
  }

  private var zonedCalendar: Calendar {
    var calendar = calendar
    calendar.timeZone = timeZone
    return calendar
  }

  private func dayText(_ date: Date) -> String {
    let calendar = zonedCalendar
    if calendar.isDate(date, inSameDayAs: now) { return "today" }
    if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
      calendar.isDate(date, inSameDayAs: yesterday)
    {
      return "yesterday"
    }
    let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
    return formatted(date, format: sameYear ? "MMM d" : "MMM d, yyyy")
  }

  private func timeText(_ date: Date) -> String {
    formatted(date, format: "h:mm a")
  }

  private func formatted(_ date: Date, format: String) -> String {
    let formatter = DateFormatter()
    formatter.calendar = zonedCalendar
    formatter.locale = locale
    formatter.timeZone = timeZone
    formatter.dateFormat = format
    return formatter.string(from: date)
  }
}
