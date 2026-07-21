import Foundation

/// bmo.js 紧凑编码的纯 Swift 移植（对照 `refs/android` 的 `BmoCodec.kt`）。
///
/// 一个 BMO 表情码形如 `(bmoC<base64url>)`，是一串 varint：每个图层一个 varuint，
/// 高位是 compact id（manifest 表 [Meta] 的下标），低 7 位是后续修饰 varint 的存在位。
///
/// ⚠️ compact id 是「按 manifest 顺序构建的表」的下标，**表的顺序必须与编码端一致**，
/// 否则解出的图层会取错部件。因此 manifest 必须**保序解析**（类目按 JSON 出现顺序）。
enum BmoCodec {

    /// 一个 manifest 部件，按 compact id 索引。
    struct Meta: Sendable, Equatable {
        let src: String
        let layer: Int
        let order: Int
        let category: String
    }

    /// 一个解码后、可渲染的图层。
    struct Item: Sendable, Equatable {
        let meta: Meta
        var flipH = false
        var flipV = false
        var rotation: Float = 0
        var hue = 0
        var light = 0
        var sat = 0
        var dx: Float = 0
        var dy: Float = 0
        var scaleX: Float = 1
        var scaleY: Float = 1
    }

    private static let FLAG_TF = 1
    private static let FLAG_H = 2
    private static let FLAG_L = 4
    private static let FLAG_S = 8
    private static let FLAG_X = 16
    private static let FLAG_Y = 32
    private static let FLAG_EXTRA = 64

    // MARK: - manifest → compact-id 表

    /// 从 manifest（bmo.js setAssets）构建 compact-id 表：按 JSON 顺序遍历类目、
    /// 按 version 分桶，再按 version 升序分配连续 id，同一 codeId 首次出现者胜。
    ///
    /// `categories` 必须**保序**（见 `parseManifest`）。
    static func buildTable(_ categories: [(key: String, value: [String: Any])]) -> [Meta] {
        struct Entry { let meta: Meta; let primaryKey: String; let version: Int; let seq: Int }

        var entries: [Entry] = []
        var seq = 0
        for (key, cat) in categories {
            guard let items = cat["items"] as? [[String: Any]] else { continue }
            let layerBase = (cat["layer"] as? NSNumber)?.intValue ?? 0
            let categoryCode = (cat["id"] as? String) ?? key
            for (j, item) in items.enumerated() {
                guard let itemId = item["id"] as? String,
                      let src = item["src"] as? String else { continue }
                let custom = (item["custom"] as? NSNumber)?.boolValue ?? false
                let codeId: String =
                    (!itemId.isEmpty && itemId.allSatisfy(\.isNumber) && !custom)
                    ? categoryCode + itemId
                    : itemId
                let versionRaw = (item["version"] as? NSNumber)?.doubleValue ?? 1.0
                let version = (versionRaw.isFinite && versionRaw > 0) ? Int(versionRaw) : 1
                entries.append(Entry(
                    meta: Meta(
                        src: "/js/lib/bmo/" + src.dropPrefixIfPresent("./"),
                        layer: (item["layer"] as? NSNumber)?.intValue ?? layerBase,
                        order: (item["order"] as? NSNumber)?.intValue ?? j,
                        category: key
                    ),
                    primaryKey: codeId,
                    version: version,
                    seq: seq
                ))
                seq += 1
            }
        }

        // version 升序、桶内保持插入顺序（stable）：按 (version, seq) 排序。
        let ordered = entries.sorted { $0.version != $1.version ? $0.version < $1.version : $0.seq < $1.seq }
        var seen = Set<String>()
        var table: [Meta] = []
        table.reserveCapacity(ordered.count)
        for e in ordered where seen.insert(e.primaryKey).inserted {
            table.append(e.meta)
        }
        return table
    }

    /// 解析 manifest JSON，**保留顶层类目顺序**。JSONSerialization 不保序，
    /// 故顶层 key 顺序单独从原文扫描得到；类目内部 `items` 数组本身有序。
    static func parseManifest(_ data: Data) -> [(key: String, value: [String: Any])]? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let text = String(data: data, encoding: .utf8) else { return nil }
        let order = orderedTopLevelKeys(text)
        var result: [(String, [String: Any])] = []
        for key in order {
            if let cat = obj[key] as? [String: Any] { result.append((key, cat)) }
        }
        return result.isEmpty ? nil : result
    }

    /// 扫描 JSON 原文，取根对象**按出现顺序**的 key。只需处理「深度 1 处、后接冒号的字符串」。
    private static func orderedTopLevelKeys(_ json: String) -> [String] {
        var keys: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var current = ""
        let scalars = Array(json)
        var i = 0
        while i < scalars.count {
            let c = scalars[i]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" {
                    inString = false
                    if depth == 1 {
                        // 后接冒号（跳过空白）→ 是根对象的 key
                        var k = i + 1
                        while k < scalars.count, scalars[k] == " " || scalars[k] == "\n" || scalars[k] == "\t" || scalars[k] == "\r" { k += 1 }
                        if k < scalars.count, scalars[k] == ":" { keys.append(current) }
                    }
                } else {
                    current.append(c)
                }
            } else {
                switch c {
                case "\"": inString = true; current = ""
                case "{", "[": depth += 1
                case "}", "]": depth -= 1
                default: break
                }
            }
            i += 1
        }
        return keys
    }

    // MARK: - 解码

    /// 解码紧凑码为**渲染排序**后的图层（layer 升序、category 名、order 升序 —— bmo.js sortItems）。
    /// 返回 nil = 不是可解码的紧凑码，调用方回退成普通文字。旧式 `(bmo_name)` 不支持。
    static func decode(_ code: String, table: [Meta]) -> [Item]? {
        var t = code.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("("), t.hasSuffix(")") { t = String(t.dropFirst().dropLast()) }
        guard t.hasPrefix("bmoC") else { return nil }
        var payload = String(t.dropFirst(4))
        if let first = payload.first, first == "_" || first == ":" || first == "-" {
            payload = String(payload.dropFirst())
        }
        if payload.isEmpty { return [] }

        guard let bytes = decodeBase64Url(payload) else { return nil }
        var reader = VarReader(bytes)
        var items: [Item] = []

        while reader.hasMore {
            guard let combined = reader.readVarUint() else { return nil }
            let compactId = Int(combined >> 7)
            let flags = Int(combined & 127)
            guard compactId >= 0, compactId < table.count else { return nil }
            var item = Item(meta: table[compactId])

            if flags & FLAG_TF != 0 {
                guard let raw = reader.readVarUint() else { return nil }
                let mask = Int(raw) & 63
                item.flipH = mask & 1 != 0
                item.flipV = mask & 2 != 0
                item.rotation = Float(((mask >> 2) & 3) * 90)
            }
            if flags & FLAG_H != 0 { guard let v = reader.readVarInt() else { return nil }; item.hue = v }
            if flags & FLAG_L != 0 { guard let v = reader.readVarInt() else { return nil }; item.light = v }
            if flags & FLAG_S != 0 { guard let v = reader.readVarInt() else { return nil }; item.sat = v }
            if flags & FLAG_X != 0 { guard let v = reader.readVarInt() else { return nil }; item.dx = Float(v) }
            if flags & FLAG_Y != 0 { guard let v = reader.readVarInt() else { return nil }; item.dy = Float(v) }
            if flags & FLAG_EXTRA != 0 {
                guard let len = reader.readVarUint(),
                      let extra = reader.readBytes(Int(len)) else { return nil }
                if let obj = try? JSONSerialization.jsonObject(with: extra) as? [String: Any] {
                    if let r = (obj["rotate"] as? NSNumber)?.floatValue { item.rotation = r }
                    if let s = (obj["scale"] as? NSNumber)?.floatValue { item.scaleX = s; item.scaleY = s }
                    if let sx = (obj["scaleX"] as? NSNumber)?.floatValue { item.scaleX = sx }
                    if let sy = (obj["scaleY"] as? NSNumber)?.floatValue { item.scaleY = sy }
                    if let x = (obj["x"] as? NSNumber)?.floatValue { item.dx = x }
                    if let y = (obj["y"] as? NSNumber)?.floatValue { item.dy = y }
                }
            }
            items.append(item)
        }

        return items.sorted {
            if $0.meta.layer != $1.meta.layer { return $0.meta.layer < $1.meta.layer }
            if $0.meta.category != $1.meta.category { return $0.meta.category < $1.meta.category }
            return $0.meta.order < $1.meta.order
        }
    }

    // MARK: - LEB128 varints + zigzag（bmo.js createVarReader）

    private struct VarReader {
        private let bytes: [UInt8]
        private var offset = 0
        init(_ bytes: [UInt8]) { self.bytes = bytes }

        var hasMore: Bool { offset < bytes.count }

        mutating func readVarUint() -> UInt64? {
            var result: UInt64 = 0
            var shift: UInt64 = 0
            while offset < bytes.count {
                let b = bytes[offset]; offset += 1
                result |= UInt64(b & 127) << shift
                if b & 128 == 0 { return result }
                shift += 7
                if shift > 35 { return nil }
            }
            return nil
        }

        mutating func readVarInt() -> Int? {
            guard let encoded = readVarUint() else { return nil }
            // zigzag decode
            let v = Int64(bitPattern: (encoded >> 1) ^ (~(encoded & 1) &+ 1))
            return Int(v)
        }

        mutating func readBytes(_ length: Int) -> Data? {
            guard length >= 0, offset + length <= bytes.count else { return nil }
            let out = Data(bytes[offset..<offset + length])
            offset += length
            return out
        }
    }

    private static func decodeBase64Url(_ str: String) -> [UInt8]? {
        var base64 = str.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return [UInt8](data)
    }
}

private extension String {
    func dropPrefixIfPresent(_ prefix: String) -> String {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : self
    }
}
