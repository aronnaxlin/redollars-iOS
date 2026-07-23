import Foundation

/// 把平铺的消息列表切成 iMessage 式的展示单元。
///
/// iMessage 的两条排版规则（蓝图 §2.3）：
/// 1. **分组**：同一发送者的连续消息紧凑排布，仅首条显示头像与昵称，仅末条带气泡尾巴
/// 2. **时间分隔**：不逐条显示时间，间隔超过阈值时插入居中分隔条
///
/// 纯函数，便于单元测试。
enum MessageGrouping {

    /// 超过这个间隔就插入时间分隔条。iMessage 的实际阈值随上下文变化，
    /// 这里取一个固定的保守值。
    static let timeSeparatorThreshold: TimeInterval = 15 * 60

    /// 同一发送者的消息间隔超过这个值就断组（避免几小时前的消息和新消息粘在一起）。
    static let groupBreakThreshold: TimeInterval = 5 * 60

    struct Item: Identifiable, Hashable {
        enum Kind: Hashable {
            case timeSeparator(Date)
            case message(MessageDTO)
            /// 未读分隔线（「以下是新消息」）。
            case unreadDivider
        }

        let id: String
        let kind: Kind
        /// 组内首条 —— 显示头像与昵称
        let isGroupStart: Bool
        /// 组内末条 —— 气泡带尾巴
        let isGroupEnd: Bool
        /// 是否为当前用户发出（决定左右对齐）
        let isOutgoing: Bool

        /// 快捷取消息（非消息类型返回 nil）。
        var message: MessageDTO? {
            if case .message(let m) = kind { m } else { nil }
        }

        /// 由消息 id 反推 `Item.id`，供 `ScrollViewProxy.scrollTo` 定位用。
        /// ⚠️ 必须与 `build(from:currentUID:)` 里消息项的 id 生成方式保持一致。
        static func messageID(_ messageID: Int64) -> String {
            String(messageID)
        }
    }

    /// - Parameters:
    ///   - messages: 正序消息列表。
    ///   - currentUID: 当前用户 uid（用于左右对齐）。
    ///   - firstUnreadID: 最早未读消息 id。非 nil 时在该消息**之前**插入未读分隔线。
    static func build(from messages: [MessageDTO], currentUID: Int64?, firstUnreadID: Int64? = nil) -> [Item] {
        var items: [Item] = []
        items.reserveCapacity(messages.count + messages.count / 8)

        for (index, message) in messages.enumerated() {
            let previous = index > 0 ? messages[index - 1] : nil
            let next = index + 1 < messages.count ? messages[index + 1] : nil

            // 未读分隔线：在最早未读消息之前插入（每条会话只出现一次）。
            if let firstUnreadID, message.id.value == firstUnreadID {
                items.append(
                    Item(
                        id: "unread-divider",
                        kind: .unreadDivider,
                        isGroupStart: false,
                        isGroupEnd: false,
                        isOutgoing: false
                    )
                )
            }

            if needsSeparator(previous: previous, current: message) {
                let date = message.sentAt
                items.append(
                    Item(
                        id: "sep-\(message.id.description)",
                        kind: .timeSeparator(date),
                        isGroupStart: false,
                        isGroupEnd: false,
                        isOutgoing: false
                    )
                )
            }

            let startsGroup = !continues(previous: previous, current: message)
            let endsGroup = !continues(previous: message, current: next)

            items.append(
                Item(
                    id: message.id.description,
                    kind: .message(message),
                    isGroupStart: startsGroup,
                    isGroupEnd: endsGroup,
                    isOutgoing: currentUID.map { $0 == message.uid.value } ?? false
                )
            )
        }

        return items
    }

    /// 两条消息是否属于同一组：同一发送者 + 间隔够近
    private static func continues(previous: MessageDTO?, current: MessageDTO?) -> Bool {
        guard let previous, let current else { return false }
        guard previous.uid == current.uid else { return false }
        let gap = current.sentAt.timeIntervalSince(previous.sentAt)
        return abs(gap) <= groupBreakThreshold
    }

    private static func needsSeparator(previous: MessageDTO?, current: MessageDTO) -> Bool {
        guard let previous else { return true }   // 首条总是带一个时间标
        return current.sentAt.timeIntervalSince(previous.sentAt) > timeSeparatorThreshold
    }
}
