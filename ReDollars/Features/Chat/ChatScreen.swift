import SwiftUI

/// 聊天主屏。
///
/// 样式对照真机 iMessage 群聊截图逐项校准（蓝图 §2.3）：
/// - **无导航栏**：标题是浮动的白色胶囊药丸，内容从其下方滚过
/// - **群聊不显示头像堆**，只显示标题；在线人数作为标题下方副标题
/// - **输入栏浮动**：无分隔线、无挡板；`+` 为独立圆钮，动作图标在胶囊**内部**
/// - **时间分隔用绝对时间**（"Today 4:53 PM" / "Mon, Sep 22 at 4:22 PM"），不是相对时间
struct ChatScreen: View {

    let store: ChatStore

    @State private var draft = ""
    /// 用户上滑看历史时不强制拉回底部 —— iMessage 的行为
    @State private var isPinnedToBottom = true

    /// 直接用 store 缓存好的分组结果 —— **不要在这里重算**（见 ChatStore.displayItems 注释）
    private var items: [MessageGrouping.Item] { store.displayItems }

    var body: some View {
        messageList
            .safeAreaInset(edge: .top, spacing: 0) { header }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer }
    }

    // MARK: - 标题（浮动药丸）

    private var header: some View {
        VStack(spacing: 3) {
            Text("Dollars")
                .font(.system(size: 16, weight: .semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 7)
                // 用系统材质而非手写「白底 + 阴影」——
                // 语义样式才能跟随系统演进（iOS 26 的 Liquid Glass 会自动接管材质表现）
                .background(.regularMaterial, in: .capsule)

            subtitle
        }
        .padding(.top, 4)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private var subtitle: some View {
        switch store.connectionState {
        case .live:
            Text("\(store.onlineCount) 人在线")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .connecting:
            Text("连接中…")
                .font(.caption2)
                .foregroundStyle(.secondary)
        case .failed:
            Text("连接失败")
                .font(.caption2)
                .foregroundStyle(.orange)
        case .idle:
            Color.clear.frame(height: 13)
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
            Text(TimeSeparatorFormat.label(for: date))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)

        case .message(let message):
            MessageBubble(item: item, message: message)
        }
    }

    // MARK: - 输入栏（浮动）

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 8) {
            // 独立圆钮。
            // ⚠️ 用 `.fill` 语义层级而非 `.regularMaterial`：材质叠在同为材质的工具条上
            // 亮度接近会糊成一片（实测胶囊直接消失）。`.fill.*` 同样是语义样式，
            // 自动适配深浅色与后续的 Liquid Glass，但能提供必要对比。
            // `.buttonStyle(.plain)` 是必须的，否则 Button 会给图标染上 tint 变蓝。
            Button {
                // TODO: 附件（相册 / 拍照 / 文件），Phase 2
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 36, height: 36)
                    .background(.fill.tertiary, in: .circle)
            }
            .buttonStyle(.plain)

            HStack(alignment: .bottom, spacing: 4) {
                TextField("消息", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .padding(.vertical, 8)

                // 动作图标在胶囊**内部**右侧：无文字时是麦克风，有文字时变发送
                if hasDraft {
                    Button {
                        // TODO: 发送闭环 —— pending_message 登记 → JS 桥发帖 → tempId 回填
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 27))
                            .foregroundStyle(.white, .tint)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 1)
                    .transition(.scale.combined(with: .opacity))
                } else {
                    Image(systemName: "waveform")
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                        .padding(.trailing, 8)
                        .padding(.bottom, 9)
                }
            }
            .padding(.leading, 15)
            .padding(.trailing, 5)
            .background(.fill.tertiary, in: .capsule)
            .animation(.snappy(duration: 0.2), value: hasDraft)
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.ultraThinMaterial)
    }

    private var hasDraft: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// 时间分隔条的文案。
///
/// ⚠️ iMessage 用**绝对时间**，不是相对时间：
/// - 今天 → `Today 4:53 PM`
/// - 本周内 → `Mon, Sep 22 at 4:22 PM`
/// - 更早 → `May 17, 2025 at 2:44 PM`
enum TimeSeparatorFormat {

    static func label(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)

        if calendar.isDateInToday(date) {
            return "今天 \(time)"
        }
        if calendar.isDateInYesterday(date) {
            return "昨天 \(time)"
        }

        let daysAgo = calendar.dateComponents([.day], from: date, to: now).day ?? 0
        if daysAgo < 7 {
            let weekday = date.formatted(.dateTime.weekday(.wide))
            return "\(weekday) \(time)"
        }

        let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
        let day = sameYear
            ? date.formatted(.dateTime.month().day())
            : date.formatted(.dateTime.year().month().day())
        return "\(day) \(time)"
    }
}
