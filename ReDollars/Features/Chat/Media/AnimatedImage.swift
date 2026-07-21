import ImageIO
import OSLog
import SwiftUI
import UIKit

/// 进程级图片加载 + 解码。**GIF / 动图 WebP 解成多帧动画 `UIImage`**。
///
/// 不用 `AsyncImage`（请求绑视图实例，列表重建会取消请求，Phase 1 踩过）。
/// 缓存的是**解码后的 `UIImage`**（动图带 `.images`），避免重复解帧。
actor ImageLoader {

    static let shared = ImageLoader()

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "media")
    private var cache: [URL: UIImage] = [:]
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let capacity = 200

    /// 落盘后的预览文件缓存（QuickLook 只认文件 URL）。
    private var fileCache: [URL: URL] = [:]

    func image(for url: URL) async -> UIImage? {
        if let cached = cache[url] { return cached }
        if let running = inFlight[url] { return await running.value }

        let task = Task<UIImage?, Never> { [logger] in
            do {
                let (data, _) = try await URLSession.shared.data(for: Self.mediaRequest(url))
                return Self.decode(data)
            } catch {
                logger.error("媒体下载失败 \(url.absoluteString, privacy: .public)：\(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        inFlight[url] = task
        let result = await task.value
        inFlight[url] = nil

        if let result {
            if cache.count >= capacity { cache.removeAll(keepingCapacity: true) }
            cache[url] = result
        }
        return result
    }

    /// 下载原始数据落盘成本地文件，返回 URL —— 供 QuickLook 预览（保留 GIF 动画）。
    /// 扩展名优先取自 URL，取不到则按魔数嗅探，QuickLook 靠它选渲染器。
    func fileURL(for url: URL) async -> URL? {
        if let cached = fileCache[url], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard let (data, _) = try? await URLSession.shared.data(for: Self.mediaRequest(url)) else { return nil }

        let ext = Self.fileExtension(url: url, data: data)
        let name = "preview-\(abs(url.absoluteString.hashValue)).\(ext)"
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(name)
        do {
            try data.write(to: dest, options: .atomic)
            fileCache[url] = dest
            return dest
        } catch {
            logger.error("预览文件写入失败：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// 媒体主机（up.ry.mk / lsky.ry.mk / bgm.tv）多在 Cloudflare 后，非浏览器 UA 会被 challenge（403）。
    /// 统一带浏览器 UA 抓取（与 BMO / 上传一致）。
    private nonisolated static func mediaRequest(_ url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue(AppConfig.browserUA, forHTTPHeaderField: "User-Agent")
        return req
    }

    private nonisolated static func fileExtension(url: URL, data: Data) -> String {
        let known: Set<String> = ["gif", "png", "jpg", "jpeg", "webp", "heic", "mp4", "mov"]
        let pathExt = url.pathExtension.lowercased()
        if known.contains(pathExt) { return pathExt }

        // 魔数嗅探
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0x47, 0x49, 0x46]) { return "gif" }                 // GIF
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }           // PNG
        if bytes.starts(with: [0xFF, 0xD8]) { return "jpg" }                       // JPEG
        if bytes.count >= 12,
           bytes[0...3] == [0x52, 0x49, 0x46, 0x46], bytes[8...11] == [0x57, 0x45, 0x42, 0x50] {
            return "webp"                                                          // RIFF....WEBP
        }
        return "jpg"
    }

    /// 多帧则合成动画 `UIImage`；单帧走普通解码。
    /// ⚠️ 各帧时长不均时，`animatedImage(with:duration:)` 只能用**总时长均摊** ——
    /// 速度大体正确，逐帧精确时序是后续事项。
    nonisolated static func decode(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return UIImage(data: data)
        }
        let count = CGImageSourceGetCount(source)
        guard count > 1 else { return UIImage(data: data) }

        var frames: [UIImage] = []
        var duration: Double = 0
        for index in 0..<count {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
            frames.append(UIImage(cgImage: cgImage))
            duration += frameDelay(source, index)
        }
        guard !frames.isEmpty else { return UIImage(data: data) }
        if duration <= 0 { duration = Double(frames.count) * 0.1 }
        return UIImage.animatedImage(with: frames, duration: duration)
    }

    /// 读单帧延时（GIF 用 GIF 字典，动图 WebP 用 WebP 字典）。
    private nonisolated static func frameDelay(_ source: CGImageSource, _ index: Int) -> Double {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        else { return 0.1 }

        for key in [kCGImagePropertyGIFDictionary, kCGImagePropertyWebPDictionary] {
            if let dict = props[key] as? [CFString: Any] {
                let unclamped = dict[kCGImagePropertyGIFUnclampedDelayTime] as? Double
                let clamped = dict[kCGImagePropertyGIFDelayTime] as? Double
                let delay = unclamped ?? clamped ?? 0.1
                return delay < 0.011 ? 0.1 : delay   // 太小的延时归一到 0.1，与浏览器行为一致
            }
        }
        return 0.1
    }
}

/// 播放动图的 `UIImageView` 包装。静态图也走这里（`.images` 为空则不动）。
struct AnimatedImageView: UIViewRepresentable {

    let image: UIImage?
    var contentMode: UIView.ContentMode = .scaleAspectFill

    func makeUIView(context: Context) -> UIImageView {
        let view = UIImageView()
        view.contentMode = contentMode
        view.clipsToBounds = true
        // 尺寸完全由 SwiftUI 的 frame 决定，别让固有尺寸把布局撑开
        view.setContentHuggingPriority(.defaultLow, for: .horizontal)
        view.setContentHuggingPriority(.defaultLow, for: .vertical)
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        return view
    }

    func updateUIView(_ view: UIImageView, context: Context) {
        view.contentMode = contentMode
        // ⚠️ 同一张图不要重设 —— 否则每次滚动触发的 updateUIView 都会打断并重启 GIF 动画。
        guard view.image !== image else { return }
        view.image = image
        if image?.images != nil {
            view.startAnimating()
        } else {
            view.stopAnimating()
        }
    }
}

/// 异步远程图片（静态 + 动图统一）。加载中占位，失败提示。
/// `onLoad` 回传解码后的图，供上层拿宽高比排版。
struct RemoteImage: View {

    let url: URL?
    var contentMode: UIView.ContentMode = .scaleAspectFill
    var onLoad: ((UIImage) -> Void)?

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        Group {
            if let image {
                AnimatedImageView(image: image, contentMode: contentMode)
            } else if failed {
                placeholder(system: "photo.badge.exclamationmark")
            } else {
                placeholder(system: nil)
            }
        }
        .task(id: url) {
            failed = false
            image = nil
            guard let url else { return }
            let loaded = await ImageLoader.shared.image(for: url)
            image = loaded
            failed = loaded == nil
            if let loaded { onLoad?(loaded) }
        }
    }

    private func placeholder(system: String?) -> some View {
        ZStack {
            Rectangle().fill(.fill.quaternary)
            if let system {
                Image(systemName: system).foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
    }
}
