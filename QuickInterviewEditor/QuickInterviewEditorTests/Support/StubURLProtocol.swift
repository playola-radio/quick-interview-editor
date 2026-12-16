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

  private static func reply(for request: URLRequest) -> Reply? {
    guard let path = request.url?.path else { return nil }
    return routes.withLock { routes in routes.first { path.contains($0.key) }?.value }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let reply = Self.reply(for: request), let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    let response = HTTPURLResponse(
      url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers)!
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
