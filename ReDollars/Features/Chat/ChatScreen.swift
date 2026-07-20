import SwiftUI

/// 聊天主屏。iMessage 式布局：贴底滚动 + 底部常驻输入栏（蓝图 §2.3）。
struct ChatScreen: View {

    let store: ChatStore

    @State private var draft = ""
    /// 用户上滑看历史时不强制拉回底部 —— iMessage 的行为
    @State private var isPinnedToBottom = true

    /// 直接用 store 缓存好的分组结果 —— **不要在这里重算**（见 ChatStore.displayItems 注释）
    private var items: [MessageGrouping.Item] { store.displayItems }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                messageList
                Divider()
                composer
            }
            .navigationTitle("Dollars")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    connectionBadge
                }
            }
        }
    }

    // MARK: - 列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(items) { item in
                        row(for: item)
                            .id(item.id)
                    }
                }
                .padding(.vertical, 8)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: store.messages.count) {
                guard isPinnedToBottom, let last = items.last else { return }
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private func row(for item: MessageGrouping.Item) -> some View {
        switch item.kind {
        case .timeSeparator(let date):
            Text(date.formatted(.relative(presentation: .named)))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)

        case .message(let message):
            MessageBubble(item: item, message: message)
        }
    }

    // MARK: - 输入栏

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("消息", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.fill.tertiary, in: .capsule)

            Button {
                // TODO: 发送闭环 —— pending_message 登记 → WebView JS 桥发帖 → tempId 回填
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 28))
            }
            .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - 状态角标

    @ViewBuilder
    private var connectionBadge: some View {
        switch store.connectionState {
        case .live:
            Label("\(store.onlineCount)", systemImage: "circle.fill")
                .font(.caption2)
                .foregroundStyle(.green)
                .labelStyle(.titleAndIcon)
        case .connecting:
            ProgressView().controlSize(.mini)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        case .idle:
            EmptyView()
        }
    }
}
