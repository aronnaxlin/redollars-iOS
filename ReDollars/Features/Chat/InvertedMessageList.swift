import SwiftUI
import UIKit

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
    @ViewBuilder let row: (MessageGrouping.Item) -> Row

    private static var reuseID: String { "msgCell" }

    func makeCoordinator() -> Coordinator {
        Coordinator(row: row, onScroll: onScroll, onReachedOldest: onReachedOldest)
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
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 60
        // 关键：不让系统安全区参与 contentInset，保证「贴底 == offset 0」这个等式干净成立。
        // 外层 SwiftUI 已把本视图框在安全区内、浮动输入栏在其下方。
        tableView.contentInsetAdjustmentBehavior = .never
        tableView.delegate = context.coordinator
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.reuseID)

        let dataSource = UITableViewDiffableDataSource<Int, String>(tableView: tableView) {
            [coordinator = context.coordinator] table, indexPath, id in
            let cell = table.dequeueReusableCell(withIdentifier: Self.reuseID, for: indexPath)
            cell.backgroundColor = .clear
            cell.selectionStyle = .none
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
        context.coordinator.apply(items: items, to: tableView, forceBottom: true)
        return tableView
    }

    func updateUIView(_ tableView: UITableView, context: Context) {
        let coordinator = context.coordinator
        // 闭包每次可能新建，刷新引用，避免 cellProvider 里用到旧的捕获。
        coordinator.row = row
        coordinator.onScroll = onScroll
        coordinator.onReachedOldest = onReachedOldest

        coordinator.apply(items: items, to: tableView, forceBottom: false)

        if scrollToLatestToken != coordinator.lastScrollToLatestToken {
            coordinator.lastScrollToLatestToken = scrollToLatestToken
            tableView.setContentOffset(.zero, animated: true)
        }
        if scrollToMessageToken != coordinator.lastScrollToMessageToken {
            coordinator.lastScrollToMessageToken = scrollToMessageToken
            if let id = scrollToMessageID, let ip = coordinator.dataSource?.indexPath(for: id) {
                // ⚠️ 整表倒置：UIKit 的 `.top` 落在视觉底、`.bottom` 落在视觉顶。
                // 「最早未读置于视觉顶」→ 传 `.bottom`；提及定位居中 → `.middle`（旋转对称）。
                tableView.scrollToRow(at: ip, at: scrollToMessageAtTop ? .bottom : .middle, animated: true)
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
        /// 上次套用的行序（id 列表）。用于「消息没变就早退」，避免滚动/动画途中被无谓 apply 搅动。
        var lastAppliedIDs: [String] = []
        var lastScrollToLatestToken = 0
        var lastScrollToMessageToken = 0

        /// 程序性设置 contentOffset 期间为真：屏蔽 `scrollViewDidScroll`，
        /// 免得在 SwiftUI 视图更新途中回写 store 触发「view update 内修改状态」告警，
        /// 也免得程序性滚动被误判成用户翻到顶而触发翻页。
        private var isApplying = false

        init(
            row: @escaping (MessageGrouping.Item) -> Row,
            onScroll: @escaping (CGFloat) -> Void,
            onReachedOldest: @escaping () -> Void
        ) {
            self.row = row
            self.onScroll = onScroll
            self.onReachedOldest = onReachedOldest
        }

        /// 套用新数据并**守住视觉位置**：
        /// - 贴底（或首帧）→ 归零，让最新消息露出（新消息自动跟随的来源）。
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

            let wasAtBottom = forceBottom || tableView.contentOffset.y <= 8

            // 非贴底时锚定「最靠近底边的可见行」（最小 indexPath）。
            var anchorID: String?
            var anchorDelta: CGFloat = 0
            if !wasAtBottom, let ip = tableView.indexPathsForVisibleRows?.min() {
                anchorID = dataSource.itemIdentifier(for: ip)
                anchorDelta = tableView.rectForRow(at: ip).minY - tableView.contentOffset.y
            }

            lookup = Dictionary(reversed.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            lastAppliedIDs = newIDs

            isApplying = true
            defer { isApplying = false }

            var snapshot = NSDiffableDataSourceSnapshot<Int, String>()
            snapshot.appendSections([0])
            snapshot.appendItems(newIDs)
            dataSource.apply(snapshot, animatingDifferences: false)
            if !changed.isEmpty {
                var s = dataSource.snapshot()
                s.reconfigureItems(changed)
                dataSource.apply(s, animatingDifferences: false)
            }
            tableView.layoutIfNeeded()

            if wasAtBottom {
                tableView.setContentOffset(.zero, animated: false)
            } else if let anchorID, let ip = dataSource.indexPath(for: anchorID) {
                let y = tableView.rectForRow(at: ip).minY - anchorDelta
                let maxY = max(0, tableView.contentSize.height - tableView.bounds.height)
                tableView.setContentOffset(CGPoint(x: 0, y: min(max(0, y), maxY)), animated: false)
            }
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard !isApplying else { return }
            let y = max(0, scrollView.contentOffset.y)
            onScroll(y)
            // 视觉顶部（最旧端）= 最大 offset。接近则向前翻页（store 侧自带节流/去重守卫）。
            let maxOffset = scrollView.contentSize.height - scrollView.bounds.height
            if maxOffset > 0, y >= maxOffset - 600 {
                onReachedOldest()
            }
        }
    }
}
