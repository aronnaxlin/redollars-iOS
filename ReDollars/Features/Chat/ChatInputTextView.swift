import SwiftUI
import UIKit

/// 聊天输入框的 UIKit 桥接。
///
/// ## 为什么必须用 UIKit（这是 `WKWebView` 之外第二个被批准的例外）
///
/// SwiftUI 的 `TextField` / `TextEditor` **不会把输入法未提交的文本（marked text）写进绑定**。
/// 中文拼音、日文假名这类需要组字的输入法，在候选未上屏前绑定始终是空串，
/// 表现为：输入框里肉眼看得见字，`text.count` 却是 0 —— 发送键因此不出现，
/// 或者打到一半跳回语音图标。这不是用法问题，SwiftUI 层面没有绕过的办法。
///
/// Telegram 的 `ChatInputTextView` 用的是 `UITextView`：
/// `textViewDidChange` **在组字期间就会触发**，且 `textView.text` **包含 marked text**，
/// 所以发送键一敲键盘就亮。本文件照这个思路实现。
///
/// ## ⚠️ 读写不对称，这是本文件最容易改错的地方
///
/// - **读**（`textViewDidChange` → 绑定）：**不判** `markedTextRange`，组字中的文本也要立刻同步出去，
///   否则就退化成 SwiftUI 那个 bug。
/// - **写**（绑定 → `UITextView`）：**必须判** `markedTextRange == nil` 才回写，
///   组字期间回写会把输入法的候选状态打断，用户打一半的拼音直接没了。
///
/// ## ⚠️ 高度走 `sizeThatFits`，不要改回「手动回传高度」
///
/// 早期版本用 `@Binding var height` + 在 `textViewDidChange` 里 `sizeThatFits` 自己量，
/// 有两个治不好的毛病：
/// 1. 只在**文字变化**时才量，用的是当时的 `bounds.width`。首次布局宽度尚未确定（≈0），
///    一行字被算成好几行、高度顶满上限，之后宽度就位了却**没有重算时机**，错误高度卡死。
/// 2. 量完要异步写回 SwiftUI state，等于在布局里插一次状态变更。
///
/// `UIViewRepresentable.sizeThatFits(_:uiView:context:)` 由 SwiftUI 带着**确定的建议宽度**
/// 主动来问，宽度变化会自动重问，既不需要回传 state，也不存在陈旧宽度。
struct ChatInputTextView: UIViewRepresentable {

    @Binding var text: String

    let isEnabled: Bool
    /// 超过这个行数就在内部滚动，不再长高。
    let maxLines: Int

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.adjustsFontForContentSizeCategory = true
        // 胶囊背景由外层 floatingSurface 画，这里必须透明
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        // 去掉 UITextView 默认的左右内边距，让文字和 SwiftUI 的 padding 对齐
        view.textContainer.lineFragmentPadding = 0
        // ⚠️ 常开。高度由 `sizeThatFits` 钳到 maxLines，
        // 没超上限时视图高度恰好等于内容高度、滚不动，超了才真的滚 ——
        // 因此**不需要**根据内容开关它（开关会在布局中途改变视图状态，反而引入抖动）。
        view.isScrollEnabled = true
        view.showsVerticalScrollIndicator = false
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        // Coordinator 持有的是值类型副本，每次更新都要换成最新的
        context.coordinator.parent = self

        // ⚠️ 组字期间绝不回写 —— 会打断输入法
        if view.markedTextRange == nil, view.text != text {
            view.text = text
        }

        if view.isEditable != isEnabled {
            view.isEditable = isEnabled
        }
    }

    /// 由 SwiftUI 带着建议宽度来问高度。内容不超 `maxLines` 时贴合内容，超了就钳住。
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UITextView,
        context: Context
    ) -> CGSize? {
        guard let font = uiView.font else { return nil }
        let width = proposal.width ?? uiView.bounds.width
        guard width > 0 else { return nil }

        let fitted = uiView.sizeThatFits(
            CGSize(width: width, height: .greatestFiniteMagnitude)
        ).height

        let chrome = uiView.textContainerInset.top + uiView.textContainerInset.bottom
        let minHeight = ceil(font.lineHeight) + chrome
        let maxHeight = ceil(font.lineHeight * CGFloat(maxLines)) + chrome

        return CGSize(width: width, height: min(max(fitted, minHeight), maxHeight))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {

        var parent: ChatInputTextView

        init(parent: ChatInputTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            // ⚠️ 这里**故意不判** `markedTextRange`：
            // 组字中的文本也要同步给绑定，发送键才会即时出现（Telegram 的行为）。
            parent.text = textView.text
            // 内容超过上限后靠内部滚动，光标可能跑到可视区外，主动跟过去
            textView.scrollRangeToVisible(textView.selectedRange)
        }
    }
}
