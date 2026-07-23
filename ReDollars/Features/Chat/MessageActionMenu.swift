import SwiftUI

/// 长按消息弹出的操作菜单（Telegram 式：暗色蒙层 + 快捷表情条 + 操作列表）。
///
/// ⚠️ **这是一个在 App 自身窗口内渲染的 SwiftUI 覆盖层**，不再用独立 `UIWindow`。
/// 旧实现（`MessageMenuManager` 挂 `windowLevel = .alert+1` 的 UIWindow）有两个致命问题：
///  1. **发灰**：`.ultraThinMaterial` 在独立空窗口里没有可采样的底层内容，材质退化成一块死灰；
///  2. **点不动**：非 key 的覆盖窗口里，SwiftUI 手势的命中在部分场景下收不到触摸，
///     表现为「菜单能弹出、按下去没反应」。
/// 放回自身窗口后，材质有内容可采样、按钮命中正常，两个问题一并消除。
///
/// 坐标：`anchorFrame` 是气泡在**窗口坐标系**中的 frame（由 `InvertedMessageList` 上报）。
/// 本视图 `.ignoresSafeArea()` 铺满整窗，局部坐标即窗口坐标，可直接用于定位。
struct MessageActionMenu: View {

    let message: MessageDTO
    let anchorFrame: CGRect
    /// 是否可管理（撤回/编辑）：本人消息且已授权后端（有 Bearer）。
    let canManageOwn: Bool

    let onReact: (String) -> Void
    let onReply: () -> Void
    let onCopy: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    let onMoreReactions: () -> Void
    let onDismiss: () -> Void

    /// 快捷反应（对照 preact `CONTEXT_MENU_REACTIONS`）。内嵌资源集合见 `QuickEmoji.codes`。
    private static let quickReactions = QuickEmoji.codes

    @State private var appeared = false
    /// 预置一个接近真实的估算高度，避免首帧按 0 高度误判「放得下下方」而闪跳。
    @State private var menuHeight: CGFloat = 300

    private static let menuWidth: CGFloat = 240
    private static let gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // 暗色蒙层：点击关闭。铺满整窗（含安全区）。
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .contentShape(.rect)
                    .onTapGesture { onDismiss() }

                menuStack
                    .frame(width: Self.menuWidth, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { menuHeight = $0 }
                    .offset(offset(in: geo.size))
                    .opacity(appeared ? 1 : 0)
                    .scaleEffect(appeared ? 1 : 0.92, anchor: .top)
            }
        }
        .ignoresSafeArea()
        .onAppear {
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) { appeared = true }
        }
    }

    // MARK: - 布局

    /// 计算菜单左上角相对整窗的偏移：水平贴气泡左缘并夹进屏内；
    /// 垂直优先放气泡下方，放不下则放上方（用实测高度判断，避免溢出屏底）。
    private func offset(in size: CGSize) -> CGSize {
        let x = min(max(Self.gap, anchorFrame.minX), size.width - Self.menuWidth - Self.gap)

        let below = anchorFrame.maxY + Self.gap
        let fitsBelow = below + menuHeight <= size.height - Self.gap
        let y = fitsBelow
            ? below
            : max(Self.gap, anchorFrame.minY - menuHeight - Self.gap)
        return CGSize(width: x, height: y)
    }

    // MARK: - 内容

    private var menuStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            reactionsBar
            actionsCard
        }
    }

    private var reactionsBar: some View {
        HStack(spacing: 10) {
            ForEach(Self.quickReactions, id: \.self) { code in
                Button {
                    onReact(code)
                } label: {
                    EmojiIcon(code: code, size: 30)
                        .contentShape(.rect)
                }
                .buttonStyle(PressableButtonStyle())
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: .capsule)
    }

    private var actionsCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 撤回的消息不给回复/复制/编辑（正文已清空），只保留关闭（点蒙层）。
            if message.isDeleted != true {
                row("回复", icon: "arrowshape.turn.up.left", action: onReply)
                divider
                row("复制", icon: "doc.on.doc", action: onCopy)
                divider
                row("更多表情", icon: "face.smiling", action: onMoreReactions)
                if canManageOwn {
                    divider
                    row("编辑", icon: "pencil", action: onEdit)
                    divider
                    row("撤回", icon: "arrow.uturn.backward", isDestructive: true, action: onDelete)
                }
            } else {
                row("复制", icon: "doc.on.doc", action: onCopy)
            }
        }
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }

    private var divider: some View {
        Divider().padding(.leading, 46)
    }

    private func row(
        _ title: String, icon: String, isDestructive: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.system(size: 16))
                    .frame(width: 22)
                Text(title)
                    .font(.body)
                Spacer(minLength: 0)
            }
            .foregroundStyle(isDestructive ? Color.red : Color.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .contentShape(.rect)
        }
        .buttonStyle(MenuRowButtonStyle())
    }
}
