import SwiftUI
import UIKit

/// 左滑回复的图标：`arrowshape.turn.up.left.fill` **预旋转 180°**（文件级，Coordinator 在泛型里
/// 不能有 static 存储属性）。倒置表整表旋转 π，swipe action 按钮也随之上下颠倒，预旋转正好抵消。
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

/// 离屏行高测量器：复用一个 `UIHostingController`，按真实表宽量 SwiftUI 行内容的理想高。
///
/// ⚠️ 这是「钉死行高」的根：行高不再靠 UITableView 自适应估算 —— **估算校正是滚动中
/// 气泡乱跳/间距变化的根因**（混合内容 44pt 文字 ↔ 300pt 图片，滚动平均估值永远不准，
/// 每行进视口都触发一次校正、推动可见行）。思路对照 refs/telegram-ios 的全量精确布局，
/// 平价替代：只量高度，内容仍由 SwiftUI/UIHostingConfiguration 渲染。
///
/// 上次精确测高失败（量偏小 → cell 重叠）的根因是**异步图片**：离屏 controller 不触发加载，
/// 按占位 200×150 量，真机 cell 解码后长成 300+。现在图片尺寸有 `image_meta`/本地上传预热
///（量的时候就是真尺寸），漏网之鱼由 `.imageNaturalSizeDidChange` 通知重查兜底。
@MainActor
private final class RowMeasurer {
    private var controller: UIHostingController<AnyView>?

    func measure<V: View>(_ content: V, id: String, width: CGFloat, traits: UITraitCollection) -> CGFloat {
        // ⚠️ `.id(id)` 必须：复用同一 controller 量不同 item 时强制重置 @State，
        // 否则上一个 item 的 @State（如 MessageImage.loaded）会泄进这一个的测量，尺寸串味。
        let view = AnyView(content.id(id))
        let hc: UIHostingController<AnyView>
        if let existing = controller {
            existing.rootView = view
            hc = existing
        } else {
            hc = UIHostingController(rootView: view)
            controller = hc
        }
        // 口径对齐真机 cell：深色/浅色与动态字体都影响排版度量。
        hc.traitOverrides.userInterfaceStyle = traits.userInterfaceStyle
        hc.traitOverrides.preferredContentSizeCategory = traits.preferredContentSizeCategory
        hc.view.bounds = CGRect(x: 0, y: 0, width: width, height: 1000)
        let size = hc.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
        return ceil(size.height)
    }
}

#if DEBUG
private extension BBBlock {
    /// 诊断日志用的块类型短名。
    var caseName: String {
        switch self {
        case .paragraph: return "p"
        case .image: return "img"
        case .imageGrid: return "grid"
        case .video: return "video"
        case .audio: return "audio"
        case .file: return "file"
        case .code: return "code"
        case .quote: return "quote"
        }
    }
}
#endif

/// 倒置消息列表。
///
/// ⚠️ 这是 CLAUDE.md 中**第二个获批的 UIKit 例外**（第一个是 WebBridge 的 WKWebView）。
/// 用户在「回底/乱跳」反复失败后拍板：照搬 `refs/exyte-chat` 的 `UIList` 做法。
///
/// 为什么非 UIKit 不可（纯 SwiftUI `ScrollView`/`LazyVStack` 做不到）：
/// - `scrollTo(.bottom)` 靠**估算**未实例化行的高度一步跳过去，翻得越深越滚不到底；
/// - 顶部插入历史 / 底部来新消息时，`LazyVStack` 会推动当前视口 → 乱跳；
/// - 没有 Compose `animateScrollToItem(index)` 那种逐条走到目标的可靠滚动。
///
/// 倒置表把这些从根上消解：
/// - 整表 `transform = rotate(π)`，每行内容再 `rotationEffect(180°)` 转正 → 视觉正常、行序底→顶为新→旧；
/// - **最新消息恒在 `contentOffset.y == 0`**：回底 = `setContentOffset(y:0)`，是硬边界、必达，不再估算；
/// - 新消息插在 row 0（内容顶端）、翻页插在高 index（内容底端），**都在当前视口之外**，永不推动视口。
///
/// 贴底判定就是 `contentOffset.y <= 0`（对照 exyte `isScrolledToBottom = contentOffset <= 0`）。
struct InvertedMessageList<Row: View>: UIViewRepresentable {

    /// 正序（旧→新）。内部 `reversed()` 后 row 0 = 最新 = 视觉底部。
    let items: [MessageGrouping.Item]
    /// `items` 的版本号（store 每次真正重建 +1）。O(1) 判「变没变」，滚动中重渲染据此跳过 apply。
    let itemsVersion: Int
    /// 每帧上报当前距底距离（贴底为 0，越大越往上翻）。驱动 store 的贴底 / 按钮显隐。
    let onScroll: (CGFloat) -> Void
    /// 滚到视觉顶部（最旧端）附近时触发向前翻页。
    let onReachedOldest: () -> Void
    /// 自增即「回到最新」。
    let scrollToLatestToken: Int
    /// 自增即「跳到 `scrollToMessageID` 那条」（提及 / 最早未读复用同一机制）。
    let scrollToMessageToken: Int
    let scrollToMessageID: String?
    /// true = 把目标放在**视觉顶部**（最早未读：往下就是新消息）；false = 居中（提及定位）。
    let scrollToMessageAtTop: Bool
    /// 长按消息时，把 cell 在窗口坐标系中的 frame 上报给上层。
    let onMessageLongPress: (MessageGrouping.Item, CGRect) -> Void
    /// 左滑气泡触发回复（原生 swipe action，见 Coordinator）。
    let onSwipeReply: (MessageGrouping.Item) -> Void
    /// **视觉底部内边距** = 悬浮输入栏顶端到屏幕底的距离（输入栏高 + 键盘/Home 指示条）。
    /// 表铺满全屏（内容延伸到输入栏后方、透过玻璃可见），靠它把最新消息顶到输入栏之上。
    /// 倒置表里作用在 `contentInset.top`（旋转后即视觉底部）；随输入栏高度/键盘实时变化。
    /// 「贴底/回底」的基准偏移相应从 0 变成 `-adjustedContentInset.top`（对照 refs/exyte-chat UIList）。
    let bottomInset: CGFloat
    @ViewBuilder let row: (MessageGrouping.Item) -> Row

    private static var reuseID: String { "msgCell" }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            row: row,
            onScroll: onScroll,
            onReachedOldest: onReachedOldest,
            onMessageLongPress: onMessageLongPress,
            onSwipeReply: onSwipeReply
        )
    }

    func makeUIView(context: Context) -> UITableView {
        let tableView = UITableView(frame: .zero, style: .plain)
        // 整表倒置。行内容各自再转 180° 转正（见 cellProvider）。
        tableView.transform = CGAffineTransform(rotationAngle: .pi)
        tableView.separatorStyle = .none
        tableView.backgroundColor = .clear
        // 倒置后竖向指示器会跑到左边，直接隐藏（iMessage 那侧也没有常驻指示器）。
        tableView.showsVerticalScrollIndicator = false
        tableView.allowsSelection = false
        tableView.scrollsToTop = false
        tableView.keyboardDismissMode = .interactive
        // 行高策略：**钉死精确高**（Coordinator.heightForRowAt 离屏量取 + 缓存）。
        // 不设固定估算 —— estimatedHeightForRowAt 用「已测量的精确值 / 按类型粗估」。
        // 自适应估算（automaticDimension）对 44pt 文字 ↔ 300pt 图片的混合内容永远估不准，
        // 每行进视口都触发一次校正、推动可见行 —— 这是滚动中气泡乱跳/间距变化的根因。
        tableView.rowHeight = UITableView.automaticDimension   // 被 heightForRowAt 覆盖，仅兜底
        tableView.estimatedRowHeight = UITableView.automaticDimension   // 被 estimatedHeightForRowAt 覆盖
        // 关键：不让系统安全区参与 contentInset，保证「贴底 == offset 0」这个等式干净成立。
        // 外层 SwiftUI 已把本视图框在安全区内、浮动输入栏在其下方。
        tableView.contentInsetAdjustmentBehavior = .never
        // ⚠️ 关键②：不把安全区塞进 cell 的布局边距。表铺满到屏幕底（Home 指示条 34pt），
        // 默认 true 会让**每个 cell** 的 contentView 布局边距被安全区顶大（实测 bottom 42），
        // 自适应测量 = SwiftUI 理想高 + ~33pt 幽灵边距 —— 与离屏精确测量口径不一致（钉矮 → 重叠）。
        tableView.insetsContentViewsToSafeArea = false
        // 视觉底部内边距（旋转后即 contentInset.top）—— 最新消息顶到悬浮输入栏之上，内容仍延伸其后。
        tableView.contentInset = UIEdgeInsets(top: bottomInset, left: 0, bottom: 0, right: 0)
        tableView.delegate = context.coordinator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.reuseID)

        // 长按手势：在 cell 级别捕获，把窗口坐标 frame 传上去
        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.4
        tableView.addGestureRecognizer(longPress)

        let dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) {
            [coordinator = context.coordinator] table, indexPath, id in
            let cell = table.dequeueReusableCell(withIdentifier: Self.reuseID, for: indexPath)
            cell.backgroundColor = .clear
            cell.selectionStyle = .none
            // 钉高偏矮的瞬时窗口里，内容宁可被裁也不能溢出盖邻居（重叠比裁剪更像 bug）。
            cell.clipsToBounds = true
            // 布局边距清零：行内容的水平/竖直留白全由 SwiftUI 行自己控制，
            // 保证「离屏测量」与「cell 自适应测量」同口径（钉死行高的前提）。
            cell.preservesSuperviewLayoutMargins = false
            cell.layoutMargins = .zero
            cell.contentView.preservesSuperviewLayoutMargins = false
            cell.contentView.layoutMargins = .zero
            if let item = coordinator.lookup[id] {
                cell.contentConfiguration = UIHostingConfiguration {
                    coordinator.row(item)
                        .rotationEffect(.degrees(180))   // 抵消整表 180°，内容转正
                }
                // ⚠️ `minSize` 归零：默认 UIHostingConfiguration 有最小尺寸，会干扰 cell 按内容
                // 自适应、导致文字测量异常（长正文被按单行理想宽度量→截断）。对照 refs/exyte-chat UIList。
                .minSize(width: 0, height: 0)
                .margins(.all, 0)
            }
            return cell
        }
        dataSource.defaultRowAnimation = .none
        context.coordinator.dataSource = dataSource
        context.coordinator.tableView = tableView
        context.coordinator.apply(items: items, to: tableView, forceBottom: true)
        return tableView
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        let coordinator = context.coordinator
        // 闭包每次可能新建，刷新引用，避免 cellProvider 里用到旧的捕获。
        coordinator.row = row
        coordinator.onScroll = onScroll
        coordinator.onReachedOldest = onReachedOldest

        // 底部内边距变化（输入栏长高 / 键盘升降）：更新 contentInset；若正贴底则同步顶到新的基准，
        // 让最新消息始终停在输入栏之上。非贴底则保持当前视觉位置不动。
        if abs(tableView.contentInset.top - bottomInset) > 0.5 {
            let wasAtBottom = tableView.contentOffset.y <= coordinator.restingOffsetY(tableView) + 8
            tableView.contentInset.top = bottomInset
            tableView.verticalScrollIndicatorInsets.top = bottomInset
            if wasAtBottom {
                tableView.setContentOffset(CGPoint(x: 0, y: coordinator.restingOffsetY(tableView)), animated: false)
            }
        }

        // O(1) 版本判据：`items` 没变（滚动中的重渲染）→ 整段 apply 跳过，不做 O(n) 白工。
        // 变了但正在滚动 → 攒起来，滚动停了再套用（边滚边改列表是抖动/乱跳的来源之一）。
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
                // ⚠️ 整表倒置：UIKit 的 `.top` 落在视觉底、`.bottom` 落在视觉顶。
                // 「最早未读置于视觉顶」→ 传 `.bottom`；提及定位居中 → `.middle`（旋转对称）。
                let position: UITableView.ScrollPosition = scrollToMessageAtTop ? .bottom : .middle
                tableView.scrollToRow(at: ip, at: position, animated: true)
                // 目标若离得远，首跳走的是粗估几何、可能偏 → 落停后周边行高已量成精确值，无声校正一次。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak tableView, weak coordinator] in
                    guard let tableView,
                          let ip = coordinator?.dataSource?.indexPath(for: id) else { return }
                    UIView.performWithoutAnimation {
                        tableView.scrollToRow(at: ip, at: position, animated: false)
                    }
                }
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITableViewDelegate {

        var row: (MessageGrouping.Item) -> Row
        var onScroll: (CGFloat) -> Void
        var onReachedOldest: () -> Void
        var dataSource: UITableViewDiffableDataSource<Int, String>?

        /// id → Item，cellProvider 按当前快照取内容。
        var lookup: [String: MessageGrouping.Item] = [:]
        /// 当前是否在拖拽/惯性滚动中。滚动期间**推迟**数据 apply，避免边滚边改列表引起抖动/乱跳。
        var isScrolling = false
        /// 滚动期间攒下的、待滚动停止后再套用的最新数据。
        var pendingItems: [MessageGrouping.Item]?
        /// 上次套用的行序（id 列表）。用于「消息没变就早退」，避免滚动/动画途中被无谓 apply 搅动。
        var lastAppliedIDs: [String] = []
        var lastScrollToLatestToken = 0
        var lastScrollToMessageToken = 0
        var lastItemsVersion = 0

        // MARK: 钉死行高（精确测高 + 缓存）

        /// itemID → 精确行高。钉死后不再有自适应估算校正，滚动中可见行永不被推动。
        private var heightCache: [String: CGFloat] = [:]
        /// 缓存对应的表宽；表宽一变（旋转/分屏）全部作废、按需重量。
        private var heightCacheWidth: CGFloat = 0
        private let rowMeasurer = RowMeasurer()
        /// 已学到真实尺寸、但相关行还没重查高的图片 URL（归一键）。滚动中攒着，停了再 flush。
        private var dirtyImageURLs: Set<String> = []
        /// 合并 flush：同一 runloop 多张图解码完只重查一次。
        private var imageFlushScheduled = false
        /// Coordinator 反向拿表（通知回调里没有 tableView 参数）。
        weak var tableView: UITableView?
        /// `nonisolated(unsafe)`：deinit 里要移除，主 actor 隔离的存储属性在 deinit 不可达。
        private nonisolated(unsafe) var imageSizeObserver: NSObjectProtocol?
        private nonisolated(unsafe) var textStyleObserver: NSObjectProtocol?

        /// 程序性设置 contentOffset 期间为真：屏蔽 `scrollViewDidScroll`，
        /// 免得在 SwiftUI 视图更新途中回写 store 触发「view update 内修改状态」告警，
        /// 也免得程序性滚动被误判成用户翻到顶而触发翻页。
        private var isApplying = false

        /// 长按消息时，把 cell 在窗口坐标系中的 frame 上报给上层。
        let onMessageLongPress: (MessageGrouping.Item, CGRect) -> Void
        /// 左滑触发回复。
        let onSwipeReply: (MessageGrouping.Item) -> Void

        init(
            row: @escaping (MessageGrouping.Item) -> Row,
            onScroll: @escaping (CGFloat) -> Void,
            onReachedOldest: @escaping () -> Void,
            onMessageLongPress: @escaping (MessageGrouping.Item, CGRect) -> Void,
            onSwipeReply: @escaping (MessageGrouping.Item) -> Void
        ) {
            self.row = row
            self.onScroll = onScroll
            self.onReachedOldest = onReachedOldest
            self.onMessageLongPress = onMessageLongPress
            self.onSwipeReply = onSwipeReply
            super.init()

            // 图片学到真实尺寸 → 按占位钉过的行高重查。队列 .main 但闭包非隔离，手动断言。
            imageSizeObserver = NotificationCenter.default.addObserver(
                forName: .imageNaturalSizeDidChange, object: nil, queue: .main
            ) { [weak self] note in
                guard let url = note.userInfo?["url"] as? String else { return }
                MainActor.assumeIsolated {
                    self?.noteImageSizeLearned(url)
                }
            }
            // 动态字体变化 → 全部重量。
            textStyleObserver = NotificationCenter.default.addObserver(
                forName: UIContentSizeCategory.didChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.noteTextStyleChanged()
                }
            }
        }

        deinit {
            if let imageSizeObserver { NotificationCenter.default.removeObserver(imageSizeObserver) }
            if let textStyleObserver { NotificationCenter.default.removeObserver(textStyleObserver) }
        }
        // 观察者用 `[weak self]`，coordinator 释放后回调即空转；本列表随 App 常驻，不显式移除（可忽略的一条注册）。

        // MARK: - 左滑回复（UITableView 原生 swipe action —— 顺滑、不卡，对照 refs/exyte-chat UIList）

        /// ⚠️ **倒置表旋转 180°，物理左滑对应 UIKit 的 `leading` 边**（内容旋转后左右互换）。
        /// 所以实现 `leadingSwipeActionsConfigurationForRowAt`（而非 trailing）才是「向左滑露出回复」。
        /// `performsFirstActionWithFullSwipe` → 快速左滑到底即触发回复；图标已预旋转 180° 保持正立。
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

        /// 长按手势处理：找到 cell，把窗口坐标 frame 传上去。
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

        /// 「贴底」的基准 contentOffset.y。有底部内边距时它是 **`-adjustedContentInset.top`**，
        /// 不再是 0（对照 exyte `minOffset = -adjustedContentInset.top`）。
        func restingOffsetY(_ tableView: UITableView) -> CGFloat {
            -tableView.adjustedContentInset.top
        }

        /// 当前视口锚点：贴底态，或「最靠底边的可见行 + 其 minY 相对 contentOffset 的 delta」。
        private struct ViewportAnchor {
            let resting: CGFloat
            let atBottom: Bool
            let anchorID: String?
            let anchorDelta: CGFloat
        }

        private func captureViewport(_ tableView: UITableView, forceBottom: Bool) -> ViewportAnchor {
            let resting = restingOffsetY(tableView)
            let atBottom = forceBottom || tableView.contentOffset.y <= resting + 8
            var anchorID: String?
            var anchorDelta: CGFloat = 0
            // 非贴底时锚定「最靠近底边的可见行」（最小 indexPath）。
            if !atBottom, let ip = tableView.indexPathsForVisibleRows?.min() {
                anchorID = dataSource?.itemIdentifier(for: ip)
                anchorDelta = tableView.rectForRow(at: ip).minY - tableView.contentOffset.y
            }
            return ViewportAnchor(resting: resting, atBottom: atBottom,
                                  anchorID: anchorID, anchorDelta: anchorDelta)
        }

        /// 还原视口：贴底顶到基准偏移；否则按锚点行更新后的真实位置还原（不推动可见内容）。
        private func restoreViewport(_ tableView: UITableView, _ v: ViewportAnchor) {
            #if DEBUG
            let before = tableView.contentOffset.y
            #endif
            if v.atBottom {
                tableView.setContentOffset(CGPoint(x: 0, y: v.resting), animated: false)
            } else if let anchorID = v.anchorID, let ip = dataSource?.indexPath(for: anchorID) {
                let y = tableView.rectForRow(at: ip).minY - v.anchorDelta
                let maxY = max(v.resting, tableView.contentSize.height - tableView.bounds.height)
                tableView.setContentOffset(CGPoint(x: 0, y: min(max(v.resting, y), maxY)), animated: false)
            }
            #if DEBUG
            let moved = tableView.contentOffset.y - before
            if abs(moved) > 4 {
                print("[ROWDBG] restore atBottom=\(v.atBottom) moved=\(moved)")
            }
            #endif
        }

        /// 套用新数据并**守住视觉位置**：
        /// - 贴底（或首帧）→ 顶到基准偏移，让最新消息露出（新消息自动跟随的来源）。
        /// - 非贴底 → 锚定当前顶端可见行，更新后按同一相对位置还原偏移 → 翻页 / 来新消息都不推动视口。
        func apply(items: [MessageGrouping.Item], to tableView: UITableView, forceBottom: Bool) {
            guard let dataSource else { return }

            let reversed = Array(items.reversed())          // row 0 = 最新
            let newIDs = reversed.map(\.id)

            // id 不变但内容变（乐观气泡状态、tempId 回填等）的行需要 reconfigure。
            let oldLookup = lookup
            let changed: [String] = reversed.compactMap { item in
                guard let old = oldLookup[item.id] else { return nil }
                return old == item ? nil : item.id
            }

            // ⚠️ 消息列表既没增删、内容也没变 → **直接早退**，一个字节都别碰 contentOffset。
            // 关键：`onScroll` 会在滚动/回底动画途中回写 store → 触发 SwiftUI 重建 → 又调到这里；
            // 若不早退，非贴底分支的「锚定还原偏移」会把正在进行的回底动画中途拽回去
            //（症状：点 ⌄ 落在最底上方几条）。
            guard newIDs != lastAppliedIDs || !changed.isEmpty else { return }

            let viewport = captureViewport(tableView, forceBottom: forceBottom)

            // 内容变化的行高度可能变 → 作废其钉死行高，下面 begin/endUpdates 触发精确重查。
            changed.forEach { heightCache.removeValue(forKey: $0) }

            lookup = Dictionary(reversed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            lastAppliedIDs = newIDs

            isApplying = true
            defer { isApplying = false }

            // ⚠️ 对照 refs/exyte-chat UIList（updateTableNoAnimation / performInsertPreservingOffset）：
            // 整段「换数据 + 布局 + 还原偏移」包进禁动画事务，杜绝行高重查/偏移还原被隐式动画插帧。
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
                snapshot.appendSections([0])
                snapshot.appendItems(newIDs)
                // ⚠️ 只 reconfigure「同 id 内容变了」的行（乐观气泡态、reaction、编辑回填…）。
                // 其余未变的可见 cell **原样保留** —— 不重挂 UIHostingConfiguration、图片不重解码、
                // 无 onLoad 反馈风暴。activity room 里 reaction/在线数刷新不再整表重建。
                if !changed.isEmpty { snapshot.reconfigureItems(changed) }
                // ⚠️ 用官方 diffable 差分 apply（非 reloadData 全量重建）：只增删/重配变化的行。
                // - reloadRows/insert/delete 直调与 diffable 冲突（禁用），但 dataSource.apply 是正道；
                // - applySnapshotUsingReloadData 会**重建所有可见 cell**（滚动/来消息时的卡顿+图片反馈根源）。
                dataSource.apply(snapshot, animatingDifferences: false)
                // ⚠️ diffable 的 insert/reconfigure **不保证重查显式行高**（实测卡旧值）。
                // begin/endUpdates 补一刀强制重查 —— **已在模拟器实证：确实回调 heightForRowAt、
                // 且不重建 cell**（推翻早期「begin/end 不重查」的结论）。对照 exyte UIList 更新末尾同款。
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
                restoreViewport(tableView, viewport)
            }
            CATransaction.commit()

            // 滚动外学到的图片尺寸此时补 flush（滚动中的留给 endScrolling）。
            flushDirtyImageSizes()
            #if DEBUG
            debugDumpVisible("apply", tableView)
            #endif
        }

        #if DEBUG
        /// 簿记对账：自适应后，表位置簿记 `rectForRow` 高必须等于 cell 实际渲染帧高 `cellH`。
        /// 二者分叉 = 「下一行盖上一行」（重叠/截断）。`cacheH` 现在只是估算值、与真高本就可不同，
        /// 仅作参考打印，不参与判据。
        private func debugDumpVisible(_ tag: String, _ tableView: UITableView) {
            guard let ips = tableView.indexPathsForVisibleRows?.sorted() else { return }
            for ip in ips {
                guard let id = dataSource?.itemIdentifier(for: ip) else { continue }
                let rectH = tableView.rectForRow(at: ip).height
                let cacheH = heightCache[id] ?? -1
                let cellH = tableView.cellForRow(at: ip)?.frame.height ?? -1
                if cellH > 0, abs(rectH - cellH) > 1 {
                    print("[ROWDBG] VISDIVERGE \(tag) row=\(ip.row) id=\(id) rectH=\(rectH) estH=\(cacheH) cellH=\(cellH)")
                }
            }
        }
        #endif

        // MARK: - 钉死行高：精确测高（heightForRowAt）+ 粗估（estimatedHeightForRowAt）

        /// 精确行高：缓存命中直接返回；否则离屏量一次（真实表宽、同 traits、@State 隔离）。
        private func exactHeight(for item: MessageGrouping.Item, in tableView: UITableView) -> CGFloat {
            let width = tableView.bounds.width
            if heightCacheWidth != width {   // 旋转/分屏变宽 → 全部作废按需重量
                heightCache.removeAll()
                heightCacheWidth = width
            }
            if let cached = heightCache[item.id] { return cached }
            let measured = rowMeasurer.measure(
                row(item), id: item.id, width: width, traits: tableView.traitCollection)
            heightCache[item.id] = measured
            #if DEBUG
            print("[ROWDBG] measure id=\(item.id) h=\(measured)")
            #endif
            return measured
        }

        /// ⚠️ **自适应真高（不再钉死离屏测量值）**。行高 == cell 实际渲染高，
        /// 测量口径与渲染同为 `UIHostingConfiguration` 一条路 —— **不可能对不齐、从根上杜绝截断**。
        /// （离屏 `RowMeasurer.sizeThatFits` 与真机 `UIHostingConfiguration` 是两套排版度量，
        /// 文字/图片在边界处必然差几 pt；钉死时「量偏小 → clipsToBounds 裁掉第二行」，
        /// 实测 8536073「现实中…气的人相处」80pt 被裁。自适应让 cell 自己长到真高，杜绝此患。）
        func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
            UITableView.automaticDimension
        }

        /// 估算高：**只**喂 contentSize 预排（决定滚动条与两端弹性、以及非贴底还原偏移的精度）。
        /// 离屏测量值降级到这里当估算 —— 估得准 → 滚动中自适应把行长到真高时位移极小（近乎不抖）；
        /// 即便估偏几 pt，自适应也只是**无声长到真高**（不裁不叠），不再像钉死那样把内容切掉。
        /// 未测量的远处行用按类型的廉价粗估，进视口时 heightForRowAt 触发自适应算真高。
        func tableView(_ tableView: UITableView, estimatedHeightForRowAt indexPath: IndexPath) -> CGFloat {
            guard let id = dataSource?.itemIdentifier(for: indexPath),
                  let item = lookup[id] else { return 60 }
            if heightCacheWidth == tableView.bounds.width, let cached = heightCache[id] { return cached }
            switch item.kind {
            case .timeSeparator, .unreadDivider: return 34
            default:
                // 首次见到即离屏量一发当估算（缓存，一次性）—— 让 contentSize 一出生就接近真值，
                // 消除「粗估 60 ↔ 图片 250」的巨大落差导致的滚动跳动（旧 automaticDimension 抖动的根）。
                return exactHeight(for: item, in: tableView)
            }
        }

        // MARK: - 图片尺寸后补：按占位钉过的行高重查

        private func noteImageSizeLearned(_ url: String) {
            dirtyImageURLs.insert(url)
            scheduleImageFlush()
        }

        /// 立即但合并地 flush：钉死行高 + 锚定还原 + 禁动画事务下，单行高校正不可见；
        /// ⚠️ 不能再等滚动停止 —— 等待期间图片内容已按真实比例长大、溢出钉矮的 cell 盖邻居（重叠）。
        private func scheduleImageFlush() {
            guard !imageFlushScheduled else { return }
            imageFlushScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.imageFlushScheduled = false
                self.flushDirtyImageSizes()
            }
        }

        /// 把「学到真实尺寸」兑现成行高重查：定位引用该图的行 → 作废钉高 → begin/endUpdates 触发
        /// 可见行重查 → 锚定还原视口。
        private func flushDirtyImageSizes() {
            guard let tableView, !dirtyImageURLs.isEmpty else { return }
            let urls = dirtyImageURLs
            dirtyImageURLs.removeAll()

            // 只处理钉过高的行：没钉过的等进视口时自然量到真尺寸，无需惊动。
            let touched: [String] = lookup.compactMap { id, item in
                guard heightCache[id] != nil,
                      let text = item.message?.message, text.contains("[img"),
                      BBCodeCache.shared.blocks(for: text).referencesImage(normalizedURLs: urls)
                else { return nil }
                return id
            }
            guard !touched.isEmpty else { return }
            touched.forEach { heightCache.removeValue(forKey: $0) }
            #if DEBUG
            print("[ROWDBG] imgflush touched=\(touched)")
            #endif

            let viewport = captureViewport(tableView, forceBottom: false)
            isApplying = true
            defer { isApplying = false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                // ⚠️ 图片解码后只是「几行高度变了」，行序没动 —— 不需要重建 cell。
                // `applySnapshotUsingReloadData` 会**重建所有可见 cell**：RemoteImage 随之重挂、
                // 再解一次码、再发一次 onLoad（实测同图 loaded 打 4+ 次），滚动中反复整表 reload → 卡顿根源。
                // `begin/endUpdates` 只**重查 heightForRowAt**（作废过的行会离屏重量到真高）、
                // 就地重排、**不碰 cell 内容** —— 无重挂、无重解码、无反馈循环（对照 exyte UIList 行 140–144）。
                tableView.beginUpdates()
                tableView.endUpdates()
                tableView.layoutIfNeeded()
                restoreViewport(tableView, viewport)
            }
            CATransaction.commit()
            #if DEBUG
            debugDumpVisible("imgflush", tableView)
            #endif
        }

        /// 动态字体变化：钉高全部作废、按锚点重排。
        private func noteTextStyleChanged() {
            guard let tableView else { return }
            heightCache.removeAll()
            let viewport = captureViewport(tableView, forceBottom: false)
            isApplying = true
            defer { isApplying = false }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            UIView.performWithoutAnimation {
                if let dataSource {
                    dataSource.applySnapshotUsingReloadData(dataSource.snapshot())
                } else {
                    tableView.reloadData()
                }
                tableView.layoutIfNeeded()
                restoreViewport(tableView, viewport)
            }
            CATransaction.commit()
        }

        // MARK: - 滚动生命周期：滚动中推迟 apply，停下再套用被攒下的最新数据。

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
            flushDirtyImageSizes()   // 滚动中攒下的图片尺寸重查，停下后补做
            #if DEBUG
            if let tableView { debugDumpVisible("scrollend", tableView) }
            #endif
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplying, let tableView = scrollView as? UITableView else { return }
            // 距底距离 = 当前偏移相对基准偏移（贴底为 0，越大越往上翻）。
            let resting = restingOffsetY(tableView)
            let distance = max(0, scrollView.contentOffset.y - resting)
            onScroll(distance)
            // 视觉顶部（最旧端）= 最大 offset。接近则向前翻页（store 侧自带节流/去重守卫）。
            let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
            if maxOffset > 0, scrollView.contentOffset.y >= maxOffset - 600 {
                onReachedOldest()
            }
        }
    }
}
