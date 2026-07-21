import Foundation

/// rymk-auth 的 JS 桥。
///
/// rymk-auth 的 popup 回调页把签名 JWT 通过 `window.opener.postMessage(...)` 交出来，
/// 并且用 `window.opener && ...` 做了保护。顶层加载的 WKWebView **没有 opener**，
/// 那个保护会短路，token 被静默丢弃。所以必须抢在页面自身脚本之前种一个假的 opener。
enum AuthBridge {

    /// JS → Swift 的消息通道名。
    static let handlerName = "rymkAuth"

    /// 只在 auth.ry.mk 上安装。
    ///
    /// ⚠️ 三个细节，少一个都收不到 token：
    /// 1. **必须 document-start 注入**。晚于页面脚本，`window.opener` 的判空就已经短路了。
    /// 2. **用 getter 而不是直接赋值**。有安全意识的页面会先跑 `window.opener = null`，
    ///    `defineProperty` 的 getter 扛得住这一下，裸赋值扛不住。
    /// 3. **`window.name` 要设成 popup 名**。Web 端流程用的就是这个名字，
    ///    回调页可能据此判断自己是不是在 popup 里。
    static let openerShim = """
    (function () {
      try { if (window.name !== 'rymk-auth') window.name = 'rymk-auth'; } catch (e) {}
      if (window.__rdAuthHook) { return; }
      window.__rdAuthHook = true;

      function send(payload) {
        try { window.webkit.messageHandlers.\(handlerName).postMessage(payload); } catch (e) {}
      }
      // 诊断通道：shim 自身是否装上、有没有被调用，只能由它自己报告 ——
      // 从 Swift 侧看不见页面里发生了什么。
      function diag(m) { send('__diag__' + m); }

      function forward(data) {
        try {
          var payload = (typeof data === 'string') ? data : JSON.stringify(data);
          diag('opener.postMessage 被调用，负载长度 ' + payload.length);
          send(payload);
        } catch (e) { diag('转发失败: ' + e); }
      }

      var shim = {
        postMessage: function (data, targetOrigin) { forward(data); },
        // 回调页可能调用这几个，给成空实现免得抛异常打断它自己的流程
        close: function () {},
        focus: function () {},
        blur: function () {}
      };

      try {
        Object.defineProperty(window, 'opener', {
          configurable: true,
          get: function () { return shim; },
          set: function () {}
        });
        diag('shim 已装(getter) @ ' + location.host);
      } catch (e) {
        try {
          window.opener = shim;
          diag('shim 已装(裸赋值，getter 失败) @ ' + location.host);
        } catch (e2) {
          diag('✗ shim 安装失败: ' + e2);
        }
      }
    })();
    """

    /// 诊断消息前缀。JS 侧用它把「shim 自身的状态」和「真正的 token 负载」区分开。
    static let diagPrefix = "__diag__"

    /// 回调页送回的负载：`{ type: 'rymk_auth', ok, token, state }`。
    struct Message {
        let ok: Bool
        let token: String?
        /// 必须与本次请求 mint 的 nonce 相同，否则是过期或外来的消息。
        let state: String?
    }

    /// 解析 postMessage 负载。非本流程的消息一律返回 nil —— 页面上什么都可能往
    /// `window.opener` 上发，不能见到消息就当成 token。
    static func parse(_ raw: String) -> Message? {
        guard let data = raw.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["type"] as? String == "rymk_auth"
        else { return nil }

        return Message(
            ok: object["ok"] as? Bool ?? false,
            token: object["token"] as? String,
            state: object["state"] as? String
        )
    }
}
