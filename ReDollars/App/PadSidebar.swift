import SwiftUI

/// iPad 侧栏目的地。只收录聊天旁边**已经存在**的页面，不新增功能。
enum PadDestination: String, Hashable, CaseIterable, Identifiable {
    case chat
    case notifications
    case search
    case gallery
    case listen
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .chat: "Dollars"
        case .notifications: "通知"
        case .search: "搜索消息"
        case .gallery: "图片墙"
        case .listen: "一起听"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .chat: "bubble.left.and.bubble.right"
        case .notifications: "bell"
        case .search: "magnifyingglass"
        case .gallery: "photo.on.rectangle"
        case .listen: "headphones"
        case .settings: "gearshape"
        }
    }
}

/// iPad 宽屏侧栏：一个 Dollars 房间 + 现有附属页。
struct PadSidebar: View {
    @Binding var selection: PadDestination?
    let notificationCount: Int
    let isListening: Bool
    let onlineCount: Int
    let connectionLive: Bool

    var body: some View {
        List(selection: $selection) {
            Section("房间") {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Dollars")
                        Text(connectionLive ? "\(onlineCount) 人在线" : "未连接")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: PadDestination.chat.symbol)
                }
                .tag(PadDestination.chat)
            }
            Section("聊天") {
                sidebarRow(.notifications, badge: notificationCount)
                sidebarRow(.search)
                sidebarRow(.gallery)
            }
            Section("更多") {
                Label {
                    Text(isListening ? "一起听（收听中）" : "一起听")
                } icon: {
                    Image(systemName: PadDestination.listen.symbol)
                }
                .tag(PadDestination.listen)
                sidebarRow(.settings)
            }
        }
        .navigationTitle("Re:Dollars")
        .listStyle(.sidebar)
    }

    private func sidebarRow(_ destination: PadDestination, badge: Int = 0) -> some View {
        Label(destination.title, systemImage: destination.symbol)
            .badge(badge)
            .tag(destination)
    }
}
