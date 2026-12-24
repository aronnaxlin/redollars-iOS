import Combine
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 聊天浮动输入栏。
///
/// ⚠️ **必须是独立的 View struct，不能写成 `ChatScreen` 的计算属性。**
/// 消息列表每来一条新消息都会重算 `ChatScreen.body`；作为计算属性时输入栏
/// 被裹在同一次求值里跟着重建，正在输入的文字随时可能被打断。
/// 独立 struct 让 SwiftUI 能在入参未变时整体跳过它 —— 这也是正规 IM
/// （微信 / Telegram / iMessage）把输入栏做成独立组件的原因。
///
/// 布局支持两种本机模式（`ComposerLayoutMode`）：
/// - **双行（默认）**：第一行输入框 + 发送，第二行表情 / 媒体 / 语音 / 文件 / `Aa`，
///   内联格式栏展开在输入卡片顶部，卡片只向上长；
/// - **单行**：经典 `+` 菜单 + 胶囊输入栏，内联格式栏浮动在输入栏上方，菜单内提供「文本格式」入口。
struct ChatComposer: View {

    @Binding var text: String
    /// 表情面板开关。与键盘互斥：开面板收键盘、键盘弹出收面板（对照 Android Composer）。
    /// **状态归 ChatScreen**：列表下拖收起（像键盘）需要滚动回调能改它。
    @Binding var showSmilies: Bool
    /// 上一条还在发。只挡住再次发送和附件，**不锁输入框**：发送要等网站发帖返回，
    /// 弱网下是好几秒，锁住就等于点了没反应。
    let isSending: Bool
    /// 图片上传用的后端 Bearer JWT（来自 rymk-auth 授权）。未授权时图片上传会被服务器拒。
    let uploadToken: String?
    /// 正在回复的消息（非 nil 时输入栏上方显示引用条）。
    let replyTarget: MessageDTO?
    /// 是否处于编辑态（草稿已预填原文，发送即改）。
    let isEditing: Bool
    let onCancelReply: () -> Void
    let onCancelEdit: () -> Void
    /// 内容变化时通知（驱动 typing_start，store 内部去抖/自动 stop）。
    let onTyping: () -> Void
    let onSend: (String) -> Void
    /// @ 提及自动补全：候选列表（store 搜索结果）。
    let mentionCandidates: [UserSearchResult]
    /// 光标处 `@query` 变化（→ store 去抖搜索）。
    let onMentionQuery: (String?) -> Void
    /// 选中某候选（→ store 记入缓存 + 收起候选；本地已完成文本插入）。
    let onPickMention: (UserSearchResult) -> Void
    /// 可选外部布局覆盖（仅用于 DEBUG 预览，生产态走 `@AppStorage`）。
    var layoutOverride: ComposerLayoutMode?
    /// 可选外部格式栏状态（仅用于 DEBUG 预览，确保首帧即就绪）。
    var externalFormatter: ComposerFormatterState?

    private let uploadApi = UploadApi()
    @AppStorage(ComposerLayoutMode.storageKey) private var storedLayoutRaw =
        ComposerLayoutMode.defaultMode.rawValue
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotosPicker = false
    @State private var showFileImporter = false
    @State private var uploadStatus: String?
    @State private var recorder = VoiceRecorder()
    /// 待插入补全（token 递增触发 `ChatInputTextView` 应用一次）。
    @State private var mentionInsertion: MentionInsertion?
    @State private var mentionToken = 0

    @State private var inputController = ChatInputController()
    @State private var ownedFormatter = ComposerFormatterState()
    @State private var lastEditorSyncedText = ""
    @FocusState private var isLinkFieldFocused: Bool

    private var formatter: ComposerFormatterState {
        externalFormatter ?? ownedFormatter
    }

    private var layoutMode: ComposerLayoutMode {
        layoutOverride ?? ComposerLayoutMode.resolve(storedLayoutRaw)
    }

    /// 有没有可发送的内容。**trim 后判空** —— 纯空格不算，不切发送键。
    private var canSend: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var isFormattingDisabled: Bool {
        recorder.phase != .idle
    }

    private var inputFieldFill: Color {
        colorScheme == .dark
            ? Color(.secondarySystemFill)
            : Color(.systemBackground).opacity(0.72)
    }

    var body: some View {
        VStack(spacing: 4) {
            Group {
                if let uploadStatus {
                    Text(uploadStatus)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .transition(.opacity)
                }
                if recorder.phase == .idle, isEditing || replyTarget != nil {
                    contextStrip
                }
                if recorder.phase == .idle, !showSmilies, !mentionCandidates.isEmpty {
                    mentionSuggestions
                }
            }
            .modifier(ComposerToolsLift(
                progress: toolsProgress, growth: toolsGrowth, reduceMotion: reduceMotion
            ))
            .animation(toolsAnimation, value: formatter.isVisible)
            .animation(toolsAnimation, value: toolsGrowth)
            switch recorder.phase {
            case .idle:
                if layoutMode.isTwoRow {
                    twoRowComposer
                } else {
                    singleRowComposer
                }
            case .recording, .paused:
                recordingBar
            case .draft:
                draftBar
            }
            // 表情面板（键盘替代区，对照 Android Composer 的 SmileyPicker）。
            if showSmilies, recorder.phase == .idle {
                SmileyPicker(mode: .composer) { code in
                    // 插入表情代码（追加到草稿末尾；选中即收面板，对照 SmileyPanel.tsx）。
                    text += code
                    showSmilies = false
                }
                .frame(height: 300)
                .padding(.top, 10)
                .floatingSurface(in: .rect(cornerRadius: 24, style: .continuous))
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // 回复 / 编辑提示进出用动画。
        .animation(.snappy(duration: 0.22), value: replyTarget?.id.value)
        .animation(.snappy(duration: 0.22), value: isEditing)
        .animation(.snappy(duration: 0.25), value: showSmilies)
        .animation(.snappy(duration: 0.2), value: mentionCandidates.map(\.id))
        // 键盘弹出 → 仅收表情面板；内联格式栏不收起（PR #13 要求）。
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
            showSmilies = false
        }
        // 链接模式开关时同步焦点到 URL 输入框（预览态除外，避免无端弹出模拟器键盘）。
        .onChange(of: formatter.isLinkMode) { _, isLink in
            guard formatter.previewHighlightRange == nil else { return }
            if isLink {
                isLinkFieldFocused = true
            } else if isLinkFieldFocused {
                isLinkFieldFocused = false
            }
        }
        // 链接输入框主动失焦（如点背景收键盘）时收起格式栏。
        .onChange(of: isLinkFieldFocused) { wasFocused, nowFocused in
            guard wasFocused, !nowFocused, formatter.isLinkMode, !inputController.isFocused else {
                return
            }
            formatter.hide()
        }
        // 输入内容变化 → 通知打字状态；非编辑器直接输入（发送清空、草稿恢复、编辑切入等）作废旧选区。
        .onChange(of: text) { _, newValue in
            if newValue != lastEditorSyncedText {
                lastEditorSyncedText = newValue
                formatter.handleProgrammaticTextChange(newText: newValue)
            }
            if !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                onTyping()
            }
        }
        .onAppear {
            lastEditorSyncedText = text
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 6)
        // 工具画在控件行之外，这里只把它占的高度报给宿主（命中区域与列表底部内边距）。
        // 宿主按底边对齐，顶上加多少都不会推动下面的控件行。
        .padding(.top, formatter.isVisible ? toolsGrowth : 0)
        // ⚠️ 同样**不加容器背景** —— 输入栏是浮动控件，不是挡板
        // 相册选择：多选图片**或视频**。图片走图片通道（需 Bearer），视频走文件通道。
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $photoItems,
            maxSelectionCount: 9,
            matching: .any(of: [.images, .videos])
        )
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            let picked = items
            photoItems = []
            Task { await attachPhotos(picked) }
        }
        // 视频 / 文件：走无鉴权的文件上传通道。
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.movie, .audio, .data],
            allowsMultipleSelection: false
        ) { result in
            if case let .success(urls) = result, let url = urls.first {
                Task { await attachFile(url) }
            }
        }
    }

    // MARK: - 双行输入栏（iOS 默认）

    /// 控件行只排自己：工具卡片和工具按钮是它的背景与浮层，开合不进这里的布局，
    /// 所以 `Aa` 和输入框没有任何随菜单变化的位置输入。
    private var twoRowComposer: some View {
        VStack(spacing: 0) {
            // 第一行：输入框 + 发送按钮
            HStack(alignment: .bottom, spacing: 8) {
                inputTextField
                    .padding(.horizontal, 12)
                    .background(inputFieldFill, in: .rect(cornerRadius: 16, style: .continuous))

                sendButton
                    .frame(width: 34, height: 34)
                    .padding(.bottom, 2)
            }
            .padding(.horizontal, 10)
            .padding(.top, ComposerToolsMetrics.cardRestingTopPadding)

            // 第二行：表情 / 媒体 / 语音 / 文件 / Aa
            HStack(spacing: 6) {
                rowActionButton(
                    systemImage: "face.smiling",
                    label: "表情",
                    isActive: showSmilies
                ) {
                    toggleSmileyPanel()
                }
                rowActionButton(
                    systemImage: "photo.on.rectangle",
                    label: "媒体",
                    isDisabled: isSending
                ) {
                    showPhotosPicker = true
                }
                rowActionButton(
                    systemImage: "mic",
                    label: "语音",
                    isDisabled: isSending
                ) {
                    startVoiceRecording()
                }
                rowActionButton(
                    systemImage: "folder",
                    label: "文件",
                    isDisabled: isSending
                ) {
                    showFileImporter = true
                }
                formatToggleButton
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 6)
        }
        .background {
            ComposerCardSurface(progress: toolsProgress, barHeight: toolsBarHeight, reduceMotion: reduceMotion)
                .animation(toolsAnimation, value: formatter.isVisible)
                .animation(toolsAnimation, value: toolsBarHeight)
        }
        .overlay(alignment: .top) { toolsLayer }
    }

    // MARK: - 文本工具的开合

    private var toolsProgress: Double { formatter.isVisible ? 1 : 0 }

    private var toolsBarHeight: CGFloat {
        ComposerToolsMetrics.barHeight(showsLinkRow: formatter.showsLinkRow)
    }

    private var toolsGrowth: CGFloat {
        ComposerToolsMetrics.growth(barHeight: toolsBarHeight, layout: layoutMode)
    }

    private var toolsAnimation: Animation {
        ComposerToolsTimeline.animation(reduceMotion: reduceMotion)
    }

    private var toolsLayer: some View {
        ComposerToolsLayer(
            progress: toolsProgress,
            barHeight: toolsBarHeight,
            isOpen: formatter.isVisible,
            layout: layoutMode,
            reduceMotion: reduceMotion,
            tools: formatterBarView
        )
        .animation(toolsAnimation, value: formatter.isVisible)
        .animation(toolsAnimation, value: toolsBarHeight)
    }

    // MARK: - 经典单行输入栏

    private var singleRowComposer: some View {
        FloatingGroup(spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                // 胶囊**外**的独立圆钮。附件菜单：图片走相册、视频/文件走文件选择器、语音、文本格式。
                Menu {
                    Button {
                        showPhotosPicker = true
                    } label: {
                        // 相册含图片与视频，故不叫「图片」
                        Label("从相册上传", systemImage: "photo.on.rectangle")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("从文件上传", systemImage: "folder")
                    }
                    // 语音从输入框右钮挪进来 —— 那个位置让给了表情面板。
                    Button(action: startVoiceRecording) {
                        Label("语音消息", systemImage: "mic")
                    }
                    Button(action: toggleManualFormatter) {
                        Label("文本格式", systemImage: "textformat")
                    }
                    .disabled(isFormattingDisabled)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                        .floatingSurface(in: .circle, interactive: true)
                }
                .buttonStyle(.plain)

                HStack(alignment: .bottom, spacing: 4) {
                    inputTextField

                    // 双键并排：表情靠左、发送靠右，发送无内容时灰色禁用。
                    // 固定高度是垂直居中的前提：单行时文本中心在距底 19pt，
                    // 插槽高 30pt 配 4pt 底距 → 中心同样在 19pt，正好对齐。
                    smileyButton
                        .frame(width: 30, height: 30)
                        .padding(.bottom, 4)
                    sendButton
                        .frame(width: 30, height: 30)
                        .padding(.trailing, 3)
                        .padding(.bottom, 4)
                }
                .padding(.leading, 15)
                .padding(.trailing, 5)
                // ⚠️ **不能用 `.capsule`**（Telegram 也不用）。胶囊的圆角半径恒为高度的一半：
                // 单行时高 36、半径 18 看着正常，长到 5 行时高 ~120、半径变成 60，
                // 左上角的弧线把填充区推向右侧，文字直接落到填充区外面去。
                // 固定半径的圆角矩形长高时圆角不变；单行时 36 高配 18 半径，
                // 外观与胶囊一致，所以单行观感没有任何损失。
                .floatingSurface(in: .rect(cornerRadius: 18, style: .continuous))
            }
        }
        // 工具条浮在输入行上方，底边固定。输入行不参与它的开合。
        .overlay(alignment: .top) { toolsLayer }
        .padding(.bottom, showSmilies ? 0 : 8)
    }

    // MARK: - 共享输入控件与格式栏

    private var inputTextField: some View {
        // ⚠️ 不能用 SwiftUI 的 TextField —— 它不把输入法未提交的文本
        // 写进绑定，中文输入时发送键不出现。详见 ChatInputTextView 的文件注释。
        ChatInputTextView(
            text: $text,
            maxLines: 5,
            controller: inputController,
            suppressesSystemEditMenu: formatter.isVisible,
            onMentionQueryChange: { onMentionQuery($0) },
            mentionInsertion: mentionInsertion,
            onSelectionChange: { currentText, selection, isFocused, isComposing in
                formatter.handleSelectionChange(
                    text: currentText,
                    selection: selection,
                    isFocused: isFocused,
                    isComposing: isComposing
                )
            },
            onUserTextChange: { currentText, selection in
                lastEditorSyncedText = currentText
                formatter.handleUserTextInput(text: currentText, selection: selection)
            },
            onEndEditing: {
                formatter.handleEditorBlur()
            },
            onTouchInEditor: {
                formatter.handleEditorTouch()
            },
            previewHighlightRange: formatter.previewHighlightRange,
            onHardwareReturn: { sendFromComposer() },
            canSendOnReturn: { canSend && !isSending }
        )
        .overlay(alignment: .leading) {
            if text.isEmpty {
                Text("说点什么...")
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
        }
    }

    private var formatterBarView: some View {
        InlineFormatterBar(
            formatter: formatter,
            isLinkFieldFocused: $isLinkFieldFocused,
            isDisabled: isFormattingDisabled,
            editActions: formatBarEditActions,
            onApplyTag: { applyFormatTag($0) },
            onEnterLinkMode: { enterLinkMode() },
            onCancelLink: { cancelLinkMode() },
            onConfirmLink: { confirmLinkMode() }
        )
    }

    private func rowActionButton(
        systemImage: String,
        label: String,
        isActive: Bool = false,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 36, height: 34)
                .background(
                    Circle()
                        .fill(isActive ? Color.accentColor.opacity(0.16) : .clear)
                )
                .contentShape(.circle)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private var formatToggleButton: some View {
        let isActive = formatter.isVisible
        return Button(action: toggleManualFormatter) {
            Text("Aa")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 36, height: 34)
                .background {
                    // 菜单开没开只看这块底：原位淡入淡出，字本身不变。
                    Circle()
                        .fill(Color.accentColor.opacity(0.16))
                        .opacity(isActive ? 1 : 0)
                        .animation(.easeInOut(duration: 0.18), value: isActive)
                }
                .contentShape(.circle)
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(isFormattingDisabled)
        .opacity(isFormattingDisabled ? 0.45 : 1)
        .accessibilityLabel("文本格式")
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    // MARK: - 表情与发送键

    /// 表情键（单行双键之左）：开关表情面板。开面板先收键盘（二者互斥，对照 Android）。
    ///
    /// ⚠️ 两个按钮都**常驻**（不随 canSend 增删）—— 结构标识稳定，不会连带重建
    /// 紧邻的输入框（否则输入法里尚未上屏的文字直接丢失，历史教训见 git blame）。
    private var smileyButton: some View {
        Button(action: toggleSmileyPanel) {
            Image(systemName: "face.smiling")
                .font(.system(size: 20))
                .foregroundStyle(showSmilies ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(PressableButtonStyle())
    }

    /// 发送键与硬件 Return 共用：无内容或正在发送时不发。
    private func sendFromComposer() {
        guard canSend, !isSending else { return }
        // 以输入框里的实时文本为准，组字未上屏的拼音也要发出去并立刻清掉。
        let outgoing = inputController.currentText.isEmpty ? text : inputController.currentText
        inputController.clearComposer()
        text = ""
        onSend(outgoing)
    }

    /// 发送键：无内容时灰色禁用，有内容点亮。
    private var sendButton: some View {
        Button {
            sendFromComposer()
        } label: {
            Image(systemName: "arrow.up.circle.fill")
                .font(.system(size: layoutMode.isTwoRow ? 30 : 28))
                .foregroundStyle(
                    AnyShapeStyle(.white),
                    canSend ? AnyShapeStyle(.tint) : AnyShapeStyle(.quaternary)
                )
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!canSend || isSending)
        .animation(.snappy(duration: 0.2), value: canSend)
        .accessibilityLabel("发送")
    }
}

// MARK: - 格式栏动作

extension ChatComposer {

    private var currentLiveSelection: NSRange {
        if inputController.textView != nil {
            return inputController.currentSelection
        }
        return NSRange(location: text.utf16.count, length: 0)
    }

    /// 格式栏上的拷贝/剪切作用选区：优先当前可见选区，否则用 `Aa` 保留的逻辑选区。
    private var selectionForEditActions: NSRange? {
        let live = currentLiveSelection
        if live.length > 0 { return live }
        if let saved = formatter.savedSelection, saved.length > 0, formatter.savedText == text {
            return saved
        }
        return nil
    }

    private var formatBarEditActions: ComposerFormatBarEditActions {
        let selection = selectionForEditActions
        let enabled = !isFormattingDisabled && !inputController.isComposing
        let hasText = !text.isEmpty
        return ComposerFormatBarEditActions(
            canPaste: enabled && inputController.textView != nil,
            canCopy: enabled && selection != nil,
            canCut: enabled && selection != nil,
            canSelectAll: enabled && hasText,
            paste: { performFormatBarPaste() },
            copy: { performFormatBarCopy() },
            cut: { performFormatBarCut() },
            selectAll: { performFormatBarSelectAll() }
        )
    }

    private func performFormatBarPaste() {
        guard !isFormattingDisabled, !inputController.isComposing else { return }
        guard inputController.pasteFromSystem() else { return }
        syncEditorAfterSystemEdit()
    }

    private func performFormatBarCopy() {
        guard !isFormattingDisabled, !inputController.isComposing else { return }
        _ = inputController.copyFromSystem(selection: selectionForEditActions)
    }

    private func performFormatBarCut() {
        guard !isFormattingDisabled, !inputController.isComposing else { return }
        guard inputController.cutFromSystem(selection: selectionForEditActions) else { return }
        syncEditorAfterSystemEdit()
    }

    private func performFormatBarSelectAll() {
        guard !isFormattingDisabled, !inputController.isComposing else { return }
        guard inputController.selectAllFromSystem() else { return }
        formatter.handleSelectionChange(
            text: inputController.currentText,
            selection: inputController.currentSelection,
            isFocused: inputController.isFocused,
            isComposing: inputController.isComposing
        )
    }

    private func syncEditorAfterSystemEdit() {
        let current = inputController.currentText
        lastEditorSyncedText = current
        text = current
        formatter.handleUserTextInput(text: current, selection: inputController.currentSelection)
        formatter.handleSelectionChange(
            text: current,
            selection: inputController.currentSelection,
            isFocused: inputController.isFocused,
            isComposing: inputController.isComposing
        )
    }

    private func toggleManualFormatter() {
        let composing = inputController.isComposing
        guard !isFormattingDisabled, !composing else { return }
        showSmilies = false
        let currentText = text
        let liveSelection = formatter.previewHighlightRange != nil
            ? NSRange(location: currentText.utf16.count, length: 0)
            : currentLiveSelection
        guard let effect = formatter.toggleManualMode(
            text: currentText,
            liveSelection: liveSelection,
            isComposing: composing
        ) else {
            return
        }
        switch effect {
        case .focusAndCollapse(let offset):
            inputController.setSelection(NSRange(location: offset, length: 0), focus: true)
        case .focusEditor:
            inputController.focus()
        }
    }

    private func applyFormatTag(_ tag: BBCodeFormatTag) {
        let composing = inputController.isComposing
        guard !isFormattingDisabled, !composing else { return }
        let keepPreviewUnfocused = formatter.previewHighlightRange != nil && !inputController.isFocused
        let liveSelection = currentLiveSelection
        guard let effect = formatter.applyFormat(
            tag,
            text: text,
            liveSelection: liveSelection,
            isComposing: composing
        ) else {
            return
        }
        if inputController.textView != nil,
           !inputController.applyEdit(
            text: effect.text,
            selection: effect.editorSelection,
            focus: !keepPreviewUnfocused
           ) {
            return
        }
        lastEditorSyncedText = effect.text
        text = effect.text
    }

    private func enterLinkMode() {
        let composing = inputController.isComposing
        guard !isFormattingDisabled, !composing else { return }
        _ = formatter.enterLinkMode(
            text: text,
            liveSelection: currentLiveSelection,
            isComposing: composing
        )
    }

    private func cancelLinkMode() {
        let shouldFocus = formatter.previewHighlightRange == nil
        isLinkFieldFocused = false
        let restored = formatter.cancelLinkMode(currentText: text)
        guard shouldFocus else { return }
        if let restored {
            inputController.setSelection(restored, focus: true)
        } else {
            inputController.focus()
        }
    }

    private func confirmLinkMode() {
        let composing = inputController.isComposing
        guard !isFormattingDisabled, !composing else { return }
        let keepPreviewUnfocused = formatter.previewHighlightRange != nil && !inputController.isFocused
        isLinkFieldFocused = false
        guard let effect = formatter.confirmLink(
            text: text,
            liveSelection: currentLiveSelection,
            isComposing: composing
        ) else {
            if !keepPreviewUnfocused {
                inputController.focus()
            }
            return
        }
        if inputController.textView != nil,
           !inputController.applyEdit(
            text: effect.text,
            selection: effect.editorSelection,
            focus: !keepPreviewUnfocused
           ) {
            return
        }
        lastEditorSyncedText = effect.text
        text = effect.text
    }

    private func toggleSmileyPanel() {
        showSmilies.toggle()
        if showSmilies {
            formatter.hide()
            inputController.resignFocus()
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil
            )
        }
    }

    private func startVoiceRecording() {
        showSmilies = false
        formatter.hide()
        inputController.resignFocus()
        Task {
            if !(await recorder.start()) {
                withAnimation { uploadStatus = "麦克风权限被拒" }
                clearStatusSoon()
            }
        }
    }

}

// MARK: - 上下文与提及条

extension ChatComposer {

    /// 回复 / 编辑上下文条：细竖线 + 一行说明 + 关闭，**套浮动玻璃底**——
    /// 条悬浮在消息列表上方，透明底会跟身后消息糊在一起（用户实测不好看）。
    @ViewBuilder
    private var contextStrip: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                if isEditing {
                    Text("编辑消息")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                } else if let reply = replyTarget {
                    Text("回复 \(reply.nickname ?? "匿名")")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.tint)
                    Text(ReplyHeader.previewText(reply.message))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            Button {
                isEditing ? onCancelEdit() : onCancelReply()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .floatingSurface(in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 2)
        .transition(.opacity)
    }

    /// @ 提及候选条：浮动玻璃卡片，每行头像 + 昵称 + @username，点选完成补全。
    /// 对照 android `MentionSuggestions`，原生玻璃样式（不用 Material 面板色）。
    private var mentionSuggestions: some View {
        let shown = Array(mentionCandidates.prefix(6))
        return VStack(spacing: 0) {
            ForEach(shown) { user in
                Button {
                    pickMention(user)
                } label: {
                    HStack(spacing: 8) {
                        AvatarView(url: user.avatarURL, size: 28)
                        Text(user.displayName)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("@\(user.username)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                if user.id != shown.last?.id {
                    Divider().padding(.leading, 48)
                }
            }
        }
        .floatingSurface(in: .rect(cornerRadius: 16, style: .continuous))
        .padding(.horizontal, 2)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
    }

    /// 选中候选：本地插入 `@username `（token 驱动 `ChatInputTextView`），并通知 store 记缓存/收候选。
    private func pickMention(_ user: UserSearchResult) {
        mentionToken += 1
        mentionInsertion = MentionInsertion(token: mentionToken, username: user.username)
        onPickMention(user)
    }

}

// MARK: - 语音录制与附件上传

extension ChatComposer {

    /// 录音条：红点 + 计时 + 暂停/继续 + 取消（✕）+ 停止（■，转草稿预览）。
    private var recordingBar: some View {
        let isRec = recorder.phase == .recording
        return HStack(spacing: 10) {
            Circle()
                .fill(isRec ? .red : .secondary)
                .frame(width: 10, height: 10)
            Text("\(isRec ? "录音中" : "已暂停") \(timeString(recorder.seconds))")
                .font(.subheadline)
                .foregroundStyle(.primary)
                .contentTransition(.numericText())
            Spacer()
            // 取消（丢弃）
            circleButton(icon: "xmark", tint: .secondary) { recorder.discard() }
            // 暂停 / 继续
            circleButton(icon: isRec ? "pause.fill" : "mic.fill", tint: .secondary) {
                isRec ? recorder.pauseRecording() : recorder.resumeRecording()
            }
            // 停止 → 草稿
            circleButton(icon: "stop.fill", tint: .white, prominent: true) {
                recorder.finishToDraft()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .floatingSurface(in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 10)
    }

    /// 草稿条：播放/暂停预览 + 时长 + 取消发送（✕）+ 发送（↑，上传）。
    private var draftBar: some View {
        HStack(spacing: 10) {
            Button {
                recorder.togglePreview()
            } label: {
                Image(systemName: recorder.isPreviewPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(.tint)
            }
            .buttonStyle(.plain)
            Text("语音 \(timeString(recorder.seconds))")
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
            // 取消发送（丢弃草稿）
            circleButton(icon: "xmark", tint: .secondary) { recorder.discard() }
            // 发送（上传）
            circleButton(icon: "arrow.up", tint: .white, prominent: true) {
                guard let url = recorder.takeDraft() else { return }
                Task { await uploadVoice(url) }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .floatingSurface(in: .rect(cornerRadius: 22, style: .continuous))
        .padding(.horizontal, 10)
    }

    /// 语音条上的小圆钮。`prominent` 用实心 tint 背景（发送/停止），否则浮动玻璃。
    @ViewBuilder
    private func circleButton(
        icon: String, tint: Color, prominent: Bool = false, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            let base = Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 36, height: 36)
            if prominent {
                base.background(.tint, in: .circle)
            } else {
                base.floatingSurface(in: .circle, interactive: true)
            }
        }
        .buttonStyle(.plain)
    }

    private func timeString(_ seconds: Int) -> String {
        String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// 上传录好的语音（走无鉴权文件通道），成功后追加 `[audio]url[/audio]`。
    private func uploadVoice(_ url: URL) async {
        withAnimation { uploadStatus = "上传语音…" }
        defer { try? FileManager.default.removeItem(at: url) }
        guard let data = try? Data(contentsOf: url) else {
            withAnimation { uploadStatus = "读取录音失败" }
            return
        }
        let result = await uploadApi.uploadFile(
            data: data, fileName: url.lastPathComponent, contentType: "audio/m4a"
        )
        if let uploaded = result.url {
            insert("[audio]\(uploaded)[/audio]")
            withAnimation { uploadStatus = "语音已附加" }
            clearStatusSoon()
        } else {
            withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
        }
    }

    // MARK: - 附件上传

    /// 上传相册选中项（图片或视频）。图片走图片通道拼 `[img]`，视频走文件通道拼 `[video]`。
    private func attachPhotos(_ items: [PhotosPickerItem]) async {
        for (index, item) in items.enumerated() {
            withAnimation { uploadStatus = "上传 \(index + 1)/\(items.count)…" }
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                withAnimation { uploadStatus = "读取失败" }
                continue
            }
            let type = item.supportedContentTypes.first
            let isVideo = type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true

            let result: UploadResult
            let tag: String
            if isVideo {
                let ext = type?.preferredFilenameExtension ?? "mp4"
                let mime = type?.preferredMIMEType ?? "video/mp4"
                result = await uploadApi.uploadFile(data: data, fileName: "video.\(ext)", contentType: mime)
                tag = result.url.map { "[video]\($0)[/video]" } ?? ""
            } else {
                result = await uploadApi.uploadImage(
                    data: data, fileName: "image.jpg", contentType: "image/jpeg", token: uploadToken
                )
                tag = result.url.map { "[img]\($0)[/img]" } ?? ""
                // 本地已知像素尺寸 → 直接灌缓存：自己发的图在首次 WS 广播（无 image_meta，
                // 由 scraper 后补）到达时行高即正确，不会 200×150 占位 → 解码后重排。
                if let uploadedURL = result.url, let size = UIImage(data: data)?.size {
                    ImageNaturalSizeCache.record(size, for: uploadedURL)
                }
            }

            if !tag.isEmpty {
                insert(tag)
            } else {
                withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
                return
            }
        }
        withAnimation { uploadStatus = items.count > 1 ? "已附 \(items.count) 项" : "已附加" }
        clearStatusSoon()
    }

    /// 上传视频/文件：图片走图片通道、其余走文件通道，按 mime 拼对应 BBCode。
    private func attachFile(_ url: URL) async {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }

        withAnimation { uploadStatus = "上传中…" }
        guard let data = try? Data(contentsOf: url) else {
            withAnimation { uploadStatus = "读取文件失败" }
            return
        }
        let name = url.lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        let mime = type?.preferredMIMEType ?? "application/octet-stream"

        let result: UploadResult
        let tag: (String) -> String
        if type?.conforms(to: .image) == true {
            result = await uploadApi.uploadImage(data: data, fileName: name, contentType: mime, token: uploadToken)
            tag = { "[img]\($0)[/img]" }
        } else if type?.conforms(to: .movie) == true || type?.conforms(to: .video) == true {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[video]\($0)[/video]" }
        } else if type?.conforms(to: .audio) == true {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[audio]\($0)[/audio]" }
        } else {
            result = await uploadApi.uploadFile(data: data, fileName: name, contentType: mime)
            tag = { "[file=\(name)]\($0)[/file]" }
        }

        if let uploaded = result.url {
            if type?.conforms(to: .image) == true, let size = UIImage(data: data)?.size {
                ImageNaturalSizeCache.record(size, for: uploaded)   // 同 attachPhotos：本地尺寸预热
            }
            insert(tag(uploaded))
            withAnimation { uploadStatus = "文件已附加" }
            clearStatusSoon()
        } else {
            withAnimation { uploadStatus = "上传失败：\(result.error ?? "未知错误")" }
        }
    }

    /// 把 BBCode 片段追加进草稿（前面按需补一个空格分隔）。
    private func insert(_ snippet: String) {
        if text.isEmpty || text.hasSuffix(" ") || text.hasSuffix("\n") {
            text += snippet
        } else {
            text += " " + snippet
        }
    }

    private func clearStatusSoon() {
        Task {
            try? await Task.sleep(for: .seconds(2))
            withAnimation { uploadStatus = nil }
        }
    }
}
