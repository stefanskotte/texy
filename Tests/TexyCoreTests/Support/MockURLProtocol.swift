import Testing
import Foundation

/// One canned HTTP response. Requests are matched to a stub by their `x-api-key` header,
/// so tests running in parallel never see each other's stubs.
final class StubResponse: @unchecked Sendable {
    let status: Int
    let headers: [String: String]
    let chunks: [Data]
    /// When true the response never completes (used to test cancellation).
    let hangs: Bool

    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var _bodies: [Data] = []
    private var _stopped = false

    init(status: Int = 200, headers: [String: String] = [:], chunks: [Data], hangs: Bool = false) {
        self.status = status
        self.headers = headers
        self.chunks = chunks
        self.hangs = hangs
    }

    convenience init(status: Int = 200, headers: [String: String] = [:], body: String, chunkSize: Int? = nil) {
        let data = Data(body.utf8)
        var chunks: [Data] = []
        if let chunkSize, chunkSize > 0 {
            var i = 0
            while i < data.count {
                chunks.append(data.subdata(in: i..<min(i + chunkSize, data.count)))
                i += chunkSize
            }
        } else {
            chunks = [data]
        }
        self.init(status: status, headers: headers, chunks: chunks)
    }

    var requests: [URLRequest] { lock.withLock { _requests } }
    var bodies: [Data] { lock.withLock { _bodies } }
    var stopped: Bool { lock.withLock { _stopped } }

    func record(_ request: URLRequest, body: Data) {
        lock.withLock { _requests.append(request); _bodies.append(body) }
    }
    func markStopped() { lock.withLock { _stopped = true } }

    /// JSON body of the first captured request.
    func jsonBody() throws -> [String: Any] {
        let data = try #require(bodies.first)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [String: StubResponse] = [:]
    nonisolated(unsafe) private static var unkeyed: [URLRequest] = []

    static func register(_ stub: StubResponse, key: String) {
        lock.withLock { stubs[key] = stub }
    }
    /// Requests that arrived without an `x-api-key` header.
    static var unkeyedRequests: [URLRequest] { lock.withLock { unkeyed } }

    /// An ephemeral session whose traffic is served by this protocol.
    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private var stub: StubResponse?

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: "x-api-key")
        let found = key.flatMap { k in Self.lock.withLock { Self.stubs[k] } }
        guard let stub = found else {
            // Only requests with no key at all count as "unkeyed"; a key without a stub is a
            // different test's business and must not disturb missing-key assertions.
            if key == nil || key == "" { Self.lock.withLock { Self.unkeyed.append(request) } }
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        self.stub = stub
        stub.record(request, body: Self.readBody(request))

        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        for chunk in stub.chunks { client?.urlProtocol(self, didLoad: chunk) }
        if !stub.hangs { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() { stub?.markStopped() }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }
}
