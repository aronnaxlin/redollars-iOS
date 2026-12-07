import SwiftUI
import UIKit

extension MessageList.Coordinator {

    func updateInsets(_ tableView: UITableView) {
        guard let table = tableView as? ChatTableView else { return }
        let content = table.contentSize.height
        let filler = max(0, table.bounds.height - table.barInset - table.composerInset - content)
        let insets = UIEdgeInsets(top: table.barInset + filler, left: 0, bottom: table.composerInset, right: 0)
        guard table.contentInset != insets else { return }
        table.contentInset = insets
        table.verticalScrollIndicatorInsets = UIEdgeInsets(
            top: table.barInset, left: 0, bottom: table.composerInset, right: 0)
    }

    func geometryDidChange(_ tableView: ChatTableView) {
        let pinned = isPinnedToBottom
        isApplying = true
        defer { isApplying = false }
        updateInsets(tableView)
        guard pinned, !isJumping, !isAutoScrolling else { return }
        let target = bottomOffsetY(tableView)
        if abs(tableView.contentOffset.y - target) > 0.5 {
            tableView.contentOffset = CGPoint(x: 0, y: target)
        }
    }

    func canApplyWhileScrolling(_ items: [MessageGrouping.Item], in tableView: UITableView) -> Bool {
        guard isScrolling, !isJumping, !isAutoScrolling,
              let firstVisible = tableView.indexPathsForVisibleRows?.map(\.row).min()
        else { return false }
        return Self.changesOnlyBeforeRow(firstVisible, appliedIDs: lastAppliedIDs, applied: lookup, newItems: items)
    }

    /// True when every row from `firstRow` to the newest is unchanged, so the update only touches history
    /// above the viewport. Both `appliedIDs` and `newItems` are chronological.
    nonisolated static func changesOnlyBeforeRow(
        _ firstRow: Int, appliedIDs: [String], applied: [String: MessageGrouping.Item],
        newItems: [MessageGrouping.Item]
    ) -> Bool {
        let keep = appliedIDs.count - firstRow
        guard firstRow >= 0, keep > 0, newItems.count >= keep else { return false }
        for back in 1...keep {
            let item = newItems[newItems.count - back]
            guard item.id == appliedIDs[appliedIDs.count - back], applied[item.id] == item else { return false }
        }
        return true
    }

    func scrollToLatest(in tableView: UITableView) {
        if isJumping { finishJump(in: tableView, correctOffset: false) }
        let target = bottomOffsetY(tableView)
        let distance = target - tableView.contentOffset.y
        guard distance > 1 else { return }
        isAutoScrolling = true
        let screen = max(tableView.bounds.height, 1)
        if distance > screen * 2 {
            tableView.setContentOffset(CGPoint(x: 0, y: target - screen), animated: false)
            tableView.layoutIfNeeded()
        }
        tableView.setContentOffset(CGPoint(x: 0, y: target), animated: true)
        autoScrollTimeout?.cancel()
        autoScrollTimeout = Task { [weak self, weak tableView] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled, let self, let tableView else { return }
            self.finishAutoScroll(in: tableView)
        }
    }

    func finishAutoScroll(in tableView: UITableView) {
        guard isAutoScrolling else { return }
        isAutoScrolling = false
        autoScrollTimeout?.cancel()
        autoScrollTimeout = nil
        isPinnedToBottom = distanceFromBottom(tableView) <= ChatStore.bottomTolerance
        endScrolling(tableView)
    }
}

final class ChatTableView: UITableView {

    var onSizeChange: ((ChatTableView) -> Void)?
    var barInset: CGFloat = 0
    var composerInset: CGFloat = 0
    private var lastSize: CGSize = .zero

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize else { return }
        lastSize = bounds.size
        onSizeChange?(self)
    }
}

/// Hosts the table plus clear views over the navigation bar and composer, registered as edge element
/// containers so iOS 26 draws its own scroll edge effect behind them.
final class ChatListView: UIView {

    let tableView = ChatTableView(frame: .zero, style: .plain)
    private let topEdgeElement = UIView()
    private let bottomEdgeElement = UIView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(tableView)
        guard #available(iOS 26.0, *) else { return }
        tableView.topEdgeEffect.style = .soft
        tableView.bottomEdgeEffect.style = .soft
        for (element, edge) in [(topEdgeElement, UIRectEdge.top), (bottomEdgeElement, .bottom)] {
            element.isUserInteractionEnabled = false
            let interaction = UIScrollEdgeElementContainerInteraction()
            interaction.scrollView = tableView
            interaction.edge = edge
            element.addInteraction(interaction)
            addSubview(element)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("unavailable") }

    override func layoutSubviews() {
        super.layoutSubviews()
        tableView.frame = bounds
        topEdgeElement.frame = CGRect(x: 0, y: 0, width: bounds.width, height: tableView.barInset)
        bottomEdgeElement.frame = CGRect(
            x: 0, y: bounds.height - tableView.composerInset, width: bounds.width, height: tableView.composerInset)
    }
}

extension View {
    @ViewBuilder
    func chatNavigationBarBackground() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            self.toolbarBackground(.visible, for: .navigationBar)
        }
    }
}
