import Foundation
import Testing
@testable import ReDollars

/// fixture 取自 Phase 0 真机实测抓到的真实帧（`SPIKE.md` §3）。
private enum Fixtures {

    /// WS `new_messages` 帧 —— 注意数组挂在 `payload` 键下
    static let newMessagesFrame = """
    {"type":"new_messages","payload":[{
      "id":8439033,"db_id":8439033,"uid":744160,
      "bangumi_id":"1784536216744160","timestamp":"1784536216",
      "nickname":"Aronnax","avatar":"000/74/41/744160_GBZSk.jpg?r=1757508253&hd=1",
      "message":"2 iOS spike 测试消息，请忽略","color":"#d24b4b",
      "is_html":false,"type":"text","reply_to_id":null,"is_deleted":false,
      "edited_at":null,"original_content":null,"reactions":[],
      "reply_details":null,"tempId":"961BDCE4-3521-405F-96ED-A758E55DC9EE"
    }]}
    """

    /// 带回复的消息 —— `reply_to_id` 实测是**字符串**
    static let replyMessage = """
    {"id":8419605,"db_id":8419605,"uid":123456,"bangumi_id":"1784486745123456",
     "timestamp":"1784486745","nickname":"某人","avatar":"000/12/34/123456_x.jpg",
     "message":"[quote=8419604][/quote]来都来了","reply_to_id":"8419604"}
    """
}

@Suite("FlexInt64")
struct FlexInt64Tests {

    @Test("吃下数字形态")
    func decodesNumber() throws {
        let value = try JSONDecoder().decode(FlexInt64.self, from: Data("8439033".utf8))
        #expect(value.value == 8_439_033)
        #expect(value.wasString == false)
    }

    @Test("吃下字符串形态")
    func decodesString() throws {
        let value = try JSONDecoder().decode(FlexInt64.self, from: Data("\"1784536216\"".utf8))
        #expect(value.value == 1_784_536_216)
        #expect(value.wasString == true)
    }

    @Test("回写保持原始形态，不把字符串字段写成数字")
    func roundTripsShape() throws {
        let asString = try JSONDecoder().decode(FlexInt64.self, from: Data("\"42\"".utf8))
        let encoded = try JSONEncoder().encode(asString)
        #expect(String(decoding: encoded, as: UTF8.self) == "\"42\"")
    }

    @Test("非法字符串应当抛错，而不是静默降级")
    func rejectsGarbage() {
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(FlexInt64.self, from: Data("\"abc\"".utf8))
        }
    }
}

@Suite("MessageDTO 解码")
struct MessageDecodingTests {

    @Test("WS new_messages 帧：数组挂在 payload 键下")
    func decodesNewMessagesFrame() throws {
        let event = try WsEventDecoder.decode(Fixtures.newMessagesFrame)
        guard case .newMessages(let messages) = event else {
            Issue.record("应解为 newMessages，实为 \(event)")
            return
        }
        #expect(messages.count == 1)
        let first = try #require(messages.first)
        #expect(first.id.value == 8_439_033)
        #expect(first.dbId.value == 8_439_033)
        #expect(first.uid.value == 744_160)
    }

    @Test("正文字段是 message 不是 content —— 必须真的解出内容")
    func decodesMessageBody() throws {
        let event = try WsEventDecoder.decode(Fixtures.newMessagesFrame)
        guard case .newMessages(let messages) = event, let first = messages.first else {
            Issue.record("解码失败")
            return
        }
        // 这是 Phase 0 踩过的坑：字段名写成 content 时可选类型会静默变 nil，
        // 断言正文非空才能真正防住
        #expect(first.message == "2 iOS spike 测试消息，请忽略")
        #expect(first.message.isEmpty == false)
    }

    @Test("tempId 挂在消息对象内，不是帧级")
    func decodesTempID() throws {
        let event = try WsEventDecoder.decode(Fixtures.newMessagesFrame)
        guard case .newMessages(let messages) = event, let first = messages.first else {
            Issue.record("解码失败")
            return
        }
        #expect(first.tempID == "961BDCE4-3521-405F-96ED-A758E55DC9EE")
    }

    @Test("字符串形态的 reply_to_id 能解出")
    func decodesStringReplyID() throws {
        let dto = try JSONDecoder().decode(MessageDTO.self, from: Data(Fixtures.replyMessage.utf8))
        #expect(dto.replyToID?.value == 8_419_604)
        #expect(dto.replyToID?.wasString == true)
    }

    @Test("缺少必填字段应当抛错，而不是静默解成 nil")
    func failsLoudlyOnMissingRequiredField() {
        // 把 message 字段改名，模拟协议漂移
        let broken = #"{"id":1,"db_id":1,"uid":1,"content":"x","timestamp":"1"}"#
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(MessageDTO.self, from: Data(broken.utf8))
        }
    }

    @Test("头像相对路径拼前缀，绝对 URL 原样保留")
    func normalizesAvatarURL() {
        let relative = AppConfig.avatarURL("000/74/41/744160_x.jpg")
        #expect(relative?.absoluteString == "https://lain.bgm.tv/pic/user/l/000/74/41/744160_x.jpg")

        let absolute = AppConfig.avatarURL("https://lain.bgm.tv/pic/user/l/foo.jpg")
        #expect(absolute?.absoluteString == "https://lain.bgm.tv/pic/user/l/foo.jpg")

        #expect(AppConfig.avatarURL(nil) == nil)
        #expect(AppConfig.avatarURL("") == nil)
    }
}

@Suite("WS 帧解码")
struct WsEventTests {

    @Test("online_count_update")
    func decodesOnlineCount() throws {
        let event = try WsEventDecoder.decode(#"{"type":"online_count_update","count":23}"#)
        guard case .onlineCount(let count) = event else {
            Issue.record("应解为 onlineCount")
            return
        }
        #expect(count == 23)
    }

    @Test("未建模的帧保留原文，不静默丢弃")
    func keepsUnhandledFrames() throws {
        let raw = #"{"type":"read_state_update","foo":1}"#
        let event = try WsEventDecoder.decode(raw)
        guard case .unhandled(let type, let kept) = event else {
            Issue.record("应解为 unhandled")
            return
        }
        #expect(type == "read_state_update")
        #expect(kept == raw)
    }

    @Test("identify 命令必须带 uid")
    func identifyCarriesUID() {
        let json = WsCommand.identify(uid: "744160").json
        #expect(json.contains("744160"))
        #expect(json.contains("identify"))
    }

    @Test("pending_message 命令包含 tempId 与正文")
    func pendingMessageShape() {
        let json = WsCommand.pendingMessage(tempID: "T-1", content: "你好").json
        #expect(json.contains("pending_message"))
        #expect(json.contains("T-1"))
        #expect(json.contains("你好"))
    }
}

@Suite("整批容错")
struct LenientArrayTests {

    /// 回归测试：`edited_at` 曾被误建模成 FlexInt64（实为 ISO 日期字符串），
    /// 导致 40 条里有 1 条被编辑过就整批解码失败，首屏白屏。
    @Test("edited_at 是 ISO 日期字符串，不是时间戳")
    func decodesISOEditedAt() throws {
        let json = """
        {"id":1,"db_id":1,"uid":1,"message":"x","timestamp":"1784500000",
         "edited_at":"2026-07-20T08:11:24.214Z","original_content":"旧文本"}
        """
        let dto = try JSONDecoder().decode(MessageDTO.self, from: Data(json.utf8))
        #expect(dto.editedAt == "2026-07-20T08:11:24.214Z")
        #expect(dto.isEdited == true)
    }

    @Test("一条坏数据不连累整批")
    func skipsBadElementOnly() throws {
        let json = """
        [{"id":1,"db_id":1,"uid":1,"message":"好","timestamp":"1"},
         {"id":2,"db_id":2,"uid":2},
         {"id":3,"db_id":3,"uid":3,"message":"也好","timestamp":"3"}]
        """
        let batch = try JSONDecoder().decode(LenientArray<MessageDTO>.self, from: Data(json.utf8))
        #expect(batch.elements.count == 2)
        #expect(batch.failures.count == 1)
        #expect(batch.failures.first?.index == 1)
    }

    @Test("坏数据必须被记录，不能静默吞掉")
    func reportsFailures() throws {
        let json = #"[{"nope":1}]"#
        let batch = try JSONDecoder().decode(LenientArray<MessageDTO>.self, from: Data(json.utf8))
        #expect(batch.elements.isEmpty)
        #expect(batch.failures.count == 1)
    }

    @Test("reply_details 正文字段叫 content，且有 firstImage")
    func decodesReplyDetails() throws {
        let json = """
        {"id":1,"db_id":1,"uid":1,"message":"x","timestamp":"1",
         "reply_details":{"uid":712539,"nickname":"某人","avatar":"a.jpg",
                          "content":"","firstImage":"https://example.com/i.webp"}}
        """
        let dto = try JSONDecoder().decode(MessageDTO.self, from: Data(json.utf8))
        #expect(dto.replyDetails?.uid?.value == 712_539)
        #expect(dto.replyDetails?.firstImage == "https://example.com/i.webp")
    }
}
