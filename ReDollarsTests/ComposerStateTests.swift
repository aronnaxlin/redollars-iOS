import Foundation
import SwiftUI
import Testing
import UIKit
@testable import ReDollars

@MainActor
@Suite("输入栏格式状态与布局设置")
struct ComposerStateTests {

    // MARK: - ComposerFormatterState 状态机

    @Test("选区自动展开内联栏、叠加高亮切换、折叠后收起")
    func selectionOpensTogglesStacksAndCloses() throws {
        let state = ComposerFormatterState()
        var text = "你好世界"

        state.handleSelectionChange(
            text: text,
            selection: NSRange(location: 0, length: 2),
            isFocused: true,
            isComposing: false
        )
        #expect(state.isVisible)
        #expect(state.activeTags.isEmpty)

        // 叠加下划线
        let underline = try #require(
            state.applyFormat(.underline, text: text, liveSelection: NSRange(location: 0, length: 2))
        )
        text = underline.text
        #expect(text == "[u]你好[/u]世界")
        #expect(underline.editorSelection == NSRange(location: 3, length: 2))
        #expect(state.activeTags == [.underline])
        #expect(state.isVisible)

        // 继续叠加加粗
        let bold = try #require(
            state.applyFormat(.bold, text: text, liveSelection: underline.editorSelection)
        )
        text = bold.text
        #expect(text == "[u][b]你好[/b][/u]世界")
        #expect(bold.editorSelection == NSRange(location: 6, length: 2))
        #expect(state.activeTags == [.underline, .bold])

        // 再次点击下划线取消 [u]
        let removeUnderline = try #require(
            state.applyFormat(.underline, text: text, liveSelection: bold.editorSelection)
        )
        text = removeUnderline.text
        #expect(text == "[b]你好[/b]世界")
        #expect(state.activeTags == [.bold])

        // 折叠选区自动收起
        state.handleSelectionChange(
            text: text,
            selection: NSRange(location: text.utf16.count, length: 0),
            isFocused: true,
            isComposing: false
        )
        #expect(!state.isVisible)
        #expect(state.activeTags.isEmpty)
    }

    @Test("中文输入法组字期间不误展开格式栏")
    func ignoresSelectionChangesDuringIMEComposition() {
        let state = ComposerFormatterState()
        state.handleSelectionChange(
            text: "ni hao",
            selection: NSRange(location: 0, length: 6),
            isFocused: true,
            isComposing: true
        )
        #expect(!state.isVisible)
    }

    @Test("组字期间 Aa、格式按钮与链接操作均安全忽略不破坏状态")
    func ignoresFormatterActionsDuringIMEComposition() {
        let closedState = ComposerFormatterState()
        let text = "nihao"
        let range = NSRange(location: 0, length: 5)

        #expect(closedState.toggleManualMode(text: text, liveSelection: range, isComposing: true) == nil)
        #expect(!closedState.isVisible)
        #expect(!closedState.isManualOpen)
        #expect(closedState.applyFormat(.bold, text: text, liveSelection: range, isComposing: true) == nil)
        #expect(!closedState.enterLinkMode(text: text, liveSelection: range, isComposing: true))
        closedState.linkURL = "https://bgm.tv"
        #expect(closedState.confirmLink(text: text, liveSelection: range, isComposing: true) == nil)

        // 已处于手动模式时开始组字，各项操作也不得改写状态
        let openState = ComposerFormatterState()
        #expect(openState.toggleManualMode(text: text, liveSelection: range) == .focusAndCollapse(to: 5))
        #expect(openState.isVisible)
        #expect(openState.isManualOpen)
        #expect(openState.savedSelection == range)

        #expect(
            openState.toggleManualMode(
                text: text,
                liveSelection: NSRange(location: 5, length: 0),
                isComposing: true
            ) == nil
        )
        #expect(openState.isVisible)
        #expect(openState.isManualOpen)
        #expect(
            openState.applyFormat(
                .bold,
                text: text,
                liveSelection: NSRange(location: 5, length: 0),
                isComposing: true
            ) == nil
        )
        #expect(
            !openState.enterLinkMode(
                text: text,
                liveSelection: NSRange(location: 5, length: 0),
                isComposing: true
            )
        )
        #expect(openState.savedSelection == range)

        // 已处于链接模式时组字，确认链接同样安全返回 nil 且不关闭链接栏
        #expect(openState.enterLinkMode(text: text, liveSelection: range))
        openState.linkURL = "https://bgm.tv"
        #expect(openState.confirmLink(text: text, liveSelection: range, isComposing: true) == nil)
        #expect(openState.isLinkMode)
        #expect(openState.isVisible)
    }

    @Test("Aa 手动模式有选区时折叠光标收系统菜单但保留选区继续叠加格式")
    func manualModePreservesSelectionWhileCollapsingCaret() throws {
        let state = ComposerFormatterState()
        var text = "Test"

        state.handleSelectionChange(
            text: text,
            selection: NSRange(location: 0, length: 4),
            isFocused: true,
            isComposing: false
        )

        let toggleEffect = state.toggleManualMode(text: text, liveSelection: NSRange(location: 0, length: 4))
        #expect(toggleEffect == .focusAndCollapse(to: 4))
        #expect(state.isVisible)
        #expect(state.isManualOpen)
        #expect(state.isPreservingManualSelection)

        // 即使编辑器选区已折叠到 4，点击格式按钮仍作用在保留选区上
        let underlined = try #require(
            state.applyFormat(.underline, text: text, liveSelection: NSRange(location: 4, length: 0))
        )
        text = underlined.text
        #expect(text == "[u]Test[/u]")
        #expect(underlined.editorSelection == NSRange(location: 7, length: 0))
        #expect(state.activeTags == [.underline])

        let stacked = try #require(
            state.applyFormat(.bold, text: text, liveSelection: underlined.editorSelection)
        )
        text = stacked.text
        #expect(text == "[u][b]Test[/b][/u]")
        #expect(state.activeTags == [.underline, .bold])

        // 再次点击 Aa 收起工具栏
        let closeEffect = state.toggleManualMode(text: text, liveSelection: stacked.editorSelection)
        #expect(closeEffect == .focusEditor)
        #expect(!state.isVisible)
        #expect(!state.isManualOpen)
    }

    @Test("Aa 手动模式无选区时在光标处插入空标签并置光标于内部")
    func manualModeInsertsEmptyTagAtCollapsedCaret() throws {
        let state = ComposerFormatterState()
        let text = "hello "

        let openEffect = state.toggleManualMode(text: text, liveSelection: NSRange(location: 6, length: 0))
        #expect(openEffect == .focusEditor)
        #expect(state.isVisible)
        #expect(state.isManualOpen)

        let inserted = try #require(
            state.applyFormat(.code, text: text, liveSelection: NSRange(location: 6, length: 0))
        )
        #expect(inserted.text == "hello [code][/code]")
        #expect(inserted.editorSelection == NSRange(location: 12, length: 0))
        #expect(state.activeTags.isEmpty)
    }

    @Test("链接模式切换焦点不误收起，返回恢复选区，确认插入并折叠至末尾")
    func linkModeHandlesBlurCancelAndConfirm() throws {
        let state = ComposerFormatterState()
        let text = "点这里打开"
        let range = NSRange(location: 1, length: 2)

        state.handleSelectionChange(text: text, selection: range, isFocused: true, isComposing: false)
        #expect(state.enterLinkMode(text: text, liveSelection: range))
        #expect(state.isLinkMode)

        // 主输入框失焦（焦点迁至 URL 输入框）不应收起格式栏
        state.handleEditorBlur()
        #expect(state.isVisible)
        #expect(state.isLinkMode)

        // 点返回应退出链接模式并给出原选区以便恢复
        let restored = state.cancelLinkMode(currentText: text)
        #expect(restored == range)
        #expect(!state.isLinkMode)
        #expect(state.isVisible)

        // 再次进入链接模式并确认
        #expect(state.enterLinkMode(text: text, liveSelection: range))
        state.linkURL = " https://bgm.tv "
        let applied = try #require(state.confirmLink(text: text, liveSelection: NSRange(location: 0, length: 0)))
        #expect(applied.text == "点[url=https://bgm.tv]这里[/url]打开")
        #expect(applied.editorSelection == NSRange(location: 29, length: 0))
        #expect(!state.isVisible)
        #expect(!state.isLinkMode)
    }

    @Test("Aa 手动模式下无选区插入链接时以 URL 作为链接文案")
    func linkModeInsertsURLAsLabelWhenCollapsedInManualMode() throws {
        let state = ComposerFormatterState()
        let text = "看看 "
        let caret = NSRange(location: 3, length: 0)

        _ = state.toggleManualMode(text: text, liveSelection: caret)
        #expect(state.enterLinkMode(text: text, liveSelection: caret))
        state.linkURL = "https://bgm.tv"

        let applied = try #require(state.confirmLink(text: text, liveSelection: caret))
        #expect(applied.text == "看看 [url=https://bgm.tv]https://bgm.tv[/url]")
        #expect(applied.editorSelection == NSRange(location: 43, length: 0))
        #expect(!state.isVisible)
    }

    @Test("程序改写文本（发送清空或恢复同长草稿）后旧 Aa 选区作废")
    func programmaticTextRewriteInvalidatesPreservedSelection() throws {
        let state = ComposerFormatterState()
        var text = "hello abc"

        _ = state.toggleManualMode(text: text, liveSelection: NSRange(location: 6, length: 3))
        let bold = try #require(
            state.applyFormat(.bold, text: text, liveSelection: NSRange(location: 9, length: 0))
        )
        text = bold.text
        #expect(text == "hello [b]abc[/b]")

        // 发送后清空为 ""
        text = ""
        state.handleProgrammaticTextChange(newText: text)
        #expect(state.isVisible)

        let italic = try #require(
            state.applyFormat(.italic, text: text, liveSelection: NSRange(location: 0, length: 0))
        )
        #expect(italic.text == "[i][/i]")
        #expect(italic.editorSelection == NSRange(location: 3, length: 0))

        // 改写为与原带标签文本相同长度的不同内容，旧选区同样不可复用
        let sameLength = String(repeating: "z", count: bold.text.utf16.count)
        state.handleProgrammaticTextChange(newText: sameLength)
        let caretEnd = NSRange(location: sameLength.utf16.count, length: 0)
        let inserted = try #require(state.applyFormat(.bold, text: sameLength, liveSelection: caretEnd))
        #expect(inserted.text == "\(sameLength)[b][/b]")
        #expect(inserted.editorSelection == NSRange(location: sameLength.utf16.count + 3, length: 0))
    }

    // MARK: - ChatInputController 与真实 UITextView 集成

    @Test("ChatInputController 同步 Unicode 文本与 UTF-16 选区并安全钳位")
    func inputControllerAppliesUnicodeEditAndClampsRange() {
        let controller = ChatInputController()
        let textView = ComposerUITextView()
        controller.attach(textView)

        let formatted = "前😀[mask][b]剧透[/b][/mask]🎉后"
        let range = (formatted as NSString).range(of: "剧透")
        controller.applyEdit(text: formatted, selection: range, focus: false)

        #expect(textView.text == formatted)
        #expect(controller.currentSelection == range)
        #expect(!controller.isApplyingProgrammaticEdit)

        controller.setSelection(NSRange(location: 999, length: 50), focus: false)
        #expect(controller.currentSelection == NSRange(location: formatted.utf16.count, length: 0))
    }

    @Test("ChatInputController 组字期间不调用 unmarkText 或覆盖候选，且保留实时同步发送键文本")
    func inputControllerProtectsMarkedTextWhileSyncingDraft() throws {
        let controller = ChatInputController()
        let textView = ComposerUITextView()
        controller.attach(textView)

        var syncedDraft = ""
        let binding = Binding(get: { syncedDraft }, set: { syncedDraft = $0 })
        let inputView = ChatInputTextView(text: binding, maxLines: 5, controller: controller)
        let coordinator = inputView.makeCoordinator()
        textView.delegate = coordinator

        textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        try #require(textView.markedTextRange != nil)
        #expect(controller.isComposing)

        // 实时同步 marked text，保证发送键在组字期间即可点亮
        coordinator.textViewDidChange(textView)
        #expect(syncedDraft == "nihao")

        // applyEdit 与 setSelection 均须安全拒绝，不得 unmarkText 或覆盖候选
        let editApplied = controller.applyEdit(
            text: "[b]nihao[/b]",
            selection: NSRange(location: 3, length: 5),
            focus: false
        )
        #expect(!editApplied)
        #expect(textView.markedTextRange != nil)
        #expect(textView.text == "nihao")

        let selectionApplied = controller.setSelection(NSRange(location: 0, length: 0), focus: false)
        #expect(!selectionApplied)
        #expect(textView.markedTextRange != nil)

        // 提交候选后恢复正常改写
        textView.unmarkText()
        #expect(!controller.isComposing)
        let committedEdit = controller.applyEdit(
            text: "[b]nihao[/b]",
            selection: NSRange(location: 3, length: 5),
            focus: false
        )
        #expect(committedEdit)
        #expect(textView.text == "[b]nihao[/b]")
        #expect(controller.currentSelection == NSRange(location: 3, length: 5))
    }

    @Test("格式栏隐藏时折叠光标保留系统编辑菜单，便于粘贴")
    func collapsedCaretKeepsSystemEditMenuWhenFormatterHidden() throws {
        let textView = ComposerUITextView()
        textView.text = "选中文字"
        let caret = NSRange(location: 2, length: 0)
        textView.selectedRange = caret

        var input = ChatInputTextView(text: .constant("选中文字"), maxLines: 5)
        input.suppressesSystemEditMenu = false
        let coordinator = input.makeCoordinator()
        coordinator.parent = input
        let actions = [UIAction(title: "粘贴") { _ in }]

        #expect(coordinator.textView(textView, editMenuForTextIn: caret, suggestedActions: actions) == nil)
        #expect(textView.selectedRange == caret)

        UIPasteboard.general.string = "可贴上的文字"
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        textView.becomeFirstResponder()
        #expect(textView.canPerformAction(#selector(UIResponder.paste(_:)), withSender: nil))
        window.isHidden = true
    }

    @Test("有选区或格式栏可见时隐藏系统编辑菜单并保留选区")
    func inputSuppressesEditMenuWithoutClearingSelection() throws {
        let textView = ComposerUITextView()
        textView.text = "选中文字"
        let selection = NSRange(location: 0, length: 2)
        textView.selectedRange = selection

        var input = ChatInputTextView(text: .constant("选中文字"), maxLines: 5)
        input.suppressesSystemEditMenu = false
        let coordinator = input.makeCoordinator()
        coordinator.parent = input
        let actions = [UIAction(title: "拷贝") { _ in }]
        let menu = try #require(
            coordinator.textView(textView, editMenuForTextIn: selection, suggestedActions: actions)
        )
        #expect(menu.children.isEmpty)
        #expect(textView.selectedRange == selection)

        let caret = NSRange(location: 2, length: 0)
        textView.selectedRange = caret
        coordinator.parent.suppressesSystemEditMenu = true
        let caretMenu = try #require(
            coordinator.textView(textView, editMenuForTextIn: caret, suggestedActions: actions)
        )
        #expect(caretMenu.children.isEmpty)
        #expect(textView.selectedRange == caret)

        if #available(iOS 26.0, *) {
            coordinator.parent.suppressesSystemEditMenu = false
            #expect(
                coordinator.textView(
                    textView,
                    editMenuForTextInRanges: [NSValue(range: caret)],
                    suggestedActions: actions
                ) == nil
            )
            let selectedMenu = try #require(
                coordinator.textView(
                    textView,
                    editMenuForTextInRanges: [NSValue(range: selection)],
                    suggestedActions: actions
                )
            )
            #expect(selectedMenu.children.isEmpty)
        }
    }

    @Test("格式栏系统编辑动作可拷贝保留选区且不读取剪贴板内容做插入")
    func formatBarUsesSystemCopyAndPasteActions() throws {
        let controller = ChatInputController()
        let textView = ComposerUITextView()
        textView.text = "hello world"
        controller.attach(textView)
        textView.becomeFirstResponder()

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        textView.becomeFirstResponder()

        let word = NSRange(location: 0, length: 5)
        textView.selectedRange = NSRange(location: 11, length: 0)
        #expect(controller.copyFromSystem(selection: word))
        #expect(textView.selectedRange == NSRange(location: 11, length: 0))
        #expect(UIPasteboard.general.string == "hello")

        // 单元测试里的程序化 paste(_:) 不算用户点按，系统可能拒绝插入；
        // 这里只确认动作可调用。真正粘贴由模拟器点按验收。
        _ = controller.pasteFromSystem()
        #expect(controller.selectAllFromSystem())
        #expect(textView.selectedRange == NSRange(location: 0, length: (textView.text as NSString).length))
        window.isHidden = true
    }

    @Test("清空绑定后，即使输入框仍是第一响应者或带着未提交组字，视图也必须跟着清空")
    func clearingBindingClearsFirstResponderAndMarkedText() throws {
        let model = ComposerClearProbeModel(text: "HelloClear133")
        let host = UIHostingController(rootView: ComposerClearProbe(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let textView = try #require(Self.findTextView(in: host.view))
        model.controller.attach(textView)
        #expect(textView.becomeFirstResponder())
        #expect(textView.isFirstResponder)
        #expect(textView.text == "HelloClear133")

        model.text = ""
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        #expect(textView.text == "")
        #expect(model.text == "")

        textView.text = ""
        textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        try #require(textView.markedTextRange != nil)
        #expect(textView.text == "nihao")
        model.text = "nihao"

        // 发送路径先清 UITextView，再清绑定。只清绑定会被组字残留的 didChange 写回。
        model.controller.clearComposer()
        model.text = ""
        let cleared = Self.waitUntil(timeout: 1) {
            host.view.layoutIfNeeded()
            return textView.markedTextRange == nil && (textView.text ?? "").isEmpty && model.text.isEmpty
        }
        #expect(cleared)
        #expect(textView.markedTextRange == nil)
        #expect(textView.text == "")
        #expect(model.text == "")

        // 组字残留若写回绑定，发送后的输入框会重新出现旧文字。
        textView.delegate?.textViewDidChange?(textView)
        #expect(model.text == "")
        window.isHidden = true
    }

    @Test("发送后残留组字会让后续编辑反复回写；先清视图再清绑定则不会")
    func leftoverMarkedTextCausesRepeatedWriteback() throws {
        let model = ComposerClearProbeModel(text: "nihao")
        let host = UIHostingController(rootView: ComposerClearProbe(model: model))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 120))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.layoutIfNeeded()

        let textView = try #require(Self.findTextView(in: host.view))
        model.controller.attach(textView)
        #expect(textView.becomeFirstResponder())
        textView.text = ""
        textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        try #require(textView.markedTextRange != nil)
        model.text = "nihao"

        // 只清绑定也必须丢掉组字，否则下一次编辑会把旧字写回，输入框跟着反复布局。
        model.text = ""
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        textView.delegate?.textViewDidChange?(textView)
        let writeback = model.text
        #expect(textView.markedTextRange == nil)
        #expect(textView.text == "")
        #expect(writeback == "")

        for index in 0..<20 {
            textView.text = "a\(index)"
            textView.delegate?.textViewDidChange?(textView)
            host.view.layoutIfNeeded()
        }
        #expect(model.text == "a19")
        window.isHidden = true
    }

    @Test("clearComposer 能丢掉未提交组字并清空输入框")
    func clearComposerDropsMarkedText() throws {
        let controller = ChatInputController()
        let textView = ComposerUITextView()
        controller.attach(textView)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 80))
        window.addSubview(textView)
        window.makeKeyAndVisible()
        #expect(textView.becomeFirstResponder())

        textView.setMarkedText("nihao", selectedRange: NSRange(location: 5, length: 0))
        try #require(textView.markedTextRange != nil)
        #expect(textView.text == "nihao")

        controller.clearComposer()
        #expect(textView.markedTextRange == nil)
        #expect(textView.text == "")
        window.isHidden = true
    }

    private static func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        return condition()
    }

    private static func findTextView(in view: UIView) -> UITextView? {
        if let textView = view as? UITextView { return textView }
        for child in view.subviews {
            if let found = findTextView(in: child) { return found }
        }
        return nil
    }

    // MARK: - 本机布局设置

    @Test("输入栏布局设置默认为双行并归一化非法值")
    func composerLayoutModeDefaultsAndNormalizes() {
        #expect(ComposerLayoutMode.allCases == [.double, .single])
        #expect(ComposerLayoutMode.allCases.map(\.title) == ["双行", "单行"])
        #expect(ComposerLayoutMode.defaultMode == .double)
        #expect(ComposerLayoutMode.resolve(nil) == .double)
        #expect(ComposerLayoutMode.resolve("single") == .single)
        #expect(ComposerLayoutMode.resolve("double") == .double)
        #expect(ComposerLayoutMode.resolve("invalid") == .double)
    }

    // MARK: - DEBUG 预览入口参数与状态

    #if DEBUG
    @Test("解析 -ComposerPreview 启动参数并构建格式化预览高亮态")
    func previewLaunchParsingAndFormattedState() throws {
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars"]) == nil)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview"]) == nil)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview", "unknown"]) == nil)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview", "idle"]) == .idle)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview", "formatted"]) == .formatted)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview", "LINK"]) == .link)
        #expect(ComposerPreviewLaunch.parse(arguments: ["ReDollars", "-ComposerPreview=formatted"]) == .formatted)

        let sample = ComposerPreviewLaunch.formattedSampleText
        let selection = ComposerPreviewLaunch.formattedSampleSelection()
        #expect((sample as NSString).substring(with: selection) == "剧透")

        let state = ComposerFormatterState()
        state.configurePreview(text: sample, selection: selection, manualOpen: true)
        #expect(state.isVisible)
        #expect(state.isManualOpen)
        #expect(!state.isLinkMode)
        #expect(state.activeTags == [.mask, .bold])
        #expect(state.previewHighlightRange == selection)

        // 预览态下直接点 B 仍复用真实格式化逻辑取消加粗
        let toggled = try #require(state.applyFormat(.bold, text: sample, liveSelection: selection))
        #expect(toggled.text == "这句话里有[mask]剧透[/mask]内容")
        #expect(state.activeTags == [.mask])
        #expect(state.previewHighlightRange == (toggled.text as NSString).range(of: "剧透"))

        // 链接预览态不叠加主输入框蓝色高亮，直接展示 URL 输入栏
        let linkState = ComposerFormatterState()
        linkState.configurePreview(
            text: sample,
            selection: selection,
            manualOpen: true,
            linkURL: ComposerPreviewLaunch.sampleLinkURL
        )
        #expect(linkState.isVisible)
        #expect(linkState.isLinkMode)
        #expect(linkState.linkURL == ComposerPreviewLaunch.sampleLinkURL)
        #expect(linkState.previewHighlightRange == nil)
    }
    #endif
}

@MainActor
@Observable
private final class ComposerClearProbeModel {
    var text: String
    let controller = ChatInputController()
    init(text: String) { self.text = text }
}

private struct ComposerClearProbe: View {
    @Bindable var model: ComposerClearProbeModel

    var body: some View {
        ChatInputTextView(text: $model.text, maxLines: 5, controller: model.controller)
            .frame(width: 280, height: 44)
    }
}
