import SwiftUI

/// 图片墙：把会话里出现过的所有图片汇成网格，点开进大图查看器。
///
/// URL 由 `ChatStore.galleryImageURLs()` 从消息正文扫 `[img]` 得到（新→旧）。
/// 直接吃 `store` 而非静态快照，故往下翻到底会触发 `loadOlderIfNeeded()` 加载更早历史、
/// 图片随之增补（对照用户反馈：早期只显示已加载消息里的图，翻不出更早的）。
struct GalleryView: View {

    let store: ChatStore
    /// 侧栏嵌入时不显示「完成」。
    var showsDismissButton = true
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Pick?

    private struct Pick: Identifiable { let id = UUID(); let url: String }
    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 4)]

    var body: some View {
        let urls = store.galleryImageURLs()
        NavigationStack {
            Group {
                if urls.isEmpty {
                    ContentUnavailableView("暂无图片", systemImage: "photo.on.rectangle.angled")
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 4) {
                            ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                                RemoteImage(url: AppConfig.mediaURL(url))
                                    .frame(height: 112)
                                    .frame(maxWidth: .infinity)
                                    .clipShape(.rect(cornerRadius: 8))
                                    .contentShape(.rect)
                                    .onTapGesture { selected = Pick(url: url) }
                                    // 接近末尾（最旧端）→ 加载更早历史，图片随之增补。
                                    .onAppear {
                                        if index >= urls.count - 6 {
                                            Task { await store.loadOlderIfNeeded() }
                                        }
                                    }
                            }
                        }
                        .padding(6)

                        if store.isLoadingOlder {
                            ProgressView().padding(.vertical, 16)
                        } else if !store.hasReachedOldest {
                            // 兜底：图片很稀疏时，靠可见的最后一张可能触发不到，给个占位继续拉。
                            Color.clear.frame(height: 1)
                                .onAppear { Task { await store.loadOlderIfNeeded() } }
                        }
                    }
                }
            }
            .navigationTitle("图片墙")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if showsDismissButton {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        .fullScreenCover(item: $selected) { pick in
            GalleryLightbox(urlString: pick.url)
                .presentationBackground(.clear)
        }
    }
}

/// 大图查看器包装：`ImageLightbox` 本身不从 URL 自加载（image 为 nil 时只转圈），
/// 这里先经 `ImageLoader`（多为缩略图已缓存、瞬时命中）取到解码图再交给它。
private struct GalleryLightbox: View {

    let urlString: String
    @State private var image: UIImage?

    var body: some View {
        ImageLightbox(image: image, urlString: urlString)
            .task {
                guard let url = AppConfig.mediaURL(urlString) else { return }
                image = await ImageLoader.shared.image(for: url)
            }
    }
}
