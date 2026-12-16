import ConcurrencyExtras
import CustomDump
import Foundation
import Testing

@testable import PlayolaInterviewEditor

struct SourceTapeAPITests {

  // MARK: - Decoding

  @Test func sourceTapeDecodesTheContractJSON() throws {
    let tapes = try PlayolaAPIResponse.decoder().decode(
      [SourceTape].self, from: Data(SourceTapeJSON.listPage.utf8))

    expectNoDifference(
      tapes,
      [
        SourceTape(
          id: "9a2b4d6e-0000-4000-8000-000000000001",
          stationId: "77c1f0aa-0000-4000-8000-000000000002",
          name: "Wildflowers Interview — Tom Petty tribute",
          durationMS: 3_134_000,
          status: .new,
          editorId: "5d1c9e2f-0000-4000-8000-000000000003",
          previewUrl: URL(string: "https://tapes.example/preview.m4a?X-Amz-Signature=p"),
          downloadUrl: URL(string: "https://tapes.example/original.wav?X-Amz-Signature=d"),
          createdAt: Date(timeIntervalSince1970: 1_797_282_000),
          updatedAt: Date(timeIntervalSince1970: 1_797_282_000.25),
          station: SourceTapeStation(
            id: "77c1f0aa-0000-4000-8000-000000000002", name: "Bri Bagwell Radio",
            curatorName: "Bri Bagwell", imageUrl: URL(string: "https://images.example/bri.png")),
          submissionCounts: SubmissionCounts(
            total: 0, readyForReview: 0, changesRequested: 0, approved: 0))
      ])
  }

  @Test func sourceTapeDecodesWithoutIncludesOrFractionalSeconds() throws {
    let tape = try PlayolaAPIResponse.decoder().decode(
      SourceTape.self, from: Data(SourceTapeJSON.updated.utf8))

    expectNoDifference(tape.status, .inProgress)
    expectNoDifference(tape.createdAt, Date(timeIntervalSince1970: 1_797_282_000))
    expectNoDifference(tape.updatedAt, Date(timeIntervalSince1970: 1_797_282_300))
    expectNoDifference(tape.station, nil)
    expectNoDifference(tape.submissionCounts, nil)
  }

  @Test func sourceTapeStatusDecodesEveryServerValue() throws {
    let statuses = try JSONDecoder().decode(
      [SourceTapeStatus].self, from: Data(#"["new","inProgress","processingCompleted"]"#.utf8))

    expectNoDifference(statuses, [.new, .inProgress, .processingCompleted])
  }

  @Test func malformedDateFailsToDecode() {
    let json = SourceTapeJSON.updated.replacingOccurrences(
      of: "2026-12-14T21:05:00Z", with: "yesterday")

    #expect(throws: DecodingError.self) {
      try PlayolaAPIResponse.decoder().decode(SourceTape.self, from: Data(json.utf8))
    }
  }

  // MARK: - Requests

  @Test func userSourceTapesRequestAsksForOnePageWithIncludes() throws {
    let request = PlayolaAPIRequests.userSourceTapes(
      environment: .staging, token: "T", userId: "u-1", limit: 25, offset: 50)

    let url = try #require(request.url)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    expectNoDifference(components.host, "admin-api-staging.playola.fm")
    expectNoDifference(components.path, "/v1/users/u-1/source-tapes")
    expectNoDifference(
      components.queryItems,
      [
        URLQueryItem(name: "includeStation", value: "true"),
        URLQueryItem(name: "includeSubmissionCounts", value: "true"),
        URLQueryItem(name: "limit", value: "25"),
        URLQueryItem(name: "offset", value: "50"),
      ])
    expectNoDifference(request.httpMethod, "GET")
    expectNoDifference(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    expectNoDifference(request.httpBody, nil)
  }

  @Test func updateSourceTapeStatusRequestPutsOnlyTheStatus() throws {
    let request = PlayolaAPIRequests.updateSourceTapeStatus(
      environment: .production, token: "T", stationId: "s-1", sourceTapeId: "t-1",
      status: .processingCompleted)

    expectNoDifference(
      request.url?.absoluteString,
      "https://admin-api.playola.fm/v1/stations/s-1/source-tapes/t-1")
    expectNoDifference(request.httpMethod, "PUT")
    expectNoDifference(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    expectNoDifference(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
    let body = try JSONDecoder().decode(
      [String: String].self, from: try #require(request.httpBody))
    expectNoDifference(body, ["status": "processingCompleted"])
  }

  @Test func idsAreEncodedAsSinglePathSegments() {
    let request = PlayolaAPIRequests.updateSourceTapeStatus(
      environment: .production, token: "T", stationId: "a/b", sourceTapeId: "c?d",
      status: .inProgress)

    expectNoDifference(
      request.url?.absoluteString,
      "https://admin-api.playola.fm/v1/stations/a%2Fb/source-tapes/c%3Fd")
  }

  // MARK: - Live client against a stubbed server

  @Test func liveClientListsAPageOfSourceTapes() async throws {
    let userId = "user-\(UUID().uuidString)"
    StubURLProtocol.register(userId) { _ in
      .init(
        status: 200, headers: ["Content-Type": "application/json"],
        chunks: [Data(SourceTapeJSON.listPage.utf8)])
    }
    let client = PlayolaAPIClient.live(session: StubURLProtocol.session())

    let tapes = try await client.userSourceTapes(.production, "T", userId, 25, 0)

    expectNoDifference(tapes.map(\.id), ["9a2b4d6e-0000-4000-8000-000000000001"])
    let request = try #require(StubURLProtocol.requests(userId).first)
    expectNoDifference(request.value(forHTTPHeaderField: "Authorization"), "Bearer T")
    try APIExchangeLog.record(
      name: "list-source-tapes", purpose: "List the signed-in editor's sourcetapes, one page",
      pathTemplate: "/v1/users/:userId/source-tapes", request: request,
      reply: (200, SourceTapeJSON.listPage))
  }

  @Test func liveClientUpdatesASourceTapesStatus() async throws {
    let tapeId = "tape-\(UUID().uuidString)"
    StubURLProtocol.register(tapeId) { _ in
      .init(
        status: 200, headers: ["Content-Type": "application/json"],
        chunks: [Data(SourceTapeJSON.updated.utf8)])
    }
    let client = PlayolaAPIClient.live(session: StubURLProtocol.session())

    let tape = try await client.updateSourceTapeStatus(.production, "T", "s-1", tapeId, .inProgress)

    expectNoDifference(tape.status, .inProgress)
    let request = try #require(StubURLProtocol.requests(tapeId).first)
    expectNoDifference(request.httpMethod, "PUT")
    let body = try JSONDecoder().decode(
      [String: String].self, from: try #require(request.httpBody))
    expectNoDifference(body, ["status": "inProgress"])
    try APIExchangeLog.record(
      name: "update-source-tape-status",
      purpose: "Set a sourcetape's status (opened → inProgress, Mark Finished, Move Back)",
      pathTemplate: "/v1/stations/:stationId/source-tapes/:sourceTapeId", request: request,
      reply: (200, SourceTapeJSON.updated))
  }

  @Test func liveClientMapsA409ToConflict() async throws {
    let tapeId = "tape-\(UUID().uuidString)"
    StubURLProtocol.register(tapeId) { _ in .init(status: 409) }
    let client = PlayolaAPIClient.live(session: StubURLProtocol.session())

    await #expect(throws: PlayolaAPIError.conflict) {
      try await client.updateSourceTapeStatus(
        .production, "T", "s-1", tapeId, .processingCompleted)
    }
  }

  // MARK: - Paging

  @Test func pagingFetchesUntilAShortPageAndKeepsEveryTapeOnce() async throws {
    let pages = [
      (0..<25).map { tape("a\($0)") },
      (0..<25).map { tape("b\($0)") },
      (0..<25).map { tape("c\($0)") },
      [tape("last-only")],
    ]
    let offsets = LockIsolated<[Int]>([])
    var client = PlayolaAPIClient.testValue
    client.userSourceTapes = { _, _, _, limit, offset in
      offsets.withValue { $0.append(offset) }
      return pages[offset / limit]
    }

    let tapes = try await client.allUserSourceTapes(
      environment: .production, token: "T", userId: "u")

    expectNoDifference(offsets.value, [0, 25, 50, 75])
    expectNoDifference(tapes.map(\.id), pages.flatMap { $0.map(\.id) })
  }

  @Test func pagingKeepsATapeRepeatedByOffsetDriftOnce() async throws {
    let first = (0..<25).map { tape("t\($0)") }
    let second = [tape("t24"), tape("t25")]
    var client = PlayolaAPIClient.testValue
    client.userSourceTapes = { _, _, _, _, offset in offset == 0 ? first : second }

    let tapes = try await client.allUserSourceTapes(
      environment: .production, token: "T", userId: "u")

    expectNoDifference(tapes.map(\.id), (0...25).map { "t\($0)" })
  }

  @Test func pagingStopsAfterAnEmptyFirstPage() async throws {
    let calls = LockIsolated(0)
    var client = PlayolaAPIClient.testValue
    client.userSourceTapes = { _, _, _, _, _ in
      calls.withValue { $0 += 1 }
      return []
    }

    let tapes = try await client.allUserSourceTapes(
      environment: .production, token: "T", userId: "u")

    expectNoDifference(tapes, [])
    expectNoDifference(calls.value, 1)
  }

  @Test func pagingPassesTheErrorThrough() async {
    var client = PlayolaAPIClient.testValue
    client.userSourceTapes = { _, _, _, _, _ in throw PlayolaAPIError.unauthorized }

    await #expect(throws: PlayolaAPIError.unauthorized) {
      try await client.allUserSourceTapes(environment: .production, token: "T", userId: "u")
    }
  }

  private func tape(_ id: String) -> SourceTape {
    SourceTape(
      id: id, stationId: "s", name: id, durationMS: 1000, status: .new, editorId: "u",
      previewUrl: nil, downloadUrl: nil, createdAt: Date(timeIntervalSince1970: 0),
      updatedAt: Date(timeIntervalSince1970: 0), station: nil, submissionCounts: nil)
  }
}

// MARK: - Fixtures

enum SourceTapeJSON {
  static let listPage = """
    [
      {
        "id": "9a2b4d6e-0000-4000-8000-000000000001",
        "stationId": "77c1f0aa-0000-4000-8000-000000000002",
        "name": "Wildflowers Interview — Tom Petty tribute",
        "durationMS": 3134000,
        "status": "new",
        "editorId": "5d1c9e2f-0000-4000-8000-000000000003",
        "previewUrl": "https://tapes.example/preview.m4a?X-Amz-Signature=p",
        "downloadUrl": "https://tapes.example/original.wav?X-Amz-Signature=d",
        "createdAt": "2026-12-14T21:00:00.000Z",
        "updatedAt": "2026-12-14T21:00:00.250Z",
        "station": {
          "id": "77c1f0aa-0000-4000-8000-000000000002",
          "name": "Bri Bagwell Radio",
          "curatorName": "Bri Bagwell",
          "imageUrl": "https://images.example/bri.png"
        },
        "submissionCounts": {
          "total": 0,
          "readyForReview": 0,
          "changesRequested": 0,
          "approved": 0
        }
      }
    ]
    """

  static let updated = """
    {
      "id": "9a2b4d6e-0000-4000-8000-000000000001",
      "stationId": "77c1f0aa-0000-4000-8000-000000000002",
      "name": "Wildflowers Interview — Tom Petty tribute",
      "durationMS": 3134000,
      "status": "inProgress",
      "editorId": "5d1c9e2f-0000-4000-8000-000000000003",
      "previewUrl": "https://tapes.example/preview.m4a?X-Amz-Signature=p",
      "downloadUrl": "https://tapes.example/original.wav?X-Amz-Signature=d",
      "createdAt": "2026-12-14T21:00:00Z",
      "updatedAt": "2026-12-14T21:05:00Z"
    }
    """
}

/// Writes each stubbed exchange to `$QIE_API_EXCHANGES_DIR/<name>.json` when that variable is
/// set (pass `TEST_RUNNER_QIE_API_EXCHANGES_DIR` to `xcodebuild`), so a PR's interface list is
/// copied from what the tests really sent and received.
enum APIExchangeLog {
  static func record(
    name: String, purpose: String, pathTemplate: String, request: URLRequest,
    reply: (status: Int, body: String)
  ) throws {
    guard let directory = ProcessInfo.processInfo.environment["QIE_API_EXCHANGES_DIR"] else {
      return
    }
    let requestBody = try request.httpBody.map { try JSONSerialization.jsonObject(with: $0) }
    let entry: [String: Any] = [
      "method": request.httpMethod ?? "GET",
      "path": pathTemplate,
      "url": request.url?.absoluteString ?? "",
      "purpose": purpose,
      "request": requestBody ?? NSNull(),
      "status": reply.status,
      "response": try JSONSerialization.jsonObject(with: Data(reply.body.utf8)),
    ]
    let folder = URL(filePath: directory, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: entry, options: [.prettyPrinted, .sortedKeys])
      .write(to: folder.appending(component: "\(name).json"))
  }
}
