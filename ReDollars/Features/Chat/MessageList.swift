import SwiftUI
import UIKit

private let swipeReplyIcon: UIImage? = UIImage(
    systemName: "arrowshape.turn.up.left.fill",
    withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
)?.withTintColor(.white, renderingMode: .alwaysOriginal)

/// 一次「跳到某条消息」的请求（回复引用 / 搜索 / 通知 / 提及 / 最早未读共用）。
///
/// 用「token + 载荷」而不是回调：SwiftUI 侧只声明**要跳到哪**，
/// 真正的落位由列表在 UIKit 侧一次性算准（见 `Coordinator.performJump`）。
struct MessageScrollRequest: Equatable {
    /// 每次请求 +1；`0` = 从未请求过。
    var token = 0
    /// 目标 `MessageGrouping.Item.id`。
    var id: String?
    /// true = 目标置于视觉顶（最早未读，往下就是新消息）；false = 居中。
    var atTop = false
    /// 落位后是否高亮闪一下（引导视线）。
    var highlight = true
}

/// Chronological UITableView (row 0 = oldest). Rows are drawn by UIKit with heights from
/// `MessageLayoutEngine` before display, so inserting history above the viewport is compensated exactly.
struct MessageList: UIViewRepresentable {

    /// 正序（旧→新）。
    let items: [MessageGrouping.Item]
    /// `items` 的版本号（store 每次真正重建 +1）。O(1) 判「变没变」。
    let itemsVersion: Int
    /// 乐观发送状态（tempID → 状态）。变化驱动失败行/降不透明度的重配。
    let outboxStates: [String: OutboxEntry.State]
    /// 当前用户 uid（反应高亮）。
    let currentUID: Int64?
    /// 每帧上报距底距离（贴底为 0，橡皮筋时为负）。
    let onScroll: (CGFloat) -> Void
    /// 滚到最旧端附近时向前翻页。
    let onReachedOldest: () -> Void
    let scrollToLatestToken: Int
    /// 跳到某条消息（引用/搜索/通知/提及/最早未读）。token 变化即执行一次。
    let scrollRequest: MessageScrollRequest
    let menuActions: MessageMenuActions
    let onSwipeReply: (MessageGrouping.Item) -> Void
    /// 悬浮输入栏 + 键盘占用的底部高度。
    let bottomInset: CGFloat
    /// 状态栏 + 导航栏高度。
    var topInset: CGFloat = 0
    /// 内容交互回调（大图/视频/链接/回复跳转/反应/重试…；剧透揭开由内部接管）。
    let callbacks: MessageCallbacks

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onScroll: onScroll,
            onReachedOldest: onReachedOldest,
            onSwipeReply: onSwipeReply
        )
    }

    func makeUIView(context: Context) -> ChatListView {
        let view = ChatListView()
        let tableView = view.tableView
        tableView.onSizeChange = { [weak coordinator = context.coordinator] table in
            coordinator?.geometryDidChange(table)
        }
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.showsVerticalScrollIndicator = false
        tableView.allowsSelection = false
        tableView.scrollsToTop = false
        tableView.keyboardDismissMode = .interactive
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = UITableView.automaticDimension
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.insetsContentViewsToSafeArea = false
        tableView.delegate = context.coordinator
        tableView.register(ChatMessageCell.self, forCellReuseIdentifier: ChatMessageCell.reuseID)

        let coordinator = context.coordinator
        let longPress = UILongPressGestureRecognizer(
            target: coordinator, action: #selector(Coordinator.handleLongPress(_:)))
        longPress.minimumPressDuration = 0.35
        tableView.addGestureRecognizer(longPress)
        let dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) { table, indexPath, id in
            let cell = table.dequeueReusableCell(withIdentifier: ChatMessageCell.reuseID, for: indexPath)
            if let cell = cell as? ChatMessageCell { coordinator.configure(cell, id: id, tableView: table) }
            return cell
        }
        dataSource.defaultRowAnimation = .none
        context.coordinator.dataSource = dataSource
        context.coordinator.tableView = tableView
        context.coordinator.externalCallbacks = callbacks
        context.coordinator.menuActions = menuActions
        context.coordinator.currentUID = currentUID
        context.coordinator.outboxStates = outboxStates
        tableView.barInset = topInset
        tableView.composerInset = bottomInset
        context.coordinator.apply(items: items, to: tableView, forceBottom: true)
        return view
    }

    func updateUIView(_ view: ChatListView, context: Context) {
        let tableView = view.tableView
        let coordinator = context.coordinator
        coordinator.onScroll = onScroll
        coordinator.onReachedOldest = onReachedOldest
        coordinator.externalCallbacks = callbacks
        coordinator.menuActions = menuActions
        if coordinator.currentUID != currentUID {
            coordinator.currentUID = currentUID
            coordinator.relayoutAll()
        }

        coordinator.updateOutboxStates(outboxStates, tableView: tableView)

        if abs(tableView.barInset - topInset) > 0.5 || abs(tableView.composerInset - bottomInset) > 0.5 {
            tableView.barInset = topInset
            tableView.composerInset = bottomInset
            coordinator.geometryDidChange(tableView)
            view.setNeedsLayout()
        }

        if itemsVersion != coordinator.lastItemsVersion {
            coordinator.lastItemsVersion = itemsVersion
            if coordinator.isBusy, !coordinator.canApplyWhileScrolling(items, in: tableView) {
                coordinator.pendingItems = items
            } else {
                coordinator.pendingItems = nil
                coordinator.apply(items: items, to: tableView, forceBottom: false)
            }
        }

        if scrollToLatestToken != coordinator.lastScrollToLatestToken {
            coordinator.lastScrollToLatestToken = scrollToLatestToken
            coordinator.scrollToLatest(in: tableView)
        }
        if scrollRequest.token != coordinator.lastScrollRequestToken {
            coordinator.lastScrollRequestToken = scrollRequest.token
            coordinator.requestJump(scrollRequest, in: tableView)
        }
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, UITableViewDelegate {

        var onScroll: (CGFloat) -> Void
        var onReachedOldest: () -> Void
        var dataSource: UITableViewDiffableDataSource<Int, String>?
        weak var tableView: UITableView?

        var lookup: [String: MessageGrouping.Item] = [:]
        var isScrolling = false
        var pendingItems: [MessageGrouping.Item]?
        var lastAppliedIDs: [String] = []
        var lastScrollToLatestToken = 0
        var lastScrollRequestToken = 0
        var lastItemsVersion = 0
        var externalCallbacks = MessageCallbacks()
        var menuActions = MessageMenuActions()
        var currentUID: Int64?
        var outboxStates: [String: OutboxEntry.State] = [:]

        let onSwipeReply: (MessageGrouping.Item) -> Void

        /// 程序性设置 contentOffset 期间屏蔽 `scrollViewDidScroll` 回写。
        var isApplying = false

        // MARK: 跳转态

        /// 目标行还没进数据源时挂起（上下文刚拉回来、数据套用被推迟），`apply` 后重试。
        private var pendingJump: MessageScrollRequest?
        /// 正在执行中的跳转（动画结束 / 超时兜底时据此收尾）。
        private var activeJump: MessageScrollRequest?
        /// 跳转动画进行中：**期间任何人不得改 contentOffset**。
        /// 媒体学到尺寸的重排、WS 新消息的套用都会 `restoreViewport`，
        /// 半路插一脚就把动画拽走 —— 「点引用/搜索跳不准」的主因。
        private(set) var isJumping = false
        private var jumpTimeout: Task<Void, Never>?
        /// 当前高亮的行 id（落位后短暂高亮引导视线；行被重配时据此续上）。
        private var highlightID: String?
        private var highlightTask: Task<Void, Never>?

        var isPinnedToBottom = true
        var isAutoScrolling = false
        var autoScrollTimeout: Task<Void, Never>?

        var isBusy: Bool { isScrolling || isJumping || isAutoScrolling }

        // MARK: 布局缓存（刚体的物质基础）

        private var metrics = LayoutMetrics()

        private struct CachedLayout {
            let itemHash: Int
            let width: CGFloat
            let spoilerRevealed: Bool
            let outboxState: OutboxEntry.State?
            let layout: MessageLayout
        }
        private var layoutCache: [String: CachedLayout] = [:]
        private var cacheWidth: CGFloat = 0
        /// 已揭开剧透/遮罩的消息（key = item.id）。
        private var revealedSpoilers: Set<String> = []
        /// 滚动中攒下的「媒体尺寸已学到」的归一键，停手后统一重排。
        private var dirtyMediaKeys: Set<String> = []

        private nonisolated(unsafe) var imageSizeObserver: NSObjectProtocol?
        private nonisolated(unsafe) var textStyleObserver: NSObjectProtocol?
        private nonisolated(unsafe) var keyboardObserver: NSObjectProtocol?
        /// Top of the keyboard in screen coordinates; nil while it is hidden.
        private var keyboardTop: CGFloat?

        init(
            onScroll: @escaping (CGFloat) -> Void,
            onReachedOldest: @escaping () -> Void,
            onSwipeReply: @escaping (MessageGrouping.Item) -> Void
        ) {
            self.onScroll = onScroll
            self.onReachedOldest = onReachedOldest
            self.onSwipeReply = onSwipeReply
            super.init()

            // 图片/表情学到真实尺寸 → 依赖它的行定点重排（滚动中攒着，停手再做）。
            imageSizeObserver = NotificationCenter.default.addObserver(
                forName: .imageNaturalSizeDidChange, object: nil, queue: .main
            ) { [weak self] note in
                guard let key = note.userInfo?["url"] as? String else { return }
                MainActor.assumeIsolated { self?.noteMediaSizeLearned(key) }
            }
            // 动态字体变化 → 全部重排。
            keyboardObserver = NotificationCenter.default.addObserver(
                forName: UIResponder.keyboardWillChangeFrameNotification, object: nil, queue: .main
            ) { [weak self] note in
                let end = (note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? NSValue)?.cgRectValue
                MainActor.assumeIsolated {
                    guard let self, let end else { return }
                    let screen = self.tableView?.window?.screen.bounds.height ?? .greatestFiniteMagnitude
                    self.keyboardTop = end.minY < screen - 1 ? end.minY : nil
                }
            }
            // 首次长按别在动画开头同步解码表情动图。
            Task { @MainActor in QuickEmoji.codes.forEach { _ = QuickEmoji.image(for: $0) } }
            textStyleObserver = NotificationCenter.default.addObserver(
                forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.metrics = LayoutMetrics()
                    self?.relayoutAll()
                }
            }
        }

        deinit {
            if let imageSizeObserver { NotificationCenter.default.removeObserver(imageSizeObserver) }
            if let textStyleObserver { NotificationCenter.default.removeObserver(textStyleObserver) }
            if let keyboardObserver { NotificationCenter.default.removeObserver(keyboardObserver) }
        }

        // MARK: 布局获取（heightForRowAt 与 cell 配置共用同一份 → 测高==摆位）

        func layout(for id: String, width: CGFloat) -> MessageLayout? {
            guard width > 0, let item = lookup[id] else { return nil }
            if cacheWidth != width {   // 旋转/分屏：全部作废
                layoutCache.removeAll()
                cacheWidth = width
            }
            let spoiler = revealedSpoilers.contains(id)
            let outbox = item.message?.tempID.flatMap { outboxStates[$0] }
            if let cached = layoutCache[id],
               cached.itemHash == item.hashValue, cached.width == width,
               cached.spoilerRevealed == spoiler, cached.outboxState == outbox {
                return cached.layout
            }
            let layout = MessageLayoutEngine.build(MessageLayoutInput(
                item: item, width: width, metrics: metrics,
                spoilerRevealed: spoiler, outboxState: outbox, currentUID: currentUID))
            layoutCache[id] = CachedLayout(
                itemHash: item.hashValue, width: width,
                spoilerRevealed: spoiler, outboxState: outbox, layout: layout)
            return layout
        }

        func configure(_ cell: ChatMessageCell, id: String, tableView: UITableView) {
            guard let layout = layout(for: id, width: tableView.bounds.width) else { return }
            var callbacks = externalCallbacks
            // 剧透揭开是列表内部状态：接管后失效该行布局并重配。
            callbacks.onToggleSpoiler = { [weak self, weak tableView] key in
                guard let self, let tableView else { return }
                if self.revealedSpoilers.contains(key) {
                    self.revealedSpoilers.remove(key)
                } else {
                    self.revealedSpoilers.insert(key)
                }
                self.layoutCache.removeValue(forKey: key)
                self.reconfigureRows([key], in: tableView)
            }
            cell.configure(layout: layout, callbacks: callbacks)
            // 高亮是**列表状态**不是一次性动画：行在高亮期间被重配/复用回来，这里续上。
            cell.setJumpHighlight(id == highlightID, animated: false)
        }

        // MARK: 行高（精确、固定 → 刚体）

        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            guard let id = dataSource?.itemIdentifier(for: indexPath),
                  let layout = layout(for: id, width: tableView.bounds.width) else { return 44 }
            return layout.height
        }

        func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            // 估算也用精确布局（缓存 O(1)；首次 reload 会顺序构建全部 —— contentSize 一出生就准，
            // 之后滚动零校正）。列表量级（≤几百行、TextKit 测量亚毫秒级）扛得住。
            guard let id = dataSource?.itemIdentifier(for: indexPath),
                  let layout = layout(for: id, width: tableView.bounds.width) else { return 60 }
            return layout.height
        }

        // MARK: 数据套用（沿用 exyte 偏移保持）

        private struct ViewportAnchor {
            let atBottom: Bool
            let anchorID: String?
            let anchorDelta: CGFloat
        }

        private func captureViewport(_ tableView: UITableView, forceBottom: Bool) -> ViewportAnchor {
            let atBottom = forceBottom || distanceFromBottom(tableView) <= ChatStore.bottomTolerance
            var anchorID: String?
            var anchorDelta: CGFloat = 0
            if !atBottom, let indexPath = tableView.indexPathsForVisibleRows?.max() {
                anchorID = dataSource?.itemIdentifier(for: indexPath)
                anchorDelta = tableView.rectForRow(at: indexPath).minY - tableView.contentOffset.y
            }
            return ViewportAnchor(atBottom: atBottom, anchorID: anchorID, anchorDelta: anchorDelta)
        }

        private func restoreViewport(_ tableView: UITableView, _ anchor: ViewportAnchor) {
            guard !isJumping else { return }
            let target: CGFloat
            if anchor.atBottom {
                target = bottomOffsetY(tableView)
            } else if let anchorID = anchor.anchorID, let indexPath = dataSource?.indexPath(for: anchorID) {
                let raw = tableView.rectForRow(at: indexPath).minY - anchor.anchorDelta
                target = isScrolling ? raw : clampOffsetY(raw, in: tableView)
            } else {
                return
            }
            isPinnedToBottom = anchor.atBottom
            guard abs(tableView.contentOffset.y - target) > 0.5 else { return }
            // Plain assignment, not setContentOffset(_:animated:), so a running deceleration keeps its momentum.
            tableView.contentOffset = CGPoint(x: tableView.contentOffset.x, y: target)
        }

        func apply(items: [MessageGrouping.Item], to tableView: UITableView, forceBottom: Bool) {
            guard let dataSource else { return }

            let newIDs = items.map(\.id)

            let oldLookup = lookup
            let changed: [String] = items.compactMap { item in
                guard let old = oldLookup[item.id] else { return nil }
                return old == item ? nil : item.id
            }

            // 没增删、没内容变化 → 早退，别碰 contentOffset（回底动画途中被拽回的教训）。
            guard newIDs != lastAppliedIDs || !changed.isEmpty else { return }

            let viewport = captureViewport(tableView, forceBottom: forceBottom)

            changed.forEach { layoutCache.removeValue(forKey: $0) }
            lookup = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            lastAppliedIDs = newIDs

            isApplying = true
            defer { isApplying = false }

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIDs)
                if !changed.isEmpty { snapshot.reconfigureItems(changed) }
                dataSource.apply(snapshot, animatingDifferences: false)
                // 变化行的高可能变：begin/endUpdates 强制重查显式行高（实证：确实回调、不重建 cell）。
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
                updateInsets(tableView)
                restoreViewport(tableView, viewport)
            }
            CATransaction.commit()

            // 目标行刚随这批数据进来（搜索/引用先拉上下文再跳）→ 补跳。
            startPendingJumpIfPossible(tableView)
        }

        /// 乐观状态（发送中/失败）变化：失效相关行并重配。
        func updateOutboxStates(_ new: [String: OutboxEntry.State], tableView: UITableView) {
            guard new != outboxStates else { return }
            let changedTempIDs = Set(new.keys).union(outboxStates.keys)
                .filter { new[$0] != outboxStates[$0] }
            outboxStates = new
            guard !changedTempIDs.isEmpty else { return }
            let ids: [String] = lookup.compactMap { id, item in
                guard let tempID = item.message?.tempID, changedTempIDs.contains(tempID) else { return nil }
                return id
            }
            guard !ids.isEmpty else { return }
            ids.forEach { layoutCache.removeValue(forKey: $0) }
            reconfigureRows(ids, in: tableView)
        }

        /// 定点重配若干行（布局已失效）：快照 reconfigure + 行高重查 + 视口锚定。
        /// `animated` = 行高变化做 0.25s 过渡（图片占位→真尺寸的视觉缓冲，消「硬跳」割裂）。
        private func reconfigureRows(_ ids: [String], in tableView: UITableView, animated: Bool = false) {
            guard let dataSource else { return }
            let existing = ids.filter { dataSource.indexPath(for: $0) != nil }
            guard !existing.isEmpty else { return }
            let viewport = captureViewport(tableView, forceBottom: false)
            isApplying = true
            defer { isApplying = false }

            var snapshot = dataSource.snapshot()
            snapshot.reconfigureItems(existing)

            if animated {
                dataSource.apply(snapshot, animatingDifferences: false)
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut]) {
                    tableView.beginUpdates()
                    tableView.endUpdates()
                    tableView.layoutIfNeeded()
                    self.updateInsets(tableView)
                    self.restoreViewport(tableView, viewport)
                }
            } else {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                UIView.performWithoutAnimation {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    tableView.beginUpdates()
                    tableView.endUpdates()
                    tableView.layoutIfNeeded()
                    updateInsets(tableView)
                    restoreViewport(tableView, viewport)
                }
                CATransaction.commit()
            }
        }

        // MARK: 媒体尺寸后补（image_meta 全 null 的现实下，唯一一次不可避免的重排）

        private func noteMediaSizeLearned(_ key: String) {
            dirtyMediaKeys.insert(key)
            guard !isBusy else { return }   // 滚动/跳转中不动布局，停手统一做
            flushDirtyMediaKeys()
        }

        private func flushDirtyMediaKeys() {
            guard let tableView, !dirtyMediaKeys.isEmpty else { return }
            let keys = dirtyMediaKeys
            dirtyMediaKeys.removeAll()
            let ids: [String] = layoutCache.compactMap { id, cached in
                cached.layout.pendingMediaKeys.isDisjoint(with: keys) ? nil : id
            }
            guard !ids.isEmpty else { return }
            ids.forEach { layoutCache.removeValue(forKey: $0) }
            // 占位→真尺寸的重排带动画（视觉缓冲），配合图片淡入消除硬跳。
            reconfigureRows(ids, in: tableView, animated: true)
        }

        /// 缓存全失效、整表重排（动态字体 / 切换账号）。
        func relayoutAll() {
            guard let tableView, let dataSource else { return }
            layoutCache.removeAll()
            let viewport = captureViewport(tableView, forceBottom: false)
            isApplying = true
            defer { isApplying = false }
            UIView.performWithoutAnimation {
                dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
                tableView.layoutIfNeeded()
                updateInsets(tableView)
                restoreViewport(tableView, viewport)
            }
        }

        // MARK: 跳到某条消息（引用 / 搜索 / 通知 / 提及 / 最早未读）
        //
        // 为什么不用 `scrollToRow(at:at:animated:)`（旧实现，实测跳不准）：
        // 1. 它按**当前**行高算落点，而沿途异步图片一学到真实尺寸就重排行高
        //    （`flushDirtyMediaKeys` → `restoreViewport`），动画半路被拽走；
        // 2. `.middle` 按整个 bounds 居中，不认悬浮输入栏与导航栏 —— 目标常压在栏下；
        // 3. 目标行还没进数据源（先拉上下文 / 套用被推迟）时**静默无效**，点了没反应。
        // 现在：自己算准偏移 → 抑制期内独占 contentOffset → 收尾再校正一次 → 高亮。

        func requestJump(_ request: MessageScrollRequest, in tableView: UITableView) {
            guard request.id != nil else { return }
            pendingJump = request
            // 数据可能正挂在 pendingItems 里（滚动中推迟套用）→ 先落地再找行。
            if let pending = pendingItems, !isScrolling, !isJumping {
                pendingItems = nil
                apply(items: pending, to: tableView, forceBottom: false)   // 内部会回调补跳
                return
            }
            startPendingJumpIfPossible(tableView)
        }

        /// 目标行进了数据源就执行；否则保持挂起，等下一次 `apply`。
        private func startPendingJumpIfPossible(_ tableView: UITableView) {
            guard !isJumping,
                  let request = pendingJump, let id = request.id,
                  let indexPath = dataSource?.indexPath(for: id)
            else { return }
            pendingJump = nil
            performJump(request, id: id, at: indexPath, in: tableView)
        }

        private func performJump(
            _ request: MessageScrollRequest, id: String,
            at indexPath: IndexPath, in tableView: UITableView
        ) {
            tableView.layoutIfNeeded()   // contentSize/行高落定后再量 rect
            guard let target = desiredOffsetY(for: indexPath, atTop: request.atTop, in: tableView) else {
                pendingJump = request    // 表还没有尺寸（首次布局前）→ 挂回去等下一轮
                return
            }

            isJumping = true
            isScrolling = false
            activeJump = request
            jumpTimeout?.cancel()

            let current = tableView.contentOffset.y
            let distance = abs(target - current)
            guard distance > 1 else {          // 已经在位（例：点引用时被引消息就在眼前）
                finishJump(in: tableView)
                return
            }

            // 远距离先瞬移到「离目标一屏」，只把最后一屏留给动画。
            // 全程动画既慢，又要滚过成百上千行（沿途图片加载 = 落点漂移的温床）。
            let screen = max(tableView.bounds.height, 1)
            if distance > screen * 2 {
                let staging = target + (target > current ? -screen : screen)
                tableView.setContentOffset(
                    CGPoint(x: 0, y: clampOffsetY(staging, in: tableView)), animated: false)
                tableView.layoutIfNeeded()
            }
            tableView.setContentOffset(CGPoint(x: 0, y: target), animated: true)

            // 兜底：动画被打断 / 偏移未变时 `scrollViewDidEndScrollingAnimation` 不回调，
            // 没有它抑制期就永远解不开（列表从此不再跟随新消息）。
            jumpTimeout = Task { [weak self, weak tableView] in
                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled, let self, let tableView else { return }
                self.finishJump(in: tableView)
            }
        }

        /// 收尾：解抑制 → 把攒下的套用/重排一次性落地 → 按最终行高校正落点 → 高亮。
        func finishJump(in tableView: UITableView, correctOffset: Bool = true) {
            guard isJumping, let request = activeJump, let id = request.id else { return }
            isJumping = false
            activeJump = nil
            jumpTimeout?.cancel()
            jumpTimeout = nil

            // 用户接手拖动时不落地（会 restoreViewport，正拖着被顶一下很难受）——
            // 留给 `endScrolling` 停手后统一做。
            if !isScrolling {
                if let pending = pendingItems {
                    pendingItems = nil
                    apply(items: pending, to: tableView, forceBottom: false)
                }
                flushDirtyMediaKeys()
            }
            // 上面的 apply 可能把**新一次**跳转（排队中的）启动了 —— 那这次就此打住，
            // 否则会把偏移校正回旧目标。
            guard !isJumping else { return }

            // 重排可能改过行高 → 按最终 rect 再钉一次（无动画，肉眼无感）。
            if correctOffset,
               let indexPath = dataSource?.indexPath(for: id),
               let target = desiredOffsetY(for: indexPath, atTop: request.atTop, in: tableView),
               abs(tableView.contentOffset.y - target) > 1 {
                tableView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
            }
            tableView.layoutIfNeeded()   // 目标 cell 就位后才拿得到它来点亮
            if request.highlight { beginHighlight(id, in: tableView) }
        }

        /// 目标行落到导航栏与悬浮输入栏之间的可用区时的 contentOffset（居中，或 `atTop` 置顶）。
        private func desiredOffsetY(
            for indexPath: IndexPath, atTop: Bool, in tableView: UITableView
        ) -> CGFloat? {
            let rect = tableView.rectForRow(at: indexPath)
            let height = tableView.bounds.height
            guard rect.height > 0, height > 0 else { return nil }
            let table = tableView as? ChatTableView
            let top = (table?.barInset ?? 0) + 8
            let usable = height - top - (table?.composerInset ?? 0)
            let visualTop = (atTop || rect.height >= usable) ? top : top + (usable - rect.height) / 2
            return clampOffsetY(rect.minY - visualTop, in: tableView)
        }

        func clampOffsetY(_ offset: CGFloat, in tableView: UITableView) -> CGFloat {
            min(max(offset, topOffsetY(tableView)), bottomOffsetY(tableView))
        }

        func topOffsetY(_ tableView: UITableView) -> CGFloat {
            -tableView.adjustedContentInset.top
        }

        func bottomOffsetY(_ tableView: UITableView) -> CGFloat {
            max(topOffsetY(tableView),
                tableView.contentSize.height + tableView.adjustedContentInset.bottom - tableView.bounds.height)
        }

        func distanceFromBottom(_ tableView: UITableView) -> CGFloat {
            bottomOffsetY(tableView) - tableView.contentOffset.y
        }

        private func beginHighlight(_ id: String, in tableView: UITableView) {
            highlightTask?.cancel()
            if let previous = highlightID, previous != id {
                applyHighlight(false, to: previous, in: tableView, animated: false)
            }
            highlightID = id
            applyHighlight(true, to: id, in: tableView, animated: true)
            highlightTask = Task { [weak self, weak tableView] in
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled, let self, let tableView else { return }
                self.highlightID = nil
                self.applyHighlight(false, to: id, in: tableView, animated: true)
            }
        }

        private func applyHighlight(
            _ on: Bool, to id: String, in tableView: UITableView, animated: Bool
        ) {
            guard let indexPath = dataSource?.indexPath(for: id),
                  let cell = tableView.cellForRow(at: indexPath) as? ChatMessageCell
            else { return }   // 不在屏上：靠 configure 时的续上逻辑生效
            cell.setJumpHighlight(on, animated: animated)
        }

        // MARK: 左滑回复

        func tableView(
            _ tableView: UITableView,
            trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
        ) -> UISwipeActionsConfiguration? {
            guard let id = dataSource?.itemIdentifier(for: indexPath),
                  let item = lookup[id], item.message != nil, item.message?.isDeleted != true
            else { return nil }

            let action = UIContextualAction(style: .normal, title: nil) { [weak self] _, _, done in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                self?.onSwipeReply(item)
                done(true)
            }
            action.image = swipeReplyIcon
            action.backgroundColor = .systemBlue

            let config = UISwipeActionsConfiguration(actions: [action])
            config.performsFirstActionWithFullSwipe = true
            return config
        }

        // MARK: 长按菜单

        private var menuOverlay: MessageMenuOverlay?

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard let tableView, let window = tableView.window else { return }
            switch gesture.state {
            case .began:
                presentMenu(at: gesture.location(in: tableView), in: tableView, window: window)
            case .changed:
                menuOverlay?.track(gesture.location(in: window))
            case .ended:
                menuOverlay?.release(at: gesture.location(in: window))
            default:
                break
            }
        }

        private func presentMenu(at point: CGPoint, in tableView: UITableView, window: UIWindow) {
            guard menuOverlay == nil,
                  let indexPath = tableView.indexPathForRow(at: point),
                  let id = dataSource?.itemIdentifier(for: indexPath),
                  let item = lookup[id], let message = item.message,
                  let cell = tableView.cellForRow(at: indexPath) as? ChatMessageCell,
                  let source = cell.liftSource(),
                  source.frame.insetBy(dx: -12, dy: -12).contains(tableView.convert(point, to: nil))
            else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            let overlay = MessageMenuOverlay(
                source: source, alignsTrailing: item.isOutgoing,
                content: menuActions.content(for: message, currentUID: currentUID))
            overlay.onClosed = { [weak self] in self?.menuOverlay = nil }
            menuOverlay = overlay
            let keyboard = keyboardTop.map { window.convert(CGPoint(x: 0, y: $0), from: nil).y }
            overlay.present(in: window, pressedAt: tableView.convert(point, to: window), bottomLimit: keyboard)
        }

        // MARK: 滚动生命周期

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            isScrolling = true
            isAutoScrolling = false
            autoScrollTimeout?.cancel()
            // 用户上手 = 跳转作废：立刻收尾（不再校正落点，但仍点亮目标供其找回）。
            if isJumping, let tableView = scrollView as? UITableView {
                finishJump(in: tableView, correctOffset: false)
            }
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { endScrolling(scrollView as? UITableView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            endScrolling(scrollView as? UITableView)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            guard let tableView = scrollView as? UITableView else { return }
            if isJumping {
                finishJump(in: tableView)   // 跳转收尾自带「落地攒下的变更」，不再走 endScrolling
            } else if isAutoScrolling {
                finishAutoScroll(in: tableView)
            } else {
                endScrolling(tableView)
            }
        }

        func endScrolling(_ tableView: UITableView?) {
            isScrolling = false
            guard !isBusy else { return }
            if let tableView, let pending = pendingItems {
                pendingItems = nil
                apply(items: pending, to: tableView, forceBottom: false)
            }
            flushDirtyMediaKeys()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplying, let tableView = scrollView as? UITableView else { return }
            let distance = distanceFromBottom(tableView)
            isPinnedToBottom = distance <= ChatStore.bottomTolerance
            onScroll(distance)
            let top = topOffsetY(tableView)
            let prefetch = max(1200, tableView.bounds.height * 2)
            if bottomOffsetY(tableView) > top, scrollView.contentOffset.y <= top + prefetch {
                onReachedOldest()
            }
        }
    }
}
