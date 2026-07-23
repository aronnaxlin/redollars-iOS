import SwiftUI
import UIKit

/// 左滑回复的图标：`arrowshape.turn.up.left.fill` **预旋转 180°**。
/// 倒置表整表旋转 π，swipe action 按钮也随之上下颠倒，预旋转正好抵消。
private let swipeReplyIcon: UIImage? = {
    let cfg = UIImage.SymbolConfiguration(pointSize: 20, weight: .semibold)
    guard let symbol = UIImage(systemName: "arrowshape.turn.up.left.fill", withConfiguration: cfg)?
        .withTintColor(.white, renderingMode: .alwaysOriginal) else { return nil }
    let size = symbol.size
    let image = UIGraphicsImageRenderer(size: size).image { ctx in
        ctx.cgContext.translateBy(x: size.width / 2, y: size.height / 2)
        ctx.cgContext.rotate(by: .pi)
        ctx.cgContext.translateBy(x: -size.width / 2, y: -size.height / 2)
        symbol.draw(in: CGRect(origin: .zero, size: size))
    }
    return image.withRenderingMode(.alwaysOriginal)
}()

/// 倒置消息列表（**UIKit 精确布局版**，CLAUDE.md 第 2/3 个获批 UIKit 例外）。
///
/// ## 为什么整行内容也 UIKit 化（第 3 个例外，用户拍板）
/// SwiftUI 内容塞 UITableView 的行高只有两条路，都撞死：
/// - 自测高（`UIHostingConfiguration` + automaticDimension，exyte 路线）：UITableView 滚动中
///   反复重测 cell，SwiftUI 理想高每次有亚像素出入 → **每条消息在自己高度内乱跳**（实测
///   contentSize 每帧 ±80 churn）；
/// - 事先测好钉死：离屏 SwiftUI 测量与真机渲染是两套口径，带头像/引用/提及的行稳定少算
///   ~33pt → **气泡截断**（实测）。
/// 唯一彻底解 = Telegram 路线（refs/telegram-ios `asyncLayoutContent` 两段式）：
/// **内容 UIKit 画、高度同一套代码手算**（`MessageLayoutEngine`）→ 测高==摆位、
/// 行高显示前已定且固定 → 刚体滚动、不抖、不截断。
///
/// ## 表壳（沿用 exyte `UIList` 的成熟机制，别动）
/// - 整表 `transform = rotate(π)`，cell 内容再转回 → 最新恒在 `contentOffset.y == restingOffsetY`；
/// - 新消息插 row 0 / 翻页插高 index，都在视口外，永不推动视口；
/// - `captureViewport/restoreViewport` = exyte `performInsertPreservingOffset`；
/// - 滚动中推迟 apply；贴底判定 `offset <= restingOffsetY`（= `-adjustedContentInset.top`，
///   悬浮输入栏的 `contentInset.top = bottomInset` 所致）。
struct InvertedMessageList: UIViewRepresentable {

    /// 正序（旧→新）。内部 `reversed()` 后 row 0 = 最新 = 视觉底部。
    let items: [MessageGrouping.Item]
    /// `items` 的版本号（store 每次真正重建 +1）。O(1) 判「变没变」。
    let itemsVersion: Int
    /// 乐观发送状态（tempID → 状态）。变化驱动失败行/降不透明度的重配。
    let outboxStates: [String: OutboxEntry.State]
    /// 当前用户 uid（反应高亮）。
    let currentUID: Int64?
    /// 每帧上报距底距离（贴底为 0）。
    let onScroll: (CGFloat) -> Void
    /// 滚到最旧端附近时向前翻页。
    let onReachedOldest: () -> Void
    let scrollToLatestToken: Int
    let scrollToMessageToken: Int
    let scrollToMessageID: String?
    let scrollToMessageAtTop: Bool
    let onMessageLongPress: (MessageGrouping.Item, CGRect) -> Void
    let onSwipeReply: (MessageGrouping.Item) -> Void
    /// 视觉底部内边距（悬浮输入栏 + 键盘），作用在旋转后的 `contentInset.top`。
    let bottomInset: CGFloat
    /// 内容交互回调（大图/视频/链接/回复跳转/反应/重试…；剧透揭开由内部接管）。
    let callbacks: MessageCallbacks

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onScroll: onScroll,
            onReachedOldest: onReachedOldest,
            onMessageLongPress: onMessageLongPress,
            onSwipeReply: onSwipeReply
        )
    }

    func makeUIView(context: Context) -> UITableView {
        let tableView = UITableView(frame: .zero, style: .plain)
        tableView.transform = CGAffineTransform(rotationAngle: .pi)
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        tableView.showsVerticalScrollIndicator = false
        tableView.allowsSelection = false
        tableView.scrollsToTop = false
        tableView.keyboardDismissMode = .interactive
        // 行高：`heightForRowAt` 返回 `MessageLayoutEngine` 的精确值（显示前已定、固定）。
        // estimated 同样走精确布局（缓存后 O(1)）→ contentSize 从一开始就是准的，零校正。
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = UITableView.automaticDimension
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.insetsContentViewsToSafeArea = false
        tableView.contentInset = UIEdgeInsets(top: bottomInset, left: 0, bottom: 0, right: 0)
        tableView.delegate = context.coordinator
        tableView.register(ChatMessageCell.self, forCellReuseIdentifier: ChatMessageCell.reuseID)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.4
        tableView.addGestureRecognizer(longPress)

        let dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) {
            [coordinator = context.coordinator] table, indexPath, id in
            let cell = table.dequeueReusableCell(
                withIdentifier: ChatMessageCell.reuseID, for: indexPath) as! ChatMessageCell
            coordinator.configure(cell, id: id, tableView: table)
            return cell
        }
        dataSource.defaultRowAnimation = .none
        context.coordinator.dataSource = dataSource
        context.coordinator.tableView = tableView
        context.coordinator.externalCallbacks = callbacks
        context.coordinator.currentUID = currentUID
        context.coordinator.outboxStates = outboxStates
        context.coordinator.apply(items: items, to: tableView, forceBottom: true)
        return tableView
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        let coordinator = context.coordinator
        coordinator.onScroll = onScroll
        coordinator.onReachedOldest = onReachedOldest
        coordinator.externalCallbacks = callbacks
        coordinator.currentUID = currentUID

        // 乐观状态变化（发送中→失败等）：失效相关行布局并重配。
        coordinator.updateOutboxStates(outboxStates, tableView: tableView)

        // 底部内边距变化（输入栏长高/键盘升降）。
        if abs(tableView.contentInset.top - bottomInset) > 0.5 {
            let wasAtBottom = tableView.contentOffset.y <= coordinator.restingOffsetY(tableView) + 8
            tableView.contentInset.top = bottomInset
            tableView.verticalScrollIndicatorInsets.top = bottomInset
            if wasAtBottom {
                tableView.setContentOffset(CGPoint(x: 0, y: coordinator.restingOffsetY(tableView)), animated: false)
            }
        }

        if itemsVersion != coordinator.lastItemsVersion {
            coordinator.lastItemsVersion = itemsVersion
            if coordinator.isScrolling {
                coordinator.pendingItems = items
            } else {
                coordinator.pendingItems = nil
                coordinator.apply(items: items, to: tableView, forceBottom: false)
            }
        }

        if scrollToLatestToken != coordinator.lastScrollToLatestToken {
            coordinator.lastScrollToLatestToken = scrollToLatestToken
            tableView.setContentOffset(CGPoint(x: 0, y: coordinator.restingOffsetY(tableView)), animated: true)
        }
        if scrollToMessageToken != coordinator.lastScrollToMessageToken {
            coordinator.lastScrollToMessageToken = scrollToMessageToken
            if let id = scrollToMessageID, let ip = coordinator.dataSource?.indexPath(for: id) {
                // 整表倒置：UIKit `.top` 落在视觉底、`.bottom` 落在视觉顶。
                let position: UITableView.ScrollPosition = scrollToMessageAtTop ? .bottom : .middle
                tableView.scrollToRow(at: ip, at: position, animated: true)
            }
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
        var lastScrollToMessageToken = 0
        var lastItemsVersion = 0
        var externalCallbacks = MessageCallbacks()
        var currentUID: Int64?
        var outboxStates: [String: OutboxEntry.State] = [:]

        let onMessageLongPress: (MessageGrouping.Item, CGRect) -> Void
        let onSwipeReply: (MessageGrouping.Item) -> Void

        /// 程序性设置 contentOffset 期间屏蔽 `scrollViewDidScroll` 回写。
        private var isApplying = false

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

        init(
            onScroll: @escaping (CGFloat) -> Void,
            onReachedOldest: @escaping () -> Void,
            onMessageLongPress: @escaping (MessageGrouping.Item, CGRect) -> Void,
            onSwipeReply: @escaping (MessageGrouping.Item) -> Void
        ) {
            self.onScroll = onScroll
            self.onReachedOldest = onReachedOldest
            self.onMessageLongPress = onMessageLongPress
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
            textStyleObserver = NotificationCenter.default.addObserver(
                forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.noteTextStyleChanged() }
            }
        }

        deinit {
            if let imageSizeObserver { NotificationCenter.default.removeObserver(imageSizeObserver) }
            if let textStyleObserver { NotificationCenter.default.removeObserver(textStyleObserver) }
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
            let resting: CGFloat
            let atBottom: Bool
            let anchorID: String?
            let anchorDelta: CGFloat
        }

        func restingOffsetY(_ tableView: UITableView) -> CGFloat {
            -tableView.adjustedContentInset.top
        }

        private func captureViewport(_ tableView: UITableView, forceBottom: Bool) -> ViewportAnchor {
            let resting = restingOffsetY(tableView)
            let atBottom = forceBottom || tableView.contentOffset.y <= resting + 8
            var anchorID: String?
            var anchorDelta: CGFloat = 0
            if !atBottom, let ip = tableView.indexPathsForVisibleRows?.min() {
                anchorID = dataSource?.itemIdentifier(for: ip)
                anchorDelta = tableView.rectForRow(at: ip).minY - tableView.contentOffset.y
            }
            return ViewportAnchor(resting: resting, atBottom: atBottom,
                                  anchorID: anchorID, anchorDelta: anchorDelta)
        }

        private func restoreViewport(_ tableView: UITableView, _ v: ViewportAnchor) {
            if v.atBottom {
                tableView.setContentOffset(CGPoint(x: 0, y: v.resting), animated: false)
            } else if let anchorID = v.anchorID, let ip = dataSource?.indexPath(for: anchorID) {
                let y = tableView.rectForRow(at: ip).minY - v.anchorDelta
                let maxY = max(v.resting, tableView.contentSize.height - tableView.bounds.height)
                tableView.setContentOffset(CGPoint(x: 0, y: min(max(v.resting, y), maxY)), animated: false)
            }
        }

        func apply(items: [MessageGrouping.Item], to tableView: UITableView, forceBottom: Bool) {
            guard let dataSource else { return }

            let reversed = Array(items.reversed())
            let newIDs = reversed.map(\.id)

            let oldLookup = lookup
            let changed: [String] = reversed.compactMap { item in
                guard let old = oldLookup[item.id] else { return nil }
                return old == item ? nil : item.id
            }

            // 没增删、没内容变化 → 早退，别碰 contentOffset（回底动画途中被拽回的教训）。
            guard newIDs != lastAppliedIDs || !changed.isEmpty else { return }

            let viewport = captureViewport(tableView, forceBottom: forceBottom)

            changed.forEach { layoutCache.removeValue(forKey: $0) }
            lookup = Dictionary(reversed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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
                restoreViewport(tableView, viewport)
            }
            CATransaction.commit()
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
                    restoreViewport(tableView, viewport)
                }
                CATransaction.commit()
            }
        }

        // MARK: 媒体尺寸后补（image_meta 全 null 的现实下，唯一一次不可避免的重排）

        private func noteMediaSizeLearned(_ key: String) {
            dirtyMediaKeys.insert(key)
            guard !isScrolling else { return }   // 滚动中不动布局，停手统一做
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

        /// 动态字体变化：度量与缓存全失效，整表重排。
        private func noteTextStyleChanged() {
            guard let tableView, let dataSource else { return }
            metrics = LayoutMetrics()
            layoutCache.removeAll()
            let viewport = captureViewport(tableView, forceBottom: false)
            isApplying = true
            defer { isApplying = false }
            UIView.performWithoutAnimation {
                dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
                tableView.layoutIfNeeded()
                restoreViewport(tableView, viewport)
            }
        }

        // MARK: 左滑回复（倒置表：物理左滑 = UIKit leading）

        func tableView(
            _ tableView: UITableView,
            leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath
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

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began,
                  let tableView = gesture.view as? UITableView
            else { return }

            let location = gesture.location(in: tableView)
            guard let indexPath = tableView.indexPathForRow(at: location),
                  let item = dataSource?.itemIdentifier(for: indexPath)
            else { return }

            let cellRect = tableView.rectForRow(at: indexPath)
            let windowRect = tableView.convert(cellRect, to: nil)

            if let messageItem = lookup[item] {
                onMessageLongPress(messageItem, windowRect)
            }
        }

        // MARK: 滚动生命周期

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            isScrolling = true
        }

        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
            if !decelerate { endScrolling(scrollView as? UITableView) }
        }

        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
            endScrolling(scrollView as? UITableView)
        }

        func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
            endScrolling(scrollView as? UITableView)
        }

        private func endScrolling(_ tableView: UITableView?) {
            isScrolling = false
            if let tableView, let pending = pendingItems {
                pendingItems = nil
                apply(items: pending, to: tableView, forceBottom: false)
            }
            flushDirtyMediaKeys()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplying, let tableView = scrollView as? UITableView else { return }
            let resting = restingOffsetY(tableView)
            // ⚠️ 传**原始**距底距离（贴底橡皮筋时为负，不 clamp）——上层靠「距离在变小」
            // 判断用户往底部方向拖动（表情面板像键盘一样拖动收起）。store 侧阈值判断不受影响。
            let distance = scrollView.contentOffset.y - resting
            onScroll(distance)
            let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
            if maxOffset > 0, scrollView.contentOffset.y >= maxOffset - 600 {
                onReachedOldest()
            }
        }
    }
}
