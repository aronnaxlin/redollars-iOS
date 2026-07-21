import AVFoundation
import Observation
import OSLog

/// 语音消息录制。录成 m4a（AAC）临时文件，停止后交上传层走文件通道 → 拼 `[audio]`。
///
/// 对照 `refs/android` 的语音草稿流程，但简化：不做本地预览播放，录完即上传。
@MainActor
@Observable
final class VoiceRecorder {

    private let logger = Logger(subsystem: "mk.ry.redollars", category: "voice")

    private(set) var isRecording = false
    /// 已录秒数，驱动录音条计时显示。
    private(set) var seconds = 0

    @ObservationIgnored private var recorder: AVAudioRecorder?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var fileURL: URL?

    /// 申请权限并开始录音。成功返回 true；权限被拒 / 初始化失败返回 false。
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
        isRecording = true
        seconds = 0
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isRecording else { break }
                self.seconds += 1
            }
        }
        return true
    }

    /// 停止录音并返回文件 URL（供上传）。
    func stop() -> URL? {
        ticker?.cancel(); ticker = nil
        recorder?.stop(); recorder = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false)
        return fileURL
    }

    /// 取消录音并删除临时文件。
    func cancel() {
        let url = stop()
        if let url { try? FileManager.default.removeItem(at: url) }
        fileURL = nil
    }

    private func requestPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVAudioApplication.requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
