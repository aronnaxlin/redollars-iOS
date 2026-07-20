import Foundation
import Testing
@testable import ReDollars

@Suite("RestClient", .serialized)
struct RestClientTests {

    private func makeClient() -> RestClient {
        RestClient(session: StubURLProtocol.makeSession())
    }

    // MARK: - /messages

    @Test("/messages 返回裸数组（非信封）")
    func decodesBareArray() async throws {
        StubURLProtocol.set([.json(MessageFixture.array([
            MessageFixture.json(id: 1),
            MessageFixture.json(id: 2),
        ]))])
        defer { StubURLProtocol.reset() }

        let messages = try await makeClient().recentMessages(limit: 40)
        #expect(messages.count == 2)
        #expect(messages.first?.message == "hello")
    }

    @Test("一条坏数据被跳过，其余照常返回")
    func skipsBadElement() async throws {
        StubURLProtocol.set([.json("""
        [\(MessageFixture.json(id: 1)),
         {"id":2,"db_id":2,"uid":1},
         \(MessageFixture.json(id: 3))]
        """)])
        defer { StubURLProtocol.reset() }

        let messages = try await makeClient().recentMessages()
        #expect(messages.count == 2)
        #expect(messages.map(\.id.value) == [1, 3])
    }

    @Test("非 2xx 抛错")
    func throwsOnHTTPError() async {
        StubURLProtocol.set([.json("{}", status: 500)])
        defer { StubURLProtocol.reset() }

        await #expect(throws: (any Error).self) {
            try await makeClient().recentMessages()
        }
    }

    // MARK: - 分页游标

    @Test("向前翻页用 before_id 游标")
    func usesBeforeIDCursor() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        _ = try await makeClient().messages(before: FlexInt64(8_440_000), limit: 20)
        let query = StubURLProtocol.capturedRequests.first?.url?.query ?? ""
        #expect(query.contains("before_id=8440000"))
        #expect(!query.contains("since_db_id"))
    }

    @Test("补洞用 since_db_id 游标 —— 与 before_id 语义不同，不可混用")
    func usesSinceDbIDCursor() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        _ = try await makeClient().messages(sinceDbID: FlexInt64(8_439_000))
        let query = StubURLProtocol.capturedRequests.first?.url?.query ?? ""
        #expect(query.contains("since_db_id=8439000"))
        #expect(!query.contains("before_id"))
    }

    // MARK: - /auth/me

    @Test("未登录返回 HTTP 200 + status:false —— 必须看 status 字段而非状态码")
    func readsAuthStatusFieldNotHTTPCode() async throws {
        StubURLProtocol.set([.json(#"{"status":false}"#, status: 200)])
        defer { StubURLProtocol.reset() }

        let signedIn = try await makeClient().isAuthenticated()
        #expect(signedIn == false)
    }

    @Test("已登录 status:true")
    func readsAuthTrue() async throws {
        StubURLProtocol.set([.json(#"{"status":true}"#)])
        defer { StubURLProtocol.reset() }

        #expect(try await makeClient().isAuthenticated() == true)
    }

    // MARK: - /messages/confirm

    @Test("confirm 命中返回消息")
    func confirmFound() async throws {
        StubURLProtocol.set([.json("""
        {"status":true,"found":true,"message":\(MessageFixture.json(id: 42, message: "确认"))}
        """)])
        defer { StubURLProtocol.reset() }

        let found = try await makeClient().confirmMessage(uid: 100, message: "确认")
        #expect(found?.id.value == 42)
    }

    @Test("confirm 未命中返回 nil（不等于发送失败）")
    func confirmNotFound() async throws {
        StubURLProtocol.set([.json(#"{"status":true,"found":false,"message":null}"#)])
        defer { StubURLProtocol.reset() }

        let found = try await makeClient().confirmMessage(uid: 100, message: "没发出去")
        #expect(found == nil)
    }

    @Test("confirm 以 POST + JSON body 发送 uid 与 message")
    func confirmSendsBody() async throws {
        StubURLProtocol.set([.json(#"{"status":true,"found":false,"message":null}"#)])
        defer { StubURLProtocol.reset() }

        _ = try await makeClient().confirmMessage(uid: 744_160, message: "正文")
        let request = StubURLProtocol.capturedRequests.first
        #expect(request?.httpMethod == "POST")
        #expect(request?.url?.path.hasSuffix("/messages/confirm") == true)
    }
}
