import Foundation

/// 富文本解析结果缓存。
///
/// `BBCodeParser.parse` 不便宜，而消息正文是不可变的（编辑会产出新串）——
/// 同一串重复解析纯属浪费。列表在实时消息/在线人数驱动下频繁重建 body，
/// 每条消息每次重算都重跑解析，长列表下累积可观。
///
/// 以**正文字符串**为键记忆化：同串必同树，天然正确；编辑后是新串、自然重算。
@MainActor
final class BBCodeCache {

    static let shared = BBCodeCache()

    private var cache: [String: [BBBlock]] = [:]
    /// 粗略上限，超了整体清空 —— 与项目里其他缓存一致的简单策略。
    private let capacity = 500

    func blocks(for message: String) -> [BBBlock] {
        if let cached = cache[message] { return cached }
        let parsed = BBCodeParser.parse(message)
        if cache.count >= capacity { cache.removeAll(keepingCapacity: true) }
        cache[message] = parsed
        return parsed
    }
}
