import AVFoundation
import Observation
import OSLog

/// 语音消息录制 + 草稿预览。
///
/// 流程（对照 `refs/exyte-chat` 的 Recorder + RecordingPlayer，简化为一段草稿）：
/// `idle` → 录音 `recording` ⇄ `paused`（可暂停/继续）→ 停止进入草稿 `draft`
/// （可播放预览、可取消丢弃、可发送）。录成 m4a（AAC）临时文件，发送时交上传层走文件通道。
@MainActor
@Observable
final class VoiceRecorder {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "voice")

    enum Phase: Sendable { case idle, recording, paused, draft }
    private(set) var phase: Phase = .idle
    /// 已录秒数（进入草稿后冻结为总时长）。
    private(set) var seconds = 0
    /// 草稿预览是否正在播放。
    private(set) var isPreviewPlaying = false

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var fileURL: URL?
    @ObservationIgnored private var preview: AVPlayer?
    @ObservationIgnored private var endObserver: NSObjectProtocol?

    var isActive: Bool { phase != .idle }

    // MARK: - 录音

    /// 申请权限并开始录音。成功返回 true。
    func start() async -> Bool {
        guard await requestPermission() else { return false }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default)
            try session.setActive(true)
        } catch {
            logger.error("音频会话激活失败：\(error.localizedDescription, privacy: .public)")
            return false
        }

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(UUID().uuidString).m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 44_100,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
        ]
        guard let rec = try? AVAudioRecorder(url: url, settings: settings), rec.record() else {
            logger.error("录音启动失败")
            return false
        }
        recorder = rec
        fileURL = url
        seconds = 0
        phase = .recording
        startTicker()
        return true
    }

    /// 暂停录音（可继续）。
    func pauseRecording() {
        guard phase == .recording else { return }
        recorder?.pause()
        ticker?.cancel(); ticker = nil
        phase = .paused
    }

    /// 继续录音。
    func resumeRecording() {
        guard phase == .paused, let recorder else { return }
        recorder.record()
        phase = .recording
        startTicker()
    }

    /// 停止录音进入**草稿**（保留文件，供预览/发送）。
    func finishToDraft() {
        guard phase == .recording || phase == .paused else { return }
        recorder?.stop(); recorder = nil
        ticker?.cancel(); ticker = nil
        phase = .draft
    }

    // MARK: - 草稿预览

    /// 播放/暂停草稿预览。
    func togglePreview() {
        guard phase == .draft, let fileURL else { return }
        if isPreviewPlaying {
            preview?.pause()
            isPreviewPlaying = false
            return
        }
        if preview == nil {
            let player = AVPlayer(url: fileURL)
            preview = player
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime, object: player.currentItem, queue: .main
            ) { [weak self] _ in
                Task { @MainActor in self?.previewReachedEnd() }
            }
        }
        preview?.play()
        isPreviewPlaying = true
    }

    private func previewReachedEnd() {
        isPreviewPlaying = false
        preview?.seek(to: .zero)
    }

    // MARK: - 结束

    /// 取走草稿文件用于上传，并复位（文件不删，由上传方发完清理）。
    func takeDraft() -> URL? {
        tearDownPreview()
        let url = fileURL
        fileURL = nil
        phase = .idle
        try? AVAudioSession.sharedInstance().setActive(false)
        return url
    }

    /// 丢弃：停止一切、删临时文件、回 idle（取消录音 / 取消发送共用）。
    func discard() {
        tearDownPreview()
        recorder?.stop(); recorder = nil
        ticker?.cancel(); ticker = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        seconds = 0
        phase = .idle
        try? AVAudioSession.sharedInstance().setActive(false)
    }

    private func tearDownPreview() {
        preview?.pause()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        preview = nil
        isPreviewPlaying = false
    }

    private func startTicker() {
        ticker?.cancel()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.phase == .recording else { break }
                self.seconds += 1
            }
        }
    }

    private func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
