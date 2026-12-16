import Dependencies
import Foundation
import IssueReporting

// MARK: - Events

struct TapeDownloadProgress: Equatable, Sendable {
  var receivedBytes: Int64
  /// `nil` when the server didn't say how big the file is.
  var expectedBytes: Int64?

  var fractionCompleted: Double? {
    guard let expectedBytes, expectedBytes > 0 else { return nil }
    return min(1, Double(receivedBytes) / Double(expectedBytes))
  }
}

enum TapeDownloadEvent: Equatable, Sendable {
  case progress(TapeDownloadProgress)
  /// The audio is in place at this URL (the requested destination).
  case completed(URL)
}

// MARK: - TapeDownloadClient

/// Downloads a sourcetape's original audio from its presigned URL. The download streams to a
/// staging file on the destination's volume and only replaces the destination once complete,
/// so a failed or cancelled download never leaves a partial file where audio belongs.
struct TapeDownloadClient: Sendable {
  /// Downloads `source` to `destination`, streaming progress, then `.completed`. Stopping the
  /// iteration cancels the download and removes its staging file.
  var download:
    @Sendable (_ source: URL, _ destination: URL) -> AsyncThrowingStream<
      TapeDownloadEvent, any Error
    >
  /// Free bytes on the volume that holds (or would hold) `url`.
  var availableCapacity: @Sendable (_ url: URL) throws -> Int64
  /// Removes staging files a crashed or killed download left behind.
  var sweepStaleStaging: @Sendable () -> Void
}

extension TapeDownloadClient: DependencyKey {
  static var liveValue: TapeDownloadClient {
    let downloader = LiveTapeDownloader(
      stagingDirectory: URL.applicationSupportDirectory
        .appending(component: AppDirectories.folderName, directoryHint: .isDirectory)
        .appending(component: TapeIndexStore.audioFolderName, directoryHint: .isDirectory)
        .appending(component: LiveTapeDownloader.stagingFolderName, directoryHint: .isDirectory))
    return TapeDownloadClient(
      download: { downloader.download(from: $0, to: $1) },
      availableCapacity: { try LiveTapeDownloader.availableCapacity(at: $0) },
      sweepStaleStaging: { downloader.sweepStaleStaging() }
    )
  }
}

extension TapeDownloadClient: TestDependencyKey {
  /// The sweep is a no-op so launching in tests never touches Application Support.
  static var testValue: TapeDownloadClient {
    TapeDownloadClient(
      download: { _, _ in
        AsyncThrowingStream { continuation in
          reportIssue("TapeDownloadClient.download called without a test override")
          continuation.finish(throwing: TapeDownloadError.unimplemented)
        }
      },
      availableCapacity: { _ in
        reportIssue("TapeDownloadClient.availableCapacity called without a test override")
        throw TapeDownloadError.unimplemented
      },
      sweepStaleStaging: {}
    )
  }
}

extension DependencyValues {
  var tapeDownloader: TapeDownloadClient {
    get { self[TapeDownloadClient.self] }
    set { self[TapeDownloadClient.self] = newValue }
  }
}

// MARK: - Errors

enum TapeDownloadError: Error, Equatable, LocalizedError {
  case unimplemented
  /// S3 answered 403: the presigned URL expired, so the list must be re-fetched for a fresh one.
  case expiredURL
  case httpStatus(Int)
  case incomplete(expected: Int64, received: Int64)
  case couldNotStore(reason: String)
  case noCapacityInformation

  var errorDescription: String? {
    switch self {
    case .unimplemented:
      "The sourcetape downloader was used without a live implementation."
    case .expiredURL:
      "The download link expired."
    case .httpStatus(let status):
      "The download failed (HTTP \(status))."
    case .incomplete(let expected, let received):
      "The download stopped early (\(received) of \(expected) bytes)."
    case .couldNotStore(let reason):
      "The downloaded audio couldn't be saved: \(reason)"
    case .noCapacityInformation:
      "The disk's free space couldn't be read."
    }
  }
}
