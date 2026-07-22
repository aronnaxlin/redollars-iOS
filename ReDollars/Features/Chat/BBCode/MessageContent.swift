import AVKit
import SwiftUI

/// 一条消息的富内容渲染：`[BBBlock]` → SwiftUI 视图，媒体走原生组件。
///
/// 气泡外观由 `MessageBubble` 决定：**纯媒体消息不套气泡**（贴近 iMessage 直接显示图片），
/// 含文字的消息才套。`isMediaOnly` 供上层判断。
struct MessageContent: View {

    let blocks: [BBBlock]
    let isOutgoing: Bool

    /// 整条消息的剧透揭示开关。含 `[mask]` 时由气泡加一个点击手势翻转。
    @State private var revealSpoilers = false

    static func isMediaBlock(_ block: BBBlock) -> Bool {
        switch block {
        case .image, .imageGrid, .video, .audio, .file: true
        case .paragraph, .code, .quote: false
        }
    }

    var body: some View {
        VStack(alignment: isOutgoing ? .trailing : .leading, spacing: 6) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                view(for: block)
            }
        }
        // 含剧透时，点一下整条消息揭开全部遮罩。
        // ⚠️ MVP：会与遮罩内链接的点击竞争（遮罩内嵌链接很少见），后续做成逐条黑条点开。
        .modifier(SpoilerReveal(enabled: containsMask, revealed: $revealSpoilers))
    }

    /// 消息里是否含 `[mask]`（只看段落层，遮罩图有自己的揭示逻辑）。
    private var containsMask: Bool {
        blocks.contains { block in
            if case .paragraph(let nodes) = block { return nodes.contains(where: Self.nodeHasMask) }
            return false
        }
    }

    private static func nodeHasMask(_ node: BBInline) -> Bool {
        switch node {
        case .mask: true
        case .styled(_, let children), .link(_, let children): children.contains(where: nodeHasMask)
        default: false
        }
    }

    @ViewBuilder
    private func view(for block: BBBlock) -> some View {
        switch block {
        case .paragraph(let nodes):
            InlineText(nodes: nodes, isOutgoing: isOutgoing, revealSpoilers: revealSpoilers)
                .textSelection(.enabled)
                // wrap + 纵向撑高、不横向截断（对照 refs/exyte-chat 的文本处理）——
                // 修回复消息正文被按单行理想宽度测量后截断加省略号的问题；短消息仍贴合内容。
                .fixedSize(horizontal: false, vertical: true)

        case .image(let image):
            MessageImage(image: image, maxWidth: 260)

        case .imageGrid(let images):
            MediaGrid(images: images)

        case .video(let url):
            VideoBlock(urlString: url)

        case .audio(let url):
            AudioBlock(urlString: url)

        case .file(let url, let name):
            FileRow(urlString: url, name: name)

        case .code(let code):
            CodeBlock(code: code)

        case .quote(let id, let blocks):
            QuoteBlock(id: id, blocks: blocks, isOutgoing: isOutgoing)
        }
    }
}

/// 仅在含剧透时挂上点击手势：点一下**揭开/收起**来回切（用户要求可再次点关闭）。
/// 无剧透的消息不挂，避免整块手势拦住选择/点击。
private struct SpoilerReveal: ViewModifier {
    let enabled: Bool
    @Binding var revealed: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(.rect)
                .onTapGesture { revealed.toggle() }
        } else {
            content
        }
    }
}

// MARK: - 回复预览

/// 被回复消息的紧凑预览。
///
/// 回复消息的正文是 `[quote=id][/quote]正文`（空引用已被解析层丢弃），被引用内容单独走
/// `reply_details` 下发。样式**克制**：一条细竖线（单一强调色）+ 昵称 + 一行内容预览，
/// **不套卡片、文字引用不放头像**（头像对纯文字引用是多余装饰）。
/// 只有**引用图片**时才显示缩略图 —— 此时缩略图即内容，不再重复「[图片]」文字。
/// 点击跳到原消息（若已加载）。
struct ReplyHeader: View {

    let reply: MessageDTO.ReplyDetails
    /// 所在气泡是否是自己发的 —— 决定强调色/预览色（蓝底上用白，灰底上用强调色）。
    var isOutgoing: Bool = false
    var onTap: (() -> Void)?

    private var accent: Color { isOutgoing ? .white : .accentColor }
    private var previewColor: Color { isOutgoing ? Color.white.opacity(0.75) : .secondary }

    /// 引用的是不是图片（有首图）。
    private var thumbURL: URL? {
        guard let img = reply.firstImage, !img.isEmpty else { return nil }
        return AppConfig.mediaURL(img)
    }

    var body: some View {
        let cleaned = Self.previewText(reply.content ?? "")
        // 有缩略图且正文只是纯媒体占位 → 缩略图已表意，不再显示「[图片]」这类冗余文字。
        let hideText = thumbURL != nil && Self.mediaPlaceholders.contains(cleaned)

        HStack(spacing: 7) {
            Rectangle()
                .fill(accent.opacity(isOutgoing ? 0.85 : 1))
                .frame(width: 2)
            if let thumbURL {
                RemoteImage(url: thumbURL)
                    .frame(width: 30, height: 30)
                    .clipShape(.rect(cornerRadius: 4))
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(reply.nickname ?? "匿名")
                    .font(.caption2).fontWeight(.semibold)
                    .foregroundStyle(accent)
                    .lineLimit(1)
                if !hideText {
                    // ⚠️ **不加 lineLimit** —— 用户要求任何地方都不能出现省略号。
                    // 靠 previewText 已把字数截短（≤40，自然 ≤2 行），够紧凑又不截断。
                    Text(cleaned.isEmpty ? "[图片]" : cleaned)
                        .font(.caption2)
                        .foregroundStyle(previewColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        // ⚠️ **不加 Spacer、也不加 maxWidth** —— 那会让引用框贪婪撑满、把气泡拉成统一宽（很割裂）。
        // 让它贴合自身内容，气泡宽度就由「引用预览」与「正文」里较宽者自然决定。
        .contentShape(.rect)
        .onTapGesture { onTap?() }
    }

    /// 纯媒体占位集合 —— 有缩略图时这些不再作为文字重复显示。
    static let mediaPlaceholders: Set<String> = ["[图片]", "[视频]", "[音频]", "[附件]", ""]

    /// 一行预览：媒体换占位符、其余 BBCode 标签剥掉、压空白、截 80 字（对照 android previewText）。
    static func previewText(_ content: String) -> String {
        var s = content
        let subs: [(String, String)] = [
            (#"\[img\][\s\S]*?\[/img\]"#, "[图片]"),
            (#"\[video\][\s\S]*?\[/video\]"#, "[视频]"),
            (#"\[audio\][\s\S]*?\[/audio\]"#, "[音频]"),
            (#"\[file=[^\]]*\][\s\S]*?\[/file\]"#, "[附件]"),
            (#"\[/?[a-zA-Z][^\]]*\]"#, ""),
            (#"\s+"#, " "),
        ]
        for (pattern, replacement) in subs {
            s = s.replacingOccurrences(
                of: pattern, with: replacement,
                options: [.regularExpression, .caseInsensitive])
        }
        // 截到 ≤40 字：够表意，又能自然控制在 ~2 行内、无需 lineLimit 省略号。
        return String(s.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40))
    }
}

// MARK: - 图片

/// 单张消息图片。点击看大图，长按弹保存/复制菜单，`masked` 时先遮盖点开。
struct MessageImage: View {

    let image: BBImage
    var maxWidth: CGFloat = 240
    /// 网格里用统一方块缩略图（更整齐）；单图按真实比例缩放。
    var square: Bool = false

    /// 单图允许的最大高度，避免长条图把气泡撑得很高。
    private let maxHeight: CGFloat = 320

    @State private var revealed = false
    /// 已解码的图，供尺寸计算、大图查看与长按保存/复制用。
    @State private var loaded: UIImage?
    @State private var showLightbox = false

    private var isCovered: Bool { image.masked && !revealed }

    /// 按图片真实比例，算出「装进 maxWidth×maxHeight 上限」的显示尺寸。
    /// ⚠️ `RemoteImage` 是 UIViewRepresentable，无固有尺寸传给 SwiftUI —— 不显式定 frame
    /// 就会摊成一大坨。必须由这里按真实比例给定。
    private var displaySize: CGSize {
        if square { return CGSize(width: maxWidth, height: maxWidth) }
        guard let loaded, loaded.size.width > 0, loaded.size.height > 0 else {
            return CGSize(width: 200, height: 150)   // 未加载时的占位比例
        }
        let natural = loaded.size
        var width = min(natural.width, maxWidth)
        var height = width * natural.height / natural.width
        if height > maxHeight {
            height = maxHeight
            width = height * natural.width / natural.height
        }
        return CGSize(width: width, height: height)
    }

    var body: some View {
        let url = AppConfig.mediaURL(image.url)
        RemoteImage(url: url, onLoad: { loaded = $0 })
            .frame(width: displaySize.width, height: displaySize.height)
            .clipShape(.rect(cornerRadius: 14))
            .overlay {
                if isCovered {
                    ZStack {
                        Rectangle().fill(.ultraThinMaterial)
                        Label("显示图片", systemImage: "eye.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    .clipShape(.rect(cornerRadius: 14))
                }
            }
            .contentShape(.rect)
            .onTapGesture {
                if isCovered {
                    revealed = true
                } else {
                    showLightbox = true
                }
            }
            // 长按 → 底部动作 sheet（遮盖态不给：隐藏的图不该被取出）。
            .modifier(ImageContextMenu(image: isCovered ? nil : loaded, urlString: image.url))
            .fullScreenCover(isPresented: $showLightbox) {
                ImageLightbox(image: loaded, urlString: image.url)
                    .presentationBackground(.clear)
            }
    }
}

/// 多图网格。2 张并排，≥3 张三列。统一方块缩略图，点开进大图。
struct MediaGrid: View {

    let images: [BBImage]

    private var columnCount: Int { images.count == 2 ? 2 : 3 }
    private var cell: CGFloat { columnCount == 2 ? 118 : 78 }

    private var columns: [GridItem] {
        Array(repeating: GridItem(.fixed(cell), spacing: 4), count: columnCount)
    }

    var body: some View {
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                MessageImage(image: image, maxWidth: cell, square: true)
            }
        }
        .fixedSize()
    }
}

// MARK: - 视频 / 音频

/// 视频：点开进全屏 **WKWebView** 播放。
///
/// ⚠️ **不能用 AVKit 内联播放**：上传后的视频落在 Cloudflare 托管质询后的主机
///（`lsky.ry.mk/f/…`），AVPlayer 无 `cf_clearance` 过不了质询、拿到的是 403 挑战页而非视频。
/// 只有浏览器引擎能解质询 → 交给 `WebVideoSheet`（见其文件注释）。故这里做成**可点卡片**。
struct VideoBlock: View {

    let urlString: String
    @State private var showPlayer = false

    var body: some View {
        Button {
            showPlayer = true
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.black)
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 46))
                    .foregroundStyle(.white.opacity(0.9))
                Text("视频")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(8)
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
            .frame(maxWidth: 260)
        }
        .buttonStyle(.plain)
        .fullScreenCover(isPresented: $showPlayer) {
            if let url = AppConfig.mediaURL(urlString) {
                WebVideoSheet(url: url).presentationBackground(.black)
            }
        }
    }

    /// 媒体主机在 Cloudflare 后，AVPlayer 默认 UA 会被 challenge（403）。
    /// iOS 16+ 用官方 `AVURLAssetHTTPUserAgentKey` 指定浏览器 UA —— 供 `AudioBlock` 复用。
    static func mediaItem(_ url: URL) -> AVPlayerItem {
        let asset = AVURLAsset(url: url, options: [AVURLAssetHTTPUserAgentKey: AppConfig.browserUA])
        return AVPlayerItem(asset: asset)
    }
}

/// 音频：紧凑的播放/暂停行。不做进度条 —— 够用即可，精细化留后续。
struct AudioBlock: View {

    let urlString: String

    @State private var player: AVPlayer?
    @State private var isPlaying = false

    var body: some View {
        Button {
            toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isPlaying ? "pause.circle.fill" : "play.circle.fill")
                    .font(.title2)
                Text("音频")
                    .font(.subheadline)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.fill.tertiary, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func toggle() {
        if player == nil, let url = AppConfig.mediaURL(urlString) {
            player = AVPlayer(playerItem: VideoBlock.mediaItem(url))
        }
        guard let player else { return }
        if isPlaying { player.pause() } else { player.play() }
        isPlaying.toggle()
    }
}

// MARK: - 附件 / 代码

struct FileRow: View {

    let urlString: String
    let name: String
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            if let url = AppConfig.mediaURL(urlString) { openURL(url) }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.fill").foregroundStyle(.secondary)
                Text(name).lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.fill.tertiary, in: .rect(cornerRadius: 10))
        }
        .buttonStyle(.plain)
    }
}

struct CodeBlock: View {

    let code: String

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Text(code)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .padding(10)
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 10))
    }
}

// MARK: - 引用

/// 引用块：左侧竖条 + 递归渲染内部块。
/// `id` 非空时理应可点击跳转到原消息 —— 跳转需要列表的 `ScrollViewProxy`，
/// 当前气泡拿不到，故暂为纯视觉，跳转留后续（与提及跳转同一套基础设施）。
struct QuoteBlock: View {

    let id: String?
    let blocks: [BBBlock]
    let isOutgoing: Bool

    var body: some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 2)
                .fill(.secondary)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    inner(block)
                }
            }
        }
        .padding(8)
        .background(.fill.quaternary, in: .rect(cornerRadius: 8))
    }

    @ViewBuilder
    private func inner(_ block: BBBlock) -> some View {
        switch block {
        case .paragraph(let nodes):
            InlineText(nodes: nodes, isOutgoing: isOutgoing, revealSpoilers: true)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        default:
            // 引用内的媒体已在解析阶段降级成占位文字，这里基本只会遇到段落；
            // 兜底把其余块也渲染出来，不至于漏内容。
            MessageContent(blocks: [block], isOutgoing: isOutgoing)
        }
    }
}
