import ConcurrencyExtras
import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

@Suite(.timeLimit(.minutes(1)))
struct LiveTapeDownloaderTests {
  let root: URL
  let downloader: LiveTapeDownloader
  let route = "tape-\(UUID().uuidString)"

  init() throws {
    root = URL.temporaryDirectory.appending(
      component: "qie-tape-downloader-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    downloader = LiveTapeDownloader(
      stagingDirectory: root.appending(component: ".staging", directoryHint: .isDirectory),
      makeConfiguration: { StubURLProtocol.configuration() }, retryDelay: .zero)
  }

  var source: URL { URL(string: "https://tapes.example/\(route)/original.wav?X-Amz-Signature=s")! }
  var destination: URL { root.appending(path: "production/tape.wav") }

  private func stagingFiles() throws -> [String] {
    let staging = downloader.stagingDirectory
    guard FileManager.default.fileExists(atPath: staging.path) else { return [] }
    return try FileManager.default.contentsOfDirectory(atPath: staging.path)
  }

  private func serve(_ chunks: [String], status: Int = 200, failsAfterChunks: Bool = false) {
    let data = chunks.map { Data($0.utf8) }
    let length = data.reduce(0) { $0 + $1.count }
    StubURLProtocol.register(
      route,
      reply: .init(
        status: status, headers: ["Content-Length": "\(length)"], chunks: data,
        failsAfterChunks: failsAfterChunks))
  }

  // MARK: - Staging and commit

  @Test func stagesThenCommitsIntoPlace() async throws {
    serve(["RIFF", "-audio-", "bytes"])
    let duringDownload = LockIsolated<[StagingSnapshot]>([])
    let staging = downloader.stagingDirectory
    let destination = destination

    let url = try await downloader.run(from: source, to: destination) { _ in
      let staged = (try? FileManager.default.contentsOfDirectory(atPath: staging.path)) ?? []
      duringDownload.withValue {
        $0.append(
          StagingSnapshot(
            stagedParts: staged.filter { $0.hasSuffix(".part") }.count,
            destinationExists: FileManager.default.fileExists(atPath: destination.path)))
      }
    }

    expectNoDifference(url, destination)
    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "RIFF-audio-bytes")
    expectNoDifference(try stagingFiles(), [])
    #expect(!duringDownload.value.isEmpty)
    #expect(
      duringDownload.value.allSatisfy {
        $0 == StagingSnapshot(stagedParts: 1, destinationExists: false)
      })
  }

  @Test func reDownloadReplacesThePriorAudio() async throws {
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: destination)
    serve(["new"])

    _ = try await downloader.run(from: source, to: destination) { _ in }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "new")
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func failedReDownloadLeavesThePriorAudioIntact() async throws {
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: destination)
    serve(["half of the n"], failsAfterChunks: true)

    await #expect(throws: (any Error).self) {
      try await downloader.run(from: source, to: destination) { _ in }
    }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "old")
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func shortBodyLeavesThePriorAudioIntact() async throws {
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: destination)
    StubURLProtocol.register(
      route,
      reply: .init(status: 200, headers: ["Content-Length": "10"], chunks: [Data("new".utf8)]))

    await #expect(throws: TapeDownloadError.incomplete(expected: 10, received: 3)) {
      try await downloader.run(from: source, to: destination) { _ in }
    }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "old")
    expectNoDifference(try stagingFiles(), [])
  }

  // MARK: - Retrying dropped connections

  @Test func droppedConnectionsAreRetriedThenCommit() async throws {
    StubURLProtocol.register(
      route,
      reply: .init(
        status: 200, headers: ["Content-Length": "5"], chunks: [Data("audio".utf8)],
        failingRequests: LiveTapeDownloader.maxAttempts - 1))

    _ = try await downloader.run(from: source, to: destination) { _ in }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "audio")
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func connectionThatKeepsDroppingFailsAfterTheLastAttempt() async throws {
    StubURLProtocol.register(
      route,
      reply: .init(
        status: 200, chunks: [Data("audio".utf8)],
        failingRequests: LiveTapeDownloader.maxAttempts))

    let error = await #expect(throws: URLError.self) {
      try await downloader.run(from: source, to: destination) { _ in }
    }

    expectNoDifference(error?.code, .secureConnectionFailed)

    expectNoDifference(FileManager.default.fileExists(atPath: destination.path), false)
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func connectionDroppedMidTransferRestartsTheFile() async throws {
    serve(["half of the n"], failsAfterChunks: true)
    let attempts = LockIsolated(0)
    let downloader = LiveTapeDownloader(
      stagingDirectory: downloader.stagingDirectory,
      makeConfiguration: { [route] in
        attempts.withValue { $0 += 1 }
        if attempts.value == LiveTapeDownloader.maxAttempts {
          StubURLProtocol.register(
            route,
            reply: .init(
              status: 200, headers: ["Content-Length": "5"], chunks: [Data("whole".utf8)]))
        }
        return StubURLProtocol.configuration()
      }, retryDelay: .zero)

    _ = try await downloader.run(from: source, to: destination) { _ in }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "whole")
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func serverErrorLeavesThePriorAudioIntact() async throws {
    try FileManager.default.createDirectory(
      at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: destination)
    serve(["<html>oops</html>"], status: 500)

    await #expect(throws: TapeDownloadError.httpStatus(500)) {
      try await downloader.run(from: source, to: destination) { _ in }
    }

    expectNoDifference(try String(contentsOf: destination, encoding: .utf8), "old")
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func s3ForbiddenIsAnExpiredURLAndCommitsNothing() async throws {
    serve(
      ["<Error><Code>AccessDenied</Code><Message>Request has expired</Message></Error>"],
      status: 403)

    await #expect(throws: TapeDownloadError.expiredURL) {
      try await downloader.run(from: source, to: destination) { _ in }
    }

    #expect(!FileManager.default.fileExists(atPath: destination.path))
    expectNoDifference(try stagingFiles(), [])
  }

  @Test func cancellationRemovesTheStagingFile() async throws {
    StubURLProtocol.register(
      route,
      reply: .init(
        status: 200,
        headers: ["Content-Length": "4096", "Content-Type": "audio/mp4"],
        // Over 512 bytes so URLSession's content sniffing hands over the response.
        chunks: [Data(repeating: 0x61, count: 1024)],
        hangs: true))
    let started = AsyncStream.makeStream(of: Void.self)
    let downloader = downloader
    let source = source
    let destination = destination

    let task = Task {
      try await downloader.run(from: source, to: destination) { _ in
        started.continuation.yield()
      }
    }
    for await _ in started.stream { break }
    expectNoDifference(try stagingFiles().count, 1)
    task.cancel()

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    expectNoDifference(try stagingFiles(), [])
  }

  /// Regression: a cancel that lands as the transfer starts (here, before it) used to reach
  /// the data task before its start did, dropping the completion and hanging the download.
  @Test func cancellationAsTheTransferStartsStillFinishes() async throws {
    StubURLProtocol.register(
      route,
      reply: .init(status: 200, headers: ["Content-Length": "4096"], chunks: [], hangs: true))
    let downloader = downloader
    let source = source
    let destination = destination

    let task = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await downloader.run(from: source, to: destination) { _ in }
    }
    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
    expectNoDifference(try stagingFiles(), [])
  }

  // MARK: - Stream

  @Test func streamReportsProgressThenCompletion() async throws {
    serve(["abc", "def"])

    var events: [TapeDownloadEvent] = []
    for try await event in downloader.download(from: source, to: destination) {
      events.append(event)
    }

    expectNoDifference(events.last, .completed(destination))
    expectNoDifference(
      events.dropLast().last,
      .progress(TapeDownloadProgress(receivedBytes: 6, expectedBytes: 6)))
  }

  @Test func streamFinishesWithTheDownloadError() async throws {
    serve([], status: 403)

    await #expect(throws: TapeDownloadError.expiredURL) {
      for try await _ in downloader.download(from: source, to: destination) {}
    }
  }

  // MARK: - Sweep

  @Test func sweepRemovesOnlyStaleStagingFiles() throws {
    let staging = downloader.stagingDirectory
    try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let stale = staging.appending(component: "stale.part")
    let fresh = staging.appending(component: "fresh.part")
    let unrelated = staging.appending(component: "notes.txt")
    for file in [stale, fresh, unrelated] {
      try Data("x".utf8).write(to: file)
    }
    try setModified(stale, now.addingTimeInterval(-LiveTapeDownloader.staleStagingAge - 1))
    try setModified(fresh, now.addingTimeInterval(-60))
    try setModified(unrelated, now.addingTimeInterval(-LiveTapeDownloader.staleStagingAge - 1))

    downloader.sweepStaleStaging(now: now)

    expectNoDifference(try stagingFiles().sorted(), ["fresh.part", "notes.txt"])
  }

  @Test func sweepWithNoStagingFolderDoesNothing() throws {
    downloader.sweepStaleStaging()

    expectNoDifference(try stagingFiles(), [])
  }

  private func setModified(_ url: URL, _ date: Date) throws {
    try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
  }

  // MARK: - Free space

  @Test func availableCapacityReadsTheVolumeOfAPathNotCreatedYet() throws {
    let capacity = try LiveTapeDownloader.availableCapacity(
      at: root.appending(path: "Playola Sourcetapes/production/tape.wav"))

    #expect(capacity > 0)
  }
}

private struct StagingSnapshot: Equatable, Sendable {
  var stagedParts: Int
  var destinationExists: Bool
}

struct TapeDownloadProgressThrottleTests {
  let start = ContinuousClock.now

  @Test func emitsOncePerWholePercent() {
    var throttle = TapeDownloadProgressThrottle()

    let emitted = [0, 4, 9, 10, 19, 20, 1000].map { received in
      throttle.shouldEmit(
        TapeDownloadProgress(receivedBytes: Int64(received), expectedBytes: 1000), at: start)
    }

    expectNoDifference(emitted, [true, false, false, true, false, true, true])
  }

  @Test func emitsEvery100MillisecondsWithinAPercent() {
    var throttle = TapeDownloadProgressThrottle()
    let progress = TapeDownloadProgress(receivedBytes: 1, expectedBytes: 1000)

    let emitted = [0, 50, 99, 100, 150, 200].map { milliseconds in
      throttle.shouldEmit(progress, at: start.advanced(by: .milliseconds(milliseconds)))
    }

    expectNoDifference(emitted, [true, false, false, true, false, true])
  }

  @Test func unknownLengthEmitsEvery100Milliseconds() {
    var throttle = TapeDownloadProgressThrottle()

    let emitted = [0, 10, 100, 120].map { milliseconds in
      throttle.shouldEmit(
        TapeDownloadProgress(receivedBytes: Int64(milliseconds), expectedBytes: nil),
        at: start.advanced(by: .milliseconds(milliseconds)))
    }

    expectNoDifference(emitted, [true, false, true, false])
  }

  @Test func fractionIsUnknownWithoutAnExpectedLength() {
    expectNoDifference(
      TapeDownloadProgress(receivedBytes: 5, expectedBytes: nil).fractionCompleted, nil)
    expectNoDifference(
      TapeDownloadProgress(receivedBytes: 5, expectedBytes: 10).fractionCompleted, 0.5)
  }
}
