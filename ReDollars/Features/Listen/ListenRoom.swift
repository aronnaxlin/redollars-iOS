import Foundation
import Observation

/// The shared listen-together room. The server is the only source of truth; this keeps its latest snapshot.
@MainActor @Observable
final class ListenRoom {
    let client = ListenClient()
    let player = ListenPlayer()
    let artwork = ListenArtwork()

    private(set) var playback: ListenPlayback?
    private(set) var clock = ListenClock()
    private(set) var listeners = ListenListeners.empty
    private(set) var history: [ListenTrack] = []
    private(set) var isHistoryExhausted = false
    private(set) var isLoadingHistory = false
    private(set) var hasToken = false
    private(set) var busyIDs: Set<Int64> = []
    var notice: String?

    @ObservationIgnored var setJoined: (Bool) async -> Void = { _ in }
    @ObservationIgnored private var coverLoad: Task<Void, Never>?
    @ObservationIgnored private var watchdog: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var hasOpened = false
    @ObservationIgnored private var coverURL: URL?

    init() {
        player.onNext = { [weak self] in Task { await self?.skip() } }
        player.onPlay = { [weak self] in self?.setListening(true) }
        player.onPause = { [weak self] in self?.setListening(false) }
    }

    var current: ListenTrack? { playback?.current }
    var queue: [ListenTrack] { playback?.queue ?? [] }
    var position: TimeInterval { playback.map { clock.position(of: $0) } ?? 0 }
    var lyricsPosition: TimeInterval { player.heardPosition ?? position }
    var isListening: Bool { player.isListening }

    func setToken(_ token: String?) async {
        await client.setToken(token)
        hasToken = token != nil
    }

    // MARK: Snapshots

    func apply(_ incoming: ListenPlayback, receivedAt: Date = Date()) {
        guard !Self.isStale(incoming, after: playback) else { return }
        let (merged, newClock) = Self.reconcile(
            incoming, previous: playback, previousClock: clock, receivedAt: receivedAt)
        let advanced = playback?.current?.id != merged.current?.id
        playback = merged
        clock = newClock
        player.follow(merged, clock: newClock, canSkip: hasToken)
        if advanced, !history.isEmpty { Task { await reloadHistory() } }
        updateCover()
    }

    private func updateCover() {
        guard hasOpened || isListening else { return }
        let cover = playback?.current?.coverURL
        guard cover != coverURL else { return }
        coverURL = cover
        coverLoad?.cancel()
        player.setCover(nil)
        coverLoad = Task {
            await artwork.load(cover)
            if !Task.isCancelled { player.setCover(artwork.image) }
        }
    }

    /// Snapshots without a usable clock would put the position back at zero; keep the old clock for the same track.
    nonisolated static func reconcile(
        _ incoming: ListenPlayback, previous: ListenPlayback?, previousClock: ListenClock, receivedAt: Date
    ) -> (ListenPlayback, ListenClock) {
        let sameTrack = incoming.current != nil && incoming.current?.id == previous?.current?.id
        guard incoming.serverNow <= 0 || incoming.startedAtMs <= 0 else {
            return (incoming, ListenClock(serverNowMs: incoming.serverNow, receivedAt: receivedAt))
        }
        guard sameTrack, let previous else { return (incoming, previousClock) }
        let repaired = ListenPlayback(current: incoming.current, startedAtMs: previous.startedAtMs,
                                      queue: incoming.queue, serverNow: previous.serverNow)
        return (repaired, previousClock)
    }

    /// A REST snapshot can land after a newer `listen_state` frame; replaying it would bring the old track back.
    nonisolated static func isStale(_ incoming: ListenPlayback, after previous: ListenPlayback?) -> Bool {
        guard let previous, incoming.serverNow > 0, previous.serverNow > 0 else { return false }
        return incoming.serverNow < previous.serverNow
    }

    func applyListeners(_ listeners: ListenListeners) {
        self.listeners = listeners
    }

    func refresh() async {
        lastRefresh = Date()
        do {
            let response = try await client.state()
            if let state = response.state, Self.isStale(state, after: playback) { return }
            if let state = response.state { apply(state) }
            if let listeners = response.listeners { self.listeners = listeners }
        } catch {
            if playback == nil { notice = error.localizedDescription }
        }
    }

    // MARK: Listening

    func open() async {
        hasOpened = true
        updateCover()
        startWatchdog()
        await refresh()
        if history.isEmpty { await loadMoreHistory() }
    }

    func setListening(_ on: Bool) {
        guard player.isListening != on else { return }
        player.isListening = on
        if on {
            startWatchdog()
            player.retry()
        }
        Task { await setJoined(on) }
    }

    /// A missed `listen_state` frame would leave a finished track on screen; poll once its time is up.
    private func startWatchdog() {
        guard watchdog == nil else { return }
        watchdog = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard let self else { return }
                let overdue = self.playback.map { self.clock.isOverdue($0, by: 3) } ?? false
                if overdue, Date().timeIntervalSince(self.lastRefresh) > 10 { await self.refresh() }
            }
        }
    }

    // MARK: History

    func loadMoreHistory() async {
        guard !isLoadingHistory, !isHistoryExhausted else { return }
        isLoadingHistory = true
        defer { isLoadingHistory = false }
        do {
            let page = try await client.history(offset: history.count)
            let known = Set(history.map(\.id))
            history += page.filter { !known.contains($0.id) }
            isHistoryExhausted = page.isEmpty
        } catch {
            notice = error.localizedDescription
        }
    }

    private func reloadHistory() async {
        guard let page = try? await client.history(offset: 0) else { return }
        let fresh = Set(page.map(\.id))
        history = page + history.filter { !fresh.contains($0.id) }
    }

    // MARK: Actions

    @discardableResult
    func queue(input: String, durationMs: Int64?) async -> Bool {
        await perform(nil) { try await self.client.queue(input: input, durationMs: durationMs) }
    }

    func remove(_ track: ListenTrack) async {
        await perform(track.id) { try await self.client.remove(track.id) }
    }

    func schedule(_ track: ListenTrack, _ when: ListenClient.When) async {
        await perform(track.id) { try await self.client.schedule(track.id, when) }
    }

    func skip() async {
        guard let id = current?.id else { return }
        await perform(id) { try await self.client.skip(current: id) }
    }

    @discardableResult
    private func perform(_ id: Int64?, _ action: () async throws -> ListenStateResponse) async -> Bool {
        if let id { busyIDs.insert(id) }
        defer { if let id { busyIDs.remove(id) } }
        do {
            let response = try await action()
            if let state = response.state { apply(state) }
            if let listeners = response.listeners { self.listeners = listeners }
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }
}
