import Foundation

/// Keeps rd.ry.mk `listen-cache` files on disk. They are immutable, so a song downloaded ahead plays and seeks
/// without touching the network when its turn comes.
@MainActor
final class ListenAudioCache {
    static let prefetchCount = 2
    nonisolated static let limitBytes: Int64 = 200 * 1024 * 1024

    private let directory: URL
    private let session: URLSession
    private var downloads: [URL: (id: UUID, task: Task<Void, Never>)] = [:]

    init(directory: URL? = nil, session: URLSession = .shared) {
        self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("listen-audio", isDirectory: true)
        self.session = session
        try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    }

    nonisolated static func fileName(for url: URL) -> String? {
        guard url.scheme == "https", url.host() == AppConfig.embedOrigin.host(),
              url.path().hasPrefix("/listen-cache/") else { return nil }
        let name = url.lastPathComponent
        guard !name.isEmpty, !name.hasPrefix("."), name != "listen-cache" else { return nil }
        return name
    }

    func playableURL(for url: URL) -> URL {
        guard let name = Self.fileName(for: url) else { return url }
        let file = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: file.path()) else { return url }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path())
        return file
    }

    /// Downloads `upcoming` and cancels downloads no longer wanted, except `keep` (the song now playing).
    func prefetch(_ upcoming: [URL], keep: URL?) {
        let wanted = Set(upcoming + [keep].compactMap(\.self))
        for (url, download) in downloads where !wanted.contains(url) {
            download.task.cancel()
            downloads[url] = nil
        }
        for url in upcoming where downloads[url] == nil {
            guard let name = Self.fileName(for: url) else { continue }
            let file = directory.appendingPathComponent(name)
            guard !FileManager.default.fileExists(atPath: file.path()) else { continue }
            let id = UUID()
            let task = Task { [weak self, session, directory] in
                await Self.download(url, to: file, session: session)
                Self.trim(directory)
                if self?.downloads[url]?.id == id { self?.downloads[url] = nil }
            }
            downloads[url] = (id, task)
        }
    }

    private nonisolated static func download(_ url: URL, to file: URL, session: URLSession) async {
        guard let (temporary, response) = try? await session.download(from: url) else { return }
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard (response as? HTTPURLResponse)?.statusCode == 200, !Task.isCancelled else { return }
        try? FileManager.default.moveItem(at: temporary, to: file)
    }

    private nonisolated static func trim(_ directory: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { file -> CachedFile? in
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return CachedFile(url: file, size: Int64(values.fileSize ?? 0),
                              usedAt: values.contentModificationDate ?? .distantPast)
        }
        for file in evictions(entries, limit: limitBytes) {
            try? FileManager.default.removeItem(at: file.url)
        }
    }

    struct CachedFile: Equatable {
        let url: URL
        let size: Int64
        let usedAt: Date
    }

    nonisolated static func evictions(_ files: [CachedFile], limit: Int64) -> [CachedFile] {
        var total = files.reduce(0) { $0 + $1.size }
        var evicted: [CachedFile] = []
        for file in files.sorted(by: { $0.usedAt < $1.usedAt }) where total > limit {
            evicted.append(file)
            total -= file.size
        }
        return evicted
    }
}
