import Dependencies
import Foundation
import IssueReporting

/// Talks to the Playola admin API: trades the one-time browser code for a token, loads the
/// signed-in user, lists the user's sourcetapes and updates a sourcetape's status. The token,
/// code and verifier are never logged.
struct PlayolaAPIClient: Sendable {
  /// Trades the one-time code plus the PKCE verifier for a Playola token.
  var exchangeCode:
    @Sendable (_ environment: PlayolaEnvironment, _ code: String, _ codeVerifier: String)
      async throws -> String
  /// The user the token belongs to.
  var currentUser:
    @Sendable (_ environment: PlayolaEnvironment, _ token: String) async throws -> PlayolaUser
  /// One page of the user's sourcetapes, with their station and submission counts.
  var userSourceTapes:
    @Sendable (
      _ environment: PlayolaEnvironment, _ token: String, _ userId: String, _ limit: Int,
      _ offset: Int
    ) async throws -> [SourceTape]
  /// Sets a sourcetape's status; the server answers with the updated tape (no includes).
  var updateSourceTapeStatus:
    @Sendable (
      _ environment: PlayolaEnvironment, _ token: String, _ stationId: String,
      _ sourceTapeId: String, _ status: SourceTapeStatus
    ) async throws -> SourceTape
}

extension PlayolaAPIClient {
  static let sourceTapesPageSize = 25

  /// Every one of the user's sourcetapes: requests the next offset until a page comes back
  /// shorter than `sourceTapesPageSize`. A tape seen on an earlier page (offset drift while paging) is
  /// kept once, in first-seen order.
  func allUserSourceTapes(
    environment: PlayolaEnvironment, token: String, userId: String
  ) async throws -> [SourceTape] {
    let pageSize = Self.sourceTapesPageSize
    var tapes: [SourceTape] = []
    var seen: Set<SourceTape.ID> = []
    var offset = 0
    while true {
      let page = try await userSourceTapes(environment, token, userId, pageSize, offset)
      for tape in page where seen.insert(tape.id).inserted {
        tapes.append(tape)
      }
      guard page.count >= pageSize else { return tapes }
      offset += pageSize
    }
  }
}

enum PlayolaAPIError: Error, Equatable {
  case unauthorized
  /// HTTP 409: the sourcetape was rejected on Playola, so its status can't change.
  case conflict
  case badStatus(Int)
  case invalidResponse
}

struct DesktopTokenResponse: Decodable {
  let playolaToken: String
}

// MARK: - Requests

enum PlayolaAPIRequests {
  static func exchange(
    environment: PlayolaEnvironment, code: String, codeVerifier: String
  ) -> URLRequest {
    var request = URLRequest(url: environment.baseURL.appending(path: "v1/auth/desktop/token"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONEncoder().encode(
      ["code": code, "codeVerifier": codeVerifier])
    return request
  }

  static func currentUser(environment: PlayolaEnvironment, token: String) -> URLRequest {
    var request = URLRequest(url: environment.baseURL.appending(path: "v1/users/me"))
    request.httpMethod = "GET"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  static func userSourceTapes(
    environment: PlayolaEnvironment, token: String, userId: String, limit: Int, offset: Int
  ) -> URLRequest {
    let url = environment.baseURL
      .appending(path: "v1/users")
      .appending(component: userId)
      .appending(path: "source-tapes")
      .appending(queryItems: [
        URLQueryItem(name: "includeStation", value: "true"),
        URLQueryItem(name: "includeSubmissionCounts", value: "true"),
        URLQueryItem(name: "limit", value: String(limit)),
        URLQueryItem(name: "offset", value: String(offset)),
      ])
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    return request
  }

  static func updateSourceTapeStatus(
    environment: PlayolaEnvironment, token: String, stationId: String, sourceTapeId: String,
    status: SourceTapeStatus
  ) -> URLRequest {
    let url = environment.baseURL
      .appending(path: "v1/stations")
      .appending(component: stationId)
      .appending(path: "source-tapes")
      .appending(component: sourceTapeId)
    var request = URLRequest(url: url)
    request.httpMethod = "PUT"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONEncoder().encode(["status": status.rawValue])
    return request
  }
}

// MARK: - Responses

enum PlayolaAPIResponse {
  static func validated(_ data: Data, _ response: URLResponse) throws(PlayolaAPIError) -> Data {
    guard let http = response as? HTTPURLResponse else { throw .invalidResponse }
    switch http.statusCode {
    case 200..<300: return data
    case 401: throw .unauthorized
    case 409: throw .conflict
    default: throw .badStatus(http.statusCode)
    }
  }

  /// Playola writes dates as ISO-8601, usually with milliseconds (`…T21:00:00.000Z`) but not
  /// always, so both forms decode.
  static func decoder() -> JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .custom { decoder in
      let container = try decoder.singleValueContainer()
      let text = try container.decode(String.self)
      for style in [
        Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle(),
      ] {
        if let date = try? Date(text, strategy: style) { return date }
      }
      throw DecodingError.dataCorruptedError(
        in: container, debugDescription: "Not an ISO-8601 date")
    }
    return decoder
  }
}

// MARK: - No-redirect delegate

/// The token must only ever go to the server it was issued for, so a redirect is never
/// followed: every one completes with `nil` and the 3xx response surfaces as a bad status.
final class PlayolaNoRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    nil
  }
}

// MARK: - Dependency

extension PlayolaAPIClient: DependencyKey {
  static func makeSession() -> URLSession {
    URLSession(
      configuration: .ephemeral, delegate: PlayolaNoRedirectDelegate(), delegateQueue: nil)
  }

  static var liveValue: PlayolaAPIClient { .live(session: makeSession()) }

  static func live(session: URLSession) -> PlayolaAPIClient {
    @Sendable func send<Value: Decodable>(
      _ request: URLRequest, as type: Value.Type
    ) async throws -> Value {
      do {
        let (data, response) = try await session.data(for: request)
        let body = try PlayolaAPIResponse.validated(data, response)
        return try PlayolaAPIResponse.decoder().decode(Value.self, from: body)
      } catch {
        logFailure(error)
        throw error
      }
    }

    return PlayolaAPIClient(
      exchangeCode: { environment, code, codeVerifier in
        let response = try await send(
          PlayolaAPIRequests.exchange(
            environment: environment, code: code, codeVerifier: codeVerifier),
          as: DesktopTokenResponse.self)
        return response.playolaToken
      },
      currentUser: { environment, token in
        try await send(
          PlayolaAPIRequests.currentUser(environment: environment, token: token),
          as: PlayolaUser.self)
      },
      userSourceTapes: { environment, token, userId, limit, offset in
        try await send(
          PlayolaAPIRequests.userSourceTapes(
            environment: environment, token: token, userId: userId, limit: limit, offset: offset),
          as: [SourceTape].self)
      },
      updateSourceTapeStatus: { environment, token, stationId, sourceTapeId, status in
        try await send(
          PlayolaAPIRequests.updateSourceTapeStatus(
            environment: environment, token: token, stationId: stationId,
            sourceTapeId: sourceTapeId, status: status),
          as: SourceTape.self)
      }
    )
  }

  private static func logFailure(_ error: any Error) {
    guard let apiError = error as? PlayolaAPIError else {
      AppLog.playola.error(
        "Playola request failed: \(String(describing: type(of: error)), privacy: .public)")
      return
    }
    switch apiError {
    case .badStatus(let status):
      AppLog.playola.error("Playola request failed with status \(status)")
    case .unauthorized:
      AppLog.playola.error("Playola request failed with status 401")
    case .conflict:
      AppLog.playola.error("Playola request failed with status 409")
    case .invalidResponse:
      AppLog.playola.error("Playola request got a non-HTTP response")
    }
  }
}

extension PlayolaAPIClient: TestDependencyKey {
  static var testValue: PlayolaAPIClient {
    PlayolaAPIClient(
      exchangeCode: unimplemented("PlayolaAPIClient.exchangeCode"),
      currentUser: unimplemented("PlayolaAPIClient.currentUser"),
      userSourceTapes: unimplemented("PlayolaAPIClient.userSourceTapes"),
      updateSourceTapeStatus: unimplemented("PlayolaAPIClient.updateSourceTapeStatus")
    )
  }
}

extension DependencyValues {
  var playolaAPI: PlayolaAPIClient {
    get { self[PlayolaAPIClient.self] }
    set { self[PlayolaAPIClient.self] = newValue }
  }
}
