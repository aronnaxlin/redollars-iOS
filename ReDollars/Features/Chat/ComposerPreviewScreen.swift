#if DEBUG
import SwiftUI

/// DEBUG 模拟器可截图预览模式，由启动参数 `-ComposerPreview <mode>` 触发。
enum ComposerPreviewMode: String, Equatable, Sendable {
    case idle
    case formatted
    case link
    case singleRowKeyboard = "keyboard"
}

/// 启动参数与固定示例文案（纯逻辑，可直接单元测试）。
enum ComposerPreviewLaunch {
    static let flag = "-ComposerPreview"
    static let formattedSampleText = "这句话里有[mask][b]剧透[/b][/mask]内容"
    static let formattedHighlightToken = "剧透"
    static let sampleLinkURL = "https://bgm.tv/"

    static func parse(arguments: [String]) -> ComposerPreviewMode? {
        for (index, arg) in arguments.enumerated() {
            if arg == flag, index + 1 < arguments.count {
                return ComposerPreviewMode(rawValue: arguments[index + 1].lowercased())
            }
            let prefix = "\(flag)="
            if arg.hasPrefix(prefix) {
                let raw = String(arg.dropFirst(prefix.count)).lowercased()
                return ComposerPreviewMode(rawValue: raw)
            }
        }
        return nil
    }

    static func formattedSampleSelection() -> NSRange {
        (formattedSampleText as NSString).range(of: formattedHighlightToken)
    }

    static func currentMode() -> ComposerPreviewMode? {
        #if targetEnvironment(simulator)
        parse(arguments: ProcessInfo.processInfo.arguments)
        #else
        nil
        #endif
    }
}

/// 独立、无需登录、无需网络与发消息、直接复用生产 `ChatComposer` 的可截图入口。
///
/// 仅在 DEBUG 模拟器通过 `-ComposerPreview idle` / `-ComposerPreview formatted`
/// （及可选 `-ComposerPreview link`）启动时渲染。
struct ComposerPreviewScreen: View {

    let mode: ComposerPreviewMode

    @State private var text: String
    @State private var showSmilies = false
    @State private var formatter: ComposerFormatterState
    @StateObject private var keyboardOverlap = KeyboardOverlapModel()

    init(mode: ComposerPreviewMode) {
        self.mode = mode
        let state = ComposerFormatterState()

        switch mode {
        case .idle:
            _text = State(initialValue: "")
        case .singleRowKeyboard:
            _text = State(initialValue: "hello world")
        case .formatted:
            let sample = ComposerPreviewLaunch.formattedSampleText
            let range = ComposerPreviewLaunch.formattedSampleSelection()
            state.configurePreview(text: sample, selection: range, manualOpen: true)
            _text = State(initialValue: sample)
        case .link:
            let sample = ComposerPreviewLaunch.formattedSampleText
            let range = ComposerPreviewLaunch.formattedSampleSelection()
            state.configurePreview(
                text: sample,
                selection: range,
                manualOpen: true,
                linkURL: ComposerPreviewLaunch.sampleLinkURL
            )
            _text = State(initialValue: sample)
        }

        _formatter = State(initialValue: state)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ChatBackgroundView()

                ComposerWindowPin(
                    clearance: keyboardOverlap.clearance,
                    columnWidth: nil,
                    animationDuration: keyboardOverlap.animationDuration,
                    content: ChatComposer(
                        text: $text,
                        showSmilies: $showSmilies,
                        isSending: false,
                        uploadToken: nil,
                        replyTarget: nil,
                        isEditing: false,
                        onCancelReply: {},
                        onCancelEdit: {},
                        onTyping: {},
                        onSend: { _ in },
                        mentionCandidates: [],
                        onMentionQuery: { _ in },
                        onPickMention: { _ in },
                        layoutOverride: mode == .singleRowKeyboard ? .single : .double,
                        externalFormatter: formatter
                    )
                )
                .ignoresSafeArea(.keyboard, edges: .bottom)
                .ignoresSafeArea(.container, edges: .bottom)
            }
            .ignoresSafeArea(.container, edges: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .background {
                KeyboardOverlapReader(model: keyboardOverlap)
            }
            .chatNavigationBarBackground()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.green)
                            .frame(width: 7, height: 7)
                        Text("Dollars")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .clipShape(.capsule)
                    .floatingSurface(in: .capsule)
                }
            }
        }
    }
}
#endif
