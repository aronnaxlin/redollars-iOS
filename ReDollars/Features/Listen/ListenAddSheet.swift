import SwiftUI
import UIKit

struct ListenAddSheet: View {
    let room: ListenRoom

    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var preview: ListenYouTubePlayer?
    @State private var isSubmitting = false
    @State private var problem: String?
    @State private var measureTimedOut = false
    @FocusState private var isFocused: Bool

    private var kind: ListenInput { ListenInput.classify(input) }
    private var trimmed: String { input.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("网易云 / B 站 / YouTube 链接或 ID", text: $input, axis: .vertical)
                        .focused($isFocused)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .onSubmit(submit)
                    if UIPasteboard.general.hasStrings {
                        Button("粘贴", systemImage: "doc.on.clipboard") {
                            input = UIPasteboard.general.string ?? input
                        }
                    }
                } footer: {
                    Text(hint)
                }
                if case .youTube(let id) = kind {
                    Section("预览") {
                        Color.black
                            .overlay { if let preview { ListenYouTubeSurface(player: preview) } }
                            .aspectRatio(16 / 9, contentMode: .fit)
                            .clipShape(.rect(cornerRadius: 10))
                            .listRowInsets(EdgeInsets())
                            .task(id: id) { await measure(id) }
                        if let code = preview?.errorCode {
                            Text(ListenYouTubePlayer.reason(code)).foregroundStyle(.red)
                        } else if let duration = preview?.measuredDurationMs {
                            LabeledContent("时长", value: ListenProgress.format(TimeInterval(duration) / 1000))
                        } else {
                            LabeledContent("时长") { ProgressView() }
                        }
                    }
                }
                if let problem {
                    Section { Text(problem).foregroundStyle(.red) }
                }
                if !room.hasToken {
                    Section { Text("需要先在设置里授权 Re:Dollars 才能点歌。").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("点歌")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isSubmitting {
                        ProgressView()
                    } else {
                        Button("点歌", action: submit).disabled(!canSubmit)
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { isFocused = true }
        .interactiveDismissDisabled(isSubmitting)
    }

    private var hint: String {
        switch kind {
        case .bilibili: "服务端要先下载 B 站音频，大约需要 10 秒。"
        case .youTube: "YouTube 只在听歌房页面打开时播放。"
        case .other: "支持网易云歌曲链接、短链或 ID，B 站视频链接、b23.tv 短链或 BV 号，以及 YouTube 链接。"
        }
    }

    private var canSubmit: Bool {
        guard room.hasToken, !trimmed.isEmpty, !isSubmitting else { return false }
        if case .youTube = kind {
            return preview?.measuredDurationMs != nil || measureTimedOut
        }
        return true
    }

    private func measure(_ id: String) async {
        let player = preview ?? ListenYouTubePlayer()
        preview = player
        measureTimedOut = false
        let deadline = Date().addingTimeInterval(12)
        while !Task.isCancelled, player.measuredDurationMs == nil {
            if Date() >= deadline {
                measureTimedOut = true
                return
            }
            player.synchronize(videoID: id, position: 0, isPlaying: true, isMuted: true)
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let duration: Int64? = if case .youTube = kind { preview?.measuredDurationMs } else { nil }
        isSubmitting = true
        problem = nil
        Task {
            let noticeBefore = room.notice
            let ok = await room.queue(input: trimmed, durationMs: duration)
            isSubmitting = false
            if ok {
                dismiss()
            } else {
                problem = room.notice ?? noticeBefore ?? "点歌失败"
                room.notice = nil
            }
        }
    }
}
