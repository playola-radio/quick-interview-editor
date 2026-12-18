import Foundation
import Synchronization

/// Answers HTTP requests in-process so live clients run with no network. Each test registers a
/// reply keyed by a unique path fragment (tests run in parallel).
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
  struct Reply: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var chunks: [Data] = []
    /// Leaves the request open after the chunks, as a slow download would.
    var hangs = false
    /// Drops the connection after the chunks.
    var failsAfterChunks = false
    /// Fails this many requests with `URLError(.secureConnectionFailed)` before answering.
    var failingRequests = 0
  }

  private static let routes = Mutex<[String: Reply]>([:])

  /// A session whose requests are all answered by registered routes.
  static func session() -> URLSession {
    URLSession(configuration: configuration())
  }

  static func configuration() -> URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubURLProtocol.self]
    return configuration
  }

  /// Answers every request whose URL path contains `fragment`.
  static func register(_ fragment: String, reply: Reply) {
    routes.withLock { $0[fragment] = reply }
  }

  private enum Answer {
    case reply(Reply)
    case dropConnection
    case unknownRoute
  }

  /// Spends one of the route's failing requests before answering with its reply.
  private static func answer(for request: URLRequest) -> Answer {
    guard let path = request.url?.path else { return .unknownRoute }
    return routes.withLock { routes in
      guard let key = routes.keys.first(where: { path.contains($0) }), var reply = routes[key]
      else { return .unknownRoute }
      guard reply.failingRequests == 0 else {
        reply.failingRequests -= 1
        routes[key] = reply
        return .dropConnection
      }
      return .reply(reply)
    }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    let reply: Reply
    switch Self.answer(for: request) {
    case .reply(let found): reply = found
    case .dropConnection:
      client?.urlProtocol(self, didFailWithError: URLError(.secureConnectionFailed))
      return
    case .unknownRoute:
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let response = HTTPURLResponse(
      url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
      headerFields: reply.headers)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    for chunk in reply.chunks {
      client?.urlProtocol(self, didLoad: chunk)
    }
    guard !reply.hangs else { return }
    if reply.failsAfterChunks {
      client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
    } else {
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}
