import SwiftUI

/// 格式栏可见时替代系统编辑菜单的粘贴 / 拷贝 / 剪切 / 全选。
struct ComposerFormatBarEditActions {
    var canPaste: Bool
    var canCopy: Bool
    var canCut: Bool
    var canSelectAll: Bool
    var paste: () -> Void
    var copy: () -> Void
    var cut: () -> Void
    var selectAll: () -> Void
}

/// 输入框上方的内联 BBCode 格式工具栏。
///
/// 布局对照 preact PR #13 并采用原生 iOS 语义样式：
/// - 主按钮行：`mask` | `b` `i` `u` `s` `code` | `link`，已生效标签以 `.tint` 柔底高亮；
/// - 编辑行：粘贴、拷贝、剪切、全选图标，尺寸与格式按钮一致（系统编辑菜单在格式栏可见时隐藏）；
/// - 链接行：返回 | URL 输入框（`.keyboardType(.URL)`）| 确认。
struct InlineFormatterBar: View {

    @Bindable var formatter: ComposerFormatterState
    var isLinkFieldFocused: FocusState<Bool>.Binding
    let isDisabled: Bool
    var editActions: ComposerFormatBarEditActions
    let onApplyTag: (BBCodeFormatTag) -> Void
    let onEnterLinkMode: () -> Void
    let onCancelLink: () -> Void
    let onConfirmLink: () -> Void

    private static let inlineStyleTags: [BBCodeFormatTag] = [
        .bold, .italic, .underline, .strikethrough, .code
    ]

    /// 换行时旧的一排立刻离场，只让新的淡入。两排交叉淡化会让链接占位字和图标叠在一起。
    private static let rowSwap = AnyTransition.asymmetric(insertion: .opacity, removal: .identity)

    var body: some View {
        Group {
            if formatter.showsLinkRow {
                linkRow
                    .frame(height: ComposerToolsMetrics.rowHeight)
                    .transition(Self.rowSwap)
            } else {
                VStack(spacing: ComposerToolsMetrics.rowSpacing) {
                    mainRow
                        .frame(height: ComposerToolsMetrics.rowHeight)
                    editRow
                        .frame(height: ComposerToolsMetrics.rowHeight)
                }
                .transition(Self.rowSwap)
            }
        }
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.45 : 1)
    }

    // MARK: - 七种格式按钮行

    private var mainRow: some View {
        HStack(spacing: 2) {
            formatButton(for: .mask)
            divider
            ForEach(Self.inlineStyleTags) { tag in
                formatButton(for: tag)
            }
            divider
            linkTriggerButton
        }
    }

    private var editRow: some View {
        HStack(spacing: 2) {
            editButton(
                systemImage: "doc.on.clipboard",
                label: "粘贴",
                enabled: editActions.canPaste,
                action: editActions.paste
            )
            editButton(
                systemImage: "doc.on.doc",
                label: "拷贝",
                enabled: editActions.canCopy,
                action: editActions.copy
            )
            editButton(
                systemImage: "scissors",
                label: "剪切",
                enabled: editActions.canCut,
                action: editActions.cut
            )
            editButton(
                systemImage: "selection.pin.in.out",
                label: "全选",
                enabled: editActions.canSelectAll,
                action: editActions.selectAll
            )
        }
    }

    private func formatButton(for tag: BBCodeFormatTag) -> some View {
        let isActive = formatter.activeTags.contains(tag)
        let fontSize: CGFloat = tag == .code ? 14 : 16

        return Button {
            onApplyTag(tag)
        } label: {
            Image(systemName: tag.systemImage)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(isActive ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity, minHeight: 34)
                .background {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.opacity(0.16))
                        .opacity(isActive ? 1 : 0)
                        .animation(.easeInOut(duration: 0.16), value: isActive)
                }
                .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(tag.accessibilityTitle)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }

    private func editButton(
        systemImage: String,
        label: String,
        enabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(enabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.tertiary))
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
    }

    private var linkTriggerButton: some View {
        Button {
            onEnterLinkMode()
        } label: {
            Image(systemName: "link")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, minHeight: 34)
                .contentShape(.rect(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel("添加链接")
    }

    // MARK: - 链接输入行

    private var linkRow: some View {
        let hasURL = !formatter.linkURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 4) {
            Button {
                onCancelLink()
            } label: {
                Image(systemName: "arrow.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 34, height: 34)
                    .contentShape(.rect(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("返回")

            divider

            TextField("输入链接 URL...", text: $formatter.linkURL)
                .font(.subheadline)
                .keyboardType(.URL)
                .textContentType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused(isLinkFieldFocused)
                .onSubmit {
                    onConfirmLink()
                }
                .onKeyPress(.escape) {
                    onCancelLink()
                    return .handled
                }
                .padding(.horizontal, 4)

            divider

            Button {
                onConfirmLink()
            } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(hasURL ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: 34, height: 34)
                    .contentShape(.rect(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle())
            .accessibilityLabel("确认")
        }
    }

    private var divider: some View {
        Rectangle()
            .fill(Color(.separator).opacity(0.6))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 3)
            .accessibilityHidden(true)
    }
}
