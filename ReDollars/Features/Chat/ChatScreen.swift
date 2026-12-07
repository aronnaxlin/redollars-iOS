import Combine
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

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
    /// 长按弹出的消息菜单（Telegram 式覆盖层）。
    @State private var menuState: MessageMenuState?
    /// 用户资料卡目标（点 @提及 / 点他人头像）。
    @State private var profileTarget: ProfileTarget?
    /// 大图 / 视频 全屏页（UIKit cell 点击上抛后由 SwiftUI present）。
    @State private var lightboxItem: LightboxItem?
    @State private var videoItem: VideoItem?
    @Environment(\.openURL) private var openURL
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

    var body: some View {
        // ⚠️ 标题走**系统导航栏**，不要手搓 safeAreaInset。
        // skill 明确：「Standard SwiftUI bars adopt Liquid Glass automatically
        // when built with the current SDK」—— 系统栏自带滚动边缘柔化、安全区处理、
        // 以及 iOS 26 的玻璃材质。手搓等于重造这些，而且做不对
        //（实测：自绘标题栏会让内容滚到顶部时与状态栏糊在一起）。
        NavigationStack {
            ZStack(alignment: .bottom) {
                ChatBackgroundView()
                // 列表铺满全屏、内容延伸到悬浮输入栏后方（透过 Liquid Glass 可见，Telegram 式）。
                // 忽略底部安全区与键盘 → 表不被推动；靠 `bottomInset` 把最新消息顶到输入栏之上。
                messageList
                    .ignoresSafeArea(.all, edges: .vertical)
                    // ⚠️ 真机实测：`.frame(in:.global).maxY` 只到**安全区下边界**（Home 指示条之上），
                    // 而列表实际画到**真正的屏幕底**。差的正是 `safeAreaInsets.bottom`（Home 指示条高）。
                    // 不补这段，最新消息会被顶少一截、落到输入栏后面（用户实测：冷启动跑到最底）。
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + $0.safeAreaInsets.bottom }
                        action: { listBottomY = $0 }

                jumpButtons
                    .padding(.trailing, 14)
                    .padding(.bottom, bottomInset + 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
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
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { composerTopY = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { topBarInset = $0 }
            .chatNavigationBarBackground()
            .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            isShowingNotifications = true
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
                .fullScreenCover(isPresented: $isShowingListen) { ListenRoomView(room: store.listen) }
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
        }
        // Telegram 式长按菜单：在 App 自身窗口内的覆盖层（不再用独立 UIWindow，见 MessageActionMenu）。
        // 挂在 NavigationStack 外层、`.ignoresSafeArea`，局部坐标 == 窗口坐标，可直接用上报的 anchorFrame。
        .overlay {
            if let state = menuState {
                MessageActionMenu(
                    message: state.message,
                    anchorFrame: state.anchorFrame,
                    canManageOwn: canManage(state.message),
                    onReact: { emoji in
                        Task { await store.toggleReaction(messageId: state.message.id.value, emoji: emoji) }
                        menuState = nil
                    },
                    onReply: { startReply(to: state.message); menuState = nil },
                    onCopy: {
                        UIPasteboard.general.string = state.message.message
                        menuState = nil
                    },
                    onEdit: { startEdit(state.message); menuState = nil },
                    onDelete: {
                        Task { await store.deleteMessage(id: state.message.id.value) }
                        menuState = nil
                    },
                    onMoreReactions: {
                        moreReactionsTarget = state.message
                        menuState = nil
                    },
                    onDismiss: { menuState = nil }
                )
            }
        }
        .animation(.easeOut(duration: 0.15), value: menuState)
        // 用户资料卡：同样是自身窗口内的浮动玻璃覆盖层。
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
            Task { await store.editMessage(id: id, content: text) }
            return
        }
        let replyID = replyTarget?.id.value
        replyTarget = nil
        Task {
            isSending = true
            await store.send(text, replyTo: replyID)
            isSending = false
            // 发出去了才回到最新。翻历史时**编辑**不打扰，**发送**才归位。
            sendCount += 1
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
                isShowingSearch = true
            } label: {
                Label("搜索消息", systemImage: "magnifyingglass")
            }

            Button {
                isShowingGallery = true
            } label: {
                Label("图片墙", systemImage: "photo.on.rectangle")
            }

            Button {
                isShowingListen = true
            } label: {
                Label(store.listen.isListening ? "一起听（收听中）" : "一起听", systemImage: "headphones")
            }

            Button {
                isShowingSettings = true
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
            onMessageLongPress: { item, frame in
                menuState = MessageMenuState(message: item.message!, anchorFrame: frame)
            },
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

// MARK: - 输入栏（浮动）

/// 输入栏。
///
/// ⚠️ **必须是独立的 View struct，不能写成 ChatScreen 的计算属性。**
/// 消息列表每来一条新消息都会重算 `ChatScreen.body`；作为计算属性时输入栏
/// 被裹在同一次求值里跟着重建，正在输入的文字随时可能被打断。
/// 独立 struct 让 SwiftUI 能在入参未变时整体跳过它 —— 这也是正规 IM
/// （微信 / Telegram / iMessage）把输入栏做成独立组件的原因。
private struct ChatComposer: View {

    @Binding var text: String
    /// 表情面板开关。与键盘互斥：开面板收键盘、键盘弹出收面板（对照 Android Composer）。
    /// **状态归 ChatScreen**：列表下拖收起（像键盘）需要滚动回调能改它。
    @Binding var showSmilies: Bool
    let isSending: Bool
    /// 图片上传用的后端 Bearer JWT（来自 rymk-auth 授权）。未授权时图片上传会被服务器拒。
    let uploadToken: String?
    /// 正在回复的消息（非 nil 时输入栏上方显示引用条）。
    let replyTarget: MessageDTO?
    /// 是否处于编辑态（草稿已预填原文，发送即改）。
    let isEditing: Bool
    let onCancelReply: () -> Void
    let onCancelEdit: () -> Void
    /// 内容变化时通知（驱动 typing_start，store 内部去抖/自动 stop）。
    let onTyping: () -> Void
    let onSend: (String) -> Void
    /// @ 提及自动补全：候选列表（store 搜索结果）。
    let mentionCandidates: [UserSearchResult]
    /// 光标处 `@query` 变化（→ store 去抖搜索）。
    let onMentionQuery: (String?) -> Void
    /// 选中某候选（→ store 记入缓存 + 收起候选；本地已完成文本插入）。
    let onPickMention: (UserSearchResult) -> Void

    private let uploadApi = UploadApi()
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var uploadStatus: String?
    @State private var recorder = VoiceRecorder()
    /// 待插入补全（token 递增触发 ChatInputTextView 应用一次）。
    @State private var mentionInsertion: MentionInsertion?
    @State private var mentionToken = 0

    /// 有没有可发送的内容。**trim 后判空** —— 纯空格不算，不切发送键。
    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 4) {
            if let uploadStatus {
                Text(uploadStatus)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .transition(.opacity)
            }
            if recorder.phase == .idle, isEditing || replyTarget != nil {
                contextStrip
            }
            if recorder.phase == .idle, !showSmilies, !mentionCandidates.isEmpty {
                mentionSuggestions
            }
            switch recorder.phase {
            case .idle: composerRow
            case .recording, .paused: recordingBar
            case .draft: draftBar
            }
            // 表情面板（键盘替代区，对照 Android Composer 的 SmileyPicker）。
            if showSmilies, recorder.phase == .idle {
                SmileyPicker(mode: .composer) { code in
                    // 插入表情代码（追加到草稿末尾；选中即收面板，对照 SmileyPanel.tsx）。
                    text += code
                    showSmilies = false
                }
                .frame(height: 300)
                .padding(.top, 10)
                .floatingSurface(in: .rect(cornerRadius: 24, style: .continuous))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 回复/编辑条进出用动画。
        .animation(.snappy(duration: 0.22), value: replyTarget?.id.value)
        .animation(.snappy(duration: 0.22), value: isEditing)
        .animation(.snappy(duration: 0.25), value: showSmilies)
        .animation(.snappy(duration: 0.2), value: mentionCandidates.map(\.id))
        // 键盘弹出 → 收表情面板（面板与键盘互斥，对照 Android `LaunchedEffect(imeVisible)`）。
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            showSmilies = false
        }
        // 输入内容变化 → 通知打字状态（空内容不发）。
        .onChange(of: text) { _, newValue in
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onTyping()
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        // ⚠️ 同样**不加容器背景** —— 输入栏是浮动控件，不是挡板
        // 相册选择：多选图片**或视频**。图片走图片通道（需 Bearer），视频走文件通道。
        .photosPicker(isPresented: $showPhotosPicker, selection: $photoItems,
                      maxSelectionCount: 9, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            photoItems = []
            Task { await attachPhotos(picked) }
        }
        // 视频 / 文件：走无鉴权的文件上传通道。
        .fileImporter(isPresented: $showFileImporter,
                      allowedContentTypes: [.movie, .audio, .data],
                      allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                Task { await attachFile(url) }
            }
        }
    }

    /// 回复 / 编辑上下文条：细竖线 + 一行说明 + 关闭，**套浮动玻璃底**——
    /// 条悬浮在消息列表上方，透明底会跟身后消息糊在一起（用户实测不好看）。
    @ViewBuilder
    private var contextStrip: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                if isEditing {
                    Text("编辑消息")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                } else if let reply = replyTarget {
                    Text("回复 \(reply.nickname ?? "匿名")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                    Text(ReplyHeader.previewText(reply.message))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                isEditing ? onCancelEdit() : onCancelReply()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .floatingSurface(in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 2)
        .transition(.opacity)
    }

    /// @ 提及候选条：浮动玻璃卡片，每行头像 + 昵称 + @username，点选完成补全。
    /// 对照 android `MentionSuggestions`，原生玻璃样式（不用 Material 面板色）。
    private var mentionSuggestions: some View {
        let shown = Array(mentionCandidates.prefix(6))
        return VStack(spacing: 0) {
            ForEach(shown) { user in
                Button {
                    pickMention(user)
                } label: {
                    HStack(spacing: 8) {
                        AvatarView(url: user.avatarURL, size: 28)
                        Text(user.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("@\(user.username)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if user.id != shown.last?.id {
                    Divider().padding(.leading, 48)
                }
            }
        }
        .floatingSurface(in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 2)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    /// 选中候选：本地插入 `@username `（token 驱动 ChatInputTextView），并通知 store 记缓存/收候选。
    private func pickMention(_ user: UserSearchResult) {
        mentionToken += 1
        mentionInsertion = MentionInsertion(token: mentionToken, username: user.username)
        onPickMention(user)
    }

    private var composerRow: some View {
        FloatingGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                // 胶囊**外**的独立圆钮。附件菜单：图片走相册、视频/文件走文件选择器。
                Menu {
                    Button {
                        showPhotosPicker = true
                    } label: {
                        // 相册含图片与视频，故不叫「图片」
                        Label("从相册上传", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件上传", systemImage: "folder")
                    }
                    // 语音从输入框右钮挪进来 —— 那个位置让给了表情面板。
                    Button {
                        showSmilies = false
                        Task {
                            if !(await recorder.start()) {
                                withAnimation { uploadStatus = "麦克风权限被拒" }
                                clearStatusSoon()
                            }
                        }
                    } label: {
                        Label("语音消息", systemImage: "mic")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .floatingSurface(in: .circle, interactive: true)
                }
                .buttonStyle(.plain)

                HStack(alignment: .bottom, spacing: 4) {
                    // ⚠️ 不能用 SwiftUI 的 TextField —— 它不把输入法未提交的文本
                    // 写进绑定，中文输入时发送键不出现。详见 ChatInputTextView 的文件注释。
                    ChatInputTextView(
                        text: $text,
                        isEnabled: !isSending,
                        maxLines: 5,
                        onMentionQueryChange: { onMentionQuery($0) },
                        mentionInsertion: mentionInsertion
                    )
                    .overlay(alignment: .leading) {
                        if text.isEmpty {
                            Text("消息")
                                .foregroundStyle(.secondary)
                                .allowsHitTesting(false)
                        }
                    }

                    // 双键并排（用户拍板）：表情靠左、发送靠右，发送无内容时灰色禁用。
                    // 固定高度是垂直居中的前提：单行时文本中心在距底 19pt，
                    // 插槽高 30pt 配 4pt 底距 → 中心同样在 19pt，正好对齐。
                    smileyButton
                        .frame(width: 30, height: 30)
                        .padding(.bottom, 4)
                    sendButton
                        .frame(width: 30, height: 30)
                        .padding(.trailing, 3)
                        .padding(.bottom, 4)
                }
                .padding(.leading, 15)
                .padding(.trailing, 5)
                // ⚠️ **不能用 `.capsule`**（Telegram 也不用）。胶囊的圆角半径恒为高度的一半：
                // 单行时高 36、半径 18 看着正常，长到 5 行时高 ~120、半径变成 60，
                // 左上角的弧线把填充区推向右侧，文字直接落到填充区外面去。
                // 固定半径的圆角矩形长高时圆角不变；单行时 36 高配 18 半径，
                // 外观与胶囊一致，所以单行观感没有任何损失。
                .floatingSurface(in: .rect(cornerRadius: 18, style: .continuous))
            }
        }
    }

    // MARK: - 语音录制

    /// 录音条：红点 + 计时 + 暂停/继续 + 取消（✕）+ 停止（■，转草稿预览）。
    private var recordingBar: some View {
        let isRec = recorder.phase == .recording
        return HStack(spacing: 10) {
            Circle()
                .fill(isRec ? .red : .secondary)
                .frame(width: 10, height: 10)
            Text("\(isRec ? "录音中" : "已暂停") \(timeString(recorder.seconds))")
                .font(.subheadline)
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
            Spacer()
            // 取消（丢弃）
            circleButton(icon: "xmark", tint: .secondary) { recorder.discard() }
            // 暂停 / 继续
            circleButton(icon: isRec ? "pause.fill" : "mic.fill", tint: .secondary) {
                isRec ? recorder.pauseRecording() : recorder.resumeRecording()
            }
            // 停止 → 草稿
            circleButton(icon: "stop.fill", tint: .white, prominent: true) {
                recorder.finishToDraft()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .floatingSurface(in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 10)
    }

    /// 草稿条：播放/暂停预览 + 时长 + 取消发送（✕）+ 发送（↑，上传）。
    private var draftBar: some View {
        HStack(spacing: 10) {
            Button {
                recorder.togglePreview()
            } label: {
                Image(systemName: recorder.isPreviewPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            Text("语音 \(timeString(recorder.seconds))")
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            // 取消发送（丢弃草稿）
            circleButton(icon: "xmark", tint: .secondary) { recorder.discard() }
            // 发送（上传）
            circleButton(icon: "arrow.up", tint: .white, prominent: true) {
                guard let url = recorder.takeDraft() else { return }
                Task { await uploadVoice(url) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .floatingSurface(in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 10)
    }

    /// 语音条上的小圆钮。`prominent` 用实心 tint 背景（发送/停止），否则浮动玻璃。
    @ViewBuilder
    private func circleButton(
        icon: String, tint: Color, prominent: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            let base = Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
            if prominent {
                base.background(.tint, in: .circle)
            } else {
                base.floatingSurface(in: .circle, interactive: true)
            }
        }
        .buttonStyle(.plain)
    }

    private func timeString(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// 上传录好的语音（走无鉴权文件通道），成功后追加 `[audio]url[/audio]`。
    private func uploadVoice(_ url: URL) async {
        withAnimation { uploadStatus = "上传语音…" }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url) else {
            withAnimation { uploadStatus = "读取录音失败" }
            return
        }
        let result = await uploadApi.uploadFile(
            data: data, fileName: url.lastPathComponent, contentType: "audio/m4a")
        if let uploaded = result.url {
            insert("[audio]\(uploaded)[/audio]")
            withAnimation { uploadStatus = "语音已附加" }
            clearStatusSoon()
        } else {
            withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
        }
    }

    // MARK: - 附件上传

    /// 上传相册选中项（图片或视频）。图片走图片通道拼 `[img]`，视频走文件通道拼 `[video]`。
    private func attachPhotos(_ items: [PhotosPickerItem]) async {
        for (i, item) in items.enumerated() {
            withAnimation { uploadStatus = "上传 \(i + 1)/\(items.count)…" }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                withAnimation { uploadStatus = "读取失败" }
                continue
            }
            let type = item.supportedContentTypes.first
            let isVideo = type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true

            let result: UploadResult
            let tag: String
            if isVideo {
                let ext = type?.preferredFilenameExtension ?? "mp4"
                let mime = type?.preferredMIMEType ?? "video/mp4"
                result = await uploadApi.uploadFile(data: data, fileName: "video.\(ext)", contentType: mime)
                tag = result.url.map { "[video]\($0)[/video]" } ?? ""
            } else {
                result = await uploadApi.uploadImage(
                    data: data, fileName: "image.jpg", contentType: "image/jpeg", token: uploadToken)
                tag = result.url.map { "[img]\($0)[/img]" } ?? ""
                // 本地已知像素尺寸 → 直接灌缓存：自己发的图在首次 WS 广播（无 image_meta，
                // 由 scraper 后补）到达时行高即正确，不会 200×150 占位 → 解码后重排。
                if let uploadedURL = result.url, let size = UIImage(data: data)?.size {
                    ImageNaturalSizeCache.record(size, for: uploadedURL)
                }
            }

            if !tag.isEmpty {
                insert(tag)
            } else {
                withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
                return
            }
        }
        withAnimation { uploadStatus = items.count > 1 ? "已附 \(items.count) 项" : "已附加" }
        clearStatusSoon()
    }

    /// 上传视频/文件：图片走图片通道、其余走文件通道，按 mime 拼对应 BBCode。
    private func attachFile(_ url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        withAnimation { uploadStatus = "上传中…" }
        guard let data = try? Data(contentsOf: url) else {
            withAnimation { uploadStatus = "读取文件失败" }
            return
        }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"

        let result: UploadResult
        let tag: (String) -> String
        if type?.conforms(to: .image) == true {
            result = await uploadApi.uploadImage(data: data, fileName: name, contentType: mime, token: uploadToken)
            tag = { "[img]\($0)[/img]" }
        } else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[video]\($0)[/video]" }
        } else if type?.conforms(to: .audio) == true {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[audio]\($0)[/audio]" }
        } else {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[file=\(name)]\($0)[/file]" }
        }

        if let uploaded = result.url {
            if type?.conforms(to: .image) == true, let size = UIImage(data: data)?.size {
                ImageNaturalSizeCache.record(size, for: uploaded)   // 同 attachPhotos：本地尺寸预热
            }
            insert(tag(uploaded))
            withAnimation { uploadStatus = "文件已附加" }
            clearStatusSoon()
        } else {
            withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
        }
    }

    /// 把 BBCode 片段追加进草稿（前面按需补一个空格分隔）。
    private func insert(_ snippet: String) {
        if text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") {
            text += snippet
        } else {
            text += " " + snippet
        }
    }

    private func clearStatusSoon() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { uploadStatus = nil }
        }
    }

    /// 表情键（双键之左）：开关表情面板。开面板先收键盘（二者互斥，对照 Android）。
    ///
    /// ⚠️ 两个按钮都**常驻**（不随 canSend 增删）—— 结构标识稳定，不会连带重建
    /// 紧邻的输入框（否则输入法里尚未上屏的文字直接丢失，历史教训见 git blame）。
    private var smileyButton: some View {
        Button {
            showSmilies.toggle()
            if showSmilies {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
            }
        } label: {
            Image(systemName: "face.smiling")
                .font(.system(size: 20))
                .foregroundStyle(showSmilies ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 发送键（双键之右）：无内容时灰色禁用，有内容点亮。
    private var sendButton: some View {
        Button {
            let outgoing = text
            text = ""
            onSend(outgoing)
        } label: {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(
                    AnyShapeStyle(.white),
                    canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)
                )
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canSend || isSending)
        .animation(.snappy(duration: 0.2), value: canSend)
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

/// 长按菜单状态（触发 + 定位）。
struct MessageMenuState: Equatable {
    let message: MessageDTO
    let anchorFrame: CGRect
}
