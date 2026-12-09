import Foundation

struct ListenUser: Decodable, Hashable, Sendable {
    let id: Int64
    let nickname: String
    let avatar: String?

    var displayName: String { nickname.isEmpty ? String(id) : nickname }

    private enum CodingKeys: String, CodingKey { case id, nickname, avatar }

    init(id: Int64, nickname: String, avatar: String?) {
        self.id = id
        self.nickname = nickname
        self.avatar = avatar
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? container.decode(FlexInt64.self, forKey: .id))?.value ?? 0
        nickname = (try? container.decode(String.self, forKey: .nickname))?
            .trimmingCharacters(in: .whitespaces) ?? ""
        avatar = try? container.decode(String.self, forKey: .avatar)
    }
}

enum ListenSource: String, Sendable {
    case netease, bilibili, youtube, upload

    var label: String {
        switch self {
        case .netease: "网易云"
        case .bilibili: "B 站"
        case .youtube: "YouTube"
        case .upload: "上传"
        }
    }
}

struct ListenTrack: Decodable, Hashable, Sendable, Identifiable {
    let id: Int64
    let source: String
    let sourceID: String?
    let playURL: String
    let streamURL: String?
    let title: String
    let artist: String?
    let cover: String?
    let durationMs: Int64?
    let addedBy: ListenUser?
    let prioritizedBy: ListenUser?
    let status: String
    let startedAt: Int64?

    private enum CodingKeys: String, CodingKey {
        case id, source, title, artist, cover, durationMs, addedBy, prioritizedBy, status, startedAt
        case sourceID = "sourceId"
        case playURL = "playUrl"
        case streamURL = "streamUrl"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(FlexInt64.self, forKey: .id).value
        source = (try? container.decode(String.self, forKey: .source)) ?? ""
        sourceID = try? container.decode(String.self, forKey: .sourceID)
        playURL = (try? container.decode(String.self, forKey: .playURL)) ?? ""
        streamURL = try? container.decode(String.self, forKey: .streamURL)
        title = (try? container.decode(String.self, forKey: .title)) ?? ""
        artist = try? container.decode(String.self, forKey: .artist)
        cover = try? container.decode(String.self, forKey: .cover)
        durationMs = (try? container.decode(FlexInt64.self, forKey: .durationMs))?.value
        addedBy = try? container.decode(ListenUser.self, forKey: .addedBy)
        prioritizedBy = try? container.decode(ListenUser.self, forKey: .prioritizedBy)
        status = (try? container.decode(String.self, forKey: .status)) ?? ""
        startedAt = (try? container.decode(FlexInt64.self, forKey: .startedAt))?.value
    }

    var kind: ListenSource? { ListenSource(rawValue: source) }
    var sourceLabel: String { kind?.label ?? source }
    var duration: TimeInterval? { durationMs.flatMap { $0 > 0 ? TimeInterval($0) / 1000 : nil } }
    var coverURL: URL? { cover.flatMap { URL(string: $0.replacingOccurrences(of: "http://", with: "https://")) } }
    var artistText: String { artist?.trimmingCharacters(in: .whitespaces) ?? "" }

    /// The cached copy on rd.ry.mk when there is one; Bilibili and YouTube `playUrl`s are web pages.
    var audioURL: URL? {
        if let cached = streamURL?.trimmingCharacters(in: .whitespaces), !cached.isEmpty {
            return URL(string: cached)
        }
        guard kind == .netease || kind == .upload, playURL.hasPrefix("http") else { return nil }
        return URL(string: playURL)
    }

    var youTubeID: String? {
        guard kind == .youtube else { return nil }
        if let sourceID, !sourceID.isEmpty { return sourceID }
        return ListenInput.youTubeID(in: playURL)
    }

    var embeddedVideoID: String? { audioURL == nil ? youTubeID : nil }

    var webURL: URL? { URL(string: playURL).flatMap { $0.scheme?.hasPrefix("http") == true ? $0 : nil } }

    var neteaseID: String? { kind == .netease ? sourceID : nil }
}

struct ListenPlayback: Decodable, Equatable, Sendable {
    let current: ListenTrack?
    let startedAtMs: Int64
    let queue: [ListenTrack]
    let serverNow: Int64

    private enum CodingKeys: String, CodingKey { case current, startedAtMs, queue, serverNow }

    init(current: ListenTrack?, startedAtMs: Int64, queue: [ListenTrack], serverNow: Int64) {
        self.current = current
        self.startedAtMs = startedAtMs
        self.queue = queue
        self.serverNow = serverNow
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        current = try? container.decode(ListenTrack.self, forKey: .current)
        startedAtMs = (try? container.decode(FlexInt64.self, forKey: .startedAtMs))?.value ?? 0
        queue = (try? container.decode(LenientArray<ListenTrack>.self, forKey: .queue))?.elements ?? []
        serverNow = (try? container.decode(FlexInt64.self, forKey: .serverNow))?.value ?? 0
    }
}

struct ListenListeners: Decodable, Equatable, Sendable {
    let count: Int
    let users: [ListenUser]

    static let empty = ListenListeners(count: 0, users: [])

    private enum CodingKeys: String, CodingKey { case count, users }

    init(count: Int, users: [ListenUser]) {
        self.count = count
        self.users = users
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        users = (try? container.decode(LenientArray<ListenUser>.self, forKey: .users))?.elements ?? []
        count = (try? container.decode(FlexInt64.self, forKey: .count)).map { Int($0.value) } ?? users.count
    }
}

struct ListenEvent: Decodable, Equatable, Sendable {
    let kind: String
    let by: ListenUser?
    let track: ListenTrack?

    private enum CodingKeys: String, CodingKey { case kind, by, track }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? container.decode(String.self, forKey: .kind)) ?? ""
        by = try? container.decode(ListenUser.self, forKey: .by)
        track = try? container.decode(ListenTrack.self, forKey: .track)
    }
}

struct ListenStateResponse: Decodable, Sendable {
    let status: Bool
    let state: ListenPlayback?
    let listeners: ListenListeners?
    let message: String?
}

struct ListenHistoryResponse: Decodable, Sendable {
    let data: LenientArray<ListenTrack>
}

/// Server time minus local time, sampled when a snapshot arrives. There is no shared pause:
/// the room position is always `serverTime - startedAtMs`.
struct ListenClock: Equatable, Sendable {
    var offset: TimeInterval = 0

    init(offset: TimeInterval = 0) { self.offset = offset }

    init(serverNowMs: Int64, receivedAt: Date) {
        offset = TimeInterval(serverNowMs) / 1000 - receivedAt.timeIntervalSince1970
    }

    func position(of playback: ListenPlayback, at now: Date = Date()) -> TimeInterval {
        guard playback.current != nil, playback.startedAtMs > 0 else { return 0 }
        return min(max(0, elapsed(playback, at: now)), playback.current?.duration ?? .infinity)
    }

    func isOverdue(_ playback: ListenPlayback, by grace: TimeInterval, at now: Date = Date()) -> Bool {
        guard let duration = playback.current?.duration, playback.startedAtMs > 0 else { return false }
        return elapsed(playback, at: now) >= duration + grace
    }

    private func elapsed(_ playback: ListenPlayback, at now: Date) -> TimeInterval {
        now.timeIntervalSince1970 + offset - TimeInterval(playback.startedAtMs) / 1000
    }
}

enum ListenInput {
    case youTube(id: String)
    case bilibili
    case other

    static func classify(_ raw: String) -> ListenInput {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let id = youTubeID(in: text) { return .youTube(id: id) }
        let lower = text.lowercased()
        let isBV = text.range(of: #"^BV[0-9A-Za-z]{10}$"#, options: .regularExpression) != nil
        if lower.contains("bilibili.com") || lower.contains("b23.tv") || isBV {
            return .bilibili
        }
        return .other
    }

    static func youTubeID(in text: String) -> String? {
        let pattern = #"(?:youtube\.com/(?:watch\?(?:.*&)?v=|shorts/|embed/|live/)|youtu\.be/)([A-Za-z0-9_-]{11})"#
        guard let match = text.range(of: pattern, options: .regularExpression) else { return nil }
        let found = String(text[match])
        return found.range(of: #"[A-Za-z0-9_-]{11}$"#, options: .regularExpression).map { String(found[$0]) }
    }
}
