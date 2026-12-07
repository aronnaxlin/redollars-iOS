import Foundation
import Testing
@testable import ReDollars

@MainActor
@Suite("ChatStore in-place updates")
struct ChatStoreEditTests {
    private func dto(_ id: Int64, _ message: String = "m", deleted: Bool? = nil) -> MessageDTO {
        MessageDTO(
            id: FlexInt64(id), dbId: FlexInt64(id), uid: FlexInt64(1),
            message: message, timestamp: FlexInt64(1_784_500_000 + id, wasString: true),
            bangumiId: nil, nickname: nil, avatar: nil, color: nil, isHTML: nil,
            kind: nil, replyToID: nil, isDeleted: deleted, editedAt: nil,
            originalContent: nil, replyDetails: nil, reactions: nil, tempID: nil, imageMeta: nil
        )
    }

    private func settle(_ store: ChatStore, until done: () -> Bool) async {
        for _ in 0..<200 where !done() {
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func editSurvivesLaterMessages() async {
        let store = ChatStore(store: nil)
        await store.apply(.newMessages([dto(1, "原文")]))
        await settle(store) { store.messages.count == 1 }

        await store.apply(.messageEdited(dto(1, "已编辑")))
        await store.apply(.newMessages([dto(2)]))
        await settle(store) { store.messages.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))

        #expect(store.messages.first { $0.id.value == 1 }?.message == "已编辑")
    }

    @Test func deletionSurvivesLaterMessages() async {
        let store = ChatStore(store: nil)
        await store.apply(.newMessages([dto(1, "原文")]))
        await settle(store) { store.messages.count == 1 }

        await store.apply(.messageDeleted(id: 1))
        await store.apply(.newMessages([dto(2)]))
        await settle(store) { store.messages.count == 2 }
        try? await Task.sleep(for: .milliseconds(50))

        #expect(store.messages.first { $0.id.value == 1 }?.isDeleted == true)
    }

    @Test func framesApplyInArrivalOrder() async {
        let store = ChatStore(store: nil)
        let like = Reaction(emoji: "👍", userId: 2, nickname: "b", avatar: nil)
        let heart = Reaction(emoji: "❤️", userId: 2, nickname: "b", avatar: nil)
        await store.apply(.newMessages([dto(1)]))
        await store.apply(.reactionAdd(messageId: 1, reaction: like))
        await store.apply(.reactionRemove(messageId: 1, userId: 2, emoji: "👍"))
        await store.apply(.reactionAdd(messageId: 1, reaction: heart))

        #expect(store.messages.first?.reactions == [heart])
    }

    @Test func echoTextMatchesDespiteEntitiesAndSpacing() {
        #expect(OutboxEntry.normalized("a &amp; b\n\n&lt;c&gt;") == OutboxEntry.normalized("a & b <c>"))
        #expect(OutboxEntry.normalized("a b") != OutboxEntry.normalized("ab"))
    }
}
