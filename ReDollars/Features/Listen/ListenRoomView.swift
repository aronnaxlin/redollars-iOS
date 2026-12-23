import SwiftUI

/// The listen-together room. Layout adapted from MusicGo's PlayerView (see NOTICE.md).
struct ListenRoomView: View {
    let room: ListenRoom
    /// 侧栏嵌入时由外层切回聊天；全屏 cover 仍走系统 dismiss。
    var onClose: (() -> Void)?

    private enum Panel { case artwork, lyrics, queue }

    @Environment(\.dismiss) private var dismiss
    @State private var panel = Panel.artwork
    @State private var lyrics: ListenLyricsModel?
    @State private var youTube: ListenYouTubePlayer?
    @State private var isAdding = false
    @State private var isShowingListeners = false

    var body: some View {
        ZStack {
            ListenArtworkBackground(colors: room.artwork.colors).ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if let track = room.current {
                    nowPlaying(track)
                } else {
                    idle
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .task {
            lyrics = lyrics ?? ListenLyricsModel(room: room)
            await room.open()
            room.setListening(true)
        }
        .onChange(of: room.current?.embeddedVideoID) { _, id in
            if id == nil { youTube = nil }
        }
        .sheet(isPresented: $isAdding) { ListenAddSheet(room: room) }
        .sheet(isPresented: $isShowingListeners) { ListenListenersSheet(listeners: room.listeners) }
        .alert(room.notice ?? "", isPresented: Binding(
            get: { room.notice != nil && !isAdding },
            set: { if !$0 { room.notice = nil } })) {
            Button("好") {}
        }
    }

    private var header: some View {
        HStack {
            Button("收起", systemImage: "chevron.down") {
                if let onClose { onClose() } else { dismiss() }
            }
                .frame(width: 44, height: 44)
            Spacer()
            Button { isShowingListeners = true } label: {
                VStack(spacing: 1) {
                    Text("一起听").font(.headline)
                    Text("\(room.listeners.count) 人在听").font(.caption).foregroundStyle(.white.opacity(0.65))
                }
            }
            Spacer()
            Button("点歌", systemImage: "plus") { isAdding = true }
                .frame(width: 44, height: 44)
        }
        .labelStyle(.iconOnly)
        .font(.title3.weight(.semibold))
        .buttonStyle(.plain)
    }

    private func nowPlaying(_ track: ListenTrack) -> some View {
        VStack(spacing: 14) {
            if let videoID = track.embeddedVideoID {
                video(videoID, track: track)
            } else if panel == .artwork {
                ListenArtworkImage(image: room.artwork.image, cornerRadius: 14)
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
                    .frame(maxHeight: .infinity)
                    .padding(.vertical, 8)
            }
            if panel == .lyrics, let lyrics {
                ListenLyricsPanel(room: room, model: lyrics, track: track)
            } else if panel == .queue {
                ListenQueueList(room: room)
            }
            info(track, showsThumbnail: panel != .artwork && track.embeddedVideoID == nil)
            TimelineView(.periodic(from: .now, by: 0.5)) { _ in
                ListenProgress(position: room.position, duration: track.duration)
            }
            buttons
            footer
        }
        .transition(.opacity)
    }

    private var idle: some View {
        VStack(spacing: 16) {
            ContentUnavailableView {
                Label("现在没有在放歌", systemImage: "music.note.list")
            } description: {
                Text("点一首歌，大家会一起听")
            } actions: {
                Button("点歌") { isAdding = true }.buttonStyle(.bordered)
            }
            .frame(maxHeight: 260)
            ListenQueueList(room: room)
        }
    }

    private func video(_ videoID: String, track: ListenTrack) -> some View {
        VStack(spacing: 8) {
            Color.black
                .overlay { if let youTube { ListenYouTubeSurface(player: youTube) } }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(.rect(cornerRadius: 12))
            if let code = youTube?.errorCode {
                HStack {
                    Text(ListenYouTubePlayer.reason(code)).font(.footnote)
                    Button("重试") { youTube?.reload() }.buttonStyle(.bordered).font(.footnote)
                }
            }
        }
        .frame(maxHeight: panel == .artwork ? .infinity : nil)
        .task(id: track.id) {
            let player = youTube ?? ListenYouTubePlayer()
            youTube = player
            while !Task.isCancelled {
                player.synchronize(videoID: videoID, position: room.position, isPlaying: true,
                                   isMuted: !room.isListening)
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func info(_ track: ListenTrack, showsThumbnail: Bool) -> some View {
        HStack(spacing: 12) {
            if showsThumbnail {
                ListenArtworkImage(image: room.artwork.image, cornerRadius: 8).frame(width: 52, height: 52)
            }
            VStack(alignment: .leading, spacing: 3) {
                MarqueeText(track.title).font(.title3.bold())
                Text(ListenTrackRow.detail(track))
                    .lineLimit(1)
                    .foregroundStyle(.white.opacity(0.65))
            }
        }
    }

    private var buttons: some View {
        HStack {
            Button(room.isListening ? "本机静音" : "在本机收听",
                   systemImage: room.isListening ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                room.setListening(!room.isListening)
            }
            .font(.title2)
            .frame(maxWidth: .infinity)

            Button("切歌", systemImage: "forward.fill") { Task { await room.skip() } }
                .font(.system(size: 34))
                .frame(maxWidth: .infinity)
                .disabled(!room.hasToken || room.current.map { room.busyIDs.contains($0.id) } ?? true)

            Button("点歌", systemImage: "plus.circle") { isAdding = true }
                .font(.title2)
                .frame(maxWidth: .infinity)
        }
        .labelStyle(.iconOnly)
        .buttonStyle(ListenButtonStyle())
        .contentTransition(.symbolEffect(.replace))
    }

    private var footer: some View {
        HStack {
            panelButton(.lyrics, "歌词", "quote.bubble")
            Text(statusText)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.65))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            panelButton(.queue, "待播", "list.bullet")
        }
    }

    private var statusText: String {
        if !room.hasToken { return "授权 Re:Dollars 后可以点歌和切歌" }
        if room.current?.embeddedVideoID != nil { return room.isListening ? "YouTube 只在这个页面打开时播放" : "本机没有出声" }
        return room.player.state.text
    }

    private func panelButton(_ target: Panel, _ title: String, _ icon: String) -> some View {
        Button(title, systemImage: icon) {
            withAnimation(.smooth(duration: 0.35)) { panel = panel == target ? .artwork : target }
        }
        .labelStyle(.iconOnly)
        .font(.title3)
        .frame(width: 44, height: 44)
        .background(.white.opacity(panel == target ? 0.25 : 0), in: .circle)
        .accessibilityAddTraits(panel == target ? .isSelected : [])
    }
}

struct ListenQueueList: View {
    let room: ListenRoom

    var body: some View {
        List {
            heading(room.queue.isEmpty ? "后面还没有歌" : "待播 \(room.queue.count) 首")
            ForEach(room.queue) { track in
                ListenTrackRow(track: track, isBusy: room.busyIDs.contains(track.id))
                    .contextMenu {
                        Button("立即播放", systemImage: "play") { Task { await room.schedule(track, .now) } }
                        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            Task { await room.schedule(track, .next) }
                        }
                        Button("移出队列", systemImage: "trash", role: .destructive) {
                            Task { await room.remove(track) }
                        }
                    }
                    .swipeActions {
                        Button("移出", systemImage: "trash", role: .destructive) { Task { await room.remove(track) } }
                    }
            }
            heading("最近播放").padding(.top, 16)
            ForEach(room.history) { track in
                ListenTrackRow(track: track, isBusy: room.busyIDs.contains(track.id))
                    .contextMenu {
                        Button("立即播放", systemImage: "play") { Task { await room.schedule(track, .now) } }
                        Button("下一首播放", systemImage: "text.line.first.and.arrowtriangle.forward") {
                            Task { await room.schedule(track, .next) }
                        }
                        Button("加到队尾", systemImage: "text.append") { Task { await room.schedule(track, .end) } }
                    }
                    .onAppear {
                        if track.id == room.history.last?.id { Task { await room.loadMoreHistory() } }
                    }
            }
            if room.isLoadingHistory {
                ProgressView().frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.hidden)
        .hidingScrollEdgeEffects()
        .contentMargins(.vertical, 12, for: .scrollContent)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                    .init(color: .black, location: 0.96), .init(color: .clear, location: 1),
                ], startPoint: .top, endPoint: .bottom)
        }
        .frame(maxHeight: .infinity)
    }

    /// Plain rows, not section headers: pinned headers draw a translucent bar that smears the rows under it.
    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.white.opacity(0.8))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .accessibilityAddTraits(.isHeader)
    }
}

private extension View {
    @ViewBuilder func hidingScrollEdgeEffects() -> some View {
        if #available(iOS 26, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

struct ListenTrackRow: View {
    let track: ListenTrack
    var isBusy = false

    var body: some View {
        HStack(spacing: 12) {
            ListenCover(url: track.coverURL).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(track.title).lineLimit(1)
                Text(Self.detail(track)).font(.footnote).foregroundStyle(.white.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if isBusy {
                ProgressView().tint(.white)
            } else {
                Text(track.duration.map(ListenProgress.format) ?? "")
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .listRowBackground(Color.clear)
    }

    static func detail(_ track: ListenTrack) -> String {
        var parts = [track.artistText, track.sourceLabel]
        if let by = track.addedBy { parts.append("\(by.displayName) 点播") }
        if let top = track.prioritizedBy { parts.append("\(top.displayName) 置顶") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct ListenListenersSheet: View {
    let listeners: ListenListeners

    var body: some View {
        NavigationStack {
            List(listeners.users, id: \.id) { user in
                HStack(spacing: 12) {
                    AsyncImage(url: user.avatar.flatMap(URL.init(string:))) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "person.crop.circle.fill").resizable().foregroundStyle(.secondary)
                    }
                    .frame(width: 36, height: 36)
                    .clipShape(.circle)
                    Text(user.displayName)
                }
            }
            .overlay {
                if listeners.users.isEmpty { ContentUnavailableView("还没有人在听", systemImage: "headphones") }
            }
            .navigationTitle("\(listeners.count) 人在听")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
