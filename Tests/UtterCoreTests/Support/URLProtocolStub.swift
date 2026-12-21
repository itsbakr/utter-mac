import Foundation
import Synchronization
@testable import UtterCore

/// Serves scripted HTTP responses. Each test registers its own host, so parallel tests never share state.
final class URLProtocolStub: URLProtocol, @unchecked Sendable {
    struct Response: Sendable {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
        /// Seconds before answering; a cancelled request never answers.
        var delay: TimeInterval = 0

        static func json(_ status: Int, _ body: String, headers: [String: String] = [:], delay: TimeInterval = 0) -> Response {
            Response(status: status, headers: headers.merging(["Content-Type": "application/json"]) { a, _ in a },
                     body: Data(body.utf8), delay: delay)
        }
    }

    struct Captured: Sendable {
        var method: String
        var url: URL
        var headers: [String: String]
        var body: Data
    }

    final class Host: Sendable {
        let name: String
        private let state = Mutex<(queue: [Response], captured: [Captured])>(([], []))

        init(name: String) { self.name = name }

        var baseURL: URL { URL(string: "https://\(name)/openai/v1")! }

        func enqueue(_ responses: Response...) { state.withLock { $0.queue += responses } }
        var captured: [Captured] { state.withLock { $0.captured } }

        fileprivate func next(for request: Captured) -> Response {
            state.withLock { state in
                state.captured.append(request)
                return state.queue.isEmpty ? .json(500, #"{"error":{"message":"no stub"}}"#) : state.queue.removeFirst()
            }
        }
    }

    private static let hosts = Mutex<[String: Host]>([:])
    private let stopped = Mutex(false)

    /// A fresh host and a client whose session routes through this stub.
    static func client(key: String? = "gsk_test_secret_value") -> (GroqClient, Host) {
        let host = Host(name: "stub-\(UUID().uuidString.lowercased()).test")
        hosts.withLock { $0[host.name] = host }
        let session = GroqClient.makeSession(protocolClasses: [URLProtocolStub.self])
        return (GroqClient(apiKey: { key }, baseURL: host.baseURL, session: session), host)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let host = Self.hosts.withLock({ $0[url.host() ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        var headers = request.allHTTPHeaderFields ?? [:]
        if headers["User-Agent"] == nil, let agent = request.value(forHTTPHeaderField: "User-Agent") {
            headers["User-Agent"] = agent
        }
        let captured = Captured(method: request.httpMethod ?? "GET", url: url, headers: headers, body: Self.body(of: request))
        let response = host.next(for: captured)
        let deliver: @Sendable () -> Void = { [self] in
            guard !stopped.withLock({ $0 }) else { return }
            let http = HTTPURLResponse(url: url, statusCode: response.status, httpVersion: "HTTP/1.1",
                                       headerFields: response.headers)!
            client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: response.body)
            client?.urlProtocolDidFinishLoading(self)
        }
        if response.delay > 0 {
            DispatchQueue.global().asyncAfter(deadline: .now() + response.delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() { stopped.withLock { $0 = true } }

    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: buffer.count)
            guard read > 0 else { break }
            data.append(buffer, count: read)
        }
        return data
    }
}
