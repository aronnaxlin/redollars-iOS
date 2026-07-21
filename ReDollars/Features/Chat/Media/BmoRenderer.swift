import OSLog
import SwiftUI
import UIKit

/// bmo.js 渲染的原生移植（对照 `refs/android` 的 `BmoRenderer.kt`）：
/// 解码 `(bmoC…)` → 从 bgm.tv 抓部件 PNG（磁盘缓存、浏览器 UA 过 Cloudflare）→
/// 63×63 合成——逐层「居中平移 + 旋转 + 翻转缩放」拉满画布、像素艺术不插值、逐像素 HSL 偏移，
/// 再按 (layer, category, order) 叠放。
actor BmoRenderer {

    static let shared = BmoRenderer()

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "bmo")
    private static let size = 63   // bmo.js DEFAULT_WIDTH/HEIGHT

    private lazy var cacheDir: URL = {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("bmo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private var renders: [String: UIImage] = [:]
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var parts: [String: UIImage] = [:]
    private var table: [BmoCodec.Meta]?
    private let renderCap = 256

    /// 渲染一个紧凑 BMO 码；码或部件无法解析时返回 nil（调用方回退成文字）。
    func render(_ code: String) async -> UIImage? {
        if let cached = renders[code] { return cached }
        if let running = inFlight[code] { return await running.value }

        let task = Task<UIImage?, Never> { await self.doRender(code) }
        inFlight[code] = task
        let result = await task.value
        inFlight[code] = nil
        if let result {
            if renders.count >= renderCap { renders.removeAll(keepingCapacity: true) }
            renders[code] = result
        }
        return result
    }

    private func doRender(_ code: String) async -> UIImage? {
        guard let table = await loadTable() else { return nil }
        guard let items = BmoCodec.decode(code, table: table), !items.isEmpty else { return nil }

        var layers: [UIImage] = []
        for item in items {
            guard let part = await loadPart(item.meta.src) else { return nil }
            layers.append(Self.renderLayer(item, part: part))
        }
        return Self.composite(layers)
    }

    // MARK: - manifest 表（内存 → 磁盘 → 网络）

    private func loadTable() async -> [BmoCodec.Meta]? {
        if let table { return table }
        let file = cacheDir.appendingPathComponent("manifest.json")
        var data = await fetch(AppConfig.bmoManifest)
        if let data { try? data.write(to: file) }
        if data == nil { data = try? Data(contentsOf: file) }
        guard let data, let categories = BmoCodec.parseManifest(data) else { return nil }
        let built = BmoCodec.buildTable(categories)
        table = built
        return built
    }

    // MARK: - 部件位图（内存 → 磁盘 → 网络）

    private func loadPart(_ src: String) async -> UIImage? {
        if let cached = parts[src] { return cached }
        let file = cacheDir.appendingPathComponent(String(src.split(separator: "/").last ?? "part"))
        var data = try? Data(contentsOf: file)
        if data == nil {
            data = await fetch(AppConfig.bmoBase + src)
            if let data { try? data.write(to: file) }
        }
        guard let data, let image = UIImage(data: data) else { return nil }
        parts[src] = image
        return image
    }

    private func fetch(_ urlString: String) async -> Data? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.setValue(AppConfig.browserUA, forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                logger.error("BMO 抓取 HTTP \(http.statusCode) \(urlString, privacy: .public)")
                return nil
            }
            return data
        } catch {
            logger.error("BMO 抓取失败 \(urlString, privacy: .public)：\(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    // MARK: - 合成（CoreGraphics，坐标同 Android Canvas：左上原点、y 向下）

    /// 单层渲染：把部件按 item 的平移/旋转/翻转缩放画到 63×63 画布（居中、不插值）。
    private nonisolated static func renderLayer(_ item: BmoCodec.Item, part: UIImage) -> UIImage {
        let s = CGFloat(size)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format)
        let layer = renderer.image { rctx in
            let cg = rctx.cgContext
            cg.interpolationQuality = .none
            cg.translateBy(x: s / 2 + CGFloat(item.dx), y: s / 2 + CGFloat(item.dy))
            if item.rotation != 0 { cg.rotate(by: CGFloat(item.rotation) * .pi / 180) }
            cg.scaleBy(
                x: CGFloat(item.scaleX) * (item.flipH ? -1 : 1),
                y: CGFloat(item.scaleY) * (item.flipV ? -1 : 1)
            )
            part.draw(in: CGRect(x: -s / 2, y: -s / 2, width: s, height: s))
        }
        if item.hue != 0 || item.light != 0 || item.sat != 0 {
            return applyHsl(layer, hue: item.hue, light: item.light, sat: item.sat) ?? layer
        }
        return layer
    }

    /// 叠放各层。
    private nonisolated static func composite(_ layers: [UIImage]) -> UIImage {
        let s = CGFloat(size)
        let format = UIGraphicsImageRendererFormat.preferred()
        format.scale = 1
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: format)
        return renderer.image { rctx in
            rctx.cgContext.interpolationQuality = .none
            for layer in layers {
                layer.draw(in: CGRect(x: 0, y: 0, width: s, height: s))
            }
        }
    }

    // MARK: - 逐像素 HSL 偏移（bmo.js applyColorAdjust；h 0..360、s/l 0..100）

    private nonisolated static func applyHsl(_ image: UIImage, hue: Int, light: Int, sat: Int) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let w = cgImage.width, h = cgImage.height
        guard w > 0, h > 0 else { return nil }
        let bytesPerRow = w * 4
        var buffer = [UInt8](repeating: 0, count: h * bytesPerRow)
        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        // ⚠️ 指针只在闭包内有效：绘制必须在闭包内完成，不能把 CGContext 带出来用。
        let drawn = buffer.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: bytesPerRow, space: cs, bitmapInfo: info) else { return false }
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        var i = 0
        while i < buffer.count {
            let a = buffer[i + 3]
            if a != 0 {
                var (hh, ss, ll) = rgbToHsl(buffer[i], buffer[i + 1], buffer[i + 2])
                hh = (hh + Float(hue) + 360).truncatingRemainder(dividingBy: 360)
                ss = min(max(ss + Float(sat), 0), 100)
                ll = min(max(ll + Float(light), 0), 100)
                let (r, g, b) = hslToRgb(hh, ss, ll)
                buffer[i] = r; buffer[i + 1] = g; buffer[i + 2] = b
            }
            i += 4
        }
        guard let out = buffer.withUnsafeMutableBytes({ raw -> CGImage? in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: bytesPerRow, space: cs, bitmapInfo: info) else { return nil }
            return c.makeImage()
        }) else { return nil }
        return UIImage(cgImage: out)
    }

    private nonisolated static func rgbToHsl(_ r255: UInt8, _ g255: UInt8, _ b255: UInt8) -> (Float, Float, Float) {
        let r = Float(r255) / 255, g = Float(g255) / 255, b = Float(b255) / 255
        let mx = max(r, g, b), mn = min(r, g, b)
        var hh: Float = 0, ss: Float = 0
        let ll = (mx + mn) / 2
        if mx != mn {
            let d = mx - mn
            ss = ll > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
            if mx == r { hh = (g - b) / d + (g < b ? 6 : 0) }
            else if mx == g { hh = (b - r) / d + 2 }
            else { hh = (r - g) / d + 4 }
            hh /= 6
        }
        return (hh * 360, ss * 100, ll * 100)
    }

    private nonisolated static func hue2rgb(_ p: Float, _ q: Float, _ t0: Float) -> Float {
        var t = t0
        if t < 0 { t += 1 }
        if t > 1 { t -= 1 }
        if t < 1.0 / 6 { return p + (q - p) * 6 * t }
        if t < 1.0 / 2 { return q }
        if t < 2.0 / 3 { return p + (q - p) * (2.0 / 3 - t) * 6 }
        return p
    }

    private nonisolated static func hslToRgb(_ h360: Float, _ s100: Float, _ l100: Float) -> (UInt8, UInt8, UInt8) {
        let h = h360 / 360, s = s100 / 100, l = l100 / 100
        let r: Float, g: Float, b: Float
        if s == 0 {
            r = l; g = l; b = l
        } else {
            let q = l < 0.5 ? l * (1 + s) : l + s - l * s
            let p = 2 * l - q
            r = hue2rgb(p, q, h + 1.0 / 3)
            g = hue2rgb(p, q, h)
            b = hue2rgb(p, q, h - 1.0 / 3)
        }
        func u8(_ v: Float) -> UInt8 { UInt8(min(max((v * 255).rounded(), 0), 255)) }
        return (u8(r), u8(g), u8(b))
    }
}

/// 行内 BMO 表情。合成完成前占等宽方位，避免行高跳动（对照 `InlineSmiley`）。
struct BmoImage: View {

    let code: String
    var height: CGFloat = InlineText.smallHeight

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                AnimatedImageView(image: image, contentMode: .scaleAspectFit)
                    .frame(width: height, height: height)
            } else {
                Color.clear.frame(width: height, height: height)
            }
        }
        // 与相邻文字的留白（FlowLayout 间距已归 0）。
        .padding(.horizontal, 1.5)
        .task(id: code) {
            image = await BmoRenderer.shared.render(code)
        }
    }
}
