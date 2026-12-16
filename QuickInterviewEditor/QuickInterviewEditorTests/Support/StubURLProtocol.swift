import Foundation
import Synchronization

/// Answers HTTP requests in-process so live clients run with no network. Each test registers a
/// route keyed by a unique path fragment (tests run in parallel), and gets back every request the
/// route received, with its body read out of the body stream.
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

  struct Route: Sendable {
    let fragment: String
    let reply: @Sendable (URLRequest) -> Reply
  }

  private static let routes = Mutex<[String: Route]>([:])
  private static let received = Mutex<[String: [URLRequest]]>([:])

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
  static func register(
    _ fragment: String, reply: @escaping @Sendable (URLRequest) -> Reply
  ) {
    routes.withLock { $0[fragment] = Route(fragment: fragment, reply: reply) }
  }

  static func requests(_ fragment: String) -> [URLRequest] {
    received.withLock { $0[fragment] ?? [] }
  }

  private static func route(for request: URLRequest) -> Route? {
    guard let path = request.url?.path else { return nil }
    return routes.withLock { routes in routes.values.first { path.contains($0.fragment) } }
  }

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    var request = self.request
    if request.httpBody == nil, let stream = request.httpBodyStream {
      request.httpBody = Self.read(stream)
    }
    guard let route = Self.route(for: request), let url = request.url else {
      client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
      return
    }
    Self.received.withLock { $0[route.fragment, default: []].append(request) }
    let reply = route.reply(request)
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

  private static func read(_ stream: InputStream) -> Data {
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
      let count = stream.read(&buffer, maxLength: buffer.count)
      guard count > 0 else { break }
      data.append(buffer, count: count)
    }
    return data
  }
}
