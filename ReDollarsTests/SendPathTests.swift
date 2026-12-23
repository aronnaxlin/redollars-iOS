import Foundation
import Testing
@testable import ReDollars

@Suite("发帖成功判定")
struct PostBridgeOutcomeTests {

    @Test("只有 JSON status 为 ok 才算成功")
    func acceptsExactJSONOK() {
        #expect(PostBridge.isSuccess(status: 200, body: #"{"status":"ok"}"#))
        #expect(PostBridge.outcome(status: 200, body: #"{"status":"ok","extra":1}"#) == .sent)
    }

    @Test("正文里碰巧出现 status 与 ok 不能当成成功")
    func rejectsLooseSubstringMatch() {
        #expect(!PostBridge.isSuccess(status: 200, body: #"{"status":"error","message":"ok"}"#))
        #expect(!PostBridge.isSuccess(status: 200, body: "<html>status ok</html>"))
        #expect(!PostBridge.isSuccess(status: 200, body: #"{"status":"okay"}"#))
        #expect(PostBridge.outcome(status: 200, body: "<html>login</html>") == .unknown)
    }

    @Test("loginrequired 视为登录失效")
    func detectsExpiredLogin() {
        #expect(PostBridge.outcome(status: 200, body: #"{"status":"loginrequired"}"#) == .expired)
        #expect(PostBridge.outcome(status: 401, body: "") == .expired)
    }
}

@Suite("confirm 与 pending 使用同一套归一化")
struct ConfirmNormalizationTests {

    @Test("HTML 实体与空白折叠后视为同一条")
    func matchesEntitiesAndWhitespace() {
        #expect(OutboxEntry.matches("a &amp; b\n&lt;c&gt;", "a & b <c>"))
        #expect(OutboxEntry.matches("say &quot;hi&quot;", #"say "hi""#))
        #expect(!OutboxEntry.matches("a b", "ab"))
    }
}

@Suite("未登录发送")
@MainActor
struct UnsignedSendTests {

    @Test("未登录时发送失败，并留下可见错误")
    func unsignedSendKeepsFailureVisible() async {
        let store = ChatStore(store: nil)
        let accepted = await store.send("Probe unsigned")
        #expect(!accepted)
        #expect(store.lastSendError == "未登录，无法发送")
        #expect(store.outbox.isEmpty)
    }
}
