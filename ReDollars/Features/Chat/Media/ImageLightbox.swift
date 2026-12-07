import Photos
import SwiftUI
import UIKit

/// 图片保存/复制动作。PhotoKit（显式申请「仅添加」授权），动图从**原始文件**存、保留 GIF。
enum ImageActions {

    /// 从本地文件存相册 —— 保留原格式（GIF 仍是动图）。
    static func saveFile(_ fileURL: URL) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, fileURL: fileURL, options: nil)
            }
        }
    }


    static func saveImage(_ image: UIImage) {
        PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
            guard status == .authorized || status == .limited else { return }
            PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }
        }
    }

    static func copyImage(_ image: UIImage) {
        UIPasteboard.general.image = image
    }

    static func copyLink(_ urlString: String) {
        UIPasteboard.general.string = AppConfig.mediaURL(urlString)?.absoluteString ?? urlString
    }
}

/// 长按图片弹出的动作菜单（消息缩略图上的快捷入口）。
///
/// ⚠️ **不能用锚定源视图的弹层**（`.contextMenu` / `Menu`）：本 App 消息列表是倒置 `UITableView`
///（整表 180° + 每行反转），这类弹层长按时要把源视图「抬起」并按其坐标定位 —— 倒置表的变换
/// 让它算到**左上角**、图也被抬走消失（contextMenu 还会额外倒转预览）。二者都试过、都坏。
/// **只有从底部弹的、不锚定源的弹层可靠** → 用系统 `confirmationDialog`（iOS 26 操作表样式），
/// 与设备圆角天然连续、无需自定义。遮盖/未加载（image==nil）时不挂 —— 隐藏的图不该被长按取出。
struct ImageContextMenu: ViewModifier {

    let image: UIImage?
    let urlString: String
    @State private var showActions = false

    func body(content: Content) -> some View {
        if let image {
            content
                .onLongPressGesture(minimumDuration: 0.4) { showActions = true }
                .confirmationDialog("", isPresented: $showActions) {
                    Button("保存到相册") {
                        Task {
                            if let url = AppConfig.mediaURL(urlString),
                               let file = await ImageLoader.shared.fileURL(for: url) {
                                ImageActions.saveFile(file)
                            } else {
                                ImageActions.saveImage(image)
                            }
                        }
                    }
                    Button("复制图片") { ImageActions.copyImage(image) }
                    Button("复制链接") { ImageActions.copyLink(urlString) }
                }
        } else {
            content
        }
    }
}


/// 全屏看图（Photos/Telegram 式，自定义 —— 原生 QuickLook 无拖动下滑关闭）。
///
/// 体验：工具栏**默认显示**、单击切换隐藏/显示；双指缩放、双击放大/复位；
/// 未放大时**拖动图片下滑关闭**（跟手 + 背景渐隐 + 轻微缩小）。
struct ImageLightbox: View {

    let image: UIImage?
    let urlString: String

    @State private var fullImage: UIImage?
    private var shownImage: UIImage? { fullImage ?? image }

    @Environment(\.dismiss) private var dismiss

    // 缩放态
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    // 下滑关闭态（仅未放大时）
    @State private var dismissDrag: CGSize = .zero
    /// 已越过阈值、正在收尾淡出。
    @State private var closing = false
    // 工具栏可见性（默认显示，单击切换）
    @State private var chromeVisible = true
    @State private var savedToast = false

    private var dragProgress: Double { Double(min(abs(dismissDrag.height) / 320, 1)) }

    var body: some View {
        ZStack {
            // 拖动时**完全淡出**到透明（不是只淡到 30%），让下方聊天干净显露，
            // 不残留黑底 —— 否则下滑时黑边看着像跟着一起动。收尾时也一并到 0。
            Color.black.opacity(closing ? 0 : 1 - dragProgress).ignoresSafeArea()

            Group {
                if let shownImage {
                    AnimatedImageView(image: shownImage, contentMode: .scaleAspectFit)
                } else {
                    ProgressView().tint(.white)
                }
            }
            .scaleEffect(scale * (1 - CGFloat(dragProgress) * 0.15))
            .offset(scale > 1 ? offset : dismissDrag)
            // 收尾走**原地淡出**，不做大位移 transform —— UIImageView 大幅平移 + 系统
            // 消失动画接力会顿。淡出对图层很顺。
            .opacity(closing ? 0 : 1)
        }
        // ⚠️ 手势挂在**全屏容器**上 —— 图片视图是 UIViewRepresentable、无固有尺寸、命中区几乎为零。
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .gesture(magnification.simultaneously(with: drag))
        .onTapGesture(count: 2) { toggleZoom() }
        .onTapGesture { withAnimation(.snappy) { chromeVisible.toggle() } }
        .overlay { controls }
        .overlay(alignment: .top) { toast }
        .statusBarHidden()
        .task(id: urlString) {
            guard let url = AppConfig.mediaURL(urlString),
                  let original = await ImageLoader.shared.originalImage(for: url) else { return }
            fullImage = original
        }
    }

    // MARK: 控件

    private var controls: some View {
        VStack {
            HStack(spacing: 12) {
                Spacer()
                circleButton("arrow.down.to.line") { saveCurrent() }
                circleButton("xmark") { dismiss() }
            }
            Spacer()
        }
        .padding()
        // 单击隐藏 + 下滑时一并淡出
        .opacity(chromeVisible ? (1 - dragProgress) : 0)
    }

    @ViewBuilder
    private var toast: some View {
        if savedToast {
            Label("已保存", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: .capsule)
                .padding(.top, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func circleButton(_ system: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: system)
                .font(.headline)
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(.ultraThinMaterial, in: .circle)
        }
    }

    // MARK: 手势

    private var magnification: some Gesture {
        MagnifyGesture()
            .onChanged { value in scale = min(max(lastScale * value.magnification, 1), 5) }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1 { withAnimation(.snappy) { resetPan() } }
            }
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                if scale > 1 {
                    offset = CGSize(
                        width: lastOffset.width + value.translation.width,
                        height: lastOffset.height + value.translation.height
                    )
                } else {
                    dismissDrag = value.translation
                }
            }
            .onEnded { value in
                if scale > 1 {
                    lastOffset = offset
                } else if value.translation.height > 120 {
                    closeSmoothly()
                } else {
                    withAnimation(.snappy) { dismissDrag = .zero }
                }
            }
    }

    private func toggleZoom() {
        withAnimation(.snappy) {
            if scale > 1 {
                scale = 1; lastScale = 1; resetPan()
            } else {
                scale = 2.5; lastScale = 2.5
            }
        }
    }

    private func resetPan() { offset = .zero; lastOffset = .zero }

    /// 越过阈值后的收尾：原地淡出 → 关掉系统消失动画后立即 dismiss。
    /// ⚠️ 不要「甩出屏 + 系统下滑」两段接力 —— UIImageView 大位移 transform 交接会顿。
    private func closeSmoothly() {
        withAnimation(.easeOut(duration: 0.2)) { closing = true }
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            // 内容已淡到透明，系统再滑一下反而多余且易顿 —— 关掉动画瞬时移除封面。
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { dismiss() }
        }
    }

    /// 下载：走原始文件保存，保留 GIF 动画。
    private func saveCurrent() {
        guard let url = AppConfig.mediaURL(urlString) else { return }
        Task {
            guard let fileURL = await ImageLoader.shared.fileURL(for: url) else { return }
            ImageActions.saveFile(fileURL)
            withAnimation(.snappy) { savedToast = true }
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation(.snappy) { savedToast = false }
        }
    }
}
