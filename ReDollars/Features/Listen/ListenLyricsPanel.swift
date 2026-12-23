import MelismaKit
import SwiftUI

/// MelismaKit draws scrolling and highlighting at display rate; this fetches lyrics and keeps time.
/// Adapted from MusicGo's LyricsModel.
@MainActor @Observable
final class ListenLyricsModel {
    enum Phase {
        case loading
        case loaded(ListenLyrics)
    }

    private(set) var phase = Phase.loading
    private(set) var isOverridden = false
    private(set) var offset = 0.0
    private(set) var configuration: LyricsConfiguration

    @ObservationIgnored let controller = LyricsController()
    @ObservationIgnored private let room: ListenRoom
    @ObservationIgnored private var track: ListenTrack?

    init(room: ListenRoom) {
        self.room = room
        var style = LyricsConfiguration()
        style.typography.fontSize = 28
        var palette = LyricsPalette.dark
        palette.mainInactive = LyricsColor(1, 1, 1, alpha: 0.4)
        palette.lineTimingInactive = LyricsColor(1, 1, 1, alpha: 0.4)
        palette.secondary = LyricsColor(1, 1, 1, alpha: 0.6)
        palette.lineTimingSecondary = LyricsColor(1, 1, 1, alpha: 0.6)
        style.appearance.palette = palette
        // The panel already masks the lyric edges; keep MelismaKit from fading them twice.
        style.effects.topEdgeFadeFraction = 0
        style.effects.bottomEdgeFadeFraction = 0
        configuration = style
    }

    func load(_ track: ListenTrack, force: Bool = false) async {
        if !force, track.id == self.track?.id, case .loaded = phase { return }
        self.track = track
        offset = ListenLyricsPreferences.offset(for: track)
        if let record = ListenLyricsPreferences.override(for: track) {
            show(record.lyrics, isOverridden: true)
            return
        }
        phase = .loading
        let lyrics = await ListenLyricsSource.lyrics(for: track)
        guard !Task.isCancelled, self.track?.id == track.id else { return }
        show(lyrics, isOverridden: false)
    }

    private func show(_ lyrics: ListenLyrics, isOverridden: Bool) {
        self.isOverridden = isOverridden
        configuration.behavior.timing.trackOffset = -offset
        if lyrics.status == .found, lyrics.isSynced {
            let duration = track?.duration
            controller.install(
                document: LyricsDocument(lyrics, mediaDuration: duration),
                mediaDuration: duration,
                time: room.lyricsPosition,
                playing: isMoving)
        } else {
            controller.clear()
        }
        phase = .loaded(lyrics)
    }

    func setOffset(_ value: Double) {
        guard let track else { return }
        offset = (value * 10).rounded() / 10
        ListenLyricsPreferences.setOffset(offset, for: track)
        configuration.behavior.timing.trackOffset = -offset
    }

    func choose(_ record: LRCLIBRecord?) async {
        guard let track else { return }
        ListenLyricsPreferences.setOverride(record, for: track)
        await load(track, force: true)
    }

    var searchQuery: String { track.map { "\($0.title) \($0.artistText)" } ?? "" }

    func synchronize() {
        controller.synchronize(time: room.lyricsPosition, playing: isMoving)
    }

    private var isMoving: Bool { room.current != nil && room.player.state != .loading }
}

extension LyricsDocument {
    init(_ lyrics: ListenLyrics, mediaDuration: Double? = nil) {
        let lines = lyrics.lines.filter { !$0.text.isEmpty }.sorted { $0.atMs < $1.atMs }
        func range(_ start: Int, _ end: Int) -> LyricRange {
            LyricRange(Double(start) / 1000, Double(max(start, end)) / 1000)
        }
        let groups = lines.enumerated().map { index, line -> LyricGroup in
            let end = max(line.endMs, line.atMs + 500)
            return LyricGroup(
                main: MelismaKit.LyricLine(
                    sourceID: "\(index)", range: range(line.atMs, end),
                    text: line.text,
                    translations: line.translation.isEmpty
                        ? [] : [LyricTextLayer(language: "zh-Hans", text: line.translation)]))
        }
        self.init(groups: groups, title: "", mediaDuration: mediaDuration, declaredTimingMode: .line)
    }
}

private enum ListenLyricsPreferences {
    private static let offsets = "listen.lyrics.offsets"
    private static let overrides = "listen.lyrics.overrides"

    private static func key(_ track: ListenTrack) -> String { "\(track.source)/\(track.sourceID ?? track.title)" }

    static func offset(for track: ListenTrack) -> Double {
        UserDefaults.standard.dictionary(forKey: offsets)?[key(track)] as? Double ?? 0
    }

    static func setOffset(_ value: Double, for track: ListenTrack) {
        set(value == 0 ? nil : value, in: offsets, for: track)
    }

    static func override(for track: ListenTrack) -> LRCLIBRecord? {
        (UserDefaults.standard.dictionary(forKey: overrides)?[key(track)] as? Data)
            .flatMap { try? JSONDecoder().decode(LRCLIBRecord.self, from: $0) }
    }

    static func setOverride(_ record: LRCLIBRecord?, for track: ListenTrack) {
        set(record.flatMap { try? JSONEncoder().encode($0) }, in: overrides, for: track)
    }

    private static func set(_ value: Any?, in name: String, for track: ListenTrack) {
        var all = UserDefaults.standard.dictionary(forKey: name) ?? [:]
        all[key(track)] = value
        UserDefaults.standard.set(all, forKey: name)
    }
}

struct ListenLyricsPanel: View {
    let room: ListenRoom
    let model: ListenLyricsModel
    let track: ListenTrack

    @Environment(\.scenePhase) private var scenePhase
    @State private var isAdjusting = false

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .bottomTrailing) {
                Button("歌词设置", systemImage: "slider.horizontal.3") { isAdjusting = true }
                    .labelStyle(.iconOnly)
                    .frame(width: 40, height: 40)
                    .background(.black.opacity(0.25), in: .circle)
            }
            .sheet(isPresented: $isAdjusting) { ListenLyricsOptions(model: model) }
            .task(id: track.id) { await model.load(track) }
            .task {
                while !Task.isCancelled {
                    model.synchronize()
                    try? await Task.sleep(for: .seconds(1))
                }
            }
            .onChange(of: room.player.state) { model.synchronize() }
            .onChange(of: scenePhase) { model.synchronize() }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView().tint(.white)
        case .loaded(let lyrics) where lyrics.status != .found:
            VStack(spacing: 12) {
                Image(systemName: "quote.bubble").font(.largeTitle)
                Text("没有找到歌词")
                Button("手动搜索") { isAdjusting = true }.buttonStyle(.bordered).tint(.white)
            }
            .foregroundStyle(.white.opacity(0.7))
        case .loaded(let lyrics) where !lyrics.isSynced:
            ScrollView {
                Text(lyrics.lines.map(\.text).joined(separator: "\n"))
                    .font(.title3.weight(.semibold))
                    .lineSpacing(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 48)
            }
            .scrollIndicators(.hidden)
        case .loaded:
            LyricsPlayer(controller: model.controller, configuration: model.configuration)
                .accessibilityLabel("歌词")
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0), .init(color: .black, location: 0.1),
                            .init(color: .black, location: 0.88), .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                }
                .padding(.horizontal, -20)
        }
    }
}

private struct ListenLyricsOptions: View {
    let model: ListenLyricsModel

    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [LRCLIBRecord]?
    @State private var problem: String?
    @State private var isSearching = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: Binding(get: { model.offset }, set: { model.setOffset($0) }),
                            in: -20...20, step: 0.1) {
                        Text(offsetText).monospacedDigit()
                    }
                    if model.offset != 0 { Button("恢复原来的时间") { model.setOffset(0) } }
                    if case .loaded(let lyrics) = model.phase, lyrics.status == .found {
                        LabeledContent("歌词来源", value: lyrics.sourceName + (model.isOverridden ? "（手动选的）" : ""))
                    }
                    if model.isOverridden { Button("恢复自动匹配的歌词") { choose(nil) } }
                } footer: {
                    Text("只影响这首歌在本机的显示。")
                }
                Section("在 LRCLIB 搜索歌词") {
                    TextField("歌名和歌手", text: $query)
                        .submitLabel(.search)
                        .onSubmit(search)
                    if isSearching { ProgressView() }
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if results?.isEmpty == true { Text("没有找到，换个关键词试试").foregroundStyle(.secondary) }
                    ForEach(results ?? []) { record in
                        Button { choose(record) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.trackName)
                                Text("\(record.artistName) · \(record.syncedLyrics == nil ? "没有时间轴" : "逐行")")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
            .navigationTitle("歌词设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { query = model.searchQuery }
    }

    private var offsetText: String {
        let seconds = abs(model.offset).formatted(.number.precision(.fractionLength(1)))
        if model.offset == 0 { return "歌词时间：原样" }
        return model.offset > 0 ? "歌词提前 \(seconds) 秒" : "歌词延后 \(seconds) 秒"
    }

    private func choose(_ record: LRCLIBRecord?) {
        Task { await model.choose(record) }
        dismiss()
    }

    private func search() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSearching else { return }
        isSearching = true
        problem = nil
        Task {
            defer { isSearching = false }
            do {
                results = try await ListenLyricsSource.searchLRCLIB(text)
            } catch {
                problem = error.localizedDescription
            }
        }
    }
}
