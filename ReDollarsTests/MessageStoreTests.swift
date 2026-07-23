import Foundation
import SwiftData
import Testing
@testable import ReDollars

@Suite("MessageStore 缓存")
struct MessageStoreTests {

    /// 用内存容器，测试之间互不污染
    private func makeStore() throws -> MessageStore {
        let container = try ModelContainer(
            for: CachedMessage.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
        return MessageStore(modelContainer: container)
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

    @Test("写入后能读回，且按 id 正序")
    func savesAndLoads() async throws {
        let store = try makeStore()
        await store.save([dto(id: 3), dto(id: 1), dto(id: 2)])

        let loaded = await store.recent()
        #expect(loaded.map(\.id.value) == [1, 2, 3])
    }

    @Test("同 id 重复写入是 upsert，不产生重复行")
    func upsertsById() async throws {
        let store = try makeStore()
        await store.save([dto(id: 1, message: "原文")])
        await store.save([dto(id: 1, message: "已编辑")])

        let loaded = await store.recent()
        #expect(loaded.count == 1)
        #expect(loaded.first?.message == "已编辑")
    }

    @Test("maxDbID 取的是 dbId 最大值，不是 id")
    func reportsMaxDbID() async throws {
        let store = try makeStore()
        // id 与 dbId 故意错开
        await store.save([dto(id: 100, dbID: 5), dto(id: 1, dbID: 999)])

        #expect(await store.maxDbID() == 999)
    }

    @Test("空库时 maxDbID 为 nil")
    func maxDbIDEmpty() async throws {
        let store = try makeStore()
        #expect(await store.maxDbID() == nil)
    }

    @Test("payload 存的是完整 DTO，字段能完整还原")
    func roundTripsFullDTO() async throws {
        let store = try makeStore()
        let original = MessageDTO(
            id: FlexInt64(7), dbId: FlexInt64(7), uid: FlexInt64(744_160),
            message: "带各种字段", timestamp: FlexInt64(1_784_500_007, wasString: true),
            bangumiId: FlexInt64(1_784_500_007_744_160, wasString: true),
            nickname: "Aronnax", avatar: "000/74/41/x.jpg", color: "#d24b4b",
            isHTML: false, kind: "text", replyToID: FlexInt64(6, wasString: true),
            isDeleted: false, editedAt: "2026-07-20T08:11:24.214Z",
            originalContent: "旧文本", replyDetails: nil, reactions: nil, tempID: nil, imageMeta: nil
        )
        await store.save([original])

        let loaded = try #require(await store.recent().first)
        #expect(loaded.nickname == "Aronnax")
        #expect(loaded.color == "#d24b4b")
        #expect(loaded.editedAt == "2026-07-20T08:11:24.214Z")
        #expect(loaded.replyToID?.value == 6)
        #expect(loaded.bangumiId?.wasString == true)
    }

    @Test("limit 生效，且返回的是最近的那批")
    func respectsLimit() async throws {
        let store = try makeStore()
        await store.save((1...10).map { dto(id: Int64($0)) })

        let loaded = await store.recent(limit: 3)
        #expect(loaded.map(\.id.value) == [8, 9, 10])
    }

    @Test("clear 清空全部")
    func clears() async throws {
        let store = try makeStore()
        await store.save([dto(id: 1)])
        await store.clear()

        #expect(await store.recent().isEmpty)
    }
}
