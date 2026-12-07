import Foundation

struct ListenLyrics: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable { case found, none }

    let status: Status
    let source: String
    let lines: [ListenLyricLine]

    static let none = ListenLyrics(status: .none, source: "", lines: [])

    var isSynced: Bool { lines.contains { $0.atMs > 0 } }

    var sourceName: String {
        switch source {
        case "netease": "网易云音乐"
        case "lrclib": "LRCLIB"
        default: source
        }
    }

    init(status: Status, source: String, lines: [ListenLyricLine]) {
        self.status = status
        self.source = source
        self.lines = lines
    }

    /// Parses LRC. A second line with the same timestamp becomes the first one's translation.
    init(lrc: String?, plain: String?, source: String) {
        self.source = source
        var offset = 0
        var entries: [(atMs: Int, text: String)] = []
        for line in (lrc ?? "").split(whereSeparator: \.isNewline) {
            if let tag = line.wholeMatch(of: /\s*\[offset:\s*([+-]?\d+)\]\s*/.ignoresCase()) {
                offset = Int(tag.1) ?? 0
                continue
            }
            let stamp = /\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]/
            let text = line.replacing(stamp, with: "").trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for match in line.matches(of: stamp) {
                let fraction = (match.3.map(String.init) ?? "").padding(toLength: 3, withPad: "0", startingAt: 0)
                let millis = ((Int(match.1) ?? 0) * 60 + (Int(match.2) ?? 0)) * 1000 + (Int(fraction) ?? 0)
                entries.append((millis, text))
            }
        }

        if entries.isEmpty {
            lines = (plain ?? "").split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
                .map { ListenLyricLine(atMs: 0, endMs: 0, text: $0, translation: "") }
            status = lines.isEmpty ? .none : .found
            return
        }

        let sorted = entries.enumerated()
            .sorted { ($0.element.atMs, $0.offset) < ($1.element.atMs, $1.offset) }
            .map(\.element)
        var merged: [ListenLyricLine] = []
        for entry in sorted {
            if let last = merged.last, entry.atMs - last.atMs < 20 {
                if last.translation.isEmpty, last.text != entry.text {
                    merged[merged.count - 1] = ListenLyricLine(atMs: last.atMs, endMs: 0, text: last.text,
                                                               translation: entry.text)
                }
            } else {
                merged.append(ListenLyricLine(atMs: entry.atMs, endMs: 0, text: entry.text, translation: ""))
            }
        }
        lines = merged.enumerated().map { index, line in
            let next = index + 1 < merged.count ? merged[index + 1].atMs : line.atMs + 5000
            return ListenLyricLine(atMs: max(0, line.atMs - offset), endMs: max(0, next - offset),
                                   text: line.text, translation: line.translation)
        }
        status = .found
    }

    /// NetEase prefixes lyrics with "作词 : …" style credit lines.
    func droppingCredits() -> ListenLyrics {
        let credit = /^\s*(作词|作曲|编曲|編曲|制作人|製作|混音|母带|Lyrics|Composer|Arranger|Producer)\s*[:：].*/
        var kept = lines
        while let first = kept.first, first.text.wholeMatch(of: credit) != nil { kept.removeFirst() }
        return ListenLyrics(status: kept.isEmpty ? .none : status, source: source, lines: kept)
    }
}

struct ListenLyricLine: Codable, Sendable, Equatable {
    let atMs: Int
    let endMs: Int
    let text: String
    let translation: String
}

struct LRCLIBRecord: Codable, Sendable, Equatable, Identifiable {
    let id: Int
    let trackName: String
    let artistName: String
    let duration: Double?
    let plainLyrics: String?
    let syncedLyrics: String?

    var lyrics: ListenLyrics { ListenLyrics(lrc: syncedLyrics, plain: plainLyrics, source: "lrclib") }
}
