import Foundation

/// Bangumi 表情代码 → 图片相对路径。
///
/// 直接移植 `refs/preact/src/utils/smilies.ts` 的 `smileyRanges` 与 `getSmileyUrl`。
/// 返回的是**相对路径**（如 `/img/smiles/tv/01.gif`），渲染层拼到 bgm.tv。
///
/// ⚠️ 各系列的编号区间、补零位数、gif/png 例外都来自参考实现的实测配置，
/// 改动前先核对 preact 那份，别凭猜。
enum Smilies {

    /// `(bgm42)` → 相对路径。各区间的编号范围、补零、gif/png 例外均取自参考实现。
    static func bgmURL(id: Int) -> String? {
        switch id {
        case 24...125:   // TV
            return "/img/smiles/tv/\(pad(id - 23, 2)).gif"
        case 1...23:     // BGM：11 与 23 是 gif，其余 png
            let ext = (id == 11 || id == 23) ? "gif" : "png"
            return "/img/smiles/bgm/\(pad(id, 2)).\(ext)"
        case 200...238:  // VS：全 png
            return "/img/smiles/tv_vs/bgm_\(id).png"
        case 500...529:  // 500 系列：部分 gif
            let gifIDs: Set<Int> = [500, 501, 505, 515, 516, 517, 518, 519, 521, 522, 523]
            let ext = gifIDs.contains(id) ? "gif" : "png"
            return "/img/smiles/tv_500/bgm_\(id).\(ext)"
        default:
            return nil
        }
    }

    /// `(musume_07)` / `(blake_12)` → 相对路径，isLarge。
    static func largeURL(prefix: String, id: Int) -> String? {
        switch prefix {
        case "musume_":
            // musumeSmileyIds = 1...96 ∪ 99...118
            guard (1...96).contains(id) || (99...118).contains(id) else { return nil }
            return "/img/smiles/musume/musume_\(pad(id, 2)).gif"
        case "blake_":
            // blakeSmileyIds = 1...118
            guard (1...118).contains(id) else { return nil }
            return "/img/smiles/blake/blake_\(pad(id, 2)).gif"
        default:
            return nil
        }
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        String(format: "%0\(width)d", value)
    }

    /// 解析表情 token（如 `(bgm42)`、`(musume_07)`）→ 完整图片 URL。
    /// 对照 Android `Smilies.urlFor` / preact `getSmileyUrl`。
    static func urlFor(_ token: String) -> URL? {
        // (musume_XX) / (blake_XX)
        if let match = token.range(of: #"^\((musume_|blake_)(\d+)\)$"#, options: .regularExpression) {
            let inner = String(token[match].dropFirst().dropLast())
            let parts = inner.split(separator: "_")
            guard parts.count == 2, let id = Int(parts[1]) else { return nil }
            let prefix = String(parts[0]) + "_"
            guard let path = largeURL(prefix: prefix, id: id) else { return nil }
            return URL(string: "https://lain.bgm.tv" + path)
        }
        // (bgmXX)
        if let match = token.range(of: #"^\(bgm(\d+)\)$"#, options: .regularExpression) {
            let digits = String(token[match].dropFirst(4).dropLast())
            guard let id = Int(digits) else { return nil }
            guard let path = bgmURL(id: id) else { return nil }
            return URL(string: "https://lain.bgm.tv" + path)
        }
        return nil
    }
}
