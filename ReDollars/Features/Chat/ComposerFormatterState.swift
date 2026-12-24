import Foundation
import Observation

/// 切换 `Aa` 手动格式模式后，输入框应执行的焦点与光标动作。
enum ComposerManualToggleEffect: Equatable, Sendable {
    /// 先聚焦并将选区折叠到指定 UTF-16 位置，收起系统拷贝/剪切菜单，同时保留逻辑选区。
    case focusAndCollapse(to: Int)
    /// 仅聚焦输入框（打开或关闭手动模式）。
    case focusEditor
}

/// 执行格式化或插入链接后，输入框应同步的新文本与 UTF-16 选区。
struct ComposerFormatEditEffect: Equatable, Sendable {
    let text: String
    let editorSelection: NSRange
}

/// 内联 BBCode 格式栏的纯状态机（与 UIKit 解耦，可直接单元测试）。
///
/// 行为对照 preact PR #13 `TextFormatter.tsx` 并适配原生 iOS：
/// - 选中非空文本时自动展开，折叠选区或失焦时收起（软键盘弹出不收起）；
/// - `Aa` 手动模式：有选区时折叠光标以收起系统拷贝/剪切菜单但保留逻辑选区继续叠加格式，
///   无选区时在光标处插入空标签并将光标停在标签中间；
/// - 发送、恢复草稿、编辑切入等程序改写文本后自动作废旧选区；
/// - 链接模式切换焦点至 URL 输入框时不误收起，返回时恢复原选区。
@MainActor
@Observable
final class ComposerFormatterState {

    private(set) var isVisible = false {
        didSet { syncPresentedRow() }
    }
    private(set) var isManualOpen = false
    private(set) var isLinkMode = false {
        didSet { syncPresentedRow() }
    }
    /// 面板上画的是链接行还是格式按钮。只在可见时跟随 `isLinkMode`，
    /// 从链接行直接收起时画面保持链接行淡出，不会中途换成另一排按钮。
    private(set) var showsLinkRow = false
    private(set) var activeTags: Set<BBCodeFormatTag> = []
    var linkURL = ""

    private(set) var savedSelection: NSRange?
    private(set) var savedText: String?
    private(set) var isPreservingManualSelection = false

    /// 仅用于 DEBUG 预览截图的无焦点选区高亮，生产态恒为 `nil`。
    private(set) var previewHighlightRange: NSRange?

    // MARK: - 编辑器事件

    func handleSelectionChange(
        text: String,
        selection: NSRange,
        isFocused: Bool,
        isComposing: Bool
    ) {
        if isLinkMode {
            if isFocused {
                isLinkMode = false
                linkURL = ""
            } else {
                return
            }
        }

        if isComposing { return }

        guard isFocused else {
            if previewHighlightRange == nil {
                hide()
            }
            return
        }

        previewHighlightRange = nil

        if isValidNonEmpty(selection, in: text) {
            isPreservingManualSelection = false
            save(selection: selection, text: text)
            activeTags = BBCodeFormatter.wrappingTags(in: text, selection: selection)
            isVisible = true
            return
        }

        if isManualOpen {
            if isPreservingManualSelection {
                if validSavedSelection(for: text) == nil {
                    isPreservingManualSelection = false
                    save(selection: clampedCollapsed(selection, in: text), text: text)
                    activeTags = []
                }
            } else {
                save(selection: clampedCollapsed(selection, in: text), text: text)
                activeTags = []
            }
            isVisible = true
            return
        }

        hide()
    }

    func handleUserTextInput(text: String, selection: NSRange) {
        isPreservingManualSelection = false
        previewHighlightRange = nil
        if isManualOpen {
            let clamped = clampedSelection(selection, in: text)
            save(selection: clamped, text: text)
            activeTags = clamped.length > 0
                ? BBCodeFormatter.wrappingTags(in: text, selection: clamped)
                : []
        }
    }

    func handleEditorTouch() {
        isPreservingManualSelection = false
        previewHighlightRange = nil
    }

    func handleEditorBlur() {
        if isLinkMode { return }
        if previewHighlightRange != nil { return }
        hide()
    }

    /// 输入框内容被程序改写（发送清空、恢复草稿、进入编辑、插入表情/附件/提及）后，
    /// 作废旧选区，防止格式误套到新文本上。
    func handleProgrammaticTextChange(newText: String) {
        guard savedText != newText else { return }
        savedSelection = nil
        savedText = nil
        isPreservingManualSelection = false
        previewHighlightRange = nil
        activeTags = []
        if !isManualOpen {
            isVisible = false
        }
        if isLinkMode {
            isLinkMode = false
            linkURL = ""
        }
    }

    // MARK: - 工具栏交互

    func toggleManualMode(
        text: String,
        liveSelection: NSRange,
        isComposing: Bool = false
    ) -> ComposerManualToggleEffect? {
        guard !isComposing else { return nil }
        let clampedLive = clampedSelection(liveSelection, in: text)

        if clampedLive.length > 0 {
            save(selection: clampedLive, text: text)
            isPreservingManualSelection = true
            previewHighlightRange = nil
            activeTags = BBCodeFormatter.wrappingTags(in: text, selection: clampedLive)
            isManualOpen = true
            isLinkMode = false
            linkURL = ""
            isVisible = true
            return .focusAndCollapse(to: clampedLive.location + clampedLive.length)
        }

        if isManualOpen {
            hide()
            return .focusEditor
        }

        save(selection: clampedLive, text: text)
        isPreservingManualSelection = false
        previewHighlightRange = nil
        activeTags = []
        isManualOpen = true
        isLinkMode = false
        linkURL = ""
        isVisible = true
        return .focusEditor
    }

    func applyFormat(
        _ tag: BBCodeFormatTag,
        text: String,
        liveSelection: NSRange,
        isComposing: Bool = false
    ) -> ComposerFormatEditEffect? {
        guard !isComposing else { return nil }
        let activeSelection = resolveActiveSelection(text: text, liveSelection: liveSelection)

        if let range = activeSelection, range.length > 0 {
            guard let result = BBCodeFormatter.toggleTag(tag, in: text, selection: range) else {
                return nil
            }

            save(selection: result.selection, text: result.text)
            activeTags = BBCodeFormatter.wrappingTags(in: result.text, selection: result.selection)

            if previewHighlightRange != nil {
                previewHighlightRange = result.selection
            }

            let editorSelection: NSRange
            if isManualOpen, previewHighlightRange == nil {
                isPreservingManualSelection = true
                editorSelection = NSRange(
                    location: result.selection.location + result.selection.length,
                    length: 0
                )
            } else {
                editorSelection = result.selection
            }

            return ComposerFormatEditEffect(text: result.text, editorSelection: editorSelection)
        }

        guard isManualOpen else { return nil }
        let caret = activeSelection?.location ?? clampedSelection(liveSelection, in: text).location
        guard let result = BBCodeFormatter.insertEmptyTag(tag, in: text, at: caret) else {
            return nil
        }

        isPreservingManualSelection = false
        previewHighlightRange = nil
        save(selection: result.selection, text: result.text)
        activeTags = []
        return ComposerFormatEditEffect(text: result.text, editorSelection: result.selection)
    }

    func enterLinkMode(
        text: String,
        liveSelection: NSRange,
        isComposing: Bool = false
    ) -> Bool {
        guard !isComposing else { return false }
        guard let candidate = resolveActiveSelection(text: text, liveSelection: liveSelection) else {
            return false
        }
        guard isManualOpen || candidate.length > 0 else {
            return false
        }

        previewHighlightRange = nil
        save(selection: candidate, text: text)
        isLinkMode = true
        isVisible = true
        return true
    }

    /// 取消链接输入，返回应恢复到主输入框的选区（若文本未被改写）。
    func cancelLinkMode(currentText: String) -> NSRange? {
        isLinkMode = false
        linkURL = ""
        return validSavedSelection(for: currentText)
    }

    /// 确认插入 `[url=...]...[/url]`。URL 为空时退出链接模式并返回 `nil`。
    func confirmLink(
        text: String,
        liveSelection: NSRange,
        isComposing: Bool = false
    ) -> ComposerFormatEditEffect? {
        guard !isComposing else { return nil }
        let trimmed = linkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            isLinkMode = false
            linkURL = ""
            return nil
        }

        let target = validSavedSelection(for: text)
            ?? resolveActiveSelection(text: text, liveSelection: liveSelection)
        guard let target,
              let result = BBCodeFormatter.applyLink(
                url: trimmed,
                in: text,
                selection: target,
                collapseToEnd: true,
                allowEmptySelection: isManualOpen
              ) else {
            isLinkMode = false
            linkURL = ""
            return nil
        }

        hide()
        return ComposerFormatEditEffect(text: result.text, editorSelection: result.selection)
    }

    func hide() {
        isVisible = false
        isManualOpen = false
        isLinkMode = false
        linkURL = ""
        activeTags = []
        savedSelection = nil
        savedText = nil
        isPreservingManualSelection = false
        previewHighlightRange = nil
    }

    func clearPreviewHighlight() {
        previewHighlightRange = nil
    }

    /// 配置静态/交互预览态（复用真实 `BBCodeFormatter.wrappingTags` 计算按钮高亮）。
    func configurePreview(
        text: String,
        selection: NSRange,
        manualOpen: Bool = true,
        linkURL: String? = nil
    ) {
        let clamped = clampedSelection(selection, in: text)
        save(selection: clamped, text: text)
        activeTags = BBCodeFormatter.wrappingTags(in: text, selection: clamped)
        isManualOpen = manualOpen
        isPreservingManualSelection = manualOpen && clamped.length > 0
        isVisible = true
        previewHighlightRange = (linkURL == nil && clamped.length > 0) ? clamped : nil
        if let linkURL {
            self.linkURL = linkURL
            isLinkMode = true
        } else {
            self.linkURL = ""
            isLinkMode = false
        }
    }

    // MARK: - 内部工具

    private func syncPresentedRow() {
        if isVisible, showsLinkRow != isLinkMode { showsLinkRow = isLinkMode }
    }

    private func save(selection: NSRange?, text: String) {
        savedSelection = selection
        savedText = selection != nil ? text : nil
    }

    private func validSavedSelection(for text: String) -> NSRange? {
        let total = text.utf16.count
        guard let saved = savedSelection,
              savedText == text,
              saved.location != NSNotFound,
              saved.location >= 0,
              saved.length >= 0,
              saved.location <= total,
              saved.length <= total - saved.location else {
            savedSelection = nil
            savedText = nil
            isPreservingManualSelection = false
            return nil
        }
        return saved
    }

    private func resolveActiveSelection(text: String, liveSelection: NSRange) -> NSRange? {
        if isValidNonEmpty(liveSelection, in: text) {
            return liveSelection
        }
        if let saved = validSavedSelection(for: text) {
            return saved
        }
        if isManualOpen {
            return clampedSelection(liveSelection, in: text)
        }
        return nil
    }

    private func isValidNonEmpty(_ range: NSRange, in text: String) -> Bool {
        let total = text.utf16.count
        return range.location != NSNotFound
            && range.location >= 0
            && range.length > 0
            && range.location <= total
            && range.length <= total - range.location
    }

    private func clampedSelection(_ range: NSRange, in text: String) -> NSRange {
        let total = text.utf16.count
        guard range.location != NSNotFound, range.location >= 0 else {
            return NSRange(location: total, length: 0)
        }
        let loc = min(range.location, total)
        let len = max(0, min(range.length, total - loc))
        return NSRange(location: loc, length: len)
    }

    private func clampedCollapsed(_ range: NSRange, in text: String) -> NSRange {
        let clamped = clampedSelection(range, in: text)
        return NSRange(location: clamped.location + clamped.length, length: 0)
    }
}
