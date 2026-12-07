import SwiftUI
import WebKit

/// YouTube's official embedded player. YouTube requires the video to stay visible, so it only plays
/// while the listen room is on screen. Adapted from MusicGo's YouTubePlayer.
@MainActor @Observable
final class ListenYouTubePlayer {
    private(set) var errorCode: Int?
    private(set) var measuredDurationMs: Int64?

    @ObservationIgnored let webView: WKWebView

    init() {
        let configuration = WKWebViewConfiguration()
        configuration.allowsInlineMediaPlayback = true
        configuration.mediaTypesRequiringUserActionForPlayback = []
        webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = .black
        webView.scrollView.isScrollEnabled = false
        configuration.userContentController.add(Receiver(self), name: "player")
        reload()
    }

    func reload() {
        errorCode = nil
        webView.loadHTMLString(Self.page, baseURL: AppConfig.embedOrigin)
    }

    func synchronize(videoID: String, position: TimeInterval, isPlaying: Bool, isMuted: Bool) {
        struct Wanted: Encodable {
            let id: String
            let at: Double
            let playing: Bool
            let muted: Bool
        }
        if measuredDurationMs != nil, lastVideoID != videoID { measuredDurationMs = nil }
        lastVideoID = videoID
        let wanted = Wanted(id: videoID, at: position, playing: isPlaying, muted: isMuted)
        guard let data = try? JSONEncoder().encode(wanted),
              let json = String(bytes: data, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.sync && sync(\(json))") { _, _ in }
    }

    @ObservationIgnored private var lastVideoID: String?

    fileprivate func receive(_ body: Any) {
        guard let message = body as? [String: Any] else { return }
        if let code = (message["error"] as? NSNumber)?.intValue { errorCode = code }
        if let duration = (message["duration"] as? NSNumber)?.int64Value, duration > 0 { measuredDurationMs = duration }
        if (message["state"] as? NSNumber)?.intValue == 1 { errorCode = nil }
    }

    private final class Receiver: NSObject, WKScriptMessageHandler {
        private weak var owner: ListenYouTubePlayer?

        init(_ owner: ListenYouTubePlayer) { self.owner = owner }

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            MainActor.assumeIsolated { owner?.receive(message.body) }
        }
    }

    private static let page = """
        <!doctype html><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="referrer" content="strict-origin-when-cross-origin">
        <style>html,body,#p{margin:0;width:100%;height:100%;background:#000;overflow:hidden}</style>
        <div id="p"></div>
        <script>
        let want, player, ready = false, failed = false, current, seekAt = 0
        const post = (m) => webkit.messageHandlers.player.postMessage(m)
        function sync(w) {
          want = w
          if (!player) { if (window.YT && YT.Player) create() } else if (ready) apply()
        }
        function onYouTubeIframeAPIReady() { if (want && !player) create() }
        function create() {
          current = want.id
          player = new YT.Player('p', {
            width: '100%', height: '100%', videoId: want.id,
            playerVars: { playsinline: 1, rel: 0, start: Math.floor(want.at), origin: location.origin },
            events: {
              onReady: () => { ready = true; apply() },
              onStateChange: (e) => post({ state: e.data }),
              onError: (e) => { failed = true; post({ error: e.data }) },
            },
          })
        }
        function apply() {
          if (current !== want.id) {
            current = want.id; failed = false; seekAt = Date.now()
            if (want.playing) player.loadVideoById(want.id, want.at)
            else player.cueVideoById(want.id, want.at)
            return
          }
          if (failed) return
          if (want.muted) player.mute(); else player.unMute()
          const state = player.getPlayerState()
          if (state === 0 && want.at > player.getDuration() - 2) return
          if (!want.playing) { if (state === 1 || state === 3) player.pauseVideo(); return }
          if (state !== 1 && state !== 3) player.playVideo()
          if (Math.abs(player.getCurrentTime() - want.at) > 2 && Date.now() - seekAt > 2500) {
            seekAt = Date.now(); player.seekTo(want.at, true)
          }
        }
        setInterval(() => {
          if (ready && player.getDuration) {
            const d = player.getDuration()
            if (d > 0) post({ duration: Math.round(d * 1000) })
          }
        }, 700)
        setTimeout(() => { if (!ready) post({ error: -1 }) }, 12000)
        </script>
        <script src="https://www.youtube.com/iframe_api"></script>
        """
}

struct ListenYouTubeSurface: UIViewRepresentable {
    let player: ListenYouTubePlayer

    func makeUIView(context: Context) -> WKWebView { player.webView }
    func updateUIView(_: WKWebView, context: Context) {}
}

extension ListenYouTubePlayer {
    static func reason(_ code: Int) -> String {
        switch code {
        case -1: "YouTube 播放器加载不出来，请检查网络"
        case 2: "这个视频的地址无效"
        case 100: "这个视频已被删除或设为私密"
        case 101, 150, 153: "YouTube 不让在这里播放这个视频（错误码 \(code)）"
        default: "YouTube 播放器出错了（错误码 \(code)）"
        }
    }
}
