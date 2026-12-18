import ConcurrencyExtras
import Dependencies
import Foundation
import Sharing

@testable import PlayolaInterviewEditor

/// Test doubles for everything the queue model touches: the Playola API, the tape downloader,
/// the tape index, document windows, the app lifecycle and the clock. Every request the model
/// makes is recorded so tests can assert on exactly what went out.
final class SourcetapeQueueHarness: Sendable {
  enum DownloadPlan: Sendable {
    /// Writes the audio, then completes.
    case complete
    /// Fails with the error.
    case fail(any Error)
    /// Waits for the test to drive it with `progress` and `completeHeld`.
    case hold
  }

  enum DocumentEvent: Equatable {
    case openProject(URL)
    case openNewSourcetape(SourcetapeLaunchRequest)
    case importLocalAudio
    case openLocalAudio(URL)
    case openLocalProject
  }

  struct ListRequest: Equatable {
    var environment: PlayolaEnvironment
    var token: String
    var userId: String
    var limit: Int
    var offset: Int
  }

  struct StatusRequest: Equatable {
    var environment: PlayolaEnvironment
    var token: String
    var stationId: String
    var sourceTapeId: String
    var status: SourceTapeStatus
  }

  struct HeldDownload {
    var continuation: AsyncThrowingStream<TapeDownloadEvent, any Error>.Continuation
    var destination: URL
  }

  static let now = Date(timeIntervalSince1970: 1_797_412_440)  // 2026-12-16 09:14 UTC
  static let dec2 = Date(timeIntervalSince1970: 1_796_212_800)
  static let nov25 = Date(timeIntervalSince1970: 1_795_608_000)
  static let yesterday = Date(timeIntervalSince1970: 1_797_336_000)
  static let user = PlayolaUser(id: "u1", firstName: "Bri", lastName: nil, email: "bri@example.com")
  static let station = SourceTapeStation(
    id: "s1", name: "Bri Bagwell Radio", curatorName: nil, imageUrl: nil)

  let root = URL.temporaryDirectory.appending(
    component: "SourcetapeQueue-\(UUID().uuidString)", directoryHint: .isDirectory)
  let clock = TestClock()
  let suiteName = "sourcetape-queue-\(UUID())"
  nonisolated(unsafe) let defaults: UserDefaults

  let foreground = AsyncStream.makeStream(of: Void.self)
  let currentDate = LockIsolated(SourcetapeQueueHarness.now)

  let tokens = LockIsolated<[PlayolaEnvironment: String]>([.production: "T"])
  let currentUserError = LockIsolated<(any Error)?>(nil)
  let serverTapes = LockIsolated<[SourceTape]>([])
  let listError = LockIsolated<(any Error)?>(nil)
  let listGate = LockIsolated<QueueGate?>(nil)
  let listRequests = LockIsolated<[ListRequest]>([])
  let statusError = LockIsolated<(any Error)?>(nil)
  let statusGate = LockIsolated<QueueGate?>(nil)
  let statusRequests = LockIsolated<[StatusRequest]>([])
  let downloadPlans = LockIsolated<[String: DownloadPlan]>([:])
  let downloadRequests = LockIsolated<[URL]>([])
  let cancelledDownloads = LockIsolated<[String]>([])
  let held = LockIsolated<[String: HeldDownload]>([:])
  let freeBytes = LockIsolated<Int64>(100_000_000_000)
  let documentEvents = LockIsolated<[DocumentEvent]>([])
  let openWindows = LockIsolated<Set<TapeIndexKey>>([])
  let playolaLinks = LockIsolated<[String: PlayolaTapeLink]>([:])
  let linkGate = LockIsolated<QueueGate?>(nil)
  let loadAllError = LockIsolated<(any Error)?>(nil)
  let recordDownloadError = LockIsolated<(any Error)?>(nil)

  /// Removes the audio, projects and preferences this harness wrote.
  deinit {
    try? FileManager.default.removeItem(at: root)
    defaults.removePersistentDomain(forName: suiteName)
  }

  init() {
    defaults = UserDefaults(suiteName: suiteName)!
  }

  // MARK: Fixtures

  static func downloadURL(_ id: String, version: Int = 1) -> URL {
    URL(string: "https://s3.example.com/\(id).wav?v=\(version)")!
  }

  static func tape(
    _ id: String, status: SourceTapeStatus = .new, name: String? = nil, version: Int = 1,
    durationMS: Int = 3_134_000, createdAt: Date = now, updatedAt: Date = now
  ) -> SourceTape {
    SourceTape(
      id: id, stationId: "s1", name: name ?? "Tape \(id.uppercased())", durationMS: durationMS,
      status: status, editorId: "u1", previewUrl: nil,
      downloadUrl: downloadURL(id, version: version), createdAt: createdAt, updatedAt: updatedAt,
      station: station, submissionCounts: nil)
  }

  static func key(_ id: String, _ environment: PlayolaEnvironment = .production) -> TapeIndexKey {
    TapeIndexKey(environment: environment, sourceTapeId: id)
  }

  static func link(_ id: String, name: String? = nil) -> PlayolaTapeLink {
    PlayolaTapeLink(
      environment: .production, stationId: "s1", sourceTapeId: id,
      stationName: "Bri Bagwell Radio", sourceTapeName: name ?? "Tape \(id.uppercased())",
      durationMS: 3_134_000, createdAt: now)
  }

  /// Where a tape's downloaded audio lands under this harness's store.
  func audioURL(_ id: String) -> URL {
    root
      .appending(component: TapeIndexStore.audioFolderName, directoryHint: .isDirectory)
      .appending(component: "production", directoryHint: .isDirectory)
      .appending(component: "\(id).wav", directoryHint: .notDirectory)
  }

  func pieURL(_ id: String) -> URL {
    root.appending(component: "Tape \(id).pie", directoryHint: .isDirectory)
  }

  /// Writes the tape's audio (and optionally a `.pie` folder) and returns its index entry.
  func localTape(
    _ id: String, audio: String? = "old audio", pie: Bool = false, pieModifiedAt: Date? = nil
  ) throws -> TapeIndexEntry {
    var entry = TapeIndexEntry(
      environment: .production, sourceTapeId: id, stationId: "s1", audioPath: nil,
      downloadedAt: nil, piePath: nil)
    if let audio {
      let url = audioURL(id)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(audio.utf8).write(to: url)
      entry.audioPath = "\(TapeIndexStore.audioFolderName)/production/\(id).wav"
      entry.downloadedAt = Self.dec2
    }
    if pie {
      let url = pieURL(id)
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      if let pieModifiedAt {
        try FileManager.default.setAttributes(
          [.modificationDate: pieModifiedAt], ofItemAtPath: url.path)
      }
      entry.piePath = url.path
    }
    return entry
  }

  func audioContents(_ id: String) -> String? {
    (try? Data(contentsOf: audioURL(id))).flatMap { String(bytes: $0, encoding: .utf8) }
  }

  func plan(_ url: URL, _ plan: DownloadPlan) {
    downloadPlans.withValue { $0[url.absoluteString] = plan }
  }

  /// The Settings checkbox, written the way Settings stores it.
  func setAutoDownload(_ enabled: Bool) {
    defaults.set(enabled, forKey: "autoDownloadNewSourcetapes")
  }

  // MARK: Driving held downloads

  func progress(_ id: String, received: Int64, expected: Int64) {
    held.value[id]?.continuation.yield(
      .progress(TapeDownloadProgress(receivedBytes: received, expectedBytes: expected)))
  }

  func completeHeld(_ id: String) {
    guard let download = held.withValue({ $0.removeValue(forKey: id) }) else { return }
    Self.writeAudio(to: download.destination)
    download.continuation.yield(.completed(download.destination))
    download.continuation.finish()
  }

  func failHeld(_ id: String, _ error: any Error) {
    guard let download = held.withValue({ $0.removeValue(forKey: id) }) else { return }
    download.continuation.finish(throwing: error)
  }

  private static func writeAudio(to destination: URL) {
    try? FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? Data("new audio".utf8).write(to: destination)
  }

  // MARK: Dependencies

  func install(_ values: inout DependencyValues, entries: [TapeIndexEntry] = []) {
    values.defaultInMemoryStorage = InMemoryStorage()
    values.defaultAppStorage = defaults
    values.date = DateGenerator { [currentDate] in currentDate.value }
    values.calendar = Calendar(identifier: .gregorian)
    values.timeZone = TimeZone(identifier: "UTC")!
    values.locale = Locale(identifier: "en_US_POSIX")
    values.continuousClock = clock
    values.secureRandom = .constant(Data(repeating: 7, count: 32))
    values.playolaTokenStore = .inMemory(tokens.value)
    values.playolaAPI = api()
    values.tapeDownloader = downloader()
    var store = TapeIndexStoreClient.inMemory(root: root, entries)
    let loadAll = store.loadAll
    store.loadAll = { [loadAllError] in
      if let error = loadAllError.value { throw error }
      return try await loadAll()
    }
    let recordDownload = store.recordDownload
    store.recordDownload = { [recordDownloadError] key, stationId, audioURL, downloadedAt in
      if let error = recordDownloadError.value { throw error }
      try await recordDownload(key, stationId, audioURL, downloadedAt)
    }
    store.readPlayolaLink = { [playolaLinks, linkGate] url in
      if let gate = linkGate.value { await gate.pass() }
      return playolaLinks.value[url.path]
    }
    values.tapeIndexStore = store
    values.sourcetapeDocuments = documents()
    values.appLifecycle = AppLifecycleClient(didBecomeActive: { [foreground] in foreground.stream })
  }

  private func api() -> PlayolaAPIClient {
    PlayolaAPIClient(
      exchangeCode: { _, _, _ in "T" },
      currentUser: { [currentUserError] _, _ in
        if let error = currentUserError.value { throw error }
        return Self.user
      },
      userSourceTapes: { [self] environment, token, userId, limit, offset in
        listRequests.withValue {
          $0.append(
            ListRequest(
              environment: environment, token: token, userId: userId, limit: limit,
              offset: offset))
        }
        if let gate = listGate.value { await gate.pass() }
        if let error = listError.value { throw error }
        let all = serverTapes.value
        guard offset < all.count else { return [] }
        return Array(all[offset..<min(all.count, offset + limit)])
      },
      updateSourceTapeStatus: { [self] environment, token, stationId, sourceTapeId, status in
        statusRequests.withValue {
          $0.append(
            StatusRequest(
              environment: environment, token: token, stationId: stationId,
              sourceTapeId: sourceTapeId, status: status))
        }
        if let gate = statusGate.value { await gate.pass() }
        if let error = statusError.value { throw error }
        var tape =
          serverTapes.value.first { $0.id == sourceTapeId } ?? Self.tape(sourceTapeId)
        tape.status = status
        tape.updatedAt = Self.now
        tape.station = nil
        tape.downloadUrl = nil
        return tape
      }
    )
  }

  private func downloader() -> TapeDownloadClient {
    TapeDownloadClient(
      download: { [self] source, destination in
        downloadRequests.withValue { $0.append(source) }
        let id = source.deletingPathExtension().lastPathComponent
        let plan = downloadPlans.value[source.absoluteString] ?? .complete
        return AsyncThrowingStream { continuation in
          continuation.onTermination = { [cancelledDownloads] termination in
            if case .cancelled = termination {
              cancelledDownloads.withValue { $0.append(id) }
            }
          }
          switch plan {
          case .complete:
            Self.writeAudio(to: destination)
            continuation.yield(
              .progress(TapeDownloadProgress(receivedBytes: 10, expectedBytes: 10)))
            continuation.yield(.completed(destination))
            continuation.finish()
          case .fail(let error):
            continuation.finish(throwing: error)
          case .hold:
            held.withValue {
              $0[id] = HeldDownload(continuation: continuation, destination: destination)
            }
          }
        }
      },
      availableCapacity: { [freeBytes] _ in freeBytes.value },
      sweepStaleStaging: {}
    )
  }

  private func documents() -> SourcetapeDocumentClient {
    SourcetapeDocumentClient(
      focusOpenWindow: { [openWindows] key in openWindows.value.contains(key) },
      openProject: { [documentEvents] url in
        documentEvents.withValue { $0.append(.openProject(url)) }
      },
      openNewSourcetape: { [documentEvents, openWindows] request in
        documentEvents.withValue { $0.append(.openNewSourcetape(request)) }
        openWindows.withValue { _ = $0.insert(request.key) }
      },
      importLocalAudio: { [documentEvents] in
        documentEvents.withValue { $0.append(.importLocalAudio) }
      },
      openLocalAudio: { [documentEvents] url in
        documentEvents.withValue { $0.append(.openLocalAudio(url)) }
      },
      openLocalProject: { [documentEvents] in
        documentEvents.withValue { $0.append(.openLocalProject) }
      }
    )
  }

  // MARK: Models

  /// A launched session (signed in when a token is stored) and a started queue.
  @MainActor
  func startedModel() async -> SourcetapeQueueModel {
    let session = PlayolaSessionModel(allowsServerSwitching: true)
    await session.appLaunched()
    let model = SourcetapeQueueModel(session: session)
    await model.start()
    await model.backgroundWorkFinished()
    return model
  }
}

/// Holds an async call until the test opens it.
struct QueueGate: Sendable {
  let started = AsyncStream.makeStream(of: Void.self)
  let release = AsyncStream.makeStream(of: Void.self)

  func pass() async {
    started.continuation.yield()
    for await _ in release.stream {}
  }

  func waitUntilStarted() async {
    var iterator = started.stream.makeAsyncIterator()
    _ = await iterator.next()
  }

  func open() {
    release.continuation.finish()
  }
}
