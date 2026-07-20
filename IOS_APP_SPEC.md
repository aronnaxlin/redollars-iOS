# Re:Dollars iOS — 开发文档

> SwiftUI 原生 iOS 客户端，对标 `refs/android`（Kotlin + Jetpack Compose）已实现的功能集。
> 本文档是项目的执行蓝图：技术选型、架构、API 契约、分阶段计划、风险清单，以及每个阶段应参考的 `skills/` 技能文档。

---

## 1. 项目概述

Re:Dollars 是 [Bangumi Dollars](https://bgm.tv/dollars)（Bangumi 实时聊天室）的第三方客户端生态：

| 组件 | 位置 | 说明 |
|---|---|---|
| 后端 | `refs/backend` | Bun + PostgreSQL，部署于 `https://rd.ry.mk`，提供 `/api/v1/*` REST 与 `/ws` WebSocket |
| Web 前端 | `refs/preact` | Preact + Signals 用户脚本，注入 bangumi.tv/chii.in 页面 |
| Android | `refs/android` | Kotlin + Compose + Material 3，**功能最全的原生客户端，iOS 版的直接蓝本** |
| iOS | 本仓库 | SwiftUI 原生客户端（待建） |

**核心架构事实**（决定 iOS 的所有关键设计）：

1. **读走后端，写走 Bangumi**。历史消息、实时流、通知、搜索、画廊等全部通过 `rd.ry.mk`；但**发消息必须在 Bangumi 域内以浏览器会话发出**（同源 `POST /dollars?ajax=1`），因为后端拿不到用户的 Bangumi httpOnly session cookie。Android 已验证：在原生 HTTP 栈里复制 cookie 发帖会被 Bangumi 静默忽略（返回 200 + 整页 HTML），**唯一可靠方案是在 WebView 内用 JS 桥发同源 fetch**。
2. **双轨认证**：
   - **Bangumi 会话**：WebView 登录 `bgm.tv`，靠 `chii_auth` / `chii_sec_id` cookie 发帖；从页面提取 `CHOBITS_UID`。发帖 body 只需 `message=…`（无需 formhash），外加 `X-Requested-With: XMLHttpRequest`。
   - **后端 JWT**：一次性通过 rymk-auth（`auth.ry.mk`）popup OAuth 流程获得签名 JWT，作为 Bearer token 用于 reactions、编辑/删除、已读状态、上传（`up.ry.mk`）、推送注册。Android 的做法：WebView 打开 `/api/auth/bangumi/start?mode=popup&client=re-dollars&origin=<BGM_HOST>&state=<nonce>`，shim `window.opener` 捕获 callback 页的 postMessage 拿到 JWT。
3. **发送确认**：WebView 发帖成功后，轮询 `POST /api/v1/messages/confirm`（body 含 uid + message），后端在 scraper/DB-tail 看到该消息后返回规范化的入库消息，客户端用它替换乐观气泡。
4. **三个可互换域名** `bangumi.tv` / `bgm.tv` / `chii.in` 共享后端但 **cookie 按域隔离**，登录与发帖必须用同一个域。Android 定为 `https://bgm.tv`（直连源站、无 Cloudflare 拦截），iOS 沿用。

---

## 2. 技术选型

| 领域 | 选型 | 理由 / 对应 skill |
|---|---|---|
| 语言 | Swift 6.x，strict concurrency | `skills/swift-language`、`skills/swift-concurrency` |
| 最低系统 | **iOS 17**（@Observable、SwiftData 的底线）；iOS 26 特性（Liquid Glass、WebKit-for-SwiftUI）做条件适配 | `skills/swiftui-liquid-glass` |
| UI | SwiftUI，单 Scene | `skills/swiftui-patterns`、`skills/swiftui-layout-components` |
| 架构 | **MV（@Observable 模型）为默认**，仅 ChatStore 这类复杂状态机上升为独立 @Observable store + actor；不引入 TCA | `skills/swift-architecture`（"选最小架构"原则） |
| 网络 | URLSession async/await；`URLSessionWebSocketTask` 承载 WS | `skills/ios-networking` |
| JSON | Codable + 自定义 `FlexInt64` 解码器（见 §4） | `skills/swift-codable` |
| 本地缓存 | **SwiftData**（对标 Android Room 的消息缓存），`@ModelActor` 后台写 | `skills/swiftdata` |
| 登录/发帖 WebView | **WKWebView**（UIViewRepresentable 包装）。需要 cookie store 访问 + JS 桥 + window.open shim，iOS 26 的 WebView/WebPage 不够用，且要向下兼容 | `skills/swiftui-uikit-interop`、`skills/swiftui-webkit` |
| 图片加载 | 首选自研轻量 `AsyncImage` 封装 + URLCache；如需内存/磁盘双层缓存与 GIF，再评估 Nuke | `skills/ios-networking`（缓存章节） |
| 音视频 | AVKit（`[video]`/`[audio]`、语音消息录制用 AVAudioRecorder） | `skills/avkit` |
| 测试 | Swift Testing（`@Test`/`#expect`），URLProtocol fixture | `skills/swift-testing` |
| 规范 | SwiftLint + Apple API 设计指南 | `skills/swiftlint`、`skills/swift-api-design-guidelines` |
| 密钥存储 | JWT 存 Keychain（`kSecAttrAccessibleAfterFirstUnlock`）；Bangumi cookie 留在 `WKWebsiteDataStore.default()` | `skills/swift-security` |

**不引入的东西**：第三方网络库（URLSession 够用）、Rx/Combine 大生态（用 async/await + AsyncStream）、跨平台层、**Firebase SDK**（推送若做则走直连 APNs，见 §2.2）。依赖越少，维护面越小。

### 2.1 分发方式：自用，不上架

**本项目不上架 App Store，也不走 TestFlight**，只通过 Xcode 直装到自己的设备。由此确定的边界：

**直接砍掉的东西**（不再出现在功能清单、计划与风险中）：
- 上架相关全部工作：`PrivacyInfo.xcprivacy`、隐私标签、App Store 审核合规、ASO 元数据与截图、原 Phase 5。
- 原风险 R5（审核 UGC 要求）随之消失。屏蔽功能仍保留，但理由回归"自己用着舒服"而非合规。

**开发者账号（决定两件事）**：
- 免费 Apple ID 签名：应用**每 7 天过期**，要连电脑用 Xcode 重装；且**无法推送**。
- 开发者团队席位：签名有效期 1 年，推送可用。可向 rd 后端作者申请加入其团队
  （App Store Connect → Users and Access 邀请你的 Apple ID，**不共享账号密码**，
  他随时可撤销），或自购 $99/年。

如果打算当日常主力客户端用，团队席位基本是刚需 —— 每周重装会很快劝退。这个决定不影响代码架构，任何阶段都能切换。

### 2.2 推送通知：待定

**先按"不做"推进**，Phase 3 之前不投入任何精力。若拿到开发者团队席位，可在 Phase 4 之后补做。在此之前，App 在前台靠 WS 实时收消息，其余用**应用内通知列表**（`GET /notifications`）覆盖。

方案倾向**直连 APNs** 而非 FCM：iOS 客户端保持零第三方依赖（不引 Firebase SDK），后端因 FCM 逻辑全封闭在 `pushService.ts`（178 行、3 个调用点、统一 payload）内，新增一条 APNs 路径是可控改动；`.p8` 密钥也能留在自己服务器而非交给 Firebase。

需要的改动（完整清单见 `TASKS.md` Phase 4 末尾）：
1. **后端现存缺陷**：`sendPushToUser` 用的是 `SELECT token`，`platform` 入了库却没读 —— 当前无法区分安卓/iOS token，任何方案都要先补上。
2. 后端按 platform 分支投递。
3. **APNs 沙盒环境**：Xcode 直装的 build 带 development entitlement，其 device token 只在 `api.sandbox.push.apple.com` 有效；发到生产环境会**静默失败**（`BadDeviceToken`，无用户可见报错）。这是自建自用场景最容易卡住的点。
4. iOS 侧：capability、权限申请、device token 上报（`platform:"ios"`）、通知深链（`GET /messages/context/{id}`）、前台抑制重复通知。

---

## 2.3 UI 体验基调：对齐 iMessage

**产品方向（2026-07-20 确定）**：聊天体验尽量接近 iMessage。这是贯穿 Phase 1–4 的 UI 约束，
凡遇到取舍，优先选 iMessage 的做法而非 Android 版的做法。

具体落到实现上：

| 方面 | 要求 |
|---|---|
| 气泡 | 自己的消息右对齐、他人左对齐；圆角气泡带尾巴（同一发送者连续消息只有最后一条带尾） |
| 分组 | 同一发送者的连续消息紧凑排布，仅首条显示头像与昵称 |
| 时间 | 不逐条显示；间隔超过阈值时插入居中的时间分隔条 |
| 输入栏 | 底部常驻，随文本增高；键盘跟随、内容不被遮挡 |
| 滚动 | 贴底跟随新消息；用户上滑查看历史时不强制拉回 |
| 发送态 | 乐观气泡即时出现，状态变化轻量（不用大块 spinner） |
| 动效 | 新消息插入、发送成功用系统级轻动效，避免自造夸张动画 |
| 材质 | **只用 SwiftUI 语义样式**（`.tint` / `.fill.*` / `.regularMaterial`），**不写死颜色、不手绘阴影描边** —— 这样 iOS 26 的 Liquid Glass 能自动接管 |
| 标题栏 | 走**系统导航栏**（`principal` toolbar item），由系统提供滚动边缘柔化与安全区处理 —— 不要手搓 `safeAreaInset` 自绘标题栏。栏内放一枚**可展开胶囊**：默认「连接状态指示灯 + Dollars」，点按展开显示在线人数。群聊**不显示头像堆** |
| 输入栏 | **浮动，无分隔线、无挡板**（用 `safeAreaInset` 而非 `VStack`）。`+` 为胶囊**外**的独立圆钮；动作图标在胶囊**内部**右侧（空文本时为波形/麦克风，有文本时变发送） |
| 时间分隔 | **绝对时间**（`今天 17:14` / `星期一 16:22` / `5月17日 14:44`），**不是**相对时间（"2 小时前"） |

**实测校准记录**：以上样式经真机 iMessage 群聊截图逐项比对得出，非凭印象仿写。
踩过的坑：材质叠材质会糊成一片（`.regularMaterial` 胶囊放在 `.ultraThinMaterial` 工具条上直接消失），
需要用 `.fill.*` 语义填充层级提供对比；`Button` 默认会给图标染 tint，图标钮须加 `.buttonStyle(.plain)`。

**与 Dollars 固有形态的冲突点**（需要在 Phase 1/2 逐个决策，不要默认照抄任何一方）：

- Dollars 是**公共群聊**，消息带 `color` 字段（每用户一色）。iMessage 的双色气泡模型
  容纳不了「每人一色」——需决定：他人气泡统一灰底而把 `color` 用于昵称，还是保留彩色气泡。
- 正文是 **BBCode 富文本**（图片/视频/音频/代码/引用/剧透），远超 iMessage 的纯文本气泡。
  块级内容（`[img]`/`[code]` 等）需要脱出气泡或使用特殊气泡样式。
- 回复形如 `[quote=<id>][/quote]正文`，对应 iMessage 的 inline reply，但视觉呈现不同。

---

## 3. 系统架构与目录结构

对 Android 的 `net / data / ui / bmo / push / voice` 分层做 Swift 化移植：

```
ReDollars/
├─ App/
│   ├─ ReDollarsApp.swift          // @main，环境注入
│   └─ AppConfig.swift             // 端点常量（对标 Config.kt，§4.1）
├─ Networking/
│   ├─ RestClient.swift            // REST（对标 RestApi.kt），actor
│   ├─ DollarsSocket.swift         // WS 客户端（对标 DollarsWs.kt），actor + AsyncStream
│   ├─ UploadClient.swift          // up.ry.mk 上传
│   └─ Models/                     // DTO（对标 Models.kt）
├─ Persistence/
│   ├─ MessageStore.swift          // SwiftData @Model + @ModelActor
│   └─ Schema.swift
├─ Data/
│   └─ MessageRepository.swift     // 单一事实源：合并 WS 事件 + REST 分页 + 本地缓存
│                                  // （对标 MessageRepository.kt，628 行，逻辑最重，照抄语义）
├─ Auth/
│   ├─ BangumiSession.swift        // WebView 会话状态、uid 提取
│   └─ RymkAuth.swift              // JWT 获取/存取（Keychain）
├─ WebBridge/
│   ├─ BangumiWebView.swift        // WKWebView 包装：登录、opener shim、发帖 JS 桥
│   └─ PostBridge.swift            // 同源 fetch 发帖脚本（对标 buildPostJs + AndroidPost 桥）
├─ Features/
│   ├─ Chat/                       // ChatScreen、MessageRow、Composer、TypingIndicator
│   ├─ Sheets/                     // Account、Notifications、Search、Gallery、Reactions、
│   │                              //   UserProfile、BlockManager（对标 ui/chat/*.kt 各 sheet）
│   └─ Render/                     // BBCode 渲染管线（§6）、Smilies、BMO、Audio/Video 视图
├─ Push/
│   └─ PushRegistrar.swift         // APNs 授权 + FCM token → /push/register
└─ Voice/
    └─ VoiceRecorder.swift
```

**状态流**（与 Android 相同的单向数据流）：

```
DollarsSocket ─(AsyncStream<WsEvent>)─┐
RestClient    ─(分页/补洞)────────────┼─→ MessageRepository ─→ ChatStore(@Observable) ─→ SwiftUI
SwiftData     ─(冷启动缓存)───────────┘         ↑
Composer 发送（乐观气泡）→ WebView 桥发帖 → confirm 轮询 ┘
```

- `DollarsSocket`、`RestClient`、`MessageRepository` 均为 actor 或运行于 actor 隔离，向 UI 只暴露 `@MainActor @Observable` 的 ChatStore。
- 断线重连后走 **gap recovery**：拿本地最大 db id 调 `GET /messages?since_db_id=`，补齐缺口再继续消费 WS 流（语义照抄 MessageRepository.kt）。

---

## 4. API 契约摘要

### 4.1 端点常量（移植自 Config.kt）

```swift
enum AppConfig {
    static let backendAPI   = URL(string: "https://rd.ry.mk/api/v1")!
    static let websocket    = URL(string: "wss://rd.ry.mk/ws")!
    static let bgmHost      = URL(string: "https://bgm.tv")!          // 登录+发帖统一用这个域
    static let dollarsPost  = "https://bgm.tv/dollars?ajax=1"
    static let avatarBase   = "https://lain.bgm.tv/pic/user/l/"       // 相对路径头像前缀
    static let authBase     = URL(string: "https://auth.ry.mk")!      // client=re-dollars
    static let uploadImage  = "https://up.ry.mk/api/upload"           // 需 JWT
    static let uploadFile   = "https://up.ry.mk/api/upload/file"      // 无需认证
    static let bmoManifest  = "https://bgm.tv/js/lib/bmo/assets/manifest.local.json"
    static let heartbeatInterval: Duration = .seconds(25)
    static let reconnectDelay:    Duration = .seconds(2)
}
```

注意：抓取 BMO 资源必须用**桌面浏览器 UA**（bgm.tv 的 Cloudflare 会拒绝非浏览器 UA）。

### 4.2 REST（Android 实际使用的子集，全部在 `/api/v1` 下）

> ⚠️ **消息正文字段名是 `message`，不是 `content`**（REST 与 WS 一致，`SPIKE.md` §3）。
> DTO 的必填字段**不要写成可选类型** —— 字段名不匹配时 Codable 会静默解成 nil，
> 解码"成功"但内容全空（已踩过）。


| 端点 | 用途 |
|---|---|
| `GET /messages?limit=` / `?before_id=` / `?since_db_id=` | 最近消息 / 历史回溯 / 补洞 |
| `GET /messages/status?since_db_id=` | latest_id、新消息数、server_time |
| `POST /messages/confirm` | 发帖后取回规范化入库消息 |
| `PUT /messages/:id`、`DELETE /messages/:id` | 编辑/删除自己的消息（JWT） |
| `POST /messages/:id/reactions` | 切换 reaction，返回 added/removed/replaced（JWT） |
| `GET /auth/me` | 用 Bearer 验证 JWT，取回 id/nickname/avatar |
| `GET /notifications?uid=`、`POST /notifications/:id/read`、`/notifications/read-all` | 提及/回复通知（未读、最新 50 条） |
| `GET /search?q=&offset=&limit=` | 全文搜索，结果为 enriched message |
| `GET /gallery?offset=&limit=` | 图片/视频媒体墙 |
| `GET /favorites?uid=`、`POST /favorites/add`、`/favorites/remove` | 收藏表情图 |
| `GET /users/:id`、`GET /users/search?q=&exact=true`、`POST /users/lookup-by-name` | 资料卡 / @补全 / 用户名→uid |
| `POST /push/register` | FCM token 注册（JWT） |

完整契约见后端 `GET /api/v1/openapi.json` 与 `refs/backend/src/http/router.ts`。**以上端点已于 2026-07-20 对线上实测核验，详见 `VERIFICATION.md`。**

补充可用端点（Android 未用但对 iOS 有价值）：`GET /messages/context/{id}`（通知深链跳转）、`GET|POST /messages/read` 与 `/messages/unread-count`（已读状态，配 `read_state_update` 帧）、`GET /preview/{type}/{id}` 与 `POST /preview/generic-url`（链接预览卡）、`GET /emojis/meanings` 与 `/emojis/community`（表情元数据）、`GET /gallery/timeline`。
上传另有后端自带的 `POST /upload`、`/upload/batch`、`/upload/file`、`/upload/video`（已上线），相比直连 `up.ry.mk` 可统一域名与 token，**iOS 优先选它**。
注意 `POST /push/register` 存在于 router 但**不在 openapi 中**，属未文档化端点。

**三个实测校正（务必遵守）**：
1. **`/messages` 返回裸数组**，而 `/search`、`/gallery`、`/notifications`、`/users/*`、`/favorites` 都是 `{status:true, …}` 信封 —— 解码层不可统一处理。
2. **`/auth/me` 未认证时返回 HTTP 200 + `{"status":false}`**，不是 401。所有判定看 `status` 字段，不看 HTTP 码。
3. DTO 需补 `is_html`、`edited_at`、`original_content`、**`db_id`**。`db_id` 必须单独建模：分页参数 `since_db_id` 与 `before_id` 语义不同，补洞逻辑依赖它。

**解码陷阱（必须处理）**：后端把 BIGINT 列（timestamp、bangumi_id、latest_id、reply_to_id…）有时序列化为 JSON 字符串、有时为数字。移植 Android 的 `FlexLongSerializer`：

```swift
/// 后端 BIGINT 字段既可能是 "1720000000" 也可能是 1720000000
@propertyWrapper struct FlexInt64: Codable, Hashable, Sendable {
    var wrappedValue: Int64
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int64.self) { wrappedValue = n }
        else { wrappedValue = Int64(try c.decode(String.self).trimmingCharacters(in: .whitespaces)) ?? 0 }
    }
    func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(wrappedValue) }
}
```

DTO 全集直接照 `refs/android/.../net/Models.kt` 翻译（MessageDto、ReactionDto、ReplyDetails、NotificationItem 双线格式、UserProfileDto、GalleryItemDto…），字段名与默认值保持一致。**注意通知有两种线格式**：REST 是嵌套（`message.{uid,nickname,...}` 且值为字符串），WS 是扁平——统一归一到一个 `NotificationItem`。

### 4.3 WebSocket 协议（`wss://rd.ry.mk/ws`，JSON 帧，`type` 字段判别）

**客户端 → 服务端**：

| 帧 | 时机 |
|---|---|
| `{"type":"identify","uid":"<uid>"}` | 连接建立后立即发 |
| `{"type":"join","user":{...}}` | 已登录时补发用户信息 |
| `{"type":"presence","open":<bool>}` | App 前后台切换 |
| `{"type":"ping"}` | 每 25s 心跳 |
| `{"type":"pending_message","tempId":"<uuid>","content":"<正文>"}` | **发送前登记乐观气泡，见 §4.4** |
| `{"type":"typing_start"}` / `typing_stop` | 输入状态 |
| `presence_subscribe` / `presence_query` / `presence_unsubscribe`（带 `uids` 数组） | 订阅他人在线状态 |

`ack` 帧在后端是空实现（`case 'ack': break;`），Android 发的 `ackId` 无人读取 —— **iOS 不实现**。

**服务端 → 客户端**：`new_messages`（⚠️ 消息数组挂在 **`payload`** 键下，且 `tempId` 挂在**消息对象内**而非帧级，见 `SPIKE.md` §3）、`notification`（扁平格式）、`message_edit`、`message_delete`、`reaction_add` / `reaction_remove`、`read_state_update`、`presence_result`、`presence_update`、`typing_start` / `typing_stop`、`online_count_update`、`pong`。（权威清单：openapi 的 `x-realtime` 段。）

实测注意：`online_count_update` 频率约 0.7 帧/秒，**在线人数的 UI 更新必须节流**（建议 1s debounce），否则拖累列表渲染。`typing_*` 帧携带 `user` 对象且其中头像是绝对 URL，而消息里的 `avatar` 是相对路径 —— 统一走 `avatarUrl()` 归一化。

重连策略：2s 固定延迟 + 重连成功后先 gap recovery 再恢复实时消费。iOS 侧额外要处理：进入后台 socket 被系统挂起 → 回前台视作断线重连，并发 `presence open`。

### 4.4 发帖流程（全项目最关键路径）

```
用户点击发送
 → ChatStore 插入乐观气泡（本地 tempId，状态 sending）
 → WS 发 {"type":"pending_message","tempId":…,"content":…}   ← 主路径，先于发帖
 → BangumiWebView.evaluateJavaScript(同源 fetch POST /dollars?ajax=1,
      body: "message=<urlencoded>", headers: X-Requested-With: XMLHttpRequest)
 → JS 桥回调 ok=true / head={"status":"ok"}
 → 收到带 **tempId** 的 new_messages 帧 → 直接替换乐观气泡（无需轮询）
      ⚠️ 实测闭环耗时 0.55s；**`identify` 必须带 uid**，否则后端按 uid+内容哈希登记的 pending 匹配不上，闭环静默失败
 → 兜底：10s 窗口过期或 WS 断开 → 轮询 POST /api/v1/messages/confirm (uid + message)
 → 失败：气泡标记 failed，提供重试
```

**主路径用 `pending_message` 而非 confirm 轮询**（与 Android 的差异，源码验证所得）：后端按 uid + 内容哈希登记待确认消息，窗口 `MESSAGE_CONFIRM_WINDOW_MS = 10s`；scraper 摄入该消息时，`broadcastNewMessages` 匹配成功后把 `tempId` 附在广播消息上回传。无轮询开销、延迟更低。confirm 端点保留为兜底路径。

WKWebView 侧必备件：
- `WKUserContentController` + `WKScriptMessageHandler` 作为 `AndroidPost` 桥的等价物（命名 `iosPost`）。
- `window.opener` shim（`WKUserScript`，documentStart 注入）承接 rymk-auth callback 的 postMessage。
- 登录后从**首页 `bgm.tv/`** 的全局 JS 变量提取 `CHOBITS_UID`。
  ⚠️ **实测更正（`SPIKE.md` §1）**：`/dollars` 是极简壳页面（整页仅 1 个 `<script>`），**取不到** `CHOBITS_UID` —— 原文写的兜底路径与实测相反。
  ⚠️ 冷启动后 uid 必然为空（来自页面 JS），**须持久化到 Keychain/UserDefaults**，不要每次现取。
- WebView 可以常驻不可见（0 高度置于视图树内），保持 cookie 会话活着供发帖使用。

---

## 5. 功能清单（对标 Android，即验收范围）

- [ ] WS 实时消息流 + REST 历史分页 + 重连补洞
- [ ] 发送：乐观气泡 → WebView 发帖 → confirm → 失败重试
- [ ] 回复（quote，`[quote=<id>][/quote]正文` + reply_details 展示）、编辑/删除自己的消息
- [ ] Reactions（unicode + `(bgm67)` 型 smiley 码），reaction picker + chips
- [ ] BBCode 渲染：文字样式、链接、`[user]` 提及、`[quote]`、`[img]`/`[video]`/`[audio]`、`[code]`、`[mask]` 剧透条、smilies、BMO emoji
- [ ] 图片 lightbox、媒体画廊、应用内全文搜索
- [ ] 在线人数、typing indicator、他人 presence
- [ ] 应用内通知列表（提及/回复）、已读、全部已读
- [ ] @提及自动补全、用户资料卡（含聊天统计）、按用户屏蔽、收藏表情
- [ ] 语音消息录制上传
- [ ] 账户面板（Bangumi 登录态 + rymk-auth JWT 状态）、浅色/深色主题

推送通知待定，Phase 3 之前不做（§2.2）。

---

## 6. BBCode 渲染管线（工作量最大的纯客户端模块）

Android 的 `ui/render/BBCode.kt`（471 行）是移植基准。SwiftUI 策略：

1. **解析层（纯函数，全项目复用）**：BBCode 字符串 → `[InlineSegment]`（文本 run 带样式属性）与 `[BlockSegment]`（图片、视频、音频、代码块、引用块）两级结构。解析器写成无状态 Swift 库目标，配 golden test（测试向量从 preact/Android 的现有渲染行为抓取）。
2. **行内渲染**：`AttributedString` + `Text`，链接/提及用自定义属性 + `.environment(\.openURL)` 拦截；smiley 与 BMO 以内联图片方式渲染（`Text` 附件能力有限，必要时行内切段为 HStack 流式布局）。
3. **块级渲染**：一条消息 = `VStack(alignment: .leading)` 内按段落交错 Text / AsyncImage / VideoPlayer / AudioPlayerRow / CodeBlock / QuoteBlock。
4. **`[mask]` 剧透**：前景色=背景色 + 点按显形（withAnimation 切换）。
5. **BMO emoji**：移植 `bmo/BmoCodec.kt` 的编解码 + manifest 加载（记得浏览器 UA），本地磁盘缓存资源。

性能红线（`skills/swiftui-performance`）：解析结果按消息 id 缓存（NSCache），滚动中绝不重复解析；列表用 `LazyVStack` + `scrollPosition`，倒序聊天列表的锚定策略先做原型验证。

---

## 7. 分阶段开发计划

### Phase 0 — Spike（风险验证，1 周内，可弃置代码）

对标 Android `SPIKE.md`，验证 iOS 平台特有的三大风险，**任何一条不通就地重新设计**：

1. **WKWebView 登录 + 凭证提取**：登录 `bgm.tv`，从 `WKWebsiteDataStore.httpCookieStore` / 页面 JS 拿到会话与 `CHOBITS_UID`；杀 App 重启后 cookie 仍在（验证 default data store 持久性，警惕 ITP 清理）。
2. **WebView 内同源发帖**：JS 桥发 `POST /dollars?ajax=1`，收到 `{"status":"ok"}`，随后 confirm 或 WS echo 出现该消息。
3. **WS + REST 读路径**：`URLSessionWebSocketTask` 连 `/ws`，identify + 心跳 + 渲染 `new_messages` 与在线人数；`GET /messages` 拉最近 40 条（验证 FlexInt64 解码过真实数据）。

产出：`SPIKE.md`（iOS 版结论，记录与 Android 的行为差异）。

### Phase 1 — 聊天核心（MVP）

- 项目正式骨架（§3 目录）、SwiftLint、CI 起步
- MessageRepository：WS 流 + 分页 + 补洞 + SwiftData 缓存冷启动
- 消息列表（头像/昵称/时间/颜色）、BBCode **纯文本子集**（样式/链接/quote 占位）
- 发送闭环：乐观气泡 → 发帖 → confirm → 重试；rymk-auth JWT 登录流
- 参考：`swiftui-patterns`、`swift-concurrency`、`swiftdata`、`ios-networking`

### Phase 2 — 富媒体渲染

- BBCode 完整管线（§6）：img + lightbox、video/audio、code、mask、smilies、BMO
- 媒体画廊 sheet、图片查看器手势（`swiftui-gestures`）
- 上传：相册/拍照/文件 → up.ry.mk（`photokit`、图片压缩）
- 参考：`swiftui-layout-components`、`swiftui-performance`、`avkit`、`photokit`

### Phase 3 — 社交功能

- 回复、编辑/删除、reactions（picker + chips + WS 增量）
- 通知 sheet + 已读状态、@补全、用户资料卡、屏蔽管理、收藏表情、搜索 sheet
- typing indicator、presence 订阅
- 参考：`swiftui-navigation`（sheet 编排）、`swift-formatstyle`（时间/数字格式）

### Phase 4 — 打磨（自用体验，无固定终点）

按"自己每天用着别难受"排序，做到够用即可，不追求完备：

- 性能：Instruments 过一遍滚动帧率与内存（`debugging-instruments`），长会话稳定性
- 语音消息（AVAudioRecorder → 文件上传 → `[audio]`）
- 深浅色打磨、Dynamic Type
- iOS 26 条件增强：Liquid Glass 材质、WebKit-for-SwiftUI 试点
- 可选、优先级最低：VoiceOver（`ios-accessibility`）、英文本地化（`ios-localization`）—— 自用场景下按需再做

**没有发布阶段**（§2.1）。Phase 3 结束即"完成"，此后是长期按需迭代。

每个 Phase 结束跑一次 `swift-testing` 全量 + 真机手测；Phase 1 起保持 main 分支随时可装到手机上 —— **能装能用是唯一的进度标尺**。

---

## 8. 测试策略

| 层 | 方法 |
|---|---|
| DTO 解码 | 真实抓包 JSON 做 fixture，重点覆盖 FlexInt64 双形态、通知双线格式 |
| REST 客户端 | URLProtocol stub：2xx / 畸形 2xx / 401 / 429 / 超时 / 取消 |
| WS 协议 | 帧编解码纯函数化，逐帧类型 golden test；重连+补洞用可注入的假 socket |
| BBCode 解析 | golden 测试向量（从 Android/preact 现有行为导出），覆盖嵌套、未闭合标签、混排 |
| Repository | 假 socket + 假 REST 注入，验证乱序/重复/补洞合并语义 |
| UI | 关键状态 Preview（loading/loaded/empty/error）+ 少量 XCUITest 冒烟（登录→发帖→出现） |

---

## 9. 风险清单

| # | 风险 | 影响 | 对策 |
|---|---|---|---|
| R1 | WKWebView 同源发帖在 iOS 上行为与 Android WebView 不一致（cookie 分区、ITP） | 致命——发不出消息 | Phase 0 首要验证项；备选：SFAuthenticationSession 重登、或与后端沟通代理发帖路径 |
| R2 | WKWebView cookie 被系统回收导致静默掉登录 | 高——偶发发帖失败 | 发帖前探测会话有效性（fetch /dollars 检查登录态），失效则引导重登 |
| R3 | 后台 WS 挂起/网络切换的消息缺口 | 中 | 回前台强制走 status + since_db_id 补洞（Phase 1 内建） |
| R4 | bgm.tv Cloudflare 对非浏览器 UA 的拦截（BMO 资源、头像 CDN） | 低 | BMO 请求带桌面浏览器 UA（Android 已验证可行）；资源本地缓存减少请求 |
| R5 | 后端字段序列化不稳定（string/number BIGINT） | 低（已知） | FlexInt64 全量覆盖 + 解码测试 |
| R6 | 免费签名 7 天过期，日常使用需反复重装 | 低（体验） | 决定是否买付费开发者账号（§2.1），与代码无关 |

已移除：原 R4（FCM→APNs 推送缺陷）、原 R5（App Store 审核）—— 推送与上架均已出局（§2.1）。

---

## 10. 待获取材料清单（向各方开发者索取）

### 向 Android 版开发者

| # | 材料 | 用途 / 优先级 |
|---|---|---|
| A1 | **`ANDROID_APP_SPEC.md`** | Android README/SPIKE/Models.kt 反复引用（如 §3 认证细节、§4 序列化），refs 里缺失。**最高优先级** |
| A2 | 真实抓包样本：登录后 `/dollars?ajax=1` 发帖的完整请求/响应报文（SPIKE 提到的 "real captured post"），以及各类 WS 帧的抓包记录（尤其 ack 请求帧、`new_messages` 批量形态、reaction/presence 帧实例） | Phase 0/1 的对照基准与解码 fixture |
| A3 | BBCode / BMO 测试向量：BmoCodec 测试用例、边缘案例消息集合（嵌套、未闭合标签、混排媒体） | Phase 2 渲染 golden test |

### 向后端（rd.ry.mk）开发者

| # | 材料 | 用途 |
|---|---|---|
| B1 | rymk-auth 客户端配置确认：`re-dollars` client 的 origin allowlist 是否直接适用于 iOS WebView 流程；如需独立 client id（`re-dollars-ios`）请开通 | JWT 登录（Phase 1） |
| B2 | 后端 `/upload*` 端点的鉴权要求与返回体样例（拟替代直连 up.ry.mk） | Phase 2 上传 |
| B3 | 测试途径：staging 环境或可随意发消息的测试许可 | 全程联调 |
| B4 | 服务端限流说明：发帖频率、confirm 轮询、REST 分页、WS 连接数的限制阈值 | 客户端退避策略 |
| B5 | `emotes.json`（表情含义配置）样本与 community emoji 目录说明 | 决定 iOS 是否支持这两个可选端点 |

（原 B2「pushService 加 apns 块」已删除 —— 推送出局，无需再向后端提这个需求。）

### 向 Bangumi / Dollars 原版开发者

| # | 材料 | 用途 |
|---|---|---|
| C1 | **原生客户端官方发帖路径**：能否用 Bangumi OAuth access token 直接调用发帖接口（等价 `/dollars?ajax=1`）？若可行，风险 R1/R2（WebView 同源发帖 + cookie 维持）整体消失，架构大幅简化。**价值最高的一项，优先谈** | 架构简化 |
| C2 | `/dollars?ajax=1` 接口契约：请求/响应格式、错误码、限流规则、变更是否提前通知 | 发帖稳定性 |
| C3 | BMO 资源稳定访问方式：不被 Cloudflare UA 拦截的路径，或允许 App 打包/镜像素材 | 消除风险 R4 |
| C4 | smilies 官方映射表（`(bgm67)` 等表情码 → 图片 URL 全集）。**注**：后端已有 `GET /emojis/meanings`，先试它，不够再找原版要 | Phase 2 渲染 |
| C5 | CDN 政策确认：`lain.bgm.tv` 头像/图片热链政策；如可能，为 App UA 加 Cloudflare 白名单 | 媒体加载可靠性 |

### 设计/品牌

| # | 材料 | 用途 |
|---|---|---|
| D1 | Re:Dollars 图标素材；preact 玻璃拟态界面的设计源文件（如有 Figma） | App 图标、视觉基准（自用，优先级低） |

## 11. 工程约定

- **SwiftUI-first**：全部 UI 用 SwiftUI；唯一批准的 UIKit 桥是 `WKWebView`（WebBridge/ 目录）。详见 `CLAUDE.md`。
- **平台前提**：iOS 编译/Preview/模拟器等操作只能在 macOS 上进行，非 macOS 环境一律先停下换环境（硬性规则，见 `CLAUDE.md`）。
- **分支**：`main` 保持可构建可安装；功能分支 PR 合入。
- **代码规范**：SwiftLint（`skills/swiftlint` 的推荐规则集）；命名遵循 `skills/swift-api-design-guidelines`。
- **并发**：Swift 6 strict concurrency 从第一天打开，禁止 `@unchecked Sendable` 逃逸（除非有注释说明的边界）。
- **skills 使用方式**：动手写某模块前，先读 `skills/<相关技能>/SKILL.md` 的 Common Mistakes 与 Review Checklist 两节，完工后按 checklist 自查。
- **对照源**：语义不确定时，以 `refs/android` 实现为准（它经过真机验证）；接口形状以 `refs/backend/src/http/router.ts` + openapi 为准；视觉/交互基准是 `refs/preact` 的玻璃拟态聊天窗，但 iOS 版应遵循 HIG 做原生化（对标 Android 版之于 Material 3 的做法）。

## 附：skills 速查（按模块）

| 模块 | 首选 skills |
|---|---|
| 架构/状态 | swift-architecture, swiftui-patterns, swift-concurrency |
| 网络/WS | ios-networking, swift-codable |
| 缓存 | swiftdata |
| WebView 桥 | swiftui-uikit-interop, swiftui-webkit, authentication |
| 渲染/列表性能 | swiftui-layout-components, swiftui-performance, swiftui-animation |
| 媒体 | avkit, photokit, swiftui-gestures |
| 测试/质量 | swift-testing, swiftlint, debugging-instruments |
| 无障碍/本地化（可选，最低优先级） | ios-accessibility, ios-localization |
| 推送（待定，§2.2） | push-notifications |

**用不到的 skills**（自用不上架，§2.1）：`app-store-review`、`app-store-optimization`、`metrickit`（线上遥测对自用无意义）。
