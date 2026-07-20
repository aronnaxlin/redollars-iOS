import Foundation

/// 网络桩。用 `URLProtocol` 拦截请求，避免测试打真实后端。
///
/// Swift 6 下静态可变状态必须自己保证并发安全，这里用锁包住。
final class StubURLProtocol: URLProtocol, @unchecked Sendable {

    struct Stub: Sendable {
        var statusCode: Int = 200
        var body: Data = Data()
        /// 命中条件：nil 表示匹配任意请求
        var matches: (@Sendable (URLRequest) -> Bool)?
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stubs: [Stub] = []
    nonisolated(unsafe) private static var captured: [URLRequest] = []

    static func set(_ stubs: [Stub]) {
        lock.lock(); defer { lock.unlock() }
        Self.stubs = stubs
        Self.captured = []
    }

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        stubs = []
        captured = []
    }

    static var capturedRequests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return captured
    }

    /// 供测试构造注入了本桩的 session
    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    // MARK: - URLProtocol

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        Self.captured.append(request)
        let stub = Self.stubs.first { $0.matches?(request) ?? true }
        Self.lock.unlock()

        guard let stub else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }

        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://stub.invalid")!,
            statusCode: stub.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension StubURLProtocol.Stub {

    static func json(_ text: String, status: Int = 200,
                     matches: (@Sendable (URLRequest) -> Bool)? = nil) -> Self {
        StubURLProtocol.Stub(statusCode: status, body: Data(text.utf8), matches: matches)
    }
}

/// 测试用的消息 JSON 构造器
enum MessageFixture {

    static func json(id: Int64, dbID: Int64? = nil, uid: Int64 = 100,
                     message: String = "hello", timestamp: Int64 = 1_784_500_000) -> String {
        """
        {"id":\(id),"db_id":\(dbID ?? id),"uid":\(uid),
         "message":"\(message)","timestamp":"\(timestamp)","nickname":"u\(uid)"}
        """
    }

    static func array(_ items: [String]) -> String {
        "[\(items.joined(separator: ","))]"
    }
}
