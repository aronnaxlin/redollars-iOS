import Foundation

/// BBCode → 节点树。纯函数，便于 golden test。
///
/// 对照 `refs/preact/src/utils/bbcode.ts` 的语义（**不是**逐行照搬它的正则替换）：
/// - `[code]` 内容受保护，不再解析
/// - 引用内的媒体（img/audio/video/file）降级成可点的占位文字
/// - `[mask][img]…[/img][/mask]` 是遮罩图特例
/// - 连续图片合并成网格
///
/// 实现用**递归扫描**而非多趟正则：遇到成对标签就截出内容子串递归解析，
/// 天然避免正则多趟之间互相干扰。配对采用「就近第一个闭合」，与 preact 的
/// 非贪婪 `[\s\S]+?` 一致（不是括号平衡匹配）。
enum BBCodeParser {

    static func parse(_ raw: String) -> [BBBlock] {
        var scanner = Scanner(chars: Array(raw))
        let elements = scanner.scanElements(insideQuote: false)
        return assemble(elements)
    }

    /// 扫描产出的线性元素：要么是行内节点，要么是块级节点。
    fileprivate enum Element: Equatable {
        case inline(BBInline)
        case block(BBBlock)
    }
}

// MARK: - 扫描

private struct Scanner {

    let chars: [Character]
    var pos = 0

    /// 会打断文字流、需要 sanitize 的 http URL 校验。
    private static func sanitizeURL(_ raw: String) -> String? {
        let cleaned = raw.replacingOccurrences(
            of: "<[^>]*>?", with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.range(of: #"^https?://[^\s<>"']+$"#, options: .regularExpression) != nil
        else { return nil }
        return cleaned
    }

    mutating func scanElements(insideQuote: Bool) -> [BBCodeParser.Element] {
        var out: [BBCodeParser.Element] = []
        var text = ""

        func flushText() {
            guard !text.isEmpty else { return }
            for node in Self.splitHashtags(text) {
                out.append(.inline(node))
            }
            text = ""
        }

        while pos < chars.count {
            let c = chars[pos]

            if c == "\n" {
                flushText()
                out.append(.inline(.lineBreak))
                pos += 1
                continue
            }
            if c == "[", let (elements, next) = tryTag(insideQuote: insideQuote) {
                flushText()
                out.append(contentsOf: elements)
                pos = next
                continue
            }
            if c == "(", let (node, next) = tryInlineToken() {
                flushText()
                out.append(.inline(node))
                pos = next
                continue
            }
            if c == "h", let (node, next) = tryAutoURL() {
                flushText()
                out.append(.inline(node))
                pos = next
                continue
            }

            text.append(c)
            pos += 1
        }

        flushText()
        return out
    }

    // MARK: 标签

    private mutating func tryTag(insideQuote: Bool) -> ([BBCodeParser.Element], Int)? {
        guard let open = readOpenTag(at: pos) else { return nil }
        let name = open.name.lowercased()

        switch name {
        case "code":
            guard let close = findClose("code", from: open.after) else { return nil }
            let content = string(open.after, close.contentStart)
            return ([.block(.code(content))], close.after)

        case "img":
            guard let close = findClose("img", from: open.after),
                  let url = Self.sanitizeURL(string(open.after, close.contentStart))
            else { return nil }
            if insideQuote {
                return ([.inline(.mediaPlaceholder(label: "[图片]", url: url))], close.after)
            }
            return ([.block(.image(BBImage(url: url, masked: false)))], close.after)

        case "audio", "video":
            guard let close = findClose(name, from: open.after),
                  let url = Self.sanitizeURL(string(open.after, close.contentStart))
            else { return nil }
            if insideQuote {
                let label = name == "audio" ? "[音频]" : "[视频]"
                return ([.inline(.mediaPlaceholder(label: label, url: url))], close.after)
            }
            let block: BBBlock = name == "audio" ? .audio(url: url) : .video(url: url)
            return ([.block(block)], close.after)

        case "file":
            guard let close = findClose("file", from: open.after),
                  let url = Self.sanitizeURL(string(open.after, close.contentStart))
            else { return nil }
            let label = (open.attr ?? "").trimmingCharacters(in: .whitespaces)
            let name = label.isEmpty ? "附件" : label
            if insideQuote {
                return ([.inline(.mediaPlaceholder(label: "[附件] \(name)", url: url))], close.after)
            }
            return ([.block(.file(url: url, name: name))], close.after)

        case "mask":
            guard let close = findClose("mask", from: open.after) else { return nil }
            let content = string(open.after, close.contentStart)
            // 特例：[mask][img]url[/img][/mask]
            if let maskedURL = Self.maskedImageURL(content) {
                if insideQuote {
                    return ([.inline(.mediaPlaceholder(label: "[图片]", url: maskedURL))], close.after)
                }
                return ([.block(.image(BBImage(url: maskedURL, masked: true)))], close.after)
            }
            let inner = Self.subParseInline(content, insideQuote: insideQuote)
            return ([.inline(.mask(inner))], close.after)

        case "b", "i", "u", "s":
            guard let close = findClose(name, from: open.after) else { return nil }
            let content = string(open.after, close.contentStart)
            let inner = Self.subParseInline(content, insideQuote: insideQuote)
            let style: BBStyle = switch name {
            case "b": .bold
            case "i": .italic
            case "u": .underline
            default: .strikethrough
            }
            return ([.inline(.styled(style, inner))], close.after)

        case "user":
            guard let close = findClose("user", from: open.after) else { return nil }
            let label = string(open.after, close.contentStart)
            return ([.inline(.mention(id: open.attr ?? "", name: label))], close.after)

        case "url":
            guard let close = findClose("url", from: open.after) else { return nil }
            let label = string(open.after, close.contentStart)
            let target = open.attr ?? label
            let inner = Self.subParseInline(label, insideQuote: insideQuote)
            return ([.inline(.link(url: target, label: inner))], close.after)

        case "emoji", "sticker":
            guard let close = findClose(name, from: open.after),
                  let url = Self.sanitizeURL(string(open.after, close.contentStart))
            else { return nil }
            return ([.inline(.smiley(path: url, isLarge: false))], close.after)

        case "quote":
            guard let close = findClose("quote", from: open.after) else { return nil }
            let content = string(open.after, close.contentStart)
            guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return ([], close.after)   // 空引用直接丢弃（对照 preact）
            }
            var inner = Scanner(chars: Array(content))
            let blocks = BBCodeParser.assemble(inner.scanElements(insideQuote: true))
            return ([.block(.quote(id: open.attr, blocks: blocks))], close.after)

        default:
            return nil   // 未知标签 → 当普通文字
        }
    }

    // MARK: 行内 token（(bgm42) / (musume_07) / (blake_12)）

    private func tryInlineToken() -> (BBInline, Int)? {
        var j = pos + 1
        var inner = ""
        // 上限放宽到 512：BMO 紧凑码（base64url 负载）可能较长，40 会误杀。
        // 仍在换行 / 嵌套 "(" 处中断，不会跨整条消息扫描。
        while j < chars.count, chars[j] != ")" {
            if chars[j] == "\n" || chars[j] == "(" || inner.count > 512 { return nil }
            inner.append(chars[j])
            j += 1
        }
        guard j < chars.count else { return nil }
        let after = j + 1

        if inner.hasPrefix("bgm") {
            let digits = String(inner.dropFirst(3))
            guard let id = Int(digits), !digits.isEmpty, let path = Smilies.bgmURL(id: id) else { return nil }
            return (.smiley(path: path, isLarge: false), after)
        }
        for prefix in ["musume_", "blake_"] where inner.hasPrefix(prefix) {
            let digits = String(inner.dropFirst(prefix.count))
            guard let id = Int(digits), !digits.isEmpty, let path = Smilies.largeURL(prefix: prefix, id: id) else { return nil }
            return (.smiley(path: path, isLarge: true), after)
        }
        // (bmoC…) 紧凑 BMO 表情 —— 交给 BmoRenderer 解码合成。旧式 (bmo_name) 不支持，当文字。
        if inner.hasPrefix("bmoC") {
            return (.bmo(code: inner), after)
        }
        return nil
    }

    // MARK: 裸链接自动识别

    private func tryAutoURL() -> (BBInline, Int)? {
        let schemes = ["https://", "http://"]
        guard let scheme = schemes.first(where: { matchLiteral($0, at: pos) }) else { return nil }
        let stop: Set<Character> = [" ", "\t", "\n", "<", ">", "\"", "'", "]", "["]
        var j = pos + scheme.count
        while j < chars.count, !stop.contains(chars[j]) { j += 1 }
        guard j > pos + scheme.count else { return nil }   // scheme 后必须有内容
        let url = string(pos, j)
        return (.link(url: url, label: [.text(url)]), j)
    }

    // MARK: 底层工具

    /// 读开标签 `[name]` 或 `[name=attr]`。attr 按**第一个** `=` 切分（URL 里的 `=` 归 attr）。
    private func readOpenTag(at start: Int) -> (name: String, attr: String?, after: Int)? {
        var i = start + 1
        var buf = ""
        while i < chars.count {
            let c = chars[i]
            if c == "]" { break }
            if c == "[" || c == "\n" { return nil }   // 不是良构标签
            buf.append(c)
            i += 1
        }
        guard i < chars.count, !buf.isEmpty else { return nil }
        let after = i + 1
        if let eqIndex = buf.firstIndex(of: "=") {
            return (String(buf[..<eqIndex]), String(buf[buf.index(after: eqIndex)...]), after)
        }
        return (buf, nil, after)
    }

    /// 从 `from` 起找**第一个** `[/name]`（大小写不敏感）。
    private func findClose(_ name: String, from: Int) -> (contentStart: Int, after: Int)? {
        let needle = Array("[/\(name.lowercased())]")
        var i = from
        while i + needle.count <= chars.count {
            if matchInsensitive(needle, at: i) {
                return (i, i + needle.count)
            }
            i += 1
        }
        return nil
    }

    private func matchLiteral(_ literal: String, at index: Int) -> Bool {
        let needle = Array(literal)
        guard index + needle.count <= chars.count else { return false }
        return matchInsensitive(needle.map { Character($0.lowercased()) }, at: index)
    }

    /// `needle` 需已是小写。
    private func matchInsensitive(_ needle: [Character], at index: Int) -> Bool {
        for k in 0..<needle.count {
            if Character(chars[index + k].lowercased()) != needle[k] { return false }
        }
        return true
    }

    private func string(_ from: Int, _ to: Int) -> String {
        String(chars[from..<to])
    }

    // MARK: 静态辅助

    /// `[mask]` 内是否恰好一张图片；是则返回 URL。
    private static func maskedImageURL(_ content: String) -> String? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let match = trimmed.range(
            of: #"^\[img\]([\s\S]+?)\[/img\]$"#,
            options: [.regularExpression, .caseInsensitive]
        ), match.lowerBound == trimmed.startIndex else { return nil }
        let inner = String(trimmed.dropFirst(5).dropLast(6))   // 去掉 [img] 与 [/img]
        return sanitizeURL(inner)
    }

    /// 子串递归解析，只取行内节点（块级会被丢弃 —— 行内容器里出现块是极少见的边角）。
    private static func subParseInline(_ content: String, insideQuote: Bool) -> [BBInline] {
        var scanner = Scanner(chars: Array(content))
        return scanner.scanElements(insideQuote: insideQuote).compactMap {
            if case .inline(let node) = $0 { return node }
            return nil
        }
    }

    /// 把纯文本切成文字与话题标签。
    /// 规则对照 preact：`#` 前是行首或空白，后接 1–50 个字母/数字/下划线，再后是行尾/空白/常见标点。
    private static func splitHashtags(_ s: String) -> [BBInline] {
        let chars = Array(s)
        var out: [BBInline] = []
        var buf = ""
        var i = 0
        while i < chars.count {
            if chars[i] == "#", i == 0 || chars[i - 1].isWhitespace {
                var j = i + 1
                var tag = ""
                while j < chars.count,
                      chars[j].isLetter || chars[j].isNumber || chars[j] == "_",
                      tag.count < 50 {
                    tag.append(chars[j]); j += 1
                }
                let followerOK = j >= chars.count || chars[j].isWhitespace || ".,!?;:)".contains(chars[j])
                if !tag.isEmpty, followerOK {
                    if !buf.isEmpty { out.append(.text(buf)); buf = "" }
                    out.append(.hashtag(tag))
                    i = j
                    continue
                }
            }
            buf.append(chars[i])
            i += 1
        }
        if !buf.isEmpty { out.append(.text(buf)) }
        return out
    }
}

// MARK: - 组装：元素流 → 块序列

extension BBCodeParser {

    fileprivate static func assemble(_ elements: [Element]) -> [BBBlock] {
        var blocks: [BBBlock] = []
        var inlineRun: [BBInline] = []

        func flushInline() {
            let trimmed = trimInline(inlineRun)
            if !trimmed.isEmpty { blocks.append(.paragraph(trimmed)) }
            inlineRun = []
        }

        var i = 0
        while i < elements.count {
            switch elements[i] {
            case .inline(let node):
                inlineRun.append(node)
                i += 1

            case .block(.image(let img)):
                flushInline()
                // 收拢连续图片；图片之间只隔换行也算连续（对照 preact 的网格合并）
                var images = [img]
                var j = i + 1
                while j < elements.count {
                    if case .block(.image(let next)) = elements[j] {
                        images.append(next); j += 1
                    } else if case .inline(.lineBreak) = elements[j] {
                        var k = j
                        while k < elements.count, case .inline(.lineBreak) = elements[k] { k += 1 }
                        if k < elements.count, case .block(.image) = elements[k] { j = k } else { break }
                    } else {
                        break
                    }
                }
                blocks.append(images.count == 1 ? .image(images[0]) : .imageGrid(images))
                i = j

            case .block(let other):
                flushInline()
                blocks.append(other)
                i += 1
            }
        }
        flushInline()
        return blocks
    }

    /// 去掉行内序列首尾的换行与纯空白文字；中间的换行保留。
    private static func trimInline(_ nodes: [BBInline]) -> [BBInline] {
        func isBlank(_ node: BBInline) -> Bool {
            switch node {
            case .lineBreak: return true
            case .text(let t): return t.trimmingCharacters(in: .whitespaces).isEmpty
            default: return false
            }
        }
        var result = nodes
        while let first = result.first, isBlank(first) { result.removeFirst() }
        while let last = result.last, isBlank(last) { result.removeLast() }
        return result
    }
}
