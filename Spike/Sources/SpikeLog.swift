import Foundation
import Observation

/// Spike 期间的共享日志。三个 spike 的观测结果都往这里写，界面上直接看。
/// 弃置代码 —— 正式骨架里会换成 OSLog + 结构化事件。
@MainActor
@Observable
final class SpikeLog {
    struct Entry: Identifiable {
        let id = UUID()
        let at: Date
        let tag: String
        let text: String
        let ok: Bool?
    }

    private(set) var entries: [Entry] = []

    func log(_ tag: String, _ text: String, ok: Bool? = nil) {
        entries.append(Entry(at: Date(), tag: tag, text: text, ok: ok))
        // spike 阶段同时打到控制台，方便 Xcode console 里回看
        print("[\(tag)] \(text)")
    }

    func clear() {
        entries.removeAll()
    }

    /// 导出成可粘贴的文本，写 SPIKE.md 时直接用
    var exportText: String {
        let fmt = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return entries.map { e in
            let mark = e.ok.map { $0 ? "✅" : "❌" } ?? "·"
            return "\(e.at.formatted(fmt)) \(mark) [\(e.tag)] \(e.text)"
        }
        .joined(separator: "\n")
    }
}
