import Foundation

/// 聊天输入栏布局模式（仅保存在本机 `UserDefaults`，不同步云端）。
///
/// iOS 为触屏设备，默认采用双行输入栏（第一行输入框 + 发送，第二行表情/媒体/语音/文件/Aa）；
/// 用户可在「设置 → 外观 → 输入栏布局」切换回经典单行模式。
enum ComposerLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case double
    case single

    static let storageKey = "chat.composerLayout"
    static let defaultMode: ComposerLayoutMode = .double

    var id: Self { self }

    var title: String {
        switch self {
        case .double: "双行"
        case .single: "单行"
        }
    }

    var isTwoRow: Bool { self == .double }

    /// 归一化存储值：缺省或非法值一律退回默认双行。
    static func resolve(_ rawValue: String?) -> ComposerLayoutMode {
        guard let rawValue, let mode = ComposerLayoutMode(rawValue: rawValue) else {
            return defaultMode
        }
        return mode
    }
}
