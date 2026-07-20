import SwiftUI

/// S2 —— WebView 内同源发帖（★最高风险 R1）
/// 验证点：JS 桥发 `POST /dollars?ajax=1` 收到 `{"status":"ok"}`
/// 反例基准：原生 HTTP 栈复制 cookie 发帖会被 Bangumi 静默忽略（200 + 整页 HTML），
/// 所以这里特意**同时**跑原生对照组，把两条路的结果并排记下来。
struct S2PostView: View {
    let engine: BangumiWebEngine
    let log: SpikeLog
    let socket: SpikeSocket

    @State private var message = "iOS spike 测试消息，请忽略"
    @State private var isPosting = false
    @State private var lastResult: BangumiWebEngine.PostResult?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("S2 同源发帖").font(.headline)
            Text("依赖 S1 已登录。发帖会真的发到 Dollars 公共频道。")
                .font(.caption).foregroundStyle(.secondary)

            TextField("消息正文", text: $message, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...4)

            HStack {
                Button {
                    Task { await post() }
                } label: {
                    if isPosting { ProgressView() } else { Text("JS 桥发帖") }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPosting || message.isEmpty)

                Button("原生对照组") {
                    Task { await nativeControlPost() }
                }
                .buttonStyle(.bordered)
                .disabled(isPosting || message.isEmpty)
            }

            Button("★ 完整闭环（pending_message + 发帖 + tempId 回传）") {
                Task { await fullLoop() }
            }
            .buttonStyle(.borderedProminent)
            .tint(.purple)
            .disabled(isPosting || message.isEmpty)

            if let r = lastResult {
                GroupBox {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(r.ok ? "成功" : "失败", systemImage: r.ok ? "checkmark.circle" : "xmark.circle")
                            .foregroundStyle(r.ok ? .green : .red)
                        Text("HTTP \(r.httpStatus)").font(.caption.monospaced())
                        ScrollView {
                            Text(r.bodyHead).font(.caption2.monospaced())
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 120)
                    }
                }
            }

            // ⚠️ 这里**不能**再嵌一个 BangumiWebView。
            // 它和 S1 返回的是同一个 WKWebView 实例，一个 UIView 只能有一个父视图，
            // 双重托管会把 UIKit 的层级数组搞坏（实测崩溃：
            // -[__NSArrayM insertObject:atIndex:] object cannot be nil）。
            // WKWebView 由 engine 强持有、挂在 S1 标签页的层级里，S2 直接调用它即可。

            Spacer()
        }
        .padding()
    }

    /// 完整发送闭环 —— 对标 `IOS_APP_SPEC.md` §4.4 的主路径：
    /// WS 登记 pending_message（**先于**发帖）→ JS 桥发帖 → 等带 tempId 的 new_messages 回传。
    /// 后端窗口 `MESSAGE_CONFIRM_WINDOW_MS = 10s`，所以登记必须在发帖之前。
    private func fullLoop() async {
        isPosting = true
        defer { isPosting = false }

        guard await socket.isConnected else {
            log.log("S2", "WS 未连接 —— 请先到 S3 标签点「连 WS」再回来", ok: false)
            return
        }

        // ① 确保 WS 已带 uid 标识自己 —— 后端按 uid + 内容哈希登记 pending
        guard let uid = engine.chobitsUID else {
            log.log("S2", "CHOBITS_UID 为空 —— 请先到 S1 的 WebView 屏打开 /dollars 并返回提取 UID", ok: false)
            return
        }
        await socket.reidentify(uid: uid)

        let tempId = UUID().uuidString
        log.log("S2", "===== 完整闭环开始 tempId=\(tempId) uid=\(uid) =====")

        // ② 登记（务必在发帖之前，后端窗口 10 秒）
        await socket.registerPending(tempId: tempId, content: message)

        // ③ 再发帖
        let r = await engine.postToDollars(message)
        lastResult = r
        guard r.ok else {
            log.log("S2", "发帖失败，闭环中止", ok: false)
            return
        }

        // ④ 等回传 —— 命中与否由 SpikeSocket 在收帧时判定并打日志
        log.log("S2", "发帖成功，等待带 tempId 的 new_messages 回传（10 秒窗口）…")
    }

    private func post() async {
        isPosting = true
        defer { isPosting = false }
        log.log("S2", "JS 桥发帖：\(message)")
        let r = await engine.postToDollars(message)
        lastResult = r
    }

    /// 对照组：用原生 URLSession + 从 WKWebView 拷过来的 cookie 发同一个请求。
    /// 预期**失败**（200 + 整页 HTML）。如果这条居然成功了，说明 R1 风险不存在，
    /// 整个 WebView 发帖架构可以推倒重来 —— 所以值得一测。
    private func nativeControlPost() async {
        log.log("S2-ctrl", "原生 URLSession 发帖（预期失败）")

        let cookies = await engine.bangumiCookies()
        let header = HTTPCookie.requestHeaderFields(with: cookies)["Cookie"] ?? ""
        guard !header.isEmpty else {
            log.log("S2-ctrl", "无 cookie，跳过", ok: nil)
            return
        }

        var req = URLRequest(url: URL(string: BangumiWebEngine.dollarsPost)!)
        req.httpMethod = "POST"
        req.setValue(header, forHTTPHeaderField: "Cookie")
        req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
        req.setValue("application/x-www-form-urlencoded; charset=UTF-8",
                     forHTTPHeaderField: "Content-Type")
        req.setValue("https://bgm.tv/dollars", forHTTPHeaderField: "Referer")
        let encoded = message.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        req.httpBody = "message=\(encoded)".data(using: .utf8)

        do {
            let (data, resp) = try await URLSession.shared.data(for: req)
            let status = (resp as? HTTPURLResponse)?.statusCode ?? -1
            let head = String(decoding: data.prefix(400), as: UTF8.self)
            let looksLikeJSON = head.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
            log.log("S2-ctrl", "HTTP \(status) JSON=\(looksLikeJSON) body[0..<400]=\(head)",
                    ok: looksLikeJSON)
        } catch {
            log.log("S2-ctrl", "请求失败 \(error.localizedDescription)", ok: false)
        }
    }
}
