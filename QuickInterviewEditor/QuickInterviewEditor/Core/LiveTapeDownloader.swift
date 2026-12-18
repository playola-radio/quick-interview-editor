import Foundation

/// Live implementation of ``TapeDownloadClient``, modelled on ``LiveModelDownloader``: streams
/// the response body straight to `<staging>/<UUID>.part` (never holding a multi-GB WAV in
/// memory), rejects non-2xx answers before anything is moved, and commits by an atomic replace
/// (re-download) or move (new file). The staging folder sits beside the downloaded audio, so the
/// commit never crosses volumes.
struct LiveTapeDownloader: Sendable {
  static let stagingFolderName = ".staging"
  static let stagingExtension = "part"
  /// A staging file untouched this long belongs to no running download: an active download
  /// writes to its file continuously, and another instance of the app may be mid-download.
  static let staleStagingAge: TimeInterval = 24 * 60 * 60

  /// Tries per download when the connection drops: S3 sometimes resets a TLS handshake
  /// mid-burst, and a moment later the same request succeeds.
  static let maxAttempts = 3

  let stagingDirectory: URL
  var makeConfiguration: @Sendable () -> URLSessionConfiguration = { .ephemeral }
  var retryDelay: Duration = .seconds(2)

  // MARK: Download

  func download(
    from source: URL, to destination: URL
  ) -> AsyncThrowingStream<TapeDownloadEvent, any Error> {
    AsyncThrowingStream { continuation in
      let task = Task {
        do {
          let url = try await run(from: source, to: destination) {
            continuation.yield(.progress($0))
          }
          continuation.yield(.completed(url))
          continuation.finish()
        } catch is CancellationError {
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in task.cancel() }
    }
  }

  /// Downloads `source` into `destination`. Returns once the audio is in place; on any failure
  /// or cancellation the staging file is removed before this returns, and `destination` is left
  /// exactly as it was.
  func run(
    from source: URL, to destination: URL,
    onProgress: @escaping @Sendable (TapeDownloadProgress) -> Void
  ) async throws -> URL {
    let fileManager = FileManager.default
    let part = stagingDirectory.appending(
      component: "\(UUID().uuidString).\(Self.stagingExtension)", directoryHint: .notDirectory)
    let handle: FileHandle
    do {
      try fileManager.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
      guard fileManager.createFile(atPath: part.path, contents: nil) else {
        throw CocoaError(.fileWriteUnknown)
      }
      handle = try FileHandle(forWritingTo: part)
    } catch {
      Self.removeIfPresent(part)
      throw TapeDownloadError.couldNotStore(reason: Self.describe(error))
    }

    do {
      let received = try await transferRetryingDroppedConnections(
        from: source, into: handle, onProgress: onProgress)
      try handle.close()
      if let expected = received.expectedBytes, expected != received.receivedBytes {
        throw TapeDownloadError.incomplete(expected: expected, received: received.receivedBytes)
      }
      try Task.checkCancellation()
      try Self.commit(part, to: destination)
      return destination
    } catch {
      try? handle.close()
      Self.removeIfPresent(part)
      if Task.isCancelled { throw CancellationError() }
      throw error
    }
  }

  /// Each retry starts the staging file over, since the server sends the whole file again.
  private func transferRetryingDroppedConnections(
    from source: URL, into handle: FileHandle,
    onProgress: @escaping @Sendable (TapeDownloadProgress) -> Void
  ) async throws -> TapeDownloadProgress {
    var attempt = 1
    while true {
      do {
        return try await TapeDataTransfer.run(
          url: source, configuration: makeConfiguration(), handle: handle, onProgress: onProgress)
      } catch let error as URLError
        where Self.droppedConnectionCodes.contains(error.code) && attempt < Self.maxAttempts
      {
        AppLog.playola.error(
          "Sourcetape download attempt \(attempt) dropped (\(error.code.rawValue)); retrying")
        attempt += 1
        try await Task.sleep(for: retryDelay)
        try handle.truncate(atOffset: 0)
      }
    }
  }

  private static let droppedConnectionCodes: Set<URLError.Code> = [
    .networkConnectionLost, .secureConnectionFailed, .timedOut, .cannotConnectToHost,
  ]

  /// Moves the finished staging file into place: an atomic replace when the destination
  /// already exists (a re-download), a move when it doesn't.
  static func commit(_ part: URL, to destination: URL) throws {
    let fileManager = FileManager.default
    do {
      try fileManager.createDirectory(
        at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
      if fileManager.fileExists(atPath: destination.path) {
        _ = try fileManager.replaceItemAt(destination, withItemAt: part)
      } else {
        try fileManager.moveItem(at: part, to: destination)
      }
    } catch {
      throw TapeDownloadError.couldNotStore(reason: describe(error))
    }
  }

  // MARK: Disk

  /// Free bytes for important data on the volume holding `url`, or its nearest existing parent.
  static func availableCapacity(at url: URL) throws -> Int64 {
    var probe = url.standardizedFileURL
    while !FileManager.default.fileExists(atPath: probe.path), probe.pathComponents.count > 1 {
      probe = probe.deletingLastPathComponent()
    }
    let values = try probe.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    guard let capacity = values.volumeAvailableCapacityForImportantUsage else {
      throw TapeDownloadError.noCapacityInformation
    }
    return capacity
  }

  /// Removes `.part` files in the staging folder that haven't been written to for
  /// `staleStagingAge`.
  func sweepStaleStaging(now: Date = Date()) {
    let fileManager = FileManager.default
    guard fileManager.fileExists(atPath: stagingDirectory.path) else { return }
    let files: [URL]
    do {
      files = try fileManager.contentsOfDirectory(
        at: stagingDirectory, includingPropertiesForKeys: [.contentModificationDateKey])
    } catch {
      AppLog.playola.error(
        "Skipping the sourcetape staging sweep: \(Self.describe(error), privacy: .public)")
      return
    }
    for file in files where file.pathExtension == Self.stagingExtension {
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate
      guard let modified, now.timeIntervalSince(modified) >= Self.staleStagingAge else { continue }
      Self.removeIfPresent(file)
    }
  }

  // MARK: Helpers

  private static func removeIfPresent(_ url: URL) {
    guard FileManager.default.fileExists(atPath: url.path) else { return }
    do {
      try FileManager.default.removeItem(at: url)
    } catch {
      AppLog.playola.error(
        "Couldn't remove a sourcetape staging file: \(describe(error), privacy: .public)")
    }
  }

  static func describe(_ error: any Error) -> String {
    let nsError = error as NSError
    return "\(error.localizedDescription) (\(nsError.domain) \(nsError.code))"
  }
}

// MARK: - Progress throttle

/// Coalesces byte-level progress to at most one event per whole percent or per 100 ms, so a fast
/// download doesn't flood the UI with thousands of updates.
struct TapeDownloadProgressThrottle: Sendable {
  private static let minimumInterval: Duration = .milliseconds(100)
  private var lastPercent: Int?
  private var lastEmitted: ContinuousClock.Instant?

  mutating func shouldEmit(_ progress: TapeDownloadProgress, at now: ContinuousClock.Instant)
    -> Bool
  {
    let percent = progress.fractionCompleted.map { Int($0 * 100) }
    let percentChanged = percent != nil && percent != lastPercent
    let intervalPassed = lastEmitted.map { now - $0 >= Self.minimumInterval } ?? true
    guard percentChanged || intervalPassed else { return false }
    lastPercent = percent
    lastEmitted = now
    return true
  }
}

// MARK: - TapeDataTransfer

/// Bridges one `URLSessionDataTask` to async/await, appending each chunk to the staging file as
/// it arrives. Every delegate callback runs on the session's serial delegate queue.
private final class TapeDataTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let handle: FileHandle
  private let onProgress: @Sendable (TapeDownloadProgress) -> Void
  private var continuation: CheckedContinuation<TapeDownloadProgress, any Error>?
  private var progress = TapeDownloadProgress(receivedBytes: 0, expectedBytes: nil)
  private var throttle = TapeDownloadProgressThrottle()
  private var lastReported: TapeDownloadProgress?
  /// Why the transfer was stopped from this side (bad status, a failed write).
  private var failure: (any Error)?
  private var isCancelled = false

  private init(handle: FileHandle, onProgress: @escaping @Sendable (TapeDownloadProgress) -> Void) {
    self.handle = handle
    self.onProgress = onProgress
  }

  static func run(
    url: URL, configuration: URLSessionConfiguration, handle: FileHandle,
    onProgress: @escaping @Sendable (TapeDownloadProgress) -> Void
  ) async throws -> TapeDownloadProgress {
    let transfer = TapeDataTransfer(handle: handle, onProgress: onProgress)
    let queue = OperationQueue()
    queue.maxConcurrentOperationCount = 1
    let session = URLSession(configuration: configuration, delegate: transfer, delegateQueue: queue)
    defer { session.finishTasksAndInvalidate() }
    let task = session.dataTask(with: url)
    // Starting and cancelling both go through the serial delegate queue, so a cancel that lands
    // before the start is seen by it, rather than finishing a task nobody is waiting on yet.
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.addOperation {
          guard !transfer.isCancelled else {
            return continuation.resume(throwing: CancellationError())
          }
          transfer.continuation = continuation
          task.resume()
        }
      }
    } onCancel: {
      queue.addOperation {
        transfer.isCancelled = true
        task.cancel()
      }
    }
  }

  /// Non-2xx bodies (an S3 `AccessDenied` page, say) are refused here, so they never reach the
  /// staging file, let alone the destination.
  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    guard let http = response as? HTTPURLResponse else {
      failure = TapeDownloadError.httpStatus(0)
      return completionHandler(.cancel)
    }
    switch http.statusCode {
    case 200..<300:
      progress.expectedBytes = http.expectedContentLength > 0 ? http.expectedContentLength : nil
      completionHandler(.allow)
    case 403:
      failure = TapeDownloadError.expiredURL
      completionHandler(.cancel)
    default:
      failure = TapeDownloadError.httpStatus(http.statusCode)
      completionHandler(.cancel)
    }
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    guard failure == nil else { return }
    do {
      try handle.write(contentsOf: data)
    } catch {
      failure = TapeDownloadError.couldNotStore(reason: LiveTapeDownloader.describe(error))
      dataTask.cancel()
      return
    }
    progress.receivedBytes += Int64(data.count)
    if throttle.shouldEmit(progress, at: .now) {
      report(progress)
    }
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?
  ) {
    if let failure {
      continuation?.resume(throwing: failure)
    } else if let error {
      continuation?.resume(throwing: error)
    } else {
      if lastReported != progress { report(progress) }
      continuation?.resume(returning: progress)
    }
    continuation = nil
  }

  private func report(_ progress: TapeDownloadProgress) {
    lastReported = progress
    onProgress(progress)
  }
}
