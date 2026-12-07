import Foundation
import Testing
@testable import ReDollars

/// `MessageRepository` 是三条数据入口（缓存 / REST 分页 / WS 实时）的交汇点，
/// 合并语义出错的症状是「偶尔少几条消息」——极难复现，所以这里覆盖要密。
@Suite("MessageRepository", .serialized)
struct MessageRepositoryTests {

    private func makeRepository() -> MessageRepository {
        MessageRepository(rest: RestClient(session: StubURLProtocol.makeSession()), store: nil)
    }

    private func dto(id: Int64, dbID: Int64? = nil, message: String = "m") -> MessageDTO {
        MessageDTO(
            id: FlexInt64(id), dbId: FlexInt64(dbID ?? id), uid: FlexInt64(1),
            message: message, timestamp: FlexInt64(1_784_500_000 + id, wasString: true),
            bangumiId: nil, nickname: nil, avatar: nil, color: nil, isHTML: nil,
            kind: nil, replyToID: nil, isDeleted: nil, editedAt: nil,
            originalContent: nil, replyDetails: nil, reactions: nil, tempID: nil, imageMeta: nil
        )
    }

    // MARK: - 合并

    @Test("按 id 去重，结果保持升序")
    func mergesAndSorts() async {
        let repo = makeRepository()
        _ = await repo.apply([dto(id: 3), dto(id: 1)])
        let result = await repo.apply([dto(id: 2), dto(id: 1)])

        #expect(result.map(\.id.value) == [1, 2, 3])
    }

    @Test("同 id 后到者覆盖 —— 消息可能被编辑")
    func laterWins() async {
        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1, message: "原文")])
        let result = await repo.apply([dto(id: 1, message: "已编辑")])

        #expect(result.count == 1)
        #expect(result.first?.message == "已编辑")
    }

    @Test("空输入不改变集合")
    func emptyIsNoop() async {
        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1)])
        let result = await repo.apply([])

        #expect(result.count == 1)
    }

    // MARK: - 翻页

    @Test("翻页用当前最旧一条的 id 作 before_id 游标")
    func paginatesFromOldest() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 500), dto(id: 300), dto(id: 900)])
        _ = try await repo.loadOlder()

        let query = StubURLProtocol.capturedRequests.first?.url?.query ?? ""
        #expect(query.contains("before_id=300"))   // 最旧的那条
    }

    @Test("返回空页即判定到顶，之后不再请求")
    func stopsAtOldest() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 10)])

        _ = try await repo.loadOlder()
        #expect(await repo.hasReachedOldest == true)

        let countAfterFirst = StubURLProtocol.capturedRequests.count
        _ = try await repo.loadOlder()
        #expect(StubURLProtocol.capturedRequests.count == countAfterFirst)   // 没有新请求
    }

    @Test("集合为空时不发翻页请求")
    func noPageWhenEmpty() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        let result = try await repo.loadOlder()

        #expect(result == nil)
        #expect(StubURLProtocol.capturedRequests.isEmpty)
    }

    @Test("翻页结果并入集合并保持有序")
    func mergesPageIntoSet() async throws {
        StubURLProtocol.set([.json(MessageFixture.array([
            MessageFixture.json(id: 100),
            MessageFixture.json(id: 200),
        ]))])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 500)])
        let result = try await repo.loadOlder()

        #expect(result?.map(\.id.value) == [100, 200, 500])
    }

    // MARK: - 补洞

    @Test("补洞用 dbId 作游标，不是 id")
    func gapRecoveryUsesDbID() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        // 故意让 id 与 dbId 不同，验证取的是 dbId
        _ = await repo.apply([dto(id: 111, dbID: 999)])
        _ = try await repo.recoverGap()

        let query = StubURLProtocol.capturedRequests.first?.url?.query ?? ""
        #expect(query.contains("since_db_id=999"))
        #expect(!query.contains("since_db_id=111"))
    }

    @Test("补洞取最新一条的 dbId 作游标")
    func gapRecoveryUsesNewest() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 10), dto(id: 30), dto(id: 20)])
        _ = try await repo.recoverGap()

        let query = StubURLProtocol.capturedRequests.first?.url?.query ?? ""
        #expect(query.contains("since_db_id=30"))
    }

    @Test("补洞无缺口时不改动集合")
    func gapRecoveryNoGap() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1)])

        #expect(try await repo.recoverGap() == false)
    }

    @Test("补洞把缺失的消息并回集合")
    func gapRecoveryMerges() async throws {
        StubURLProtocol.set([.json(MessageFixture.array([
            MessageFixture.json(id: 2),
            MessageFixture.json(id: 3),
        ]))])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1)])
        #expect(try await repo.recoverGap() == true)

        #expect(await repo.window().messages.map(\.id.value) == [1, 2, 3])
    }

    @Test("集合为空且无缓存时补洞不发请求")
    func gapRecoveryNoCursor() async throws {
        StubURLProtocol.set([.json("[]")])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        #expect(try await repo.recoverGap() == false)
        #expect(StubURLProtocol.capturedRequests.isEmpty)
    }

    private static func param(_ request: URLRequest, _ name: String) -> String? {
        request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?
            .queryItems?.first { $0.name == name }?.value
    }

    @Test("补洞逐页拉到不满一页为止 —— 服务端每页最多 100 条")
    func gapRecoveryPages() async throws {
        let full = MessageFixture.array((2...101).map { MessageFixture.json(id: Int64($0)) })
        StubURLProtocol.set([
            .json(full, matches: { Self.param($0, "since_db_id") == "1" }),
            .json(MessageFixture.array([MessageFixture.json(id: 102)]),
                  matches: { Self.param($0, "since_db_id") == "101" }),
        ])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1)])
        _ = try await repo.recoverGap()

        #expect(await repo.window().messages.map(\.id.value) == Array(1...102))
        #expect(StubURLProtocol.capturedRequests.count == 2)
    }

    @Test("落后太多页时丢掉旧窗口、从最新一页重来，不在中间留洞")
    func gapRecoveryRestartsWhenTooFarBehind() async throws {
        let full = MessageFixture.array((2...101).map { MessageFixture.json(id: Int64($0)) })
        StubURLProtocol.set([
            .json(full, matches: { Self.param($0, "since_db_id") != nil }),
            .json(MessageFixture.array([MessageFixture.json(id: 5000)])),
        ])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply([dto(id: 1)])
        _ = try await repo.recoverGap()

        #expect(await repo.window().messages.map(\.id.value) == [5000])
        #expect(StubURLProtocol.capturedRequests.count == MessageRepository.gapMaxPages + 1)
    }

    @Test("跳转拉来的上下文不带走翻页游标")
    func contextIslandKeepsPagingCursor() async throws {
        StubURLProtocol.set([
            .json(MessageFixture.array((45...55).map { MessageFixture.json(id: Int64($0)) }),
                  matches: { $0.url?.path.contains("context") == true }),
            .json("[]"),
        ])
        defer { StubURLProtocol.reset() }

        let repo = makeRepository()
        _ = await repo.apply((100...140).map { dto(id: Int64($0)) })
        #expect(try await repo.loadContext(of: 50) == true)
        _ = try await repo.loadOlder()

        #expect(StubURLProtocol.capturedRequests.last.flatMap { Self.param($0, "before_id") } == "100")
    }
}
