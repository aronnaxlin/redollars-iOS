import Foundation

extension ChatStore {

    /// 发送一条消息。返回 `true` 表示发送已被接受（草稿可以清掉）。
    ///
    /// `replyTo` 非 nil 时把正文写成 `[quote=<id>][/quote]<正文>`（与 android/preact 一致）——
    /// bgm 存原文、后端 scraper 从前导 quote 解出 `reply_to_id`，回来的消息即带 `reply_details`。
    /// ⚠️ 前缀必须在**登记 pending_message 之前**拼好：后端按 uid + 完整正文哈希匹配 tempId，
    /// 登记内容与 WebView 实际发帖内容必须逐字节一致，否则 tempId 回传落空。
    @discardableResult
    func send(_ text: String, replyTo: Int64? = nil) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            noteSendRejected("消息是空的")
            return false
        }
        // @username → [user=id]nickname[/user]（补全过的用户才转，见 transformMentions）。
        // ⚠️ 必须在拼 quote 前缀、登记 pending 之前完成 —— 后端按最终正文哈希匹配 tempId。
        let body = transformMentions(trimmed)
        let content = replyTo.map { "[quote=\($0)][/quote]\(body)" } ?? body
        guard currentUID != nil else {
            noteSendRejected("未登录，无法发送")
            return false
        }
        guard let engine else {
            noteSendRejected("页面未就绪，无法发送")
            return false
        }

        // 同源发帖的前置：WebView 需停在 bgm.tv。失败时草稿必须留下。
        guard await engine.ensureOnBangumiOrigin() else {
            noteSendRejected("当前页面不在 bgm.tv，无法发送")
            return false
        }

        await stopTyping()
        noteSendAccepted()

        let entry = OutboxEntry(content: content, after: messages.last?.id.value ?? 0)
        outbox[entry.id] = entry
        rebuildDisplayItems()

        // WS 登记必须真正写出，且先于发帖。断开时排队等重连，不能静默丢帧。
        let registered = await socket.registerPendingMessage(tempID: entry.id, content: content)
        guard registered else {
            outbox.removeValue(forKey: entry.id)
            rebuildDisplayItems()
            noteSendRejected("连接中断，消息未发出")
            return false
        }

        let result = await engine.postToDollars(content)
        guard var current = outbox[entry.id] else { return true }

        if result.timedOut || result.outcome == .unknown {
            current.mayHaveLanded = true
            current.state = .failed(reason: "发送结果不明，请先核对历史")
            outbox[current.id] = current
            rebuildDisplayItems()
            logger.error("发帖结果不明 HTTP \(result.httpStatus, privacy: .public)")
            return true
        }

        guard result.ok else {
            current.mayHaveLanded = result.httpStatus == 200
            current.state = .failed(reason: result.outcome == .expired ? "网站登录已失效" : "HTTP \(result.httpStatus)")
            outbox[current.id] = current
            rebuildDisplayItems()
            logger.error("发帖失败 HTTP \(result.httpStatus, privacy: .public)")
            return true
        }

        current.mayHaveLanded = true
        current.state = .awaitingEcho
        outbox[current.id] = current
        logger.info("发帖成功，等待 tempId 回传")

        Task { [weak self] in
            guard let self else { return }
            await self.confirmFallback(current)
        }
        return true
    }

    /// tempId 未回传时的兜底。对照官方 Android `confirmLoop`：轮询，而不是只查一次。
    /// 匹配走 pending 同一套归一化（HTML 实体 + 空白折叠）。
    func confirmFallback(_ entry: OutboxEntry) async {
        guard let uid = currentUID else { return }
        for attempt in 0..<AppConfig.confirmAttempts {
            if attempt > 0 {
                let delay = min(1_000, 250 + attempt * 125)
                try? await Task.sleep(for: .milliseconds(delay))
            }
            guard outbox[entry.id] != nil else { return }
            if await settleConfirmed(entry, uid: uid) { return }
        }
        dropEchoedOutbox()
        if outbox[entry.id] == nil { return }
        markFailed(entry, reason: "未确认送达")
    }

    /// 重试失败的乐观气泡。可能已经发出去的，先 confirm，绝不直接再 POST。
    func retry(_ tempID: String) async {
        guard let entry = outbox[tempID] else { return }
        if let uid = currentUID, await settleConfirmed(entry, uid: uid) { return }
        if entry.mayHaveLanded {
            markFailed(entry, reason: "发送结果不明，请先核对历史")
            return
        }
        outbox.removeValue(forKey: tempID)
        rebuildDisplayItems()
        await send(entry.content)
    }

    func discard(_ tempID: String) {
        outbox.removeValue(forKey: tempID)
        rebuildDisplayItems()
    }

    private func settleConfirmed(_ entry: OutboxEntry, uid: Int64) async -> Bool {
        dropEchoedOutbox()
        if outbox[entry.id] == nil { return true }
        do {
            if let confirmed = try await confirmMatching(uid: uid, content: entry.content) {
                logger.info("confirm 查到消息已入库，乐观气泡替换为真实消息")
                await repository.apply([confirmed])
                outbox.removeValue(forKey: entry.id)
                await syncFromRepository()
                rebuildDisplayItems()
                return true
            }
        } catch {
            logger.error("confirm 失败：\(error.localizedDescription, privacy: .public)")
        }
        return false
    }

    /// 服务端 confirm 只折叠空白、不解码实体。原文对不上时再用 pending 那套解码文本查一次。
    private func confirmMatching(uid: Int64, content: String) async throws -> MessageDTO? {
        if let found = try await rest.confirmMessage(uid: uid, message: content),
           OutboxEntry.matches(found.message, content) {
            return found
        }
        let decoded = OutboxEntry.decodedEntities(content)
        if decoded != content,
           let found = try await rest.confirmMessage(uid: uid, message: decoded),
           OutboxEntry.matches(found.message, content) {
            return found
        }
        let normalized = OutboxEntry.normalized(content)
        if normalized != content, normalized != decoded,
           let found = try await rest.confirmMessage(uid: uid, message: normalized),
           OutboxEntry.matches(found.message, content) {
            return found
        }
        return nil
    }

    private func markFailed(_ entry: OutboxEntry, reason: String) {
        guard var stale = outbox[entry.id] else { return }
        stale.state = .failed(reason: reason)
        outbox[entry.id] = stale
        rebuildDisplayItems()
    }
}
