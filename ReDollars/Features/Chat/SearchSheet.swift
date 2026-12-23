import SwiftUI

/// 全文搜索 sheet（从三点菜单进入）。
///
/// 对照 android `SearchSheet.kt` / preact 搜索：输入关键字回车搜索，支持 `user:xxx` /
/// `from:xxx` 按用户过滤（后端 `searchMessages` 解析）；点结果跳转到原消息。
struct SearchSheet: View {
    let store: ChatStore
    /// 点结果时跳转到该 messageId（关闭 sheet 后由 ChatScreen 执行滚动）。
    var onJumpToMessage: (Int64) -> Void
    /// 侧栏嵌入时不显示「关闭」，点结果也不 dismiss sheet。
    var showsDismissButton = true
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [MessageDTO]?
    @State private var isSearching = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if isSearching {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let results {
                    if results.isEmpty {
                        ContentUnavailableView(
                            "没有找到",
                            systemImage: "magnifyingglass",
                            description: Text("没有匹配「\(query)」的消息")
                        )
                    } else {
                        resultList(results)
                    }
                } else {
                    ContentUnavailableView(
                        "搜索消息",
                        systemImage: "magnifyingglass",
                        description: Text("输入关键字回车搜索。\n可用 user:昵称 或 from:uid 限定发送者。")
                    )
                }
            }
            .navigationTitle("搜索")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("关闭") { dismiss() }
                    }
                }
            }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索消息")
            .searchFocused($focused)
            .onSubmit(of: .search) { runSearch() }
            .onChange(of: query) { _, newValue in
                if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    results = nil
                }
            }
        }
        .onAppear { focused = true }
    }

    private func resultList(_ results: [MessageDTO]) -> some View {
        List(results) { message in
            Button {
                if showsDismissButton { dismiss() }
                onJumpToMessage(message.id.value)
            } label: {
                HStack(alignment: .top, spacing: 12) {
                    AvatarView(url: message.avatarURL)
                        .frame(width: 36, height: 36)
                        .clipShape(.circle)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(message.nickname ?? "匿名")
                                .font(.subheadline.weight(.medium))
                            Spacer()
                            Text(message.sentAt, format: .dateTime.month().day().hour().minute())
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Text(ReplyHeader.previewText(message.message))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
        .listStyle(.plain)
    }

    private func runSearch() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSearching = true
        Task {
            do {
                let (found, _) = try await store.searchMessages(query: trimmed)
                results = found
            } catch {
                results = []
            }
            isSearching = false
        }
    }
}
