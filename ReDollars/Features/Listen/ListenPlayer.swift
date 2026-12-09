import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Plays the room's current track on this device, following the room clock. Adapted from MusicGo's RoomPlayer.
@MainActor @Observable
final class ListenPlayer {
    enum State: Equatable {
        case idle, loading, playing, off
        case video
        case unsupported
        case failed(String)

        var text: String {
            switch self {
            case .idle: "现在没有在放歌"
            case .loading: "正在加载…"
            case .playing: "正在一起听"
            case .off: "本机没有出声"
            case .video: "YouTube 在听歌房页面里播放"
            case .unsupported: "这首歌没有可播放的音频"
            case .failed(let reason): reason
            }
        }
    }

    private(set) var state = State.idle
    var isListening = false {
        didSet {
            guard isListening != oldValue else { return }
            if isListening {
                isInterrupted = false
                activate()
                if player.currentItem == nil {
                    tries = 0
                    load()
                }
            }
            update()
            updateNowPlaying()
        }
    }

    @ObservationIgnored var onNext: (() -> Void)?
    @ObservationIgnored var onPlay: (() -> Void)?
    @ObservationIgnored var onPause: (() -> Void)?

    @ObservationIgnored private let player = AVPlayer()
    @ObservationIgnored private let cache = ListenAudioCache()
    @ObservationIgnored private var playerObservations: [NSKeyValueObservation] = []
    @ObservationIgnored private var playback: ListenPlayback?
    @ObservationIgnored private var clock = ListenClock()
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var retryTask: Task<Void, Never>?
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []
    @ObservationIgnored private var tries = 0
    @ObservationIgnored private var failure: String?
    @ObservationIgnored private var hasEnded = false
    @ObservationIgnored private var isInterrupted = false
    @ObservationIgnored private var cover: UIImage?
    @ObservationIgnored private var alignedAt = Date.distantPast
    @ObservationIgnored private let silence = try? AVAudioPlayer(data: ListenPlayer.silentWAV)
    @ObservationIgnored private var retrySessionAt: Date?

    private static let maxTries = 6
    private static let maxDrift = 1.8
    private static let alignInterval = 5.0
    /// Room positions this close to the start play from zero: seeking into a file's first frames often drops audio.
    static let naturalStart = 2.5

    var heardPosition: TimeInterval? {
        guard state == .playing, !hasEnded, player.timeControlStatus == .playing else { return nil }
        return player.currentTime().seconds
    }

    func setCover(_ image: UIImage?) {
        cover = image
        updateNowPlaying()
    }

    func follow(_ playback: ListenPlayback, clock: ListenClock, canSkip: Bool) {
        let changed = Self.session(of: playback) != self.playback.map(Self.session)
        self.playback = playback
        self.clock = clock
        guard isListening else {
            if changed { player.replaceCurrentItem(with: nil) }
            return
        }
        MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled = canSkip && playback.current != nil
        if changed {
            tries = 0
            load()
            updateNowPlaying()
        }
        update()
    }

    func stop() {
        ticker?.cancel()
        ticker = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        playerObservations = []
        cache.prefetch([], keep: nil)
        let remote = MPRemoteCommandCenter.shared()
        [remote.playCommand, remote.pauseCommand, remote.togglePlayPauseCommand, remote.nextTrackCommand]
            .forEach { $0.removeTarget(nil) }
        playback = nil
        cover = nil
        isListening = false
        load()
        silence?.stop()
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        state = .idle
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func retry() {
        guard failure != nil else { return }
        tries = 0
        load()
        update()
    }

    nonisolated static func session(of playback: ListenPlayback) -> String {
        "\(playback.current?.id ?? 0)@\(playback.startedAtMs)"
    }

    // MARK: Playback

    private func load() {
        retryTask?.cancel()
        retryTask = nil
        player.replaceCurrentItem(with: nil)
        hasEnded = false
        failure = nil
        guard let url = playback?.current?.audioURL else { return }
        tries += 1
        let source = cache.playableURL(for: url)
        let item = AVPlayerItem(url: source)
        item.preferredForwardBufferDuration = 8
        player.automaticallyWaitsToMinimizeStalling = !source.isFileURL
        player.replaceCurrentItem(with: item)
    }

    private func failed(_ error: (any Error)?) {
        guard tries < Self.maxTries else {
            player.replaceCurrentItem(with: nil)
            failure = error?.localizedDescription ?? "音频无法播放"
            return
        }
        player.replaceCurrentItem(with: nil)
        let wait = Double(tries)
        retryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.load()
        }
    }

    private func align() {
        guard let playback, let item = player.currentItem, item.status == .readyToPlay else { return }
        alignedAt = Date()
        let target = clock.position(of: playback)
        if target < Self.naturalStart, player.currentTime().seconds < Self.naturalStart { return }
        let tolerance = CMTime(seconds: 0.1, preferredTimescale: 600)
        player.seek(to: CMTime(seconds: target, preferredTimescale: 600),
                    toleranceBefore: tolerance, toleranceAfter: tolerance)
    }

    private func update() {
        if let retrySessionAt, Date() >= retrySessionAt {
            self.retrySessionAt = nil
            resumeIfQuiet()
        }
        let next = advance()
        keepAwakeBetweenSongs()
        if next == .playing, let playback { prefetch(after: playback) }
        guard next != state else { return }
        state = next
        updateNowPlaying()
    }

    private func prefetch(after playback: ListenPlayback) {
        let upcoming = playback.queue.lazy.compactMap(\.audioURL).prefix(ListenAudioCache.prefetchCount)
        cache.prefetch(Array(upcoming), keep: playback.current?.audioURL)
    }

    /// A backgrounded app without sound is suspended within seconds and misses the next track.
    private func keepAwakeBetweenSongs() {
        let isLoading = playback?.current?.audioURL != nil && failure == nil
            && (hasEnded || player.timeControlStatus != .playing)
        let isAwaiting = playback != nil && playback?.current == nil
        let isNeeded = isListening && !isInterrupted && (isLoading || isAwaiting)
        if isNeeded, silence?.isPlaying == false {
            if takeSession() { silence?.play() }
        } else if !isNeeded, silence?.isPlaying == true {
            silence?.pause()
        }
    }

    private static let silentWAV: Data = {
        func bytes<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        let length: UInt32 = 16000
        var wav = Data("RIFF".utf8)
        wav += bytes(36 + length)
        wav += Data("WAVEfmt ".utf8)
        wav += bytes(UInt32(16))
        wav += bytes(UInt16(1))
        wav += bytes(UInt16(1))
        wav += bytes(UInt32(8000))
        wav += bytes(length)
        wav += bytes(UInt16(2))
        wav += bytes(UInt16(16))
        wav += Data("data".utf8)
        wav += bytes(length)
        wav += Data(count: Int(length))
        return wav
    }()

    private func takeSession() -> Bool {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            retrySessionAt = nil
            return true
        } catch {
            isInterrupted = true
            retrySessionAt = Date().addingTimeInterval(5)
            return false
        }
    }

    private func resumeIfQuiet() {
        guard isInterrupted, !AVAudioSession.sharedInstance().isOtherAudioPlaying else { return }
        isInterrupted = false
    }

    private func advance() -> State {
        guard let playback, let track = playback.current else {
            player.pause()
            return .idle
        }
        guard track.audioURL != nil else {
            player.pause()
            return track.youTubeID == nil ? .unsupported : .video
        }
        if let item = player.currentItem, item.status == .failed {
            failed(item.error)
        }
        if let failure { return .failed(failure) }

        guard isListening, !isInterrupted else {
            player.pause()
            return .off
        }
        guard let item = player.currentItem, item.status == .readyToPlay else { return .loading }

        let current = player.currentTime().seconds
        if !hasEnded, item.duration.isNumeric, current >= item.duration.seconds - 0.3 { hasEnded = true }
        if hasEnded { return .playing }

        if player.rate == 0 {
            guard takeSession() else { return .off }
            align()
            player.play()
        } else if player.timeControlStatus == .playing,
                  abs(current - clock.position(of: playback)) >= Self.maxDrift,
                  Date().timeIntervalSince(alignedAt) >= Self.alignInterval {
            align()
        }
        return player.timeControlStatus == .playing ? .playing : .loading
    }

    // MARK: System

    private func activate() {
        guard ticker == nil else { return }
        silence?.numberOfLoops = -1
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                self?.update()
            }
        }
        observeSession()
        observePlayer()
        registerRemoteCommands()
    }

    private func observeSession() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { note in
                let began = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                    == AVAudioSession.InterruptionType.began.rawValue
                let wasSuspended = note.userInfo?[AVAudioSessionInterruptionReasonKey] as? UInt == 1
                MainActor.assumeIsolated { [weak self] in
                    self?.isInterrupted = began && !wasSuspended
                    self?.update()
                }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in
                    self?.resumeIfQuiet()
                    self?.update()
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                               queue: .main) { _ in
                MainActor.assumeIsolated { [weak self] in
                    self?.tries = 0
                    self?.load()
                }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { note in
                let unplugged = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                    == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
                MainActor.assumeIsolated { [weak self] in
                    if unplugged { self?.onPause?() }
                }
            },
        ]
    }

    private func observePlayer() {
        let changed: @Sendable () -> Void = { [weak self] in
            Task { @MainActor in self?.update() }
        }
        playerObservations = [
            player.observe(\.timeControlStatus) { _, _ in changed() },
            player.observe(\.currentItem?.status) { _, _ in changed() },
        ]
    }

    private func registerRemoteCommands() {
        let remote = MPRemoteCommandCenter.shared()
        remote.changePlaybackPositionCommand.isEnabled = false
        remote.playCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.onPlay?() }
            return .success
        }
        remote.pauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.onPause?() }
            return .success
        }
        remote.togglePlayPauseCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isListening { self.onPause?() } else { self.onPlay?() }
            }
            return .success
        }
        remote.nextTrackCommand.addTarget { @Sendable [weak self] _ in
            Task { @MainActor in self?.onNext?() }
            return .success
        }
    }

    private func updateNowPlaying() {
        let center = MPNowPlayingInfoCenter.default()
        guard isListening, let playback, let track = playback.current, track.audioURL != nil else {
            center.nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistText.isEmpty ? "一起听" : track.artistText,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clock.position(of: playback),
            MPNowPlayingInfoPropertyPlaybackRate: state == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        info[MPMediaItemPropertyPlaybackDuration] = track.duration
        info[MPMediaItemPropertyArtwork] = cover.map(Self.artwork)
        center.nowPlayingInfo = info
    }

    private nonisolated static func artwork(_ image: UIImage) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: image.size) { @Sendable _ in image }
    }
}
