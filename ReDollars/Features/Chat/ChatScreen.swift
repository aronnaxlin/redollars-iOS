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
    let session: BangumiSession

    @State private var draft = ""
    /// 用户上滑看历史时不强制拉回底部 —— iMessage 的行为
    @State private var isPinnedToBottom = true
    /// 标题胶囊是否展开显示在线人数
    @State private var isTitleExpanded = false
    @State private var isShowingLogin = false
    @State private var isShowingSettings = false
    @State private var isSending = false

    /// 直接用 store 缓存好的分组结果 —— **不要在这里重算**（见 ChatStore.displayItems 注释）
    private var items: [MessageGrouping.Item] { store.displayItems }

    var body: some View {
        // ⚠️ 标题走**系统导航栏**，不要手搓 safeAreaInset。
        // skill 明确：「Standard SwiftUI bars adopt Liquid Glass automatically
        // when built with the current SDK」—— 系统栏自带滚动边缘柔化、安全区处理、
        // 以及 iOS 26 的玻璃材质。手搓等于重造这些，而且做不对
        //（实测：自绘标题栏会让内容滚到顶部时与状态栏糊在一起）。
        NavigationStack {
            messageList
                .safeAreaInset(edge: .bottom, spacing: 0) { composer }
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .principal) { titleCapsule }
                    ToolbarItem(placement: .topBarTrailing) { accountMenu }
                }
                .sheet(isPresented: $isShowingLogin) {
                    LoginSheet(session: session)
                }
                .navigationDestination(isPresented: $isShowingSettings) {
                    SettingsView(session: session)
                }
        }
    }

    /// 标题胶囊：常驻「指示灯 + Dollars」，点按展开显示在线人数。
    ///
    /// 放在导航栏的 principal 位 —— 系统栏负责滚动边缘柔化与安全区，
    /// 胶囊本身用 `floatingSurface` 贴玻璃/材质。展开靠容器尺寸变化自然形变。
    private var titleCapsule: some View {
        Button {
            withAnimation(.snappy(duration: 0.28)) {
                isTitleExpanded.toggle()
            }
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)

                Text("Dollars")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)

                if isTitleExpanded {
                    Text(expandedDetail)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        // ⚠️ 不要用 .move(edge:) —— 人数文字在 "Dollars" 右侧，
                        // 位移式转场会让它在收起时横穿标题，造成文字重叠。
                        // .blurReplace 原地虚化替换，不产生位移，天然不会撞到兄弟视图。
                        .transition(.blurReplace)
                        // 固定内在尺寸，避免收缩过程中被挤压换行
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            // 裁剪兜底：容器宽度变化期间，内容不外溢出胶囊轮廓
            .clipShape(.capsule)
            .floatingSurface(in: .capsule, interactive: true)
        }
        .buttonStyle(.plain)
    }

    /// 指示灯。颜色承载语义（与「装饰性配色不写死」不冲突），
    /// 同时反映**连接**与**授权**两个维度：
    /// - 绿：已连通且已登录 —— 可读可发
    /// - 黄：已连通但未登录 —— 只读，需要走三点菜单授权
    /// - 灰：连接中
    /// - 红：连接失败
    private var statusColor: Color {
        switch store.connectionState {
        case .live: session.state.isSignedIn ? .green : .yellow
        case .connecting: .secondary
        case .failed: .red
        case .idle: .secondary
        }
    }

    private var expandedDetail: String {
        switch store.connectionState {
        case .live:
            session.state.isSignedIn
                ? "\(store.onlineCount) 人在线"
                : "\(store.onlineCount) 人在线 · 未登录"
        case .connecting: "连接中…"
        case .failed: "连接失败"
        case .idle: "未连接"
        }
    }

    // MARK: - 账号菜单

    private var accountMenu: some View {
        Menu {
            Button {
                isShowingSettings = true
            } label: {
                Label("设置", systemImage: "gearshape")
            }

            // 登录 / 退出互斥出现
            if session.state.isSignedIn {
                Button(role: .destructive) {
                    session.signOut()
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
            } else {
                Button {
                    isShowingLogin = true
                } label: {
                    Label("登录 Bangumi", systemImage: "person.crop.circle.badge.plus")
                }
            }
        } label: {
            // ⚠️ 这里**不要**再加 floatingSurface —— 系统工具栏在 iOS 26 上
            // 已经给 toolbar item 提供了玻璃背景，自己再叠一层会出现双层背景。
            Image(systemName: "ellipsis")
        }
    }

    // MARK: - 列表

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    // 顶部哨兵：进入可视区即加载更早的历史。
                    // 必须等首屏落定后才挂上，否则初次布局就会触发翻页并推走滚动位置。
                    if store.hasLoadedInitial, !store.hasReachedOldest {
                        ProgressView()
                            .padding(.vertical, 12)
                            .onAppear { Task { await store.loadOlderIfNeeded() } }
                    }

                    ForEach(items) { item in
                        row(for: item)
                            .id(item.id)
                    }
                }
                .padding(.top, 8)
                // 静止时末条消息与输入栏之间留出呼吸间距。
                // 这是**内容内边距**，不影响滚动行为 —— 上滑时消息照常滚到输入栏下方。
                .padding(.bottom, 20)
            }
            .defaultScrollAnchor(.bottom)
            // 内容分两批到达（先缓存、后网络），`defaultScrollAnchor` 只在首次布局生效，
            // 因此首屏落定后必须**显式**贴底一次，否则最新消息会被压在输入栏后面。
            .onChange(of: store.hasLoadedInitial) { _, done in
                guard done, let last = items.last else { return }
                proxy.scrollTo(last.id, anchor: .bottom)
            }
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
            MessageBubble(
                item: item,
                message: message,
                outboxState: message.tempID.flatMap { store.outbox[$0]?.state },
                onRetry: { tempID in Task { await store.retry(tempID) } },
                onDiscard: { tempID in store.discard(tempID) }
            )
        }
    }

    // MARK: - 输入栏（浮动）

    private var composer: some View {
        FloatingGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                // 胶囊**外**的独立圆钮。
                // `.buttonStyle(.plain)` 必须有，否则 Button 会给图标染上 tint 变蓝。
                Button {
                    // TODO: 附件（相册 / 拍照 / 文件），Phase 2
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .floatingSurface(in: .circle, interactive: true)
                }
                .buttonStyle(.plain)

                HStack(alignment: .bottom, spacing: 4) {
                    TextField("消息", text: $draft, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .padding(.vertical, 8)
                        .disabled(isSending)

                    // ⚠️ 固定尺寸的**稳定插槽**：只切换内容，不改变 HStack 的子视图结构。
                    // 早期直接用 `if hasDraft { Button } else { Image }` 会让兄弟结构变化，
                    // TextField 被重新识别，导致清空 draft 的绑定更新被丢掉
                    //（表现为：消息已发出，但文本仍留在输入框）。
                    //
                    // 固定高度也是垂直居中的前提：单行时文本中心在距底 19pt，
                    // 插槽高 30pt 配 4pt 底距 → 中心同样在 19pt，正好对齐。
                    actionSlot
                        .frame(width: 30, height: 30)
                        .padding(.trailing, 3)
                        .padding(.bottom, 4)
                }
                .padding(.leading, 15)
                .padding(.trailing, 5)
                .floatingSurface(in: .capsule)
                .animation(.snappy(duration: 0.2), value: hasDraft)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        // ⚠️ 同样**不加容器背景** —— 输入栏是浮动控件，不是挡板
    }

    /// 右侧动作图标：空文本时波形，有文本时发送。
    @ViewBuilder
    private var actionSlot: some View {
        if hasDraft {
            Button {
                let text = draft
                draft = ""
                Task {
                    isSending = true
                    await store.send(text)
                    isSending = false
                }
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.white, .tint)
            }
            .buttonStyle(.plain)
            .disabled(isSending)
            .transition(.scale.combined(with: .opacity))
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
                .transition(.scale.combined(with: .opacity))
        }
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
