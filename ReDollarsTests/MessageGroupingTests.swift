import Foundation
import Testing
@testable import ReDollars

/// iMessage 式排版的分组规则（蓝图 §2.3）。纯函数，直接测。
@Suite("消息分组")
struct MessageGroupingTests {

    private func message(id: Int64, uid: Int64, at offset: TimeInterval) -> MessageDTO {
        MessageDTO(
            id: FlexInt64(id),
            dbId: FlexInt64(id),
            uid: FlexInt64(uid),
            message: "m\(id)",
            timestamp: FlexInt64(Int64(1_784_500_000 + offset), wasString: true),
            bangumiId: nil, nickname: "u\(uid)", avatar: nil, color: nil,
            isHTML: nil, kind: "text", replyToID: nil, isDeleted: nil,
            editedAt: nil, originalContent: nil, replyDetails: nil, reactions: nil, tempID: nil, imageMeta: nil
        )
    }

    @Test("同一发送者的连续消息归为一组：仅首条为组首、仅末条为组尾")
    func groupsConsecutiveFromSameSender() {
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 100, at: 30),
            message(id: 3, uid: 100, at: 60),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let bubbles = items.filter { if case .message = $0.kind { true } else { false } }

        #expect(bubbles.count == 3)
        #expect(bubbles[0].isGroupStart == true)
        #expect(bubbles[0].isGroupEnd == false)
        #expect(bubbles[1].isGroupStart == false)
        #expect(bubbles[1].isGroupEnd == false)
        #expect(bubbles[2].isGroupStart == false)
        #expect(bubbles[2].isGroupEnd == true)
    }

    @Test("换发送者即断组")
    func breaksGroupOnSenderChange() {
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 200, at: 10),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let bubbles = items.filter { if case .message = $0.kind { true } else { false } }

        #expect(bubbles[0].isGroupEnd == true)
        #expect(bubbles[1].isGroupStart == true)
    }

    @Test("同一发送者但间隔过久也断组")
    func breaksGroupOnLongGap() {
        let gap = MessageGrouping.groupBreakThreshold + 60
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 100, at: gap),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let bubbles = items.filter { if case .message = $0.kind { true } else { false } }

        #expect(bubbles[0].isGroupEnd == true)
        #expect(bubbles[1].isGroupStart == true)
    }

    @Test("间隔超过阈值插入时间分隔条")
    func insertsTimeSeparator() {
        let gap = MessageGrouping.timeSeparatorThreshold + 60
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 100, at: gap),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let separators = items.filter { if case .timeSeparator = $0.kind { true } else { false } }

        // 首条自带一个，加上跨阈值的那个
        #expect(separators.count == 2)
    }

    @Test("间隔在阈值内不插分隔条")
    func noSeparatorWithinThreshold() {
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 100, at: 60),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let separators = items.filter { if case .timeSeparator = $0.kind { true } else { false } }

        #expect(separators.count == 1)   // 只有首条那个
    }

    @Test("按 currentUID 判定左右对齐")
    func marksOutgoing() {
        let messages = [
            message(id: 1, uid: 100, at: 0),
            message(id: 2, uid: 200, at: 10),
        ]
        let items = MessageGrouping.build(from: messages, currentUID: 100)
        let bubbles = items.filter { if case .message = $0.kind { true } else { false } }

        #expect(bubbles[0].isOutgoing == true)
        #expect(bubbles[1].isOutgoing == false)
    }

    @Test("未登录时全部视为他人消息")
    func noOutgoingWhenSignedOut() {
        let messages = [message(id: 1, uid: 100, at: 0)]
        let items = MessageGrouping.build(from: messages, currentUID: nil)
        let bubbles = items.filter { if case .message = $0.kind { true } else { false } }

        #expect(bubbles[0].isOutgoing == false)
    }

    @Test("空输入产出空列表")
    func handlesEmpty() {
        #expect(MessageGrouping.build(from: [], currentUID: nil).isEmpty)
    }
}
