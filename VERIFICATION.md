# 接口验证报告（2026-07-20，Linux 环境）

对 `IOS_APP_SPEC.md` 中从 Android 代码反推的契约做实测对账。环境为 Linux，**iOS 编译/Preview/模拟器验证按 `CLAUDE.md` 规则全部跳过**，本报告只覆盖后端接口与协议。

**验证手段**：curl 打线上 `rd.ry.mk`、Python `websockets` 实连 `wss://rd.ry.mk/ws` 观测 45 秒、比对 `refs/backend/src` 源码。

**结论：文档主体成立，但有 3 处需要修正、1 个确认的缺陷、若干补充。**

---

## 1. 通过验证的假设

| 假设 | 结果 |
|---|---|
| 后端在线，`/api/v1` + `/ws` 可用 | ✅ `{"name":"re-dollars-backend-next","version":"0.1.0"}` |
| BIGINT 字段 string/number 混用（FlexInt64 必需） | ✅ **实锤**。`timestamp:"1784486745"`、`bangumi_id:"…"`、`reply_to_id:"8419604"` 是字符串；`id`、`uid`、`db_id` 是数字 |
| 头像为相对路径，需拼 `lain.bgm.tv` 前缀 | ✅ 且**混用**：消息/reply_details 里是相对路径，typing 帧、`/users/*` 里是绝对 URL。`avatarUrl()` 归一化逻辑必需 |
| 回复正文形如 `[quote=<id>][/quote]正文` | ✅ 实测捕获 `"[quote=8419604][/quote]来都来了"` + 独立 `reply_details` |
| WS 无需认证即可读；identify/ping/pong 可用 | ✅ 匿名连接成功，`ping`→`pong` |
| WS 帧类型（new_messages / online_count_update / typing_*） | ✅ 45 秒内实测到 4 类帧 |
| 通知 REST/WS 双线格式（REST 嵌套且值为字符串） | ✅ `message:{id:"8382649",uid:"1251873",…}` |
| REST 端点集合（messages/search/gallery/favorites/users/…） | ✅ 全部存在 |

## 2. 需要修正文档的地方

### M1 — `/messages` 返回裸数组，不是信封
实测返回 `[...]` 而非 `{status,messages:[]}`。但 `/search`、`/gallery`、`/notifications`、`/users/*`、`/favorites` **都是**信封（`{status:true, ...}`）。解码层不能统一处理。

### M2 — DTO 缺字段
真实消息含文档未列出的字段：`is_html`、`edited_at`、`original_content`、`db_id`、（`/users` 还有 `source`）。
其中 **`db_id` 必须建模**：它与 `id` 在实测样本中同值，但分页参数 `since_db_id` / `before_id` 语义不同，补洞逻辑依赖它，不能混用。`edited_at` / `original_content` 是编辑功能的展示依据。

### M3 — `/auth/me` 未认证时返回 HTTP 200 + `{"status":false}`
不是 401。**所有客户端判定必须看 `status` 字段而非 HTTP 状态码**，否则会把未登录误判为已登录。

## 3. 确认的缺陷（需后端改动）

### ⚠️ R4 升级：iOS 推送在当前后端实现下收不到可见通知

`refs/backend/src/services/pushService.ts:127` 发往 FCM v1 的报文是：

```json
{ "message": { "token": "...", "data": { ...8个字段... }, "android": { "priority": "HIGH" } } }
```

**data-only + 只有 `android` 块，没有 `notification` 块，也没有 `apns` 块。** 对 iOS 的后果：
- 无 `apns.payload.aps.alert` → **不会弹出任何用户可见通知**；
- data-only 在 APNs 上等价于静默推送，需要 `apns.payload.aps.content-available:1` 和 `apns-priority:5` 才会投递，当前报文没有 → iOS 端大概率**完全收不到**。

`push_tokens` 表已有 `platform` 列（`registerPushToken` 默认 `'android'`，iOS 传 `'ios'` 即可入库），所以注册侧没问题，**问题在发送侧**。

需要后端加一个按 platform 分支的 apns 块，大致形如：

```ts
...(platform === 'ios' && {
  apns: {
    headers: { 'apns-priority': '10' },
    payload: { aps: { alert: { title: nickname, body: content }, sound: 'default', 'mutable-content': 1 } },
  },
}),
```

这是向后端开发者提需求时可以直接给出的具体改动，比原来的"确认一下 FCM 通道"精确得多。

## 4. 重要新发现

### F1 — `pending_message` 机制可替代 confirm 轮询 ★

后端 WS 支持文档此前遗漏的 `pending_message` 帧（`ws/hub.ts:386-406`），机制如下：

1. 客户端发 `{"type":"pending_message","tempId":"<uuid>","content":"<正文>"}`；
2. 后端按 uid + 内容哈希登记，窗口 `MESSAGE_CONFIRM_WINDOW_MS = 10_000`（10 秒）；
3. scraper/tailer 摄入该消息时，`broadcastNewMessages` 匹配成功后**把 `tempId` 附加在广播消息上**；
4. 客户端收到带 `tempId` 的 `new_messages`，直接替换乐观气泡。

**比 Android 用的 confirm 轮询更优**：无轮询开销、延迟更低、语义更准。iOS 应以 `pending_message` 为主路径，`POST /messages/confirm` 作为兜底（10 秒窗口过期或 WS 断开时）。

### F2 — WS 帧清单以 openapi 的 `x-realtime` 为准

`http/openapi.ts` 末尾有权威清单，文档 §4.3 漏了两个：
- 客户端→服务端补 **`pending_message`**；
- 服务端→客户端补 **`read_state_update`**。

另外 **`ack` 在后端是空实现**（`case 'ack': break;`），Android 发的 `ackId` 后端根本不读 —— iOS 可以直接不实现。

### F3 — 后端自带上传端点，可替代 up.ry.mk
`POST /upload`、`/upload/batch`、`/upload/file`、`/upload/video` 均已上线（实测返回 400 "Invalid multipart form data"，证明路由已接通）。相比 Android 直连 `up.ry.mk`，走后端代理可**统一到一个域名和一个 Bearer token**，建议 iOS 优先用它（Phase 2 时实测确认鉴权与返回体）。

### F4 — 可用但文档未列的端点
- `GET /messages/context/{id}` — 取某条消息的上下文，**通知点击深链跳转的正解**；
- `GET /messages/read`、`POST /messages/read`、`GET /messages/unread-count` — 已读状态（配 `read_state_update` 帧）；
- `GET /messages/by-date`、`GET /messages/sync`、`GET /gallery/timeline`；
- `GET /preview/{type}/{id}`、`POST /preview/generic-url` — 链接预览卡片；
- `GET /emojis/community`、`GET /emojis/meanings` — 表情元数据（可能替代向原版开发者索取的 C4）；
- `GET /users/map-uid-to-username/{uid}`。

注：**`POST /push/register` 存在于 `router.ts:357` 但不在 openapi 里**，属未文档化端点，依赖它时要留意后端重构风险。

### F5 — `online_count_update` 频率高
45 秒内收到 32 帧（约 0.7 帧/秒）。iOS 侧**必须对在线人数做 UI 更新节流**（建议 1s debounce），否则聊天列表会被无谓重绘拖累。

## 5. 未能在本环境验证（需 macOS / 需登录态）

- 全部 iOS 侧内容：WKWebView 同源发帖（**R1，最高风险**）、cookie 持久性（R2）、SwiftUI 渲染与性能。
- 需要 Bangumi 登录态的路径：实际发帖、`/messages/confirm` 的成功返回、`pending_message` 端到端闭环。
- 需要 JWT 的路径：reactions、编辑/删除、上传鉴权、`/push/register`。
- FCM→APNs 实际投递（依赖 Firebase 项目配置）。

这些构成 Phase 0 spike 在 macOS 上的验证清单。

---

## 6. 后续：iOS 侧验证已完成（2026-07-20）

本报告第 5 节列出的"未能验证"项，已在 **iOS 26.3.1 模拟器**上补齐，结论见 **`SPIKE.md`**。

对本报告的**确认**：
- M1（`/messages` 裸数组）✅ 成立
- M2（`db_id` 必须建模，与 `id` 同值但分页语义不同）✅ 成立，20/20 同值
- F1（`pending_message` 可替代 confirm 轮询）✅ **端到端成立，回传耗时 0.55s**
- F5（`online_count_update` 频率高需节流）✅ 实测约 0.7 帧/秒

对本报告的**补充/更正**：
- 消息正文字段名是 **`message`**，本报告与蓝图均未点明
- `new_messages` 帧的消息数组挂在 **`payload`** 键下，`tempId` 挂在**消息对象内**
- 原生 HTTP 栈发帖被静默忽略（200 + 整页 HTML）—— **在 iOS 上坐实**，此前仅为 Android 继承假设
- R4（iOS 推送收不到）暂未验证：推送整体推迟至 Phase 3 之后

> ⚠️ `SPIKE.md` 的全部结论来自**模拟器**。目标真机为 iOS 27 Beta，
> 受工具链限制（Xcode 26.3 不支持 iOS 27）尚未复核。
