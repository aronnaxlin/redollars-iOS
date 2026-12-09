import Foundation
import Testing
@testable import ReDollars

private enum ListenFixtures {
    static let stateResponse = """
    {"status":true,"state":{"current":{"id":1850,"source":"netease","sourceId":"666122",
    "playUrl":"https://music.163.com/song/media/outer/url?id=666122.mp3","title":"Goodbye Happiness",
    "artist":"宇多田ヒカル","cover":"http://p2.music.126.net/x.jpg","durationMs":321410,
    "addedBy":{"id":668665,"nickname":".ZiP","avatar":"https://lain.bgm.tv/pic/user/l/000/66/86/668665.jpg"},
    "status":"playing","startedAt":1796609697286,
    "streamUrl":"https://rd.ry.mk/listen-cache/netease-666122-451a6fa20e2a.mp3"},
    "startedAtMs":1796609697286,
    "queue":[{"id":1852,"source":"bilibili","sourceId":"BV1bvCMzYE7t_p1",
    "playUrl":"https://www.bilibili.com/video/BV1bvCMzYE7t/?p=1","title":"B 站","durationMs":246566,
    "prioritizedBy":{"id":"744160","nickname":"Aronnax"},"status":"queued"},
    {"id":1853,"source":"youtube","sourceId":"dQw4w9WgXcQ","playUrl":"https://www.youtube.com/watch?v=dQw4w9WgXcQ",
    "title":"YT","durationMs":213000,"status":"queued"}],
    "serverNow":1796609707286},
    "listeners":{"count":2,"users":[{"id":668665,"nickname":".ZiP"},{"id":744160,"nickname":"Aronnax"}]}}
    """

    static let stateFrame = """
    {"type":"listen_state","state":{"current":{"id":198,"source":"netease","sourceId":"3446250848",
    "playUrl":"https://music.163.com/song/media/outer/url?id=3446250848.mp3","title":"朋友的酒",
    "durationMs":236146,"status":"playing","startedAt":1796221086818,
    "streamUrl":"https://rd.ry.mk/listen-cache/netease-3446250848-e2b2c8b87762.mp3"},
    "startedAtMs":1796221086818,"queue":[],"serverNow":1796221086822},
    "event":{"kind":"advanced","track":{"id":197,"title":"劣等哀歌"}}}
    """

    static let listenersFrame = """
    {"type":"listen_listeners","count":1,"users":[{"id":744160,"nickname":"Aronnax","avatar":null}]}
    """

    static func track(_ fields: String) throws -> ListenTrack {
        try JSONDecoder().decode(ListenTrack.self, from: Data("{\"id\":1,\(fields)}".utf8))
    }
}

@Suite("Listen decoding")
struct ListenDecodingTests {
    @Test func restState() throws {
        let response = try JSONDecoder().decode(ListenStateResponse.self, from: Data(ListenFixtures.stateResponse.utf8))
        let state = try #require(response.state)
        #expect(state.current?.title == "Goodbye Happiness")
        #expect(state.current?.duration == 321.41)
        #expect(state.current?.coverURL?.scheme == "https")
        #expect(state.queue.map(\.id) == [1852, 1853])
        #expect(state.queue[0].prioritizedBy?.id == 744160)
        #expect(state.queue[1].youTubeID == "dQw4w9WgXcQ")
        #expect(response.listeners?.count == 2)
    }

    @Test func wsStateFrame() throws {
        guard case .listenState(let state, let event) = try WsEventDecoder.decode(ListenFixtures.stateFrame) else {
            Issue.record("not listen_state")
            return
        }
        #expect(state.current?.id == 198)
        #expect(state.serverNow == 1796221086822)
        #expect(event?.kind == "advanced")
        #expect(event?.track?.title == "劣等哀歌")
    }

    @Test func wsListenersFrame() throws {
        guard case .listenListeners(let listeners) = try WsEventDecoder.decode(ListenFixtures.listenersFrame) else {
            Issue.record("not listen_listeners")
            return
        }
        #expect(listeners.count == 1)
        #expect(listeners.users.first?.displayName == "Aronnax")
    }

    @Test func joinCommands() {
        #expect(WsCommand.listenJoin.json == #"{"type":"listen_join"}"#)
        #expect(WsCommand.listenLeave.json == #"{"type":"listen_leave"}"#)
    }
}

@Suite("Listen playback rules")
struct ListenPlaybackTests {
    @Test func audioURLPrefersCache() throws {
        let cached = try ListenFixtures.track(#""source":"bilibili","playUrl":"https://b23.tv/x","streamUrl":"https://rd.ry.mk/c.m4a""#)
        #expect(cached.audioURL?.absoluteString == "https://rd.ry.mk/c.m4a")
        let netease = try ListenFixtures.track(#""source":"netease","playUrl":"https://music.163.com/a.mp3""#)
        #expect(netease.audioURL?.host == "music.163.com")
        let bilibili = try ListenFixtures.track(#""source":"bilibili","playUrl":"https://www.bilibili.com/video/BV1""#)
        #expect(bilibili.audioURL == nil)
        let youTube = try ListenFixtures.track(#""source":"youtube","playUrl":"https://youtu.be/dQw4w9WgXcQ""#)
        #expect(youTube.audioURL == nil)
        #expect(youTube.youTubeID == "dQw4w9WgXcQ")
        #expect(youTube.embeddedVideoID == "dQw4w9WgXcQ")
        let cachedYouTube = try ListenFixtures.track(
            #""source":"youtube","playUrl":"https://youtu.be/dQw4w9WgXcQ","streamUrl":"https://rd.ry.mk/y.m4a""#)
        #expect(cachedYouTube.audioURL?.absoluteString == "https://rd.ry.mk/y.m4a")
        #expect(cachedYouTube.embeddedVideoID == nil)
    }

    @Test func clockFollowsServerTime() throws {
        let track = try ListenFixtures.track(#""source":"netease","durationMs":100000"#)
        let playback = ListenPlayback(current: track, startedAtMs: 1_000_000, queue: [], serverNow: 1_030_000)
        let received = Date(timeIntervalSince1970: 500)
        let clock = ListenClock(serverNowMs: playback.serverNow, receivedAt: received)
        #expect(abs(clock.position(of: playback, at: received) - 30) < 0.001)
        #expect(abs(clock.position(of: playback, at: received.addingTimeInterval(5)) - 35) < 0.001)
        #expect(clock.position(of: playback, at: received.addingTimeInterval(500)) == 100)
        #expect(!clock.isOverdue(playback, by: 3, at: received.addingTimeInterval(72)))
        #expect(clock.isOverdue(playback, by: 3, at: received.addingTimeInterval(73)))

        let older = ListenPlayback(current: track, startedAtMs: 1_000_000, queue: [], serverNow: 1_020_000)
        #expect(ListenRoom.isStale(older, after: playback))
        #expect(!ListenRoom.isStale(playback, after: older))
        #expect(!ListenRoom.isStale(older, after: nil))
        let idle = ListenPlayback(current: nil, startedAtMs: 1_000_000, queue: [], serverNow: 1_030_000)
        #expect(clock.position(of: idle, at: received) == 0)
    }

    @Test func snapshotWithoutClockKeepsPosition() throws {
        let track = try ListenFixtures.track(#""source":"netease","durationMs":100000"#)
        let good = ListenPlayback(current: track, startedAtMs: 1_000_000, queue: [], serverNow: 1_030_000)
        let clock = ListenClock(serverNowMs: good.serverNow, receivedAt: Date(timeIntervalSince1970: 500))
        let bare = ListenPlayback(current: track, startedAtMs: 0, queue: [track], serverNow: 0)
        let (merged, kept) = ListenRoom.reconcile(bare, previous: good, previousClock: clock,
                                                  receivedAt: Date(timeIntervalSince1970: 510))
        #expect(merged.startedAtMs == 1_000_000)
        #expect(merged.queue.count == 1)
        #expect(kept == clock)
    }

    @Test func sessionChangesWithRestart() throws {
        let track = try ListenFixtures.track(#""source":"netease""#)
        let first = ListenPlayback(current: track, startedAtMs: 1, queue: [], serverNow: 1)
        let restarted = ListenPlayback(current: track, startedAtMs: 2, queue: [], serverNow: 2)
        #expect(ListenPlayer.session(of: first) != ListenPlayer.session(of: restarted))
    }

    @Test(arguments: [
        ("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=10", "dQw4w9WgXcQ"),
        ("https://youtu.be/dQw4w9WgXcQ?si=abc", "dQw4w9WgXcQ"),
        ("https://www.youtube.com/shorts/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
        ("https://m.youtube.com/embed/dQw4w9WgXcQ", "dQw4w9WgXcQ"),
    ])
    func youTubeLinks(link: String, id: String) {
        guard case .youTube(let found) = ListenInput.classify(link) else {
            Issue.record("not YouTube: \(link)")
            return
        }
        #expect(found == id)
    }

    @Test func otherInputs() {
        #expect(ListenInput.classify("https://b23.tv/abc").isBilibili)
        #expect(ListenInput.classify("BV1bvCMzYE7t").isBilibili)
        #expect(!ListenInput.classify("https://music.163.com/song?id=666122").isBilibili)
        if case .youTube = ListenInput.classify("666122") { Issue.record("id is not YouTube") }
    }
}

@Suite("Listen lyrics")
struct ListenLyricsTests {
    @Test func translationJoinsSameTimestamp() {
        let lrc = """
        [00:01.00]作词 : 某人
        [00:02.50]Hello
        [00:05.00]World
        [00:02.50]你好
        [00:05.00]世界
        """
        let lyrics = ListenLyrics(lrc: lrc, plain: nil, source: "netease").droppingCredits()
        #expect(lyrics.status == .found)
        #expect(lyrics.isSynced)
        #expect(lyrics.lines.map(\.text) == ["Hello", "World"])
        #expect(lyrics.lines.map(\.translation) == ["你好", "世界"])
        #expect(lyrics.lines[0].atMs == 2500)
        #expect(lyrics.lines[0].endMs == 5000)
    }

    @Test func offsetTagShiftsTimes() {
        let lyrics = ListenLyrics(lrc: "[offset:500]\n[00:02.00]Hi", plain: nil, source: "lrclib")
        #expect(lyrics.lines.first?.atMs == 1500)
    }

    @Test func plainFallback() {
        let lyrics = ListenLyrics(lrc: nil, plain: "a\n\nb", source: "lrclib")
        #expect(lyrics.status == .found)
        #expect(!lyrics.isSynced)
        #expect(lyrics.lines.map(\.text) == ["a", "b"])
    }

    @Test func onlyCreditsMeansNone() {
        let lyrics = ListenLyrics(lrc: "[00:00.00]作词：甲\n[00:01.00]作曲：乙", plain: nil, source: "netease")
        #expect(lyrics.droppingCredits().status == .none)
    }
}

@Suite("Listen audio cache")
struct ListenAudioCacheTests {
    @Test func cachesOnlyServerListenCacheFiles() {
        let name = ListenAudioCache.fileName(for: URL(string: "https://rd.ry.mk/listen-cache/youtube-ab-1f.m4a")!)
        #expect(name == "youtube-ab-1f.m4a")
        #expect(ListenAudioCache.fileName(for: URL(string: "https://music.163.com/song/media/outer/url?id=1.mp3")!) == nil)
        #expect(ListenAudioCache.fileName(for: URL(string: "https://rd.ry.mk/api/v1/listen/state")!) == nil)
        #expect(ListenAudioCache.fileName(for: URL(string: "http://rd.ry.mk/listen-cache/a.mp3")!) == nil)
    }

    @Test func evictsLeastRecentlyUsedUntilUnderLimit() {
        func file(_ name: String, _ size: Int64, _ age: TimeInterval) -> ListenAudioCache.CachedFile {
            .init(url: URL(fileURLWithPath: "/c/\(name)"), size: size, usedAt: Date(timeIntervalSince1970: age))
        }
        let files = [file("new", 40, 300), file("old", 40, 100), file("mid", 40, 200)]
        #expect(ListenAudioCache.evictions(files, limit: 100).map(\.url.lastPathComponent) == ["old"])
        #expect(ListenAudioCache.evictions(files, limit: 50).map(\.url.lastPathComponent) == ["old", "mid"])
        #expect(ListenAudioCache.evictions(files, limit: 120).isEmpty)
    }
}
