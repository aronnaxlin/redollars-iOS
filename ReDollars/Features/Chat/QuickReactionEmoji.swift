import SwiftUI
import UIKit

/// 内嵌的快捷反应表情。
///
/// 快捷贴的那几个表情**打进 App bundle**（`Resources/QuickEmoji/<code>.gif`），
/// 免得每次长按都现拉网络——弱网/被墙时会卡半天甚至加载不出（用户实测）。
/// 其余表情仍走网络。
@MainActor
enum QuickEmoji {

    /// 长按菜单顶部的快捷反应（对照 preact `CONTEXT_MENU_REACTIONS`）。
    static let codes = ["(bgm67)", "(bgm63)", "(bgm38)", "(bgm124)", "(bgm46)", "(bgm106)"]

    /// 解码后的动画 `UIImage` 缓存（仅主线程访问）。
    private static var cache: [String: UIImage] = [:]

    /// 取内嵌解码图；无对应资源返回 nil（调用方回退网络）。
    static func image(for code: String) -> UIImage? {
        if let cached = cache[code] { return cached }
        // "(bgm67)" → 资源名 "bgm67"
        let name = code.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        guard let url = Bundle.main.url(forResource: name, withExtension: "gif"),
              let data = try? Data(contentsOf: url),
              let image = ImageLoader.decode(data)
        else { return nil }
        cache[code] = image
        return image
    }
}

/// 表情小图：优先内嵌（离线/秒显、保留动图），回退网络，再回退文字。
///
/// ⚠️ 纯展示，**整体禁用命中测试**：内嵌走 `AnimatedImageView`（UIKit `UIImageView`），
/// 放进 `Button` 里时那层 UIView 会吞掉点击 → 快捷贴表情「点了没反应」（用户实测）。
/// `allowsHitTesting(false)` 让点击穿透回外层 Button。
struct EmojiIcon: View {
    let code: String
    var size: CGFloat = 30

    var body: some View {
        content.allowsHitTesting(false)
    }

    @ViewBuilder
    private var content: some View {
        if let img = QuickEmoji.image(for: code) {
            AnimatedImageView(image: img, contentMode: .scaleAspectFit)
                .frame(width: size, height: size)
        } else if let url = Smilies.urlFor(code) {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFit()
            } placeholder: {
                Color.clear
            }
            .frame(width: size, height: size)
        } else {
            Text(code).font(.caption2).frame(width: size, height: size)
        }
    }
}
