import SwiftUI

/// S3 —— WS + REST 读路径
/// 验证点：`URLSessionWebSocketTask` 连 `/ws`（identify + 心跳 + 帧解码）
///        + `GET /messages` 用**真实数据**验证 FlexInt64
struct S3NetworkView: View {
    let engine: BangumiWebEngine
    let log: SpikeLog
    /// 与 S2 的 pending_message 闭环共用同一条 WS（由 SpikeApp 持有）
    let socket: SpikeSocket

    @State private var isSocketOn = false
    @State private var socketTask: Task<Void, Never>?
    @State private var messages: [MessageDTO] = []
    @State private var flexReport: [String] = []
    @State private var isFetching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("S3 WS + REST").font(.headline)

            HStack {
                Button(isSocketOn ? "断开 WS" : "连 WS") {
                    Task { await toggleSocket() }
                }
                .buttonStyle(.borderedProminent)

                Button("GET /messages") {
                    Task { await fetchMessages() }
                }
                .buttonStyle(.bordered)
                .disabled(isFetching)
            }

            if !flexReport.isEmpty {
                GroupBox("FlexInt64 实测形态") {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(flexReport, id: \.self) { line in
                            Text(line).font(.caption2.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
            }

            List(messages) { m in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(m.nickname ?? "?")  id=\(m.id.description) db_id=\(m.dbId?.description ?? "—")")
                        .font(.caption.monospaced())
                    Text(m.message ?? "⚠️ 正文为 nil").font(.caption2).lineLimit(2)
                }
            }
            .listStyle(.plain)
        }
        .padding()
        // ⚠️ 这里**不能**在 onDisappear 里取消 socketTask。
        // WS 是 App 级共享的（S2 的 pending_message 闭环也用它），
        // 而 onDisappear 在**切换标签页**时就会触发 —— 一切走就把接收循环取消了，
        // 表现为：发送仍正常、心跳仍在发，但再也收不到任何帧（实测整场只收到 1 帧）。
        // 断开只应由用户显式点「断开 WS」触发。
    }

    private func toggleSocket() async {
        if isSocketOn {
            await socket.disconnect()
            socketTask?.cancel()
            socketTask = nil
            isSocketOn = false
        } else {
            isSocketOn = true
            let uid = engine.chobitsUID
            socketTask = Task { [socket] in await socket.connect(uid: uid) }
        }
    }

    private func fetchMessages() async {
        isFetching = true
        defer { isFetching = false }
        do {
            let list = try await SpikeREST.recentMessages(limit: 20)
            messages = list
            // ⚠️ 必须校验正文非 nil。字段名写错时可选字段会静默变 nil，
            // 解码照样"成功" —— 早期把 message 写成 content，20 条正文全 nil 而未被察觉。
            let withBody = list.filter { !($0.message ?? "").isEmpty }.count
            let bodyOK = withBody == list.count
            log.log("S3", "GET /messages 解码 \(list.count) 条（裸数组，非信封）；正文非空 \(withBody)/\(list.count)",
                    ok: bodyOK)
            if !bodyOK {
                log.log("S3", "⚠️ 有正文为 nil 的条目 —— 疑似字段名不匹配", ok: false)
            }
            buildFlexReport(list)
        } catch {
            log.log("S3", "GET /messages 失败：\(error.localizedDescription)", ok: false)
        }
    }

    /// 统计每个 BIGINT 字段在真实数据里到底是 string 还是 number —— 这是 S3 的核心产出
    private func buildFlexReport(_ list: [MessageDTO]) {
        func tally(_ name: String, _ vals: [FlexInt64?]) -> String {
            let present = vals.compactMap { $0 }
            guard !present.isEmpty else { return "\(name): 全为 null" }
            let strs = present.filter(\.wasString).count
            let nums = present.count - strs
            let verdict = strs > 0 && nums > 0 ? "⚠️ 混用" : (strs > 0 ? "string" : "number")
            return "\(name): \(verdict)  (str=\(strs) num=\(nums) / \(present.count))"
        }

        flexReport = [
            tally("id", list.map { Optional($0.id) }),
            tally("db_id", list.map(\.dbId)),
            tally("uid", list.map(\.uid)),
            tally("bangumi_id", list.map(\.bangumiId)),
            tally("timestamp", list.map(\.timestamp)),
            tally("reply_to_id", list.map(\.replyToId)),
            tally("edited_at", list.map(\.editedAt)),
        ]
        for line in flexReport { log.log("S3", line) }

        // db_id 与 id 是否同值 —— VERIFICATION.md M2 的关键论断
        let sameCount = list.filter { $0.dbId?.value == $0.id.value }.count
        log.log("S3", "db_id == id 的条数：\(sameCount)/\(list.count)（同值但分页语义不同，不可混用）")
    }
}
