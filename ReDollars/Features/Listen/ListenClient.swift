import Foundation

/// `/api/v1/listen/*`. Writes need the backend bearer; reads are anonymous.
actor ListenClient {

    enum Failure: LocalizedError {
        case loginRequired
        case server(String)
        case http(Int)

        var errorDescription: String? {
            switch self {
            case .loginRequired: "需要先在设置里授权 Re:Dollars"
            case .server(let message): message
            case .http(let code): "请求失败（HTTP \(code)）"
            }
        }
    }

    enum When: String { case now, next, end }

    private let session: URLSession
    private var token: String?

    init(session: URLSession = .shared) {
        self.session = session
    }

    func setToken(_ token: String?) { self.token = token }

    var hasToken: Bool { token != nil }

    func state() async throws -> ListenStateResponse {
        try await send("GET", "listen/state", authorized: false)
    }

    func history(offset: Int, limit: Int = 30) async throws -> [ListenTrack] {
        let response: ListenHistoryResponse = try await send(
            "GET", "listen/history", query: ["offset": String(offset), "limit": String(limit)], authorized: false)
        return response.data.elements
    }

    /// Bilibili audio is downloaded by the server before it answers.
    func queue(input: String, durationMs: Int64?) async throws -> ListenStateResponse {
        var body: [String: Any] = ["input": input]
        body["durationMs"] = durationMs
        let slow = ListenInput.classify(input).isBilibili
        return try await send("POST", "listen/tracks", body: body, timeout: slow ? 90 : 30)
    }

    func queueUpload(url: String, title: String, durationMs: Int64) async throws -> ListenStateResponse {
        try await send("POST", "listen/tracks",
                       body: ["source": "upload", "url": url, "title": title, "durationMs": durationMs])
    }

    func remove(_ id: Int64) async throws -> ListenStateResponse {
        try await send("DELETE", "listen/tracks/\(id)")
    }

    func schedule(_ id: Int64, _ when: When) async throws -> ListenStateResponse {
        try await send("POST", "listen/tracks/\(id)/schedule", body: ["when": when.rawValue])
    }

    func skip(current id: Int64) async throws -> ListenStateResponse {
        try await send("POST", "listen/control", body: ["action": "skip", "trackId": id])
    }

    private func send<Response: Decodable>(
        _ method: String, _ path: String, query: [String: String] = [:], body: [String: Any]? = nil,
        authorized: Bool = true, timeout: TimeInterval = 30
    ) async throws -> Response {
        var components = URLComponents(
            url: AppConfig.backendAPI.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !query.isEmpty { components?.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) } }
        guard let url = components?.url else { throw Failure.http(-1) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if authorized {
            guard let token else { throw Failure.loginRequired }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 200
        let envelope = try? JSONDecoder().decode(Envelope.self, from: data)
        if code == 401 || code == 403 { throw Failure.loginRequired }
        if envelope?.status == false || !(200..<300).contains(code) {
            if let message = envelope?.message ?? envelope?.error, !message.isEmpty { throw Failure.server(message) }
            throw Failure.http(code)
        }
        return try JSONDecoder().decode(Response.self, from: data)
    }

    private struct Envelope: Decodable {
        let status: Bool?
        let message: String?
        let error: String?
    }
}

extension ListenInput {
    var isBilibili: Bool { if case .bilibili = self { true } else { false } }
}

/// NetEase lyrics for NetEase tracks, LRCLIB for everything else (and as a fallback).
enum ListenLyricsSource {

    static func lyrics(for track: ListenTrack) async -> ListenLyrics {
        if let id = track.neteaseID, let found = try? await netease(id), found.status == .found { return found }
        guard track.kind != .bilibili || !track.artistText.isEmpty else { return ListenLyrics.none }
        if let found = try? await lrclib(track), found.status == .found { return found }
        return ListenLyrics.none
    }

    static func netease(_ id: String) async throws -> ListenLyrics {
        var components = URLComponents(string: "https://music.163.com/api/song/lyric")
        components?.queryItems = [.init(name: "id", value: id), .init(name: "lv", value: "-1"),
                                  .init(name: "tv", value: "-1")]
        guard let url = components?.url else { return .none }
        struct Response: Decodable {
            struct Body: Decodable { let lyric: String? }
            let lrc: Body?
            let tlyric: Body?
        }
        let (data, _) = try await URLSession.shared.data(for: request(url))
        let response = try JSONDecoder().decode(Response.self, from: data)
        let combined = [response.lrc?.lyric, response.tlyric?.lyric].compactMap { $0 }.joined(separator: "\n")
        return ListenLyrics(lrc: combined, plain: nil, source: "netease").droppingCredits()
    }

    static func lrclib(_ track: ListenTrack) async throws -> ListenLyrics {
        var components = URLComponents(string: "https://lrclib.net/api/get")
        var items = [URLQueryItem(name: "track_name", value: track.title),
                     URLQueryItem(name: "artist_name", value: track.artistText)]
        if let duration = track.duration { items.append(.init(name: "duration", value: String(Int(duration)))) }
        components?.queryItems = items
        guard let url = components?.url else { return .none }
        let (data, response) = try await URLSession.shared.data(for: request(url))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { return .none }
        return try JSONDecoder().decode(LRCLIBRecord.self, from: data).lyrics
    }

    static func searchLRCLIB(_ query: String) async throws -> [LRCLIBRecord] {
        var components = URLComponents(string: "https://lrclib.net/api/search")
        components?.queryItems = [.init(name: "q", value: query)]
        guard let url = components?.url else { return [] }
        let (data, _) = try await URLSession.shared.data(for: request(url))
        return try JSONDecoder().decode([LRCLIBRecord].self, from: data).filter { $0.lyrics.status == .found }
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("ReDollars-iOS", forHTTPHeaderField: "User-Agent")
        return request
    }
}
