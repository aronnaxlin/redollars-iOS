import UIKit

/// What long-pressing a message can do; `MessageMenuOverlay` shows it.
struct MessageMenuActions {
    var react: (MessageDTO, String) -> Void = { _, _ in }
    var reply: (MessageDTO) -> Void = { _ in }
    var copy: (MessageDTO) -> Void = { _ in }
    var edit: (MessageDTO) -> Void = { _ in }
    var delete: (MessageDTO) -> Void = { _ in }
    var moreReactions: (MessageDTO) -> Void = { _ in }
    var canManage: (MessageDTO) -> Bool = { _ in false }

    @MainActor
    func content(for message: MessageDTO, currentUID: Int64?) -> MessageMenuContent {
        let copyItem = MessageMenuItem(title: "复制", symbol: "doc.on.doc") { copy(message) }
        guard message.isDeleted != true else {
            return MessageMenuContent(sections: [[copyItem]])
        }
        var sections = [[
            MessageMenuItem(title: "回复", symbol: "arrowshape.turn.up.left") { reply(message) },
            copyItem,
        ]]
        if canManage(message) {
            sections.append([
                MessageMenuItem(title: "编辑", symbol: "pencil") { edit(message) },
                MessageMenuItem(title: "撤回", symbol: "arrow.uturn.backward", isDestructive: true) { delete(message) },
            ])
        }
        let mine = Set((message.reactions ?? []).filter { Int64($0.userId) == currentUID }.map(\.emoji))
        return MessageMenuContent(
            sections: sections,
            reactions: QuickEmoji.codes,
            myReactions: mine,
            react: { react(message, $0) },
            moreReactions: { moreReactions(message) })
    }
}

struct MessageMenuItem {
    let title: String
    let symbol: String
    var isDestructive = false
    let run: () -> Void
}

struct MessageMenuContent {
    var sections: [[MessageMenuItem]]
    /// Empty hides the reaction bar.
    var reactions: [String] = []
    var myReactions: Set<String> = []
    var react: (String) -> Void = { _ in }
    var moreReactions: () -> Void = {}
}

/// The pressed message, cut to its own shape.
struct MessageLiftSource {
    let snapshot: UIView
    /// In window coordinates.
    let frame: CGRect
    /// In the snapshot's own coordinates.
    let shape: CGPath
}
