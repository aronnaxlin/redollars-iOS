import Foundation
import Testing
@testable import ReDollars

@Suite("BBCode 选区格式化")
struct BBCodeFormatterTests {

    private func nsRange(of substring: String, in text: String) throws -> NSRange {
        let range = (text as NSString).range(of: substring)
        try #require(range.location != NSNotFound)
        return range
    }

    // MARK: - 基础包裹与七种格式

    @Test("六种成对基础标签均可包裹并保留内层选区")
    func wrapsAllSixBasicTags() throws {
        let text = "你好世界"
        let selection = try nsRange(of: "你好", in: text)

        for tag in BBCodeFormatTag.allCases {
            let result = try #require(BBCodeFormatter.toggleTag(tag, in: text, selection: selection))
            #expect(result.text == "\(tag.openTag)你好\(tag.closeTag)世界")
            #expect(result.selection == NSRange(location: tag.openUTF16Length, length: 2))
            #expect(BBCodeFormatter.wrappingTags(in: result.text, selection: result.selection) == [tag])
        }
    }

    @Test("支持多层叠加高亮并按任意层级取消包裹")
    func stacksAndUnwrapsAnyLayer() throws {
        let first = try #require(
            BBCodeFormatter.toggleTag(.mask, in: "这句话里有剧透内容", selection: NSRange(location: 5, length: 2))
        )
        #expect(first.text == "这句话里有[mask]剧透[/mask]内容")
        #expect(first.selection == NSRange(location: 11, length: 2))

        let second = try #require(
            BBCodeFormatter.toggleTag(.bold, in: first.text, selection: first.selection)
        )
        #expect(second.text == "这句话里有[mask][b]剧透[/b][/mask]内容")
        #expect(second.selection == NSRange(location: 14, length: 2))
        #expect(BBCodeFormatter.wrappingTags(in: second.text, selection: second.selection) == [.mask, .bold])

        let third = try #require(
            BBCodeFormatter.toggleTag(.italic, in: second.text, selection: second.selection)
        )
        #expect(third.text == "这句话里有[mask][b][i]剧透[/i][/b][/mask]内容")
        #expect(
            BBCodeFormatter.wrappingTags(in: third.text, selection: third.selection) == [.mask, .bold, .italic]
        )

        // 取消最外层 [mask]
        let removedOuter = try #require(
            BBCodeFormatter.toggleTag(.mask, in: third.text, selection: third.selection)
        )
        #expect(removedOuter.text == "这句话里有[b][i]剧透[/i][/b]内容")
        #expect(
            BBCodeFormatter.wrappingTags(in: removedOuter.text, selection: removedOuter.selection)
                == [.bold, .italic]
        )

        // 从三层叠加里直接取消中间层 [b]
        let removedMiddle = try #require(
            BBCodeFormatter.toggleTag(.bold, in: third.text, selection: third.selection)
        )
        #expect(removedMiddle.text == "这句话里有[mask][i]剧透[/i][/mask]内容")
        #expect(
            BBCodeFormatter.wrappingTags(in: removedMiddle.text, selection: removedMiddle.selection)
                == [.mask, .italic]
        )
    }

    @Test("选区恰好包含整对标签时取消包裹，不跨越两个独立标签对")
    func unwrapsDirectSelectionWithoutCrossingPairs() throws {
        let single = "[u]你好[/u]"
        let unwrapped = try #require(
            BBCodeFormatter.toggleTag(.underline, in: single, selection: NSRange(location: 0, length: 9))
        )
        #expect(unwrapped == BBCodeEditResult(text: "你好", selection: NSRange(location: 0, length: 2)))

        let separatePairs = "[u]你好[/u] [u]世界[/u]"
        let wrapped = try #require(
            BBCodeFormatter.toggleTag(
                .underline,
                in: separatePairs,
                selection: NSRange(location: 0, length: separatePairs.utf16.count)
            )
        )
        #expect(wrapped.text == "[u][u]你好[/u] [u]世界[/u][/u]")
        #expect(wrapped.selection == NSRange(location: 3, length: separatePairs.utf16.count))
    }

    @Test("标签匹配不区分大小写")
    func matchesTagsCaseInsensitively() throws {
        let text = "[MASK][B]剧透[/B][/MASK]"
        let selection = try nsRange(of: "剧透", in: text)

        #expect(BBCodeFormatter.wrappingTags(in: text, selection: selection) == [.mask, .bold])

        let toggledBold = try #require(BBCodeFormatter.toggleTag(.bold, in: text, selection: selection))
        #expect(toggledBold.text == "[MASK]剧透[/MASK]")
        #expect(toggledBold.selection == NSRange(location: 6, length: 2))
        #expect(BBCodeFormatter.wrappingTags(in: toggledBold.text, selection: toggledBold.selection) == [.mask])

        let directUpper = "[CODE]let x = 1[/code]"
        let unwrappedCode = try #require(
            BBCodeFormatter.toggleTag(
                .code,
                in: directUpper,
                selection: NSRange(location: 0, length: directUpper.utf16.count)
            )
        )
        #expect(unwrappedCode.text == "let x = 1")
        #expect(unwrappedCode.selection == NSRange(location: 0, length: 9))
    }

    @Test("空选区插入成对标签并将光标置于标签内部")
    func insertsEmptyTagPair() throws {
        let result = try #require(BBCodeFormatter.insertEmptyTag(.code, in: "hello ", at: 6))
        #expect(result == BBCodeEditResult(text: "hello [code][/code]", selection: NSRange(location: 12, length: 0)))

        #expect(BBCodeFormatter.insertEmptyTag(.bold, in: "hello", at: -1) == nil)
        #expect(BBCodeFormatter.insertEmptyTag(.bold, in: "hello", at: 9) == nil)
    }

    @Test("链接标签包裹选区、支持折叠光标与空选区直插")
    func appliesLinks() throws {
        let wrappedSelected = try #require(
            BBCodeFormatter.applyLink(
                url: " https://bgm.tv ",
                in: "点这里打开",
                selection: NSRange(location: 1, length: 2),
                collapseToEnd: false
            )
        )
        #expect(wrappedSelected.text == "点[url=https://bgm.tv]这里[/url]打开")
        #expect(wrappedSelected.selection == NSRange(location: 1, length: 28))

        let wrappedCollapsed = try #require(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv",
                in: "点这里打开",
                selection: NSRange(location: 1, length: 2),
                collapseToEnd: true
            )
        )
        #expect(wrappedCollapsed.text == "点[url=https://bgm.tv]这里[/url]打开")
        #expect(wrappedCollapsed.selection == NSRange(location: 29, length: 0))

        #expect(
            BBCodeFormatter.applyLink(url: "   ", in: "点这里打开", selection: NSRange(location: 1, length: 2)) == nil
        )
        #expect(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv",
                in: "看看 ",
                selection: NSRange(location: 3, length: 0),
                allowEmptySelection: false
            ) == nil
        )

        let emptyInserted = try #require(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv",
                in: "看看 ",
                selection: NSRange(location: 3, length: 0),
                allowEmptySelection: true
            )
        )
        #expect(emptyInserted.text == "看看 [url=https://bgm.tv]https://bgm.tv[/url]")
        #expect(emptyInserted.selection == NSRange(location: 43, length: 0))
    }

    @Test("空选区、越界和溢出选区均安全返回 nil")
    func rejectsInvalidSelections() {
        #expect(BBCodeFormatter.toggleTag(.bold, in: "你好", selection: NSRange(location: 1, length: 0)) == nil)
        #expect(BBCodeFormatter.toggleTag(.bold, in: "你好", selection: NSRange(location: 0, length: 5)) == nil)
        #expect(BBCodeFormatter.toggleTag(.bold, in: "你好", selection: NSRange(location: NSNotFound, length: 0)) == nil)
        #expect(BBCodeFormatter.toggleTag(.bold, in: "你好", selection: NSRange(location: Int.max, length: 1)) == nil)
        #expect(BBCodeFormatter.wrappingTags(in: "你好", selection: NSRange(location: 0, length: 0)).isEmpty)
        #expect(BBCodeFormatter.wrappingTags(in: "你好", selection: NSRange(location: Int.max, length: 2)).isEmpty)
    }

    // MARK: - Unicode 选区与格式

    @Test("含代理对 Emoji 时按 UTF-16 选区准确包裹、叠加与取消")
    func handlesSurrogatePairEmojiSelections() throws {
        let text = "前😀剧透🎉后"
        // "前"(1) + "😀"(2) = 3，"剧透"占 2 个 UTF-16 码元
        let targetRange = try nsRange(of: "剧透", in: text)
        #expect(targetRange == NSRange(location: 3, length: 2))

        let masked = try #require(BBCodeFormatter.toggleTag(.mask, in: text, selection: targetRange))
        #expect(masked.text == "前😀[mask]剧透[/mask]🎉后")
        #expect(masked.selection == NSRange(location: 9, length: 2))

        let stacked = try #require(BBCodeFormatter.toggleTag(.bold, in: masked.text, selection: masked.selection))
        #expect(stacked.text == "前😀[mask][b]剧透[/b][/mask]🎉后")
        #expect(stacked.selection == NSRange(location: 12, length: 2))
        #expect(BBCodeFormatter.wrappingTags(in: stacked.text, selection: stacked.selection) == [.mask, .bold])

        // 直接选中代理对 Emoji 本身
        let emojiText = "A😀🎉B"
        let emojiRange = try nsRange(of: "😀🎉", in: emojiText)
        #expect(emojiRange == NSRange(location: 1, length: 4))
        let boldEmoji = try #require(BBCodeFormatter.toggleTag(.bold, in: emojiText, selection: emojiRange))
        #expect(boldEmoji.text == "A[b]😀🎉[/b]B")
        #expect(boldEmoji.selection == NSRange(location: 4, length: 4))

        let unwrapped = try #require(
            BBCodeFormatter.toggleTag(.bold, in: boldEmoji.text, selection: boldEmoji.selection)
        )
        #expect(unwrapped.text == emojiText)
        #expect(unwrapped.selection == emojiRange)
    }

    @Test("ZWJ 组合家庭 Emoji 与国旗 Emoji 选区及链接保持 UTF-16 对齐")
    func handlesZWJAndFlagEmoji() throws {
        let family = "👨‍👩‍👧‍👦"
        let text = "看\(family)和🇨🇳吧"
        let familyRange = try nsRange(of: family, in: text)
        #expect(familyRange.length == family.utf16.count)

        let linked = try #require(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv",
                in: text,
                selection: familyRange,
                collapseToEnd: true
            )
        )
        #expect(linked.text == "看[url=https://bgm.tv]\(family)[/url]和🇨🇳吧")
        #expect(linked.selection == NSRange(location: 1 + "[url=https://bgm.tv]\(family)[/url]".utf16.count, length: 0))

        // 在 ZWJ Emoji 之后的国旗上包裹删除线
        let flagRange = try nsRange(of: "🇨🇳", in: text)
        let struck = try #require(BBCodeFormatter.toggleTag(.strikethrough, in: text, selection: flagRange))
        #expect(struck.text == "看\(family)和[s]🇨🇳[/s]吧")
        #expect(BBCodeFormatter.wrappingTags(in: struck.text, selection: struck.selection) == [.strikethrough])
    }

    @Test("组合音标字符选区格式化保持完整")
    func handlesCombiningDiacritics() throws {
        let accented = "e\u{0301}"
        let text = "caf\(accented) 剧透"
        let accentedRange = try nsRange(of: accented, in: text)
        #expect(accentedRange == NSRange(location: 3, length: 2))

        let italic = try #require(BBCodeFormatter.toggleTag(.italic, in: text, selection: accentedRange))
        #expect(italic.text == "caf[i]\(accented)[/i] 剧透")
        #expect(italic.selection == NSRange(location: 6, length: 2))
        #expect(BBCodeFormatter.wrappingTags(in: italic.text, selection: italic.selection) == [.italic])
    }

    @Test("落入 UTF-16 代理对中间的非法偏移被安全拒绝")
    func rejectsSurrogatePairSplitOffsets() {
        let emoji = "😀"
        #expect(emoji.utf16.count == 2)

        #expect(BBCodeFormatter.toggleTag(.bold, in: emoji, selection: NSRange(location: 0, length: 1)) == nil)
        #expect(BBCodeFormatter.toggleTag(.bold, in: emoji, selection: NSRange(location: 1, length: 1)) == nil)
        #expect(BBCodeFormatter.insertEmptyTag(.bold, in: emoji, at: 1) == nil)
        #expect(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv",
                in: emoji,
                selection: NSRange(location: 1, length: 0),
                allowEmptySelection: true
            ) == nil
        )
    }

    @Test("含大小写长度会变化的 Unicode 字符（如 İ / ß）时标签匹配不偏位")
    func handlesCaseLengthChangingUnicodeChars() throws {
        let text = "İ[B]剧透[/B]ß"
        let targetRange = try nsRange(of: "剧透", in: text)
        #expect(targetRange == NSRange(location: 4, length: 2))
        #expect(BBCodeFormatter.wrappingTags(in: text, selection: targetRange) == [.bold])

        let unwrapped = try #require(BBCodeFormatter.toggleTag(.bold, in: text, selection: targetRange))
        #expect(unwrapped.text == "İ剧透ß")
        #expect(unwrapped.selection == NSRange(location: 1, length: 2))
    }

    @Test("格式化产物可被 BBCodeParser 正确解析")
    func roundTripsThroughBBCodeParser() throws {
        let masked = try #require(
            BBCodeFormatter.toggleTag(.mask, in: "剧透", selection: NSRange(location: 0, length: 2))
        )
        let stacked = try #require(
            BBCodeFormatter.toggleTag(.bold, in: masked.text, selection: masked.selection)
        )
        #expect(
            BBCodeParser.parse(stacked.text)
                == [.paragraph([.mask([.styled(.bold, [.text("剧透")])])])]
        )

        let linked = try #require(
            BBCodeFormatter.applyLink(
                url: "https://bgm.tv/dollars",
                in: "剧透",
                selection: NSRange(location: 0, length: 2)
            )
        )
        #expect(
            BBCodeParser.parse(linked.text)
                == [.paragraph([.link(url: "https://bgm.tv/dollars", label: [.text("剧透")])])]
        )
    }
}
