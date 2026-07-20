import Foundation
import WebKit

/// WebView 内同源发帖的 JS 桥（对标 Android 的 `buildPostJs` + `AndroidPost` 桥）。
///
/// **为什么必须走 WebView**：后端拿不到用户的 httpOnly `chii_auth` cookie，
/// 而原生 HTTP 栈即使携带完整 cookie 也会被 Bangumi **静默忽略**
/// （返回 HTTP 200 + 整页 HTML，消息不入库）—— Phase 0 已在 iOS 上实测坐实（`SPIKE.md` §2）。
enum PostBridge {

    /// JS 桥的消息处理器名。
    static let handlerName = "iosPost"

    /// 构造同源 fetch 脚本。
    ///
    /// ⚠️ 这是 **async IIFE**，返回 Promise。WebKit 无法把 Promise 序列化回原生，
    /// `evaluateJavaScript` 的 completion 会**立刻**带一个 "unsupported type" 错误 ——
    /// **那不是发帖失败**。真正结果只由本脚本 postMessage 回来的 `postResult` 给出。
    static func script(message: String) -> String {
        """
        (async function () {
          try {
            const res = await fetch('\(AppConfig.dollarsPost)', {
              method: 'POST',
              credentials: 'include',
              headers: {
                'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
                'X-Requested-With': 'XMLHttpRequest'
              },
              body: 'message=' + encodeURIComponent(\(jsLiteral(message)))
            });
            const text = await res.text();
            window.webkit.messageHandlers.\(handlerName).postMessage({
              kind: 'postResult', status: res.status, body: text.slice(0, 400)
            });
          } catch (e) {
            window.webkit.messageHandlers.\(handlerName).postMessage({
              kind: 'postResult', status: -1, body: 'JS error: ' + String(e)
            });
          }
        })();
        """
    }

    /// 判定发帖是否成功。Bangumi 成功时返回 `{"status":"ok"}`；
    /// 失败时典型表现是 HTTP 200 + 整页 HTML。
    static func isSuccess(status: Int, body: String) -> Bool {
        guard status == 200 else { return false }
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{") else { return false }   // 整页 HTML 直接排除
        return trimmed.contains("\"status\"") && trimmed.contains("ok")
    }

    /// 把 Swift 字符串安全地嵌进 JS 源码
    private static func jsLiteral(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text]),
              let array = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return String(array.dropFirst().dropLast())   // ["..."] → "..."
    }
}
