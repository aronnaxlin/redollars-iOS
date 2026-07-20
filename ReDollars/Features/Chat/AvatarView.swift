import SwiftUI
import OSLog

/// 带内存缓存的头像视图。
///
/// ⚠️ **为什么不用 `AsyncImage`**：`AsyncImage` 的请求生命周期绑定视图实例，
/// 视图一被重建，正在进行的请求就被取消（`NSURLErrorCancelled` / -999）。
/// 聊天列表在实时消息与在线人数驱动下会频繁重建，头像因此永远加载不完 ——
/// Phase 1 实测踩过：40 条消息的头像全是灰圈，日志里全是 -999。
///
/// 这里改为**按 URL 缓存到进程级 actor**，加载完成后视图重建也不会重来。
struct AvatarView: View {

    let url: URL?
    var size: CGFloat = 30

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Circle().fill(.quaternary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(.circle)
        .task(id: url) {
            guard let url else { return }
            image = await AvatarCache.shared.image(for: url)
        }
    }
}

/// 进程级头像缓存。同一 URL 只下载一次，并发请求合流。
actor AvatarCache {

    static let shared = AvatarCache()

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "avatar")
    private var cache: [URL: UIImage] = [:]
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]

    /// 上限很粗糙，Phase 4 做性能打磨时再换成 NSCache + 磁盘层
    private let capacity = 300

    func image(for url: URL) async -> UIImage? {
        if let cached = cache[url] { return cached }

        if let running = inFlight[url] {
            return await running.value
        }

        let task = Task<UIImage?, Never> { [logger] in
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                return UIImage(data: data)
            } catch {
                logger.error("头像下载失败 \(url.absoluteString, privacy: .public)：\(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
        inFlight[url] = task

        let result = await task.value
        inFlight[url] = nil

        if let result {
            if cache.count >= capacity {
                cache.removeAll(keepingCapacity: true)
            }
            cache[url] = result
        }
        return result
    }
}
