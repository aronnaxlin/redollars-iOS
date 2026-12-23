import SwiftUI
import UIKit

/// 聊天主屏。
///
/// 样式对照真机 iMessage 群聊截图逐项校准：
/// - **无导航栏**：标题是浮动的白色胶囊药丸，内容从其下方滚过
/// - **群聊不显示头像堆**，只显示标题；在线人数作为标题下方副标题
/// - **输入栏浮动**：无分隔线、无挡板；`+` 为独立圆钮，动作图标在胶囊**内部**
/// - **时间分隔用绝对时间**（"Today 4:53 PM" / "Mon, Sep 22 at 4:22 PM"），不是相对时间
struct ChatScreen: View {

    let store: ChatStore
    let session: BangumiSession
    let rymkAuth: RymkAuth

    @AppStorage("chat.composerDraft") private var draft = ""
    /// 每发送成功一次 +1。**只用来触发「回到最新」这一个动作** ——
    /// 用计数器而不是 Bool，是为了让连发两条也能各自触发一次 onChange。
    @State private var sendCount = 0
    /// 每次 +1 命令列表回到最新。
    @State private var jumpToLatestToken = 0
    /// 跳到某条消息（引用 / 搜索 / 通知 / 提及 / 最早未读共用）。token 变化即执行一次。
    @State private var scrollRequest = MessageScrollRequest()
    /// sheet 里点的跳转目标：**等 sheet 关完再跳**（见 `performPendingJump`）。
    @State private var pendingSheetJumpID: Int64?
    /// 标题胶囊是否展开显示在线人数
    @State private var isTitleExpanded = false
    @State private var isShowingSettings = false
    @State private var isSending = false
    @State private var sendNotice: String?
    @State private var isShowingGallery = false
    @State private var isShowingNotifications = false
    @State private var isShowingSearch = false
    @State private var isShowingListen = false
    /// 正在回复的目标消息（发送时前缀 `[quote=id][/quote]`）。
    @State private var replyTarget: MessageDTO?
    /// 正在编辑的目标消息（发送时走 `PUT /messages/{id}`）。
    @State private var editingTarget: MessageDTO?
    /// 「更多表情」选择器的目标消息。
    @State private var moreReactionsTarget: MessageDTO?
    /// 用户资料卡目标（点 @提及 / 点他人头像）。
    @State private var profileTarget: ProfileTarget?
    /// 大图 / 视频 全屏页（UIKit cell 点击上抛后由 SwiftUI present）。
    @State private var lightboxItem: LightboxItem?
    @State private var videoItem: VideoItem?
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// iPad 宽屏侧栏当前页。紧凑宽度（iPhone / Slide Over）不用侧栏。
    @State private var padSelection: PadDestination? = .chat
    /// 表情面板开关（状态在此层：列表下拖收起需要滚动回调参与，见 onScroll）。
    @State private var showSmilies = false
    // Written every scroll frame; a plain @State value would re-render the whole screen per frame.
    @State private var scrollTracker = ScrollTracker()

    @State private var topBarInset: CGFloat = 0

    // 悬浮输入栏几何测量：列表底缘（屏幕底）与输入栏顶端（全局坐标），差值即列表底部内边距。
    @State private var listBottomY: CGFloat = 0
    @State private var composerTopY: CGFloat = 0
    /// 最新消息要顶到输入栏之上的内边距（随输入栏高度/键盘实时变化）。
    /// 末尾 +8 是「最新消息与输入栏之间留一点点间隙」（用户要求：默认态不贴脸、更不该被遮）。
    private var bottomInset: CGFloat {
        let raw = listBottomY - composerTopY
        return raw > 1 ? raw + 8 : 0
    }

    /// iPad 且横向 regular 才上侧栏。iPhone 横屏不会走到这里（仍锁竖屏）。
    private var usesPadLayout: Bool {
        UIDevice.current.userInterfaceIdiom == .pad && horizontalSizeClass == .regular
    }

    /// 宽屏把聊天列收成可读宽度，避免气泡和输入栏拉满 13 寸。
    private var chatColumnMaxWidth: CGFloat {
        usesPadLayout ? PadChatColumn.maxWidth : .infinity
    }

    /// 详情栏可用宽度。键盘弹出时用它把输入栏钉在同一列宽上。
    @State private var chatCanvasWidth: CGFloat = 0
    /// 软件键盘盖住窗口底部的高度。系统键盘安全区在 iPad 横屏分栏里抬不够，第二行会被挡住。
    @State private var keyboardOverlap: CGFloat = 0

    private var chatColumnWidth: CGFloat? {
        guard usesPadLayout, chatCanvasWidth > 1 else { return nil }
        return PadChatColumn.width(available: chatCanvasWidth, padLayout: true)
    }

    var body: some View {
        Group {
            if usesPadLayout {
                padSplit
            } else {
                chatNavigation
            }
        }
        // 用户资料卡：自身窗口内的浮动玻璃覆盖层。
        .overlay {
            if let target = profileTarget {
                UserProfileCard(
                    uid: target.uid,
                    fallbackName: target.name,
                    isBlocked: store.isBlocked(target.uid),
                    canBlock: target.uid != store.currentUID,
                    load: { await store.userProfile(uid: $0) },
                    onToggleBlock: { store.setBlocked(target.uid, !store.isBlocked(target.uid)) },
                    onOpenBangumi: { url in openURL(url); profileTarget = nil },
                    onDismiss: { profileTarget = nil }
                )
            }
        }
    }

    private var padSplit: some View {
        NavigationSplitView {
            PadSidebar(
                selection: $padSelection,
                notificationCount: store.notificationCount,
                isListening: store.listen.isListening,
                onlineCount: store.onlineCount,
                connectionLive: store.connectionState == .live
            )
        } detail: {
            padDetail
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func updateKeyboardOverlap(_ note: Notification) {
        guard let frame = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue,
              let window = Self.keyWindow()
        else {
            keyboardOverlap = 0
            return
        }
        keyboardOverlap = KeyboardGeometry.overlapHeight(ofScreenKeyboard: frame, in: window)
    }

    private static func keyWindow() -> UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }

    /// 侧栏切走时仍挂着聊天页，避免拆掉 `UITableView` 后回到聊天丢失贴底位置。
    private var isPadChatVisible: Bool {
        (padSelection ?? .chat) == .chat
    }

    @ViewBuilder
    private var padDetail: some View {
        ZStack {
            chatNavigation
                .opacity(isPadChatVisible ? 1 : 0)
                .allowsHitTesting(isPadChatVisible)
                .accessibilityHidden(!isPadChatVisible)
                .toolbar(isPadChatVisible ? .automatic : .hidden, for: .navigationBar)

            if !isPadChatVisible {
                padOverlay
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.background)
            }
        }
    }

    @ViewBuilder
    private var padOverlay: some View {
        switch padSelection ?? .chat {
        case .chat:
            EmptyView()
        case .notifications:
            NotificationsSheet(store: store, onJumpToMessage: { messageId in
                padSelection = .chat
                jump(to: messageId)
            }, showsDismissButton: false)
        case .search:
            SearchSheet(store: store, onJumpToMessage: { messageId in
                padSelection = .chat
                jump(to: messageId)
            }, showsDismissButton: false)
        case .gallery:
            GalleryView(store: store, showsDismissButton: false)
        case .listen:
            ListenRoomView(room: store.listen) { padSelection = .chat }
        case .settings:
            NavigationStack {
                SettingsView(session: session, store: store, rymkAuth: rymkAuth)
            }
        }
    }

    /// ⚠️ 标题走**系统导航栏**，不要手搓 safeAreaInset。
    /// skill 明确：「Standard SwiftUI bars adopt Liquid Glass automatically
    /// when built with the current SDK」—— 系统栏自带滚动边缘柔化、安全区处理、
    /// 以及 iOS 26 的玻璃材质。手搓等于重造这些，而且做不对
    /// （实测：自绘标题栏会让内容滚到顶部时与状态栏糊在一起）。
    private var chatNavigation: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ChatBackgroundView()
                // 列表铺满全屏、内容延伸到悬浮输入栏后方（透过 Liquid Glass 可见，Telegram 式）。
                // 忽略底部安全区与键盘 → 表不被推动；靠 `bottomInset` 把最新消息顶到输入栏之上。
                messageList
                    .frame(width: chatColumnWidth)
                    .frame(maxWidth: chatColumnMaxWidth)
                    .frame(maxWidth: .infinity)
                    .ignoresSafeArea(.all, edges: .vertical)
                    // ⚠️ 真机实测：`.frame(in:.global).maxY` 只到**安全区下边界**（Home 指示条之上），
                    // 而列表实际画到**真正的屏幕底**。差的正是 `safeAreaInsets.bottom`（Home 指示条高）。
                    // 不补这段，最新消息会被顶少一截、落到输入栏后面（用户实测：冷启动跑到最底）。
                    // 列表与输入栏都用 global，分屏时同一窗口内的差值仍然成立。
                    .onGeometryChange(for: CGFloat.self) {
                        $0.frame(in: .global).maxY + $0.safeAreaInsets.bottom
                    } action: { listBottomY = $0 }

                jumpButtons
                    .padding(.trailing, 14)
                    .padding(.bottom, bottomInset + 12)
                    .frame(width: chatColumnWidth)
                    .frame(maxWidth: chatColumnMaxWidth, maxHeight: .infinity, alignment: .bottomTrailing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea(.all, edges: .bottom)

                // 悬浮输入栏。**不忽略键盘** → 随键盘上浮；量其顶端算 bottomInset。
                // 打字指示器不再占输入栏上方 —— 挪进了标题胶囊（见 titleCapsule）。
                VStack(spacing: 0) {
                    ChatComposer(
                        text: $draft,
                        showSmilies: $showSmilies,
                        isSending: isSending,
                        uploadToken: rymkAuth.token,
                        replyTarget: replyTarget,
                        isEditing: editingTarget != nil,
                        onCancelReply: { replyTarget = nil },
                        onCancelEdit: { cancelEdit() },
                        onTyping: { store.noteTypingActivity() },
                        onSend: { text in submit(text) },
                        mentionCandidates: store.mentionCandidates,
                        onMentionQuery: { store.updateMentionQuery($0) },
                        onPickMention: { store.notePickedMention($0) }
                    )
                }
                .frame(width: chatColumnWidth)
                .frame(maxWidth: chatColumnMaxWidth)
                .frame(maxWidth: .infinity)
                // 自己按窗口坐标抬到键盘上方，避免系统安全区在横屏分栏里少抬一截、输入栏被拉宽。
                .padding(.bottom, keyboardOverlap)
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .onGeometryChange(for: CGFloat.self) {
                    $0.frame(in: .global).minY
                } action: { composerTopY = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { chatCanvasWidth = $0 }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { topBarInset = $0 }
            .onReceive(
                NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)
            ) { note in
                updateKeyboardOverlap(note)
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardOverlap = 0
            }
            .chatNavigationBarBackground()
            .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            openNotifications()
                        } label: {
                            Image(systemName: "bell")
                        }
                        .badge(store.notificationCount)
                    }
                    ToolbarItem(placement: .principal) { titleCapsule }
                    ToolbarItem(placement: .topBarTrailing) { accountMenu }
                }
                .sheet(isPresented: $isShowingGallery) {
                    GalleryView(store: store)
                }
                .fullScreenCover(isPresented: $isShowingListen) {
                    ListenRoomView(room: store.listen, onClose: nil)
                }
                .sheet(isPresented: $isShowingNotifications, onDismiss: performPendingJump) {
                    NotificationsSheet(store: store) { messageId in
                        pendingSheetJumpID = messageId
                    }
                }
                .navigationDestination(isPresented: $isShowingSettings) {
                    SettingsView(session: session, store: store, rymkAuth: rymkAuth)
                }
                .sheet(isPresented: $isShowingSearch, onDismiss: performPendingJump) {
                    SearchSheet(store: store) { messageId in
                        pendingSheetJumpID = messageId
                    }
                }
                .sheet(item: $moreReactionsTarget) { target in
                    ReactionPickerSheet { emoji in
                        Task { await store.toggleReaction(messageId: target.id.value, emoji: emoji) }
                        moreReactionsTarget = nil
                    }
                    .presentationDetents([.medium, .large])
                }
                .alert(sendNotice ?? "", isPresented: Binding(
                    get: { sendNotice != nil },
                    set: { if !$0 { sendNotice = nil } }
                )) {
                    Button("好", role: .cancel) { sendNotice = nil }
                }
        }
    }

    private final class ScrollTracker {
        var lastDistance: CGFloat = 0
    }

    /// 资料卡目标（点 @提及 / 点他人头像）。
    private struct ProfileTarget: Identifiable {
        let uid: Int64
        let name: String
        var id: Int64 { uid }
    }

    /// 打开某 uid 的资料卡（就近取已知昵称做占位名）。
    private func openProfile(uid: Int64) {
        profileTarget = ProfileTarget(uid: uid, name: store.nickname(forUID: uid) ?? "uid \(uid)")
    }

    // MARK: - 回复 / 编辑 / 发送

    /// 本人消息且已授权后端（有 Bearer）→ 可撤回/编辑。
    private func canManage(_ message: MessageDTO) -> Bool {
        message.uid.value == store.currentUID && rymkAuth.isAuthorized && message.isDeleted != true
    }

    /// 进入回复态（长按菜单或左滑触发）。回复与编辑互斥。
    private func startReply(to message: MessageDTO) {
        editingTarget = nil
        replyTarget = message
    }

    /// 进入编辑态：预填正文，切换发送按钮语义。
    private func startEdit(_ message: MessageDTO) {
        replyTarget = nil
        editingTarget = message
        draft = message.message
    }

    private func cancelEdit() {
        editingTarget = nil
        draft = ""
    }

    /// 跳到某条消息（搜索/通知/回复引用共用）。**必要时先拉上下文**再滚动，
    /// 否则目标不在已加载窗口内时找不到行、点了没反应（用户实测搜索点击无效）。
    private func jump(to messageId: Int64) {
        Task { @MainActor in
            guard await store.loadContextIfNeeded(messageId: messageId) else { return }
            requestScroll(to: messageId)
        }
    }

    /// 目标已在列表里，直接下达滚动指令（提及 / 最早未读）。
    private func requestScroll(to messageId: Int64, atTop: Bool = false, highlight: Bool = true) {
        scrollRequest = MessageScrollRequest(
            token: scrollRequest.token + 1,
            id: MessageGrouping.Item.messageID(messageId),
            atTop: atTop,
            highlight: highlight
        )
    }

    private func openNotifications() {
        if usesPadLayout { padSelection = .notifications } else { isShowingNotifications = true }
    }

    private func openSearch() {
        if usesPadLayout { padSelection = .search } else { isShowingSearch = true }
    }

    private func openGallery() {
        if usesPadLayout { padSelection = .gallery } else { isShowingGallery = true }
    }

    private func openListen() {
        if usesPadLayout { padSelection = .listen } else { isShowingListen = true }
    }

    private func openSettings() {
        if usesPadLayout { padSelection = .settings } else { isShowingSettings = true }
    }

    /// sheet 关闭后再跳。
    /// ⚠️ 不能在 sheet 里直接 `dismiss()` + 跳 —— 关闭转场与滚动动画同时跑，
    /// 落点会被转场期间的布局搅乱（用户实测搜索跳转不准）。
    private func performPendingJump() {
        guard let id = pendingSheetJumpID else { return }
        pendingSheetJumpID = nil
        jump(to: id)
    }

    /// 统一的发送入口：编辑态走编辑接口，否则正常发送（带可选回复前缀）。
    private func submit(_ text: String) {
        store.clearMentions()
        if let editing = editingTarget {
            let id = editing.id.value
            editingTarget = nil
            draft = ""
            Task { await store.editMessage(id: id, content: text) }
            return
        }
        let replyID = replyTarget?.id.value
        Task {
            isSending = true
            let accepted = await store.send(text, replyTo: replyID)
            isSending = false
            if accepted {
                replyTarget = nil
                if draft == text { draft = "" }
                // 发出去了才回到最新。翻历史时**编辑**不打扰，**发送**才归位。
                sendCount += 1
            } else {
                sendNotice = store.lastSendError ?? "无法发送"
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

                // 有人打字时标题让位给「XX 正在输入…」（用户建议：别占输入栏上方，胶囊本来就是状态位）。
                Text(typingTitle)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .contentTransition(.numericText())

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
        .animation(.snappy(duration: 0.25), value: typingTitle)
    }

    /// 标题文案：默认「Dollars」，有人打字时换成「XX 正在输入…」（1/2/多人三档，
    /// 逻辑对照原 TypingIndicator）。
    private var typingTitle: String {
        let names = Array(store.typingUsers.values)
        switch names.count {
        case 0: return "Dollars"
        case 1: return "\(names[0]) 正在输入…"
        case 2: return "\(names[0]) 和 \(names[1]) 正在输入…"
        default: return "\(names.count) 人正在输入…"
        }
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
                openSearch()
            } label: {
                Label("搜索消息", systemImage: "magnifyingglass")
            }

            Button {
                openGallery()
            } label: {
                Label("图片墙", systemImage: "photo.on.rectangle")
            }

            Button {
                openListen()
            } label: {
                Label(store.listen.isListening ? "一起听（收听中）" : "一起听", systemImage: "headphones")
            }

            Button {
                openSettings()
            } label: {
                Label("设置", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
    }

    // MARK: - 列表

    private var messageList: some View {
        MessageList(
            items: store.displayItems,
            itemsVersion: store.displayItemsVersion,
            outboxStates: store.outbox.mapValues(\.state),
            currentUID: store.currentUID,
            onScroll: { distance in
                store.updateScrollOffset(max(0, distance))
                // 面板开着时在列表上明显拖动（任意方向）→ 像键盘一样收起（对照 Telegram）。
                if showSmilies, abs(distance - scrollTracker.lastDistance) > 8 { showSmilies = false }
                scrollTracker.lastDistance = distance
            },
            onReachedOldest: { Task { await store.loadOlderIfNeeded() } },
            scrollToLatestToken: jumpToLatestToken,
            scrollRequest: scrollRequest,
            menuActions: MessageMenuActions(
                react: { message, emoji in
                    Task { await store.toggleReaction(messageId: message.id.value, emoji: emoji) }
                },
                reply: { startReply(to: $0) },
                copy: { UIPasteboard.general.string = $0.message },
                edit: { startEdit($0) },
                delete: { message in Task { await store.deleteMessage(id: message.id.value) } },
                moreReactions: { moreReactionsTarget = $0 },
                canManage: { canManage($0) }
            ),
            onSwipeReply: { item in
                if let message = item.message { startReply(to: message) }
            },
            bottomInset: bottomInset,
            topInset: topBarInset,
            callbacks: messageCallbacks
        )
        // 大图 / 视频：cell 上抛，SwiftUI 负责 present（全屏页保持 SwiftUI）。
        .fullScreenCover(item: $lightboxItem) { item in
            ImageLightbox(image: item.image, urlString: item.urlString)
                .presentationBackground(.clear)
        }
        .fullScreenCover(item: $videoItem) { item in
            WebVideoSheet(url: item.url).presentationBackground(.black)
        }
        // 自己发出消息后回到最新。贴底时列表已自动跟随；这里覆盖「翻着历史时发送」。
        // ⚠️ 只认**发送完成**这个边沿，不认输入框内容变化 —— 翻历史时打字不该把人拽回底部。
        .onChange(of: sendCount) {
            store.markCaughtUp()
            jumpToLatestToken += 1
        }
    }

    // MARK: - 右下角跳转按钮（逻辑对照 refs/preact `FloatingUI`，组件全用 SwiftUI 原生）

    @ViewBuilder
    private var jumpButtons: some View {
        VStack(spacing: 10) {
            // 提及按钮在上、回底按钮在下 —— 与 preact 的上下排布一致
            if !store.mentionJumpList.isEmpty {
                jumpButton(
                    icon: "at",
                    badge: store.mentionJumpList.count,
                    tint: .accentColor
                ) {
                    guard let target = store.consumeNextMention() else { return }
                    requestScroll(to: target)   // 提及：居中定位 + 高亮
                }
            }

            // ⚠️ 显隐用 `showScrollButton`（带迟滞的 120/60pt），**不是** `isAtBottom`（20pt）。
            // 两者分开是为了消除临界点抖动导致的闪烁 —— 见 ChatStore.showScrollButton 注释。
            if store.showScrollButton {
                jumpButton(
                    icon: "chevron.down",
                    badge: store.unreadWhileScrolled,
                    tint: .secondary
                ) {
                    // Telegram 式两段跳：有未读 → 先到最早未读（置顶，往下就是新消息）；
                    // 消费锚点后保留徽标，下一跳（firstUnreadID 已空）才真正回到最底。
                    if let firstUnread = store.firstUnreadID {
                        // 置顶（往下就是新消息）；已有未读分隔线引导，不再高亮。
                        requestScroll(to: firstUnread, atTop: true, highlight: false)
                        store.consumeFirstUnread()
                    } else {
                        store.markCaughtUp()
                        jumpToLatestToken += 1
                    }
                }
            }
        }
        .animation(.snappy(duration: 0.22), value: store.showScrollButton)
        .animation(.snappy(duration: 0.22), value: store.mentionJumpList.count)
    }

    /// 圆形浮动按钮 + 右上角计数气泡。`badge` 为 0 时不显示气泡。
    private func jumpButton(
        icon: String,
        badge: Int,
        tint: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 38, height: 38)
                .floatingSurface(in: .circle, interactive: true)
                // ⚠️ 保证整块 38pt 圆都可点 —— 否则命中区可能只有 SF Symbol 那一小块玻璃，
                // 稍偏就点空（用户报「很大概率点了没反应」的疑因之一）。
                .contentShape(.circle)
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99+" : "\(badge)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(.tint, in: .capsule)
                            .fixedSize()
                            .offset(x: 6, y: -4)
                    }
                }
        }
        .buttonStyle(PressableButtonStyle())
        .transition(.scale.combined(with: .opacity))
    }

    // MARK: - 消息内容交互（UIKit cell 上抛 → 这里统一处理/present）

    /// 大图查看目标（点图上抛）。
    private struct LightboxItem: Identifiable {
        let urlString: String
        let image: UIImage?
        var id: String { urlString }
    }

    /// 视频播放目标。
    private struct VideoItem: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private var messageCallbacks: MessageCallbacks {
        MessageCallbacks(
            onJumpToMessage: { id in jump(to: id) },
            onToggleReaction: { messageId, emoji in
                Task { await store.toggleReaction(messageId: messageId, emoji: emoji) }
            },
            onRetry: { tempID in Task { await store.retry(tempID) } },
            onDiscard: { tempID in store.discard(tempID) },
            onImageTap: { urlString, image in
                lightboxItem = LightboxItem(urlString: urlString, image: image)
            },
            onVideoTap: { urlString in
                if let url = AppConfig.mediaURL(urlString) { videoItem = VideoItem(url: url) }
            },
            onOpenURL: { url in openURL(url) },
            // onToggleSpoiler 由 MessageList 内部接管（列表状态）。
            onOpenProfile: { uid in openProfile(uid: uid) }
        )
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
