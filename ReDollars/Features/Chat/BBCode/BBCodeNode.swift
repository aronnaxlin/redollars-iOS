import Foundation

/// BBCode 解析后的节点树。
///
/// 对照 `refs/preact/src/utils/bbcode.ts`，但**不产出 HTML** —— 产出原生节点，
/// 由 SwiftUI 渲染，媒体走 iOS 原生组件。保持忠实的是**语义**：
/// 哪些标签、嵌套规则、「引用内媒体降级为文字」、遮罩图特例、连续图片成网格。
///
/// ## 两层结构
///
/// 一条消息是若干 **block** 的竖直排列；block 内的文字是若干 **inline** 的水平流。
/// 块级标签（img/video/audio/file/code/quote）会打断文字流、各自成块 ——
/// 这与 preact 里「图片是 `<div>`、引用是 `<blockquote>`」的块级语义一致。
enum BBBlock: Equatable {
    /// 一段行内内容。可含换行（`.lineBreak`）。
    case paragraph([BBInline])
    /// 单图。
    case image(BBImage)
    /// 连续多图 —— 渲染成网格（对照 preact 的 `message-media-grid`）。
    case imageGrid([BBImage])
    case video(url: String)
    case audio(url: String)
    case file(url: String, name: String)
    /// 代码块。内容原样保留，**不再解析**（preact 用占位符保护）。
    case code(String)
    /// 引用块。`id` 非空时可点击跳转到原消息。
    /// 内部同样是块序列 —— 引用里可以有换行、甚至嵌套结构。
    case quote(id: String?, blocks: [BBBlock])
}

/// 图片。`masked` 对应 `[mask][img]...[/img][/mask]`，需要点一下才显示。
struct BBImage: Equatable {
    let url: String
    let masked: Bool
}

/// 行内节点。
indirect enum BBInline: Equatable {
    case text(String)
    case lineBreak
    /// 粗/斜/下划线/删除线。可嵌套。
    case styled(BBStyle, [BBInline])
    /// 剧透遮罩条 `[mask]...[/mask]`。
    case mask([BBInline])
    /// `[user=id]昵称[/user]` → 提及。
    case mention(id: String, name: String)
    /// `[url=...]标签[/url]` 或裸链接自动识别。
    case link(url: String, label: [BBInline])
    /// 表情：bgm / musume / blake 系列，以及自定义图片表情。
    /// `path` 是**相对路径或完整 URL**，渲染层负责归一化到 bgm.tv。
    /// `isLarge` 区分大尺寸动图（musume/blake），渲染尺寸不同。
    case smiley(path: String, isLarge: Bool)
    /// BMO 紧凑表情 `(bmoC…)`。`code` 为括号内原文（含 `bmoC` 前缀），
    /// 渲染层用 `BmoRenderer` 解码并合成 63×63 像素图。
    case bmo(code: String)
    /// 话题标签 `#tag`。
    case hashtag(String)
    /// 引用内媒体降级成的占位文字（如「[图片]」），本身可点开原链接。
    case mediaPlaceholder(label: String, url: String)
}

enum BBStyle: Equatable {
    case bold
    case italic
    case underline
    case strikethrough
}
