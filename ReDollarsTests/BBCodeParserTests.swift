import Foundation
import Testing
@testable import ReDollars

/// BBCode 解析的 golden test。语义对照 `refs/preact/src/utils/bbcode.ts`。
@Suite("BBCode 解析")
struct BBCodeParserTests {

    // MARK: 纯文本 / 换行

    @Test("纯文本成单段落")
    func plainText() {
        #expect(BBCodeParser.parse("你好世界") == [.paragraph([.text("你好世界")])])
    }

    @Test("换行保留在段落内")
    func lineBreak() {
        #expect(BBCodeParser.parse("a\nb") == [.paragraph([.text("a"), .lineBreak, .text("b")])])
    }

    @Test("首尾空行被裁掉")
    func trimEdges() {
        #expect(BBCodeParser.parse("\n\n正文\n\n") == [.paragraph([.text("正文")])])
    }

    // MARK: 行内样式

    @Test("粗体")
    func bold() {
        #expect(BBCodeParser.parse("[b]粗[/b]") == [.paragraph([.styled(.bold, [.text("粗")])])])
    }

    @Test("样式嵌套")
    func nestedStyle() {
        #expect(
            BBCodeParser.parse("[b]粗[i]斜[/i][/b]")
            == [.paragraph([.styled(.bold, [.text("粗"), .styled(.italic, [.text("斜")])])])]
        )
    }

    @Test("四种样式标签")
    func allStyles() {
        #expect(BBCodeParser.parse("[u]x[/u]") == [.paragraph([.styled(.underline, [.text("x")])])])
        #expect(BBCodeParser.parse("[s]x[/s]") == [.paragraph([.styled(.strikethrough, [.text("x")])])])
    }

    @Test("大小写不敏感")
    func caseInsensitive() {
        #expect(BBCodeParser.parse("[B]x[/B]") == [.paragraph([.styled(.bold, [.text("x")])])])
    }

    @Test("未闭合样式当普通文字")
    func unclosedStyle() {
        #expect(BBCodeParser.parse("[b]没闭合") == [.paragraph([.text("[b]没闭合")])])
    }

    // MARK: 提及 / 链接

    @Test("用户提及")
    func mention() {
        #expect(
            BBCodeParser.parse("[user=744160]阿宅[/user]")
            == [.paragraph([.mention(id: "744160", name: "阿宅")])]
        )
    }

    @Test("带标签的链接")
    func labeledLink() {
        #expect(
            BBCodeParser.parse("[url=https://bgm.tv/x]看这里[/url]")
            == [.paragraph([.link(url: "https://bgm.tv/x", label: [.text("看这里")])])]
        )
    }

    @Test("链接 URL 里的等号归 attr")
    func linkWithQuery() {
        #expect(
            BBCodeParser.parse("[url=https://x.com/?a=b]t[/url]")
            == [.paragraph([.link(url: "https://x.com/?a=b", label: [.text("t")])])]
        )
    }

    @Test("裸链接自动识别")
    func autoURL() {
        #expect(
            BBCodeParser.parse("看 https://bgm.tv/dollars 吧")
            == [.paragraph([
                .text("看 "),
                .link(url: "https://bgm.tv/dollars", label: [.text("https://bgm.tv/dollars")]),
                .text(" 吧"),
            ])]
        )
    }

    // MARK: 表情

    @Test("bgm 表情")
    func bgmSmiley() {
        #expect(
            BBCodeParser.parse("(bgm38)")
            == [.paragraph([.smiley(path: "/img/smiles/tv/15.gif", isLarge: false)])]
        )
    }

    @Test("musume 大表情")
    func musumeSmiley() {
        #expect(
            BBCodeParser.parse("(musume_07)")
            == [.paragraph([.smiley(path: "/img/smiles/musume/musume_07.gif", isLarge: true)])]
        )
    }

    @Test("越界的表情当普通文字")
    func outOfRangeSmiley() {
        #expect(BBCodeParser.parse("(bgm999)") == [.paragraph([.text("(bgm999)")])])
    }

    @Test("bmoC 紧凑码解析为 bmo 节点")
    func bmoCompactNode() {
        #expect(BBCodeParser.parse("(bmoC_hello)") == [.paragraph([.bmo(code: "bmoC_hello")])])
    }

    @Test("旧式 (bmo_name) 仍当普通文字")
    func legacyBmoAsText() {
        #expect(BBCodeParser.parse("(bmo_name)") == [.paragraph([.text("(bmo_name)")])])
    }

    // MARK: 媒体（块级）

    @Test("单张图片成块")
    func singleImage() {
        #expect(
            BBCodeParser.parse("[img]https://lsky.ry.mk/a.webp[/img]")
            == [.image(BBImage(url: "https://lsky.ry.mk/a.webp", masked: false))]
        )
    }

    @Test("连续图片合并成网格")
    func imageGrid() {
        let out = BBCodeParser.parse("[img]https://x/1.png[/img]\n[img]https://x/2.png[/img]")
        #expect(out == [.imageGrid([
            BBImage(url: "https://x/1.png", masked: false),
            BBImage(url: "https://x/2.png", masked: false),
        ])])
    }

    @Test("遮罩图特例")
    func maskedImage() {
        #expect(
            BBCodeParser.parse("[mask][img]https://x/s.png[/img][/mask]")
            == [.image(BBImage(url: "https://x/s.png", masked: true))]
        )
    }

    @Test("非法图片 URL 当普通文字")
    func invalidImage() {
        #expect(BBCodeParser.parse("[img]not a url[/img]") == [.paragraph([.text("[img]not a url[/img]")])])
    }

    @Test("视频 / 音频 / 附件")
    func media() {
        #expect(BBCodeParser.parse("[video]https://x/v.mp4[/video]") == [.video(url: "https://x/v.mp4")])
        #expect(BBCodeParser.parse("[audio]https://x/a.mp3[/audio]") == [.audio(url: "https://x/a.mp3")])
        #expect(
            BBCodeParser.parse("[file=报告.pdf]https://x/f.pdf[/file]")
            == [.file(url: "https://x/f.pdf", name: "报告.pdf")]
        )
    }

    // MARK: 代码

    @Test("代码块内容不解析")
    func codeNotParsed() {
        #expect(BBCodeParser.parse("[code][b]raw[/b][/code]") == [.code("[b]raw[/b]")])
    }

    // MARK: 引用

    @Test("带 id 的引用")
    func quoteWithID() {
        #expect(
            BBCodeParser.parse("[quote=8450400]原话[/quote]")
            == [.quote(id: "8450400", blocks: [.paragraph([.text("原话")])])]
        )
    }

    @Test("空引用被丢弃")
    func emptyQuoteDropped() {
        #expect(BBCodeParser.parse("[quote=1][/quote]正文") == [.paragraph([.text("正文")])])
    }

    @Test("引用内的图片降级成占位文字")
    func mediaInsideQuoteCollapses() {
        #expect(
            BBCodeParser.parse("[quote][img]https://x/i.png[/img]看图[/quote]")
            == [.quote(id: nil, blocks: [.paragraph([
                .mediaPlaceholder(label: "[图片]", url: "https://x/i.png"),
                .text("看图"),
            ])])]
        )
    }

    // MARK: 遮罩

    @Test("文字遮罩")
    func textMask() {
        #expect(
            BBCodeParser.parse("[mask]剧透[/mask]")
            == [.paragraph([.mask([.text("剧透")])])]
        )
    }

    // MARK: 话题标签

    @Test("话题标签")
    func hashtag() {
        #expect(
            BBCodeParser.parse("聊聊 #动画 好吗")
            == [.paragraph([.text("聊聊 "), .hashtag("动画"), .text(" 好吗")])]
        )
    }

    @Test("C# 不是话题标签")
    func hashNotTag() {
        #expect(BBCodeParser.parse("我用 C# 写") == [.paragraph([.text("我用 C# 写")])])
    }

    // MARK: 组合

    @Test("图文混排：文字段 + 图片块分开")
    func mixedTextAndImage() {
        let out = BBCodeParser.parse("看这个\n[img]https://x/p.png[/img]")
        #expect(out == [
            .paragraph([.text("看这个")]),
            .image(BBImage(url: "https://x/p.png", masked: false)),
        ])
    }
}
