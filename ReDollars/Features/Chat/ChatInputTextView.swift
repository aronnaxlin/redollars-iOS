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
/// 一次「把补全选中的用户插进输入框」的指令（token 变化即执行一次）。
struct MentionInsertion: Equatable {
    let token: Int
    let username: String
}

/// 命令式控制 `UITextView` 的桥接句柄（焦点、选区、格式改写）。
@MainActor
final class ChatInputController {
    weak var textView: UITextView?
    /// 正在由格式栏执行程序改写时置真，防止 `UITextViewDelegate` 同步回调误清状态。
    private(set) var isApplyingProgrammaticEdit = false

    var currentText: String { textView?.text ?? "" }

    var currentSelection: NSRange {
        guard let textView else { return NSRange(location: 0, length: 0) }
        return Self.clampedRange(textView.selectedRange, utf16Length: textView.text.utf16.count)
    }

    var isFocused: Bool { textView?.isFirstResponder ?? false }
    var isComposing: Bool { textView?.markedTextRange != nil }

    func attach(_ textView: UITextView) {
        self.textView = textView
    }

    func focus() {
        textView?.becomeFirstResponder()
    }

    func resignFocus() {
        textView?.resignFirstResponder()
    }

    /// 系统粘贴动作。不读取 `UIPasteboard`，由 `UITextView` 自己完成插入。
    @discardableResult
    func pasteFromSystem() -> Bool {
        performStandardEdit(#selector(UIResponder.paste(_:))) { textView in
            textView.paste(nil)
        }
    }

    /// 系统拷贝动作。`selection` 用于 `Aa` 折叠光标后仍作用在保留选区上。
    @discardableResult
    func copyFromSystem(selection: NSRange? = nil) -> Bool {
        performStandardEdit(
            #selector(UIResponder.copy(_:)),
            selection: selection
        ) { textView in
            textView.copy(nil)
        }
    }

    /// 系统剪切动作。`selection` 用于 `Aa` 折叠光标后仍作用在保留选区上。
    @discardableResult
    func cutFromSystem(selection: NSRange? = nil) -> Bool {
        performStandardEdit(
            #selector(UIResponder.cut(_:)),
            selection: selection
        ) { textView in
            textView.cut(nil)
        }
    }

    /// 系统全选动作。格式栏按钮点按时 `canPerformAction(selectAll:)` 可能仍为 false，
    /// 因此在已有文本时直接调用 `selectAll(_:)`。
    @discardableResult
    func selectAllFromSystem() -> Bool {
        guard let textView, textView.markedTextRange == nil else { return false }
        let length = (textView.text as NSString).length
        guard length > 0 else { return false }
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        isApplyingProgrammaticEdit = true
        textView.selectAll(nil)
        if textView.selectedRange.length != length {
            textView.selectedRange = NSRange(location: 0, length: length)
        }
        isApplyingProgrammaticEdit = false
        return textView.selectedRange.length == length
    }

    private func performStandardEdit(
        _ action: Selector,
        selection: NSRange? = nil,
        _ body: (UITextView) -> Void
    ) -> Bool {
        guard let textView, textView.markedTextRange == nil else { return false }
        if !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        let restore = textView.selectedRange
        let shouldRestore = selection != nil
        if let selection {
            textView.selectedRange = Self.clampedRange(selection, utf16Length: textView.text.utf16.count)
        }
        guard textView.canPerformAction(action, withSender: nil) else {
            if shouldRestore {
                textView.selectedRange = restore
            }
            return false
        }
        isApplyingProgrammaticEdit = true
        body(textView)
        isApplyingProgrammaticEdit = false
        if shouldRestore, action == #selector(UIResponder.copy(_:)) {
            textView.selectedRange = restore
        }
        return true
    }

    /// 发送或程序清空时调用。组字保护不能挡住这一步，否则未提交的拼音会留在输入框里，
    /// 下一次 `textViewDidChange` 再把旧字写回绑定。
    func clearComposer() {
        guard let textView else { return }
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }
        if textView.markedTextRange != nil {
            textView.unmarkText()
        }
        if !(textView.text ?? "").isEmpty {
            textView.text = ""
        }
        textView.selectedRange = NSRange(location: 0, length: 0)
    }

    @discardableResult
    func applyEdit(text: String, selection: NSRange, focus: Bool) -> Bool {
        // 组字期间绝不主动 unmarkText() 或覆盖文本，避免强行提交或清掉输入法候选。
        guard let textView, textView.markedTextRange == nil else { return false }
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }

        textView.text = text
        textView.font = .preferredFont(forTextStyle: .body)
        textView.textColor = .label

        let clamped = Self.clampedRange(selection, utf16Length: text.utf16.count)
        if focus, !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = clamped
        textView.scrollRangeToVisible(clamped)
        return true
    }

    @discardableResult
    func setSelection(_ range: NSRange, focus: Bool = false) -> Bool {
        guard let textView, textView.markedTextRange == nil else { return false }
        isApplyingProgrammaticEdit = true
        defer { isApplyingProgrammaticEdit = false }

        let clamped = Self.clampedRange(range, utf16Length: textView.text.utf16.count)
        if focus, !textView.isFirstResponder {
            textView.becomeFirstResponder()
        }
        textView.selectedRange = clamped
        textView.scrollRangeToVisible(clamped)
        return true
    }

    private static func clampedRange(_ range: NSRange, utf16Length: Int) -> NSRange {
        guard range.location != NSNotFound, range.location >= 0 else {
            return NSRange(location: utf16Length, length: 0)
        }
        let loc = min(range.location, utf16Length)
        let len = max(0, min(range.length, utf16Length - loc))
        return NSRange(location: loc, length: len)
    }
}

/// 捕获用户点击输入框本身的手势，用于退出 `Aa` 保留选区态。
final class ComposerUITextView: UITextView {
    var onTouchBegan: (@MainActor () -> Void)?
    /// 硬件 Shift 是否按下。Shift-Return 插入换行，不发送。
    private(set) var shiftHeld = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        onTouchBegan?()
        super.touchesBegan(touches, with: event)
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateShift(presses, held: true)
        super.pressesBegan(presses, with: event)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateShift(presses, held: false)
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        updateShift(presses, held: false)
        super.pressesCancelled(presses, with: event)
    }

    private func updateShift(_ presses: Set<UIPress>, held: Bool) {
        for press in presses {
            guard let key = press.key else { continue }
            if key.modifierFlags.contains(.shift) || key.keyCode == .keyboardLeftShift
                || key.keyCode == .keyboardRightShift {
                shiftHeld = held
            }
        }
    }

    func dismissEditMenu() {
        for case let interaction as UIEditMenuInteraction in interactions {
            interaction.dismissMenu()
        }
    }
}

struct ChatInputTextView: UIViewRepresentable {

    @Binding var text: String

    /// 超过这个行数就在内部滚动，不再长高。
    let maxLines: Int
    /// 可选命令控制器（供内联格式栏读写选区与焦点）。
    var controller: ChatInputController?
    /// 格式栏可见时隐藏系统编辑菜单，避免盖住输入框上方的工具栏。
    var suppressesSystemEditMenu = false
    /// 光标处的 `@query`（无则 nil）。@ 提及自动补全的输入信号。
    var onMentionQueryChange: (String?) -> Void = { _ in }
    /// 待插入的补全（token 变化即把光标处 `@query` 替换成 `@username `）。
    var mentionInsertion: MentionInsertion?
    /// 选区变化回调（仅在非 SwiftUI 更新/非程序改写期间触发）。
    var onSelectionChange: @MainActor (
        _ text: String, _ selection: NSRange, _ isFocused: Bool, _ isComposing: Bool
    ) -> Void = { _, _, _, _ in }
    /// 用户主动编辑文本回调。
    var onUserTextChange: @MainActor (_ text: String, _ selection: NSRange) -> Void = { _, _ in }
    /// 失焦回调。
    var onEndEditing: @MainActor () -> Void = {}
    /// 用户触摸输入框回调。
    var onTouchInEditor: @MainActor () -> Void = {}
    /// 仅 DEBUG 预览使用的静态选区高亮（生产态为 `nil`）。
    var previewHighlightRange: NSRange?
    /// 硬件键盘 Return：能发则发送。软件键盘仍插入换行。
    var onHardwareReturn: () -> Void = {}
    var canSendOnReturn: () -> Bool = { false }

    func makeUIView(context: Context) -> ComposerUITextView {
        let view = ComposerUITextView()
        view.delegate = context.coordinator
        view.font = .preferredFont(forTextStyle: .body)
        view.textColor = .label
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
        view.onTouchBegan = { [weak coordinator = context.coordinator] in
            coordinator?.handleTouchBegan()
        }
        controller?.attach(view)
        return view
    }

    func updateUIView(_ view: ComposerUITextView, context: Context) {
        // Coordinator 持有的是值类型副本，每次更新都要换成最新的
        context.coordinator.parent = self
        controller?.attach(view)

        context.coordinator.isUpdatingFromSwiftUI = true
        defer { context.coordinator.isUpdatingFromSwiftUI = false }

        if suppressesSystemEditMenu || view.selectedRange.length > 0 {
            view.dismissEditMenu()
        }

        // 组字期间不回写，避免打断候选。绑定已被清空时除外：那是发送或程序清空，
        // 不是输入法还在组字。空绑定配上残留 marked text 时，下一次编辑会把旧字写回绑定。
        if text.isEmpty {
            clearComposerText(on: view)
        } else if view.markedTextRange == nil {
            syncText(on: view, coordinator: context.coordinator)
        }

        // 补全插入：token 变化时把光标处 `@query` 换成 `@username `（一次）。
        if let insertion = mentionInsertion,
           insertion.token != context.coordinator.lastInsertionToken {
            context.coordinator.lastInsertionToken = insertion.token
            context.coordinator.applyMention(insertion.username, to: view)
        }
    }

    private func syncText(on view: ComposerUITextView, coordinator: Coordinator) {
        if let highlight = previewHighlightRange,
           !view.isFirstResponder,
           highlight.location != NSNotFound,
           highlight.location >= 0,
           highlight.length > 0,
           highlight.location <= text.utf16.count,
           highlight.length <= text.utf16.count - highlight.location {
            let key = PreviewHighlightKey(text: text, range: highlight)
            guard coordinator.lastPreviewHighlightKey != key else { return }
            coordinator.lastPreviewHighlightKey = key

            let bodyFont = UIFont.preferredFont(forTextStyle: .body)
            let baseAttributes: [NSAttributedString.Key: Any] = [
                .font: bodyFont,
                .foregroundColor: UIColor.label
            ]
            let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
            attributed.addAttribute(
                .backgroundColor,
                value: UIColor.tintColor.withAlphaComponent(0.24),
                range: highlight
            )
            view.attributedText = attributed
            view.selectedRange = highlight
            view.typingAttributes = baseAttributes
            return
        }

        if coordinator.lastPreviewHighlightKey != nil {
            coordinator.lastPreviewHighlightKey = nil
            view.text = text
            view.font = .preferredFont(forTextStyle: .body)
            view.textColor = .label
            return
        }

        if view.text != text {
            view.text = text
        }
    }

    private func clearComposerText(on view: ComposerUITextView) {
        if view.markedTextRange != nil {
            view.unmarkText()
        }
        if !(view.text ?? "").isEmpty {
            view.text = ""
        }
        if view.selectedRange != NSRange(location: 0, length: 0) {
            view.selectedRange = NSRange(location: 0, length: 0)
        }
    }

    /// 由 SwiftUI 带着建议宽度来问高度。内容不超 `maxLines` 时贴合内容，超了就钳住。
    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: ComposerUITextView,
        context: Context
    ) -> CGSize? {
        let font = uiView.font ?? UIFont.preferredFont(forTextStyle: .body)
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

    struct PreviewHighlightKey: Equatable {
        let text: String
        let range: NSRange
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {

        var parent: ChatInputTextView
        /// 上一次应用过的插入 token（防重复应用）。
        var lastInsertionToken = 0
        /// SwiftUI `updateUIView` 期间屏蔽重入 delegate 回调，避免修改 state 告警。
        var isUpdatingFromSwiftUI = false
        var lastPreviewHighlightKey: PreviewHighlightKey?
        /// 上次检测到的光标处 `@query` 的完整 range（含 `@`），插入时据此替换。
        private var mentionRange: NSRange?

        /// `(^|\s)@(query)$` —— 光标前紧邻的 @提及片段（query 为非空白，1–30 长）。
        private static let mentionRegex = try? NSRegularExpression(
            pattern: "(?:^|\\s)@(\\S{1,30})$", options: [])

        init(parent: ChatInputTextView) {
            self.parent = parent
        }

        private var isSuppressingCallbacks: Bool {
            isUpdatingFromSwiftUI || (parent.controller?.isApplyingProgrammaticEdit == true)
        }

        func handleTouchBegan() {
            parent.onTouchInEditor()
        }

        func textView(
            _ textView: UITextView,
            shouldChangeTextIn range: NSRange,
            replacementText text: String
        ) -> Bool {
            let send = ComposerReturnKey.shouldSend(
                replacement: text,
                hasMarkedText: textView.markedTextRange != nil,
                hardwareKeyboard: HardwareKeyboard.isAttached,
                shiftHeld: (textView as? ComposerUITextView)?.shiftHeld == true
            )
            guard send else { return true }
            if parent.canSendOnReturn() {
                parent.onHardwareReturn()
            }
            return false
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !isSuppressingCallbacks else { return }
            let current = textView.text ?? ""
            // ⚠️ 这里**故意不判** `markedTextRange`：
            // 组字中的文本也要同步给绑定，发送键才会即时出现（Telegram 的行为）。
            parent.text = current
            parent.onUserTextChange(current, textView.selectedRange)
            // 内容超过上限后靠内部滚动，光标可能跑到可视区外，主动跟过去
            textView.scrollRangeToVisible(textView.selectedRange)
            reportMention(textView)
            reportSelection(textView)
        }

        func textView(
            _ textView: UITextView,
            editMenuForTextIn range: NSRange,
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            menuForEditing(in: [range])
        }

        @available(iOS 26.0, *)
        func textView(
            _ textView: UITextView,
            editMenuForTextInRanges ranges: [NSValue],
            suggestedActions: [UIMenuElement]
        ) -> UIMenu? {
            menuForEditing(in: ranges.map(\.rangeValue))
        }

        /// 格式栏隐藏且仅有折叠光标时返回 `nil`，让系统菜单提供粘贴。
        /// 有选区或格式栏可见时返回空菜单，避免盖住输入框上方的工具栏。
        private func menuForEditing(in ranges: [NSRange]) -> UIMenu? {
            let hasSelection = ranges.contains { $0.length > 0 }
            if parent.suppressesSystemEditMenu || hasSelection {
                return UIMenu(children: [])
            }
            return nil
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            if parent.suppressesSystemEditMenu || textView.selectedRange.length > 0 {
                (textView as? ComposerUITextView)?.dismissEditMenu()
            }
            guard !isSuppressingCallbacks else { return }
            reportMention(textView)
            reportSelection(textView)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            guard !isSuppressingCallbacks else { return }
            reportSelection(textView)
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            guard !isSuppressingCallbacks else { return }
            parent.onEndEditing()
        }

        private func reportSelection(_ textView: UITextView) {
            let current = textView.text ?? ""
            parent.onSelectionChange(
                current,
                textView.selectedRange,
                textView.isFirstResponder,
                textView.markedTextRange != nil
            )
        }

        // MARK: @ 提及

        /// 计算光标处的 `@query` 并上报（组字中 / 非折叠选区 / 无匹配 → nil）。
        private func reportMention(_ textView: UITextView) {
            // 组字期间不检测（marked text 未定，位置会乱跳）。
            guard textView.markedTextRange == nil else {
                clearMention()
                return
            }
            let sel = textView.selectedRange
            guard sel.length == 0 else { clearMention(); return }
            let ns = (textView.text ?? "") as NSString
            guard sel.location <= ns.length else { clearMention(); return }
            let prefix = ns.substring(to: sel.location)
            guard let regex = Self.mentionRegex,
                  let match = regex.firstMatch(
                    in: prefix, range: NSRange(location: 0, length: (prefix as NSString).length)) else {
                clearMention()
                return
            }
            let queryRange = match.range(at: 1)             // query（不含 @）
            let query = (prefix as NSString).substring(with: queryRange)
            // 完整 @query range（含前导 @）：query 起点前一位就是 @。
            mentionRange = NSRange(location: queryRange.location - 1, length: queryRange.length + 1)
            parent.onMentionQueryChange(query)
        }

        private func clearMention() {
            if mentionRange != nil { mentionRange = nil }
            parent.onMentionQueryChange(nil)
        }

        /// 把光标处的 `@query` 替换成 `@username `，光标落到其后。
        func applyMention(_ username: String, to textView: UITextView) {
            guard !username.isEmpty else { return }
            let ns = (textView.text ?? "") as NSString
            let range = mentionRange ?? textView.selectedRange   // 兜底：无检测则插在光标处
            guard range.location + range.length <= ns.length else { return }
            let insert = "@\(username) "
            let replaced = ns.replacingCharacters(in: range, with: insert)
            textView.text = replaced
            let caret = range.location + (insert as NSString).length
            textView.selectedRange = NSRange(location: caret, length: 0)
            mentionRange = nil
            // 绑定回写放到下一拍，避免「view update 期间改 state」告警。
            let parent = parent
            DispatchQueue.main.async {
                parent.text = replaced
                parent.onMentionQueryChange(nil)
            }
            textView.scrollRangeToVisible(textView.selectedRange)
        }
    }
}
