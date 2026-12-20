import Foundation

/// 内联格式栏支持的六种成对 BBCode 基础标签（按工具栏展示顺序排列）。
enum BBCodeFormatTag: String, CaseIterable, Hashable, Sendable, Identifiable {
    case mask
    case bold = "b"
    case italic = "i"
    case underline = "u"
    case strikethrough = "s"
    case code

    var id: Self { self }

    var openTag: String { "[\(rawValue)]" }
    var closeTag: String { "[/\(rawValue)]" }

    var openUTF16Length: Int { openTag.utf16.count }
    var closeUTF16Length: Int { closeTag.utf16.count }

    var accessibilityTitle: String {
        switch self {
        case .mask: "防剧透"
        case .bold: "加粗"
        case .italic: "斜体"
        case .underline: "下划线"
        case .strikethrough: "删除线"
        case .code: "等宽代码"
        }
    }

    var systemImage: String {
        switch self {
        case .mask: "eye.slash"
        case .bold: "bold"
        case .italic: "italic"
        case .underline: "underline"
        case .strikethrough: "strikethrough"
        case .code: "chevron.left.forwardslash.chevron.right"
        }
    }
}

/// 一次 BBCode 文本编辑的结果：新文本及 UTF-16 选区范围（直接对应 `UITextView.selectedRange`）。
struct BBCodeEditResult: Equatable, Sendable {
    let text: String
    let selection: NSRange
}

/// 纯 Swift 的 BBCode 选区格式化引擎。
///
/// 选区偏移统一使用 UTF-16 码元（`NSRange`），与 `UITextView.selectedRange` 保持一致；
/// 所有切片前都会校验 Unicode scalar 边界，避免截断 UTF-16 代理对；
/// 标签匹配采用纯 ASCII 大小写不敏感比较，不受区域设置或 Unicode 大小写长度变化（如 `İ`）影响。
enum BBCodeFormatter {

    private struct TagSpan {
        let tag: BBCodeFormatTag
        let openStart: Int
        let openEnd: Int
        let closeStart: Int
        let closeEnd: Int
    }

    /// 返回当前选区已经生效的格式标签集合，用于高亮工具栏按钮状态。
    static func wrappingTags(in text: String, selection: NSRange) -> Set<BBCodeFormatTag> {
        guard validNonEmptyBounds(in: text, selection: selection) != nil else {
            return []
        }
        return Set(collectWrappingSpans(in: text, selection: selection).map(\.tag))
    }

    /// 为选区切换指定 BBCode 标签：若已成对包裹则取消包裹，否则包裹并保留内层文本选中状态。
    static func toggleTag(
        _ tag: BBCodeFormatTag,
        in text: String,
        selection: NSRange
    ) -> BBCodeEditResult? {
        guard let bounds = validNonEmptyBounds(in: text, selection: selection) else {
            return nil
        }

        if let existing = collectWrappingSpans(in: text, selection: selection)
            .first(where: { $0.tag == tag }) {
            return unwrap(span: existing, in: text, selection: selection)
        }

        let openTag = tag.openTag
        let closeTag = tag.closeTag
        let before = text[..<bounds.start]
        let selected = text[bounds.start..<bounds.end]
        let after = text[bounds.end...]
        let nextText = "\(before)\(openTag)\(selected)\(closeTag)\(after)"

        return BBCodeEditResult(
            text: nextText,
            selection: NSRange(
                location: selection.location + tag.openUTF16Length,
                length: selection.length
            )
        )
    }

    /// 在空选区光标处插入成对 BBCode 标签，并将光标停在标签内部方便直接输入。
    static func insertEmptyTag(
        _ tag: BBCodeFormatTag,
        in text: String,
        at location: Int
    ) -> BBCodeEditResult? {
        guard let index = scalarIndex(atUTF16Offset: location, in: text) else {
            return nil
        }

        let openTag = tag.openTag
        let closeTag = tag.closeTag
        let nextText = "\(text[..<index])\(openTag)\(closeTag)\(text[index...])"
        let caret = location + tag.openUTF16Length

        return BBCodeEditResult(
            text: nextText,
            selection: NSRange(location: caret, length: 0)
        )
    }

    /// 为选区添加 `[url=...]...[/url]` 链接标签；空选区且允许时插入以 URL 为文本的链接。
    static func applyLink(
        url rawURL: String,
        in text: String,
        selection: NSRange,
        collapseToEnd: Bool = true,
        allowEmptySelection: Bool = false
    ) -> BBCodeEditResult? {
        let url = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }

        let isCollapsed = allowEmptySelection && selection.length == 0
        let bounds: (start: String.Index, end: String.Index)

        if isCollapsed {
            guard let index = scalarIndex(atUTF16Offset: selection.location, in: text) else {
                return nil
            }
            bounds = (index, index)
        } else {
            guard let nonEmpty = validNonEmptyBounds(in: text, selection: selection) else {
                return nil
            }
            bounds = nonEmpty
        }

        let label = isCollapsed ? url : String(text[bounds.start..<bounds.end])
        let wrapped = "[url=\(url)]\(label)[/url]"
        let nextText = "\(text[..<bounds.start])\(wrapped)\(text[bounds.end...])"
        let wrappedLength = wrapped.utf16.count
        let nextSelection: NSRange = (collapseToEnd || isCollapsed)
            ? NSRange(location: selection.location + wrappedLength, length: 0)
            : NSRange(location: selection.location, length: wrappedLength)

        return BBCodeEditResult(text: nextText, selection: nextSelection)
    }

    // MARK: - 内部实现

    private static func unwrap(
        span: TagSpan,
        in text: String,
        selection: NSRange
    ) -> BBCodeEditResult? {
        guard let openStartIdx = scalarIndex(atUTF16Offset: span.openStart, in: text),
              let openEndIdx = scalarIndex(atUTF16Offset: span.openEnd, in: text),
              let closeStartIdx = scalarIndex(atUTF16Offset: span.closeStart, in: text),
              let closeEndIdx = scalarIndex(atUTF16Offset: span.closeEnd, in: text) else {
            return nil
        }

        let openLen = span.openEnd - span.openStart
        let closeLen = span.closeEnd - span.closeStart
        let nextText = String(text[..<openStartIdx])
            + String(text[openEndIdx..<closeStartIdx])
            + String(text[closeEndIdx...])

        let selectionEnd = selection.location + selection.length
        let isDirectSelectionSpan = span.openStart == selection.location && span.closeEnd == selectionEnd
        let nextSelection: NSRange = isDirectSelectionSpan
            ? NSRange(location: selection.location, length: selection.length - openLen - closeLen)
            : NSRange(location: selection.location - openLen, length: selection.length)

        return BBCodeEditResult(text: nextText, selection: nextSelection)
    }

    /// 收集紧贴选区外侧成对包裹的 BBCode 标签，以及选区本身恰好首尾匹配的单个标签。
    private static func collectWrappingSpans(in text: String, selection: NSRange) -> [TagSpan] {
        var spans: [TagSpan] = []
        var left = selection.location
        var right = selection.location + selection.length

        // 先向外逐层剥离紧贴选区边界的 [tag]...[/tag]
        while let matched = matchOuterSpan(in: text, left: left, right: right) {
            spans.append(matched)
            left = matched.openStart
            right = matched.closeEnd
        }

        // 再检查选区内部是否恰好是单个完整的 [tag]...[/tag]
        if let directSpan = matchDirectSelectionSpan(in: text, selection: selection, existing: spans) {
            spans.append(directSpan)
        }

        return spans
    }

    private static func matchOuterSpan(in text: String, left: Int, right: Int) -> TagSpan? {
        guard let leftIdx = scalarIndex(atUTF16Offset: left, in: text),
              let rightIdx = scalarIndex(atUTF16Offset: right, in: text) else {
            return nil
        }

        let before = text[..<leftIdx]
        let after = text[rightIdx...]

        for tag in BBCodeFormatTag.allCases {
            let openLen = tag.openUTF16Length
            let closeLen = tag.closeUTF16Length
            guard left >= openLen,
                  right + closeLen <= text.utf16.count,
                  hasASCIISuffix(before, tag.openTag),
                  hasASCIIPrefix(after, tag.closeTag) else {
                continue
            }
            return TagSpan(
                tag: tag,
                openStart: left - openLen,
                openEnd: left,
                closeStart: right,
                closeEnd: right + closeLen
            )
        }

        return nil
    }

    private static func matchDirectSelectionSpan(
        in text: String,
        selection: NSRange,
        existing: [TagSpan]
    ) -> TagSpan? {
        guard let bounds = validNonEmptyBounds(in: text, selection: selection) else {
            return nil
        }

        let selected = text[bounds.start..<bounds.end]
        let selectionEnd = selection.location + selection.length

        for tag in BBCodeFormatTag.allCases {
            let openLen = tag.openUTF16Length
            let closeLen = tag.closeUTF16Length
            guard selection.length > openLen + closeLen,
                  hasASCIIPrefix(selected, tag.openTag),
                  hasASCIISuffix(selected, tag.closeTag) else {
                continue
            }

            let innerStartOffset = selection.location + openLen
            let innerEndOffset = selectionEnd - closeLen
            guard let innerStart = scalarIndex(atUTF16Offset: innerStartOffset, in: text),
                  let innerEnd = scalarIndex(atUTF16Offset: innerEndOffset, in: text) else {
                break
            }

            let inner = text[innerStart..<innerEnd]
            let alreadyMatched = existing.contains { $0.tag == tag }
            if !containsASCII(inner, lowercaseASCII: tag.closeTag), !alreadyMatched {
                return TagSpan(
                    tag: tag,
                    openStart: selection.location,
                    openEnd: innerStartOffset,
                    closeStart: innerEndOffset,
                    closeEnd: selectionEnd
                )
            }
            break
        }

        return nil
    }

    // MARK: - UTF-16 & ASCII 工具

    private static func validNonEmptyBounds(
        in text: String,
        selection: NSRange
    ) -> (start: String.Index, end: String.Index)? {
        guard selection.location != NSNotFound,
              selection.location >= 0,
              selection.length > 0 else {
            return nil
        }

        let (endOffset, overflow) = selection.location.addingReportingOverflow(selection.length)
        guard !overflow,
              let start = scalarIndex(atUTF16Offset: selection.location, in: text),
              let end = scalarIndex(atUTF16Offset: endOffset, in: text) else {
            return nil
        }

        return (start, end)
    }

    private static func scalarIndex(atUTF16Offset offset: Int, in text: String) -> String.Index? {
        let utf16 = text.utf16
        guard offset >= 0, offset <= utf16.count else { return nil }
        let utf16Index = utf16.index(utf16.startIndex, offsetBy: offset)
        return utf16Index.samePosition(in: text.unicodeScalars)
    }

    private static func asciiLower(_ codeUnit: UInt16) -> UInt16 {
        (codeUnit >= 0x41 && codeUnit <= 0x5A) ? codeUnit + 0x20 : codeUnit
    }

    private static func hasASCIIPrefix(_ slice: Substring, _ lowercaseASCII: String) -> Bool {
        let needle = lowercaseASCII.utf16
        let haystack = slice.utf16
        guard haystack.count >= needle.count else { return false }

        var hayIdx = haystack.startIndex
        for expected in needle {
            if asciiLower(haystack[hayIdx]) != expected {
                return false
            }
            hayIdx = haystack.index(after: hayIdx)
        }
        return true
    }

    private static func hasASCIISuffix(_ slice: Substring, _ lowercaseASCII: String) -> Bool {
        let needle = lowercaseASCII.utf16
        let haystack = slice.utf16
        guard haystack.count >= needle.count else { return false }

        var hayIdx = haystack.index(haystack.endIndex, offsetBy: -needle.count)
        for expected in needle {
            if asciiLower(haystack[hayIdx]) != expected {
                return false
            }
            hayIdx = haystack.index(after: hayIdx)
        }
        return true
    }

    private static func containsASCII(_ slice: Substring, lowercaseASCII: String) -> Bool {
        let needle = Array(lowercaseASCII.utf16)
        let haystack = Array(slice.utf16)
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }

        let lastStart = haystack.count - needle.count
        for start in 0...lastStart {
            var matched = true
            for offset in 0..<needle.count where asciiLower(haystack[start + offset]) != needle[offset] {
                matched = false
                break
            }
            if matched { return true }
        }
        return false
    }
}
