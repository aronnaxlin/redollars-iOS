# Phase 0 Spike 结论（iOS）

**日期**：2026-07-20
**验证环境**：
- iOS 26.3.1 **模拟器**（iPhone 17 Pro）· Xcode 26.3 (17C529) · Swift 6.2.3 · macOS Sequoia 15.7.3
- **iPhone 15 Pro Max / iOS 27.0 Developer Beta 真机** ✅ 全链路复核通过

**代码**：`Spike/`（xcodegen 管理，弃置代码，不进正式骨架）

> ✅ **结论已在 iOS 27 真机复核**：登录、UID 提取、同源发帖、`pending_message` 闭环
> 全部通过，**零崩溃**，tempId 回传耗时 **0.35s**（模拟器 0.55s）。
> 触摸崩溃的规避（`delaysContentTouches = false`）对 iOS 27 同样有效。
>
> ⚠️ 仍需注意：Xcode 26.3 不支持 iOS 27，真机崩溃**拿不到符号化堆栈**。
> 目前"能跑、能验证"，但一旦出问题只能回模拟器排查。详见 §6。

---

## 0. 一句话结论

**三条风险路径全部打通，架构主干成立，Phase 1 可以开工。**
最高风险项 R1（WebView 内同源发帖）已验证可行，且发现了官方 API 无法替代它的硬证据。

| Spike | 结论 |
|---|---|
| **S1** WKWebView 登录 + 凭证提取 | ✅ 通过 |
| **S2** WebView 内同源发帖（★R1） | ✅ 通过，`pending_message` 闭环 模拟器 0.55s / **真机 0.35s** |
| **S3** WS + REST 读路径 | ✅ 通过 |

---

## 1. S1 —— 登录与会话持久性

### 结果

- 登录 `bgm.tv` 成功
- **会话跨 App 杀进程 + 冷启动持久**（`WKWebsiteDataStore.default()` 落盘有效）
- `CHOBITS_UID` = `744160`

### 实测 cookie（登录后 7 个）

`_ga`, `_ga_1109JLGMHN`, `chii_auth`, `chii_cookietime`, `chii_sec_id`, `chii_sid`, `chii_theme`

| cookie | httpOnly | secure | 过期 |
|---|---|---|---|
| `chii_auth` | **true** | false | 2026-08-19（约 30 天） |
| `chii_sec_id` | false | false | 2027-07-20（约 1 年） |

**两者都有明确过期时间，不是 session cookie**，天然具备跨重启存活条件。
`chii_auth` 为 httpOnly，印证蓝图 §1：后端拿不到它，发帖只能在 WebView 内同源发出。

### ⚠️ 坑 1：cookie store 异步加载，冷启动瞬时读得到空集

`WKWebsiteDataStore` 从磁盘加载 cookie 是异步的。App 启动瞬间调 `getAllCookies` 返回**空集**，
稍后再读则完整（实测第 2 次尝试就绪）。

**不处理的后果**：误判已登录用户为未登录并踢去重登；只在冷启动偶发，极难排查。
**解法**：重试至非空（本 spike：最多 8 次 × 150ms）。
→ **Phase 1 的启动态判定必须用重试版本。**

### ⚠️ 坑 2：`CHOBITS_UID` 只在首页有，`/dollars` 页没有

多路探测诊断：

```
首页 bgm.tv/  → 命中来源 global，uid=744160
/dollars      → none|url=/dollars|hasGlobal=false|scripts=1
```

`/dollars` 是极简壳页面（**整页只有 1 个 `<script>`**），全局变量确实不存在。

→ **蓝图 §4.4 把 `/dollars` 写成提取 uid 的兜底路径，与实测相反，应改为首页。**
→ 冷启动后 uid 必然为空（来自页面 JS，冷启动无页面），
  **Phase 1 应把 uid 持久化到 Keychain/UserDefaults，不要每次现取。**

### 未验证

- ITP 长期清理行为（需跨天/跨周观察，且模拟器与真机可能不同）

---

## 2. S2 —— WebView 内同源发帖（★最高风险 R1）

### 结果：通过

```
[S2] HTTP 200 ok=true body={"status":"ok"}
```

消息真实出现在 Dollars 聊天室（人工确认）。**R1 风险解除。**

### 生效配置

- WebView 停在 `bgm.tv` 域下任意页面（同源只看域，不看路径）
- `fetch('https://bgm.tv/dollars?ajax=1')`，`credentials: 'include'`
- 头：`Content-Type: application/x-www-form-urlencoded; charset=UTF-8` + `X-Requested-With: XMLHttpRequest`
- body：`message=<urlencoded>` —— **确认无需 formhash**，与蓝图 §4.4 一致

### 原生对照组：确认失败（符合预期）

```
[S2-ctrl] HTTP 200 JSON=false body=<!DOCTYPE html>
```

原生 `URLSession` 携带从 WKWebView 拷贝的完整 cookie（含 `chii_auth`）发同一请求，
Bangumi 返回 **HTTP 200 + 整页 HTML**，消息未发出 —— **静默忽略**。

→ **在 iOS 上坐实了 WebView 同源发帖的必要性**，不再是从 Android 继承的假设。

### `pending_message` 闭环：成立 —— 模拟器 0.55s，**iOS 27 真机 0.35s**

```
[S3→] {"type":"identify","uid":"744160"}
[S3→] {"type":"pending_message","tempId":"961BDCE4-…","content":"…"}
[S2] HTTP 200 ok=true body={"status":"ok"}
[S2] ★ tempId 回传命中！帧=new_messages 耗时=0.55s
```

`VERIFICATION.md` F1 的判断得证：**主路径用 `pending_message`，`POST /messages/confirm` 降为兜底。**

### ⚠️ 坑 3：`evaluateJavaScript` 执行 async IIFE 会立即返回"不支持的类型"错误

async IIFE 返回 **Promise**，WebKit 无法序列化回原生，`evaluateJavaScript` 的 completion
**立刻**带错误回调 —— **那不是发帖失败**，真正结果几百毫秒后才由 JS 桥的 `postResult` 消息送回。

早期实现在该错误分支里 `resume(ok: false)`，导致**界面报失败而实际发帖成功**（假阴性）。
生产环境的后果：用户看到失败 → 重试 → 发出重复消息，而日志一切正常。

→ **Phase 1 的发帖闭环必须以 JS 桥回调为唯一结果来源**，`evaluateJavaScript` 的错误只记录；
  另加超时兜底防永久挂起（本 spike：20s）。

### ⚠️ 坑 4：`identify` 必须带 uid

后端按 **uid + 内容哈希**登记 pending。冷启动时 uid 为空，此时连 WS 只能发
`{"type":"identify"}`，pending 无法匹配，**闭环静默失败**（发帖成功但 tempId 永不回传）。

→ 拿到 uid 后必须补发带 uid 的 identify。

---

## 3. S3 —— WS + REST 读路径

### WebSocket

- `identify` → 连接成功；`ping`/`pong` 往返正常
- `online_count_update` 持续推送（实测约 **0.7 帧/秒**，在线 19–24 人）
  → **UI 更新必须节流**（建议 1s debounce），否则拖累列表渲染

### REST `GET /messages?limit=20`

- **裸数组，非信封**（`VERIFICATION.md` M1 成立）
- FlexInt64 实测形态（20 条样本，**各字段形态稳定，未出现混用**）：

| 字段 | 形态 |
|---|---|
| `id` / `db_id` / `uid` | number (20/20) |
| `bangumi_id` / `timestamp` | **string** (20/20) |
| `reply_to_id` | **string** (7/7 有回复的) |
| `edited_at` | 全 null |

- `db_id == id` 20/20，证实 `VERIFICATION.md` M2「同值但分页语义不同，不可混用」

### 实测 `new_messages` 帧形状

⚠️ 消息数组挂在 **`payload`** 键下 —— 不是裸数组，也不是 `messages`：

```json
{ "type": "new_messages", "payload": [ {
    "id": 8439033, "db_id": 8439033, "uid": 744160,
    "bangumi_id": "1784536216744160",
    "timestamp": "1784536216",
    "nickname": "Aronnax",
    "avatar": "000/74/41/744160_GBZSk.jpg?r=…&hd=1",
    "message": "…",
    "color": "#d24b4b", "is_html": false, "type": "text",
    "reply_to_id": null, "is_deleted": false,
    "edited_at": null, "original_content": null,
    "reactions": [], "reply_details": null,
    "tempId": "961BDCE4-…"
} ] }
```

要点：

- **`tempId` 挂在消息对象内**（非帧级），乐观气泡按此替换
- `bangumi_id` = `timestamp` + `uid` 拼接（`1784536216` + `744160`）
- `avatar` 为相对路径，需拼 `lain.bgm.tv` 前缀
- 消息级 `type`（值 `"text"`）与信封级 `type`（值 `"new_messages"`）**同名不同义，勿混**

### ⚠️ 坑 5：消息正文字段是 `message` 不是 `content`（REST 与 WS 一致）

早期 `MessageDTO` 写成 `content: String?` —— **可选类型让解码"成功"而正文恒为 nil**，
20 条全中而未被察觉，并据此报告过"解码成功"。

→ **必填字段不要一律写成可选**，否则字段名不匹配会被 Codable 静默吞掉。
→ Phase 1 的 DTO 必填字段用非可选类型，或解码后加非空校验。

### ⚠️ 坑 6：WS 接收循环不能绑在视图生命周期上

`.onDisappear { socketTask?.cancel() }` 会在**切换标签页**时触发，取消接收循环。
症状极具迷惑性：**发送正常、心跳照发、连接看似活着，但再也收不到任何帧**
（实测整场只收到 1 帧 `online_count_update`；4 个 ping 零 pong）。

→ **Phase 1 的 WS 生命周期必须挂在 App/Scene 级**，不能绑到任何单个视图。

---

## 4. 架构结论：官方 API 不能替代 WebView 发帖

阅读官方客户端 [bangumi/Bangumi-iOS](https://github.com/bangumi/Bangumi-iOS)（2026-07-20 clone 至 `refs/bangumi-ios`）：

- 官方 App **不用 WebView 登录**，走 OAuth（callback `chii://oauth/callback`），
  API 鉴权用 `Authorization: Bearer <accessToken>`
- 写操作（发话题/评论/日志等）用 **API + `turnstileToken`**，token 由唯一的
  `App/Components/TurnstileView.swift` 渲染 Cloudflare Turnstile 组件后经 JS 桥取回
- **但全仓库 298 个 Swift 文件 + `openapi.yaml` 中没有任何 `dollars` 字样**

→ **Dollars 聊天不在官方 API 覆盖范围内**，蓝图 §10 材料 C1 的问题有了答案：
  **官方路径不可行，WebView 同源发帖必须保留**，R1 无法通过架构调整消除。
→ 附带收获：其 Turnstile 的 JS 桥写法可作为 `iosPost` 桥的参考实现。

---

## 5. WKWebView 触摸崩溃（已规避，**根因未查明**）

**症状**：`NSInvalidArgumentException: -[__NSArrayM insertObject:atIndex:]: object cannot be nil`
**触发**：触摸 WebView（点击输入框等）

**符号化堆栈**（模拟器；真机因未装设备符号只有裸地址）：

```
-[__NSArrayM insertObject:atIndex:]
← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
← -[UIGestureRecognizer _delayTouchesForEventIfNeeded:]
← -[UIGestureEnvironment _updateForEvent:window:]
← -[UIWindow sendEvent:]
```

**规避方案**（有效）：

```swift
webView.scrollView.delaysContentTouches = false
webView.scrollView.canCancelContentTouches = true
```

关掉滚动视图的"延迟触摸"簿记，绕开崩溃路径。**这是对症规避，不是根因修复。**

### 排查过程中被逐一证伪的九个假设（勿重复）

双重托管 · LogView 的 ScrollViewReader · 缺 UIViewController 容器 · 受限高度尺寸协商 ·
cookie store 访问路径 · WebView 与 List 同屏 · delegate 内改 `@Observable` 状态 ·
iOS 27 与 Xcode 26.3 不匹配 · WebView 在宿主间搬迁

### 方法论教训

1. **该崩溃在真机上无符号**（未装设备符号），纯地址无法定位，靠推理连错九次；
   **换到模拟器一次即拿到符号化堆栈，立刻看清方向。**
   → 遇到系统框架内部崩溃，优先在模拟器复现取符号，不要在真机上硬猜。
2. **多次未控住单一变量**（手写对照组时顺手简化无关代码、同时改两处），导致结论无效。
   → 对照组必须由真实视图加开关生成，不要重写。
3. **反复在"看起来修好了"时过早宣布成功**（检查窗口太短、条件不等价）。

---

## 6. 环境约束（Phase 1 前置）

| | 版本 |
|---|---|
| 真机 | **iPhone 15 Pro Max / iOS 27.0 Developer Beta** |
| 开发机 | macOS Sequoia **15.7.3**，Apple M1 / 8GB |
| Xcode | 26.3 (17C529)，iOS SDK 26.2 |
| 模拟器 runtime | iOS 26.3.1 (23D8133) |
| 签名 | 免费 Personal Team `VZ6Y74S52H`（7 天有效期） |

**Xcode 版本要求**（[官方](https://developer.apple.com/xcode/system-requirements/)）：

| Xcode | 最低 macOS |
|---|---|
| 27 beta | macOS Tahoe **26.4+**（不支持 Intel Mac） |
| 26.4 – 26.6 | macOS Tahoe 26.2+ |
| **26.3（当前）** | macOS Sequoia 15.6+ |

→ **Xcode 26.3 是最后一个能跑在 Sequoia 上的版本，当前工具链已到顶。**
→ **实测：iOS 27 真机可以构建、安装、运行、验证**（Phase 0 全链路已在真机复核通过）。
→ 但真机崩溃**拿不到符号化堆栈**（无设备符号），排查只能回模拟器。
→ 因此 macOS 升级 Tahoe 26.4+ **不是 Phase 1 的硬前置**，而是「出问题时的调试能力」投资。

---

## 7. 对蓝图的修正清单

| 位置 | 原文 | 实测 |
|---|---|---|
| §4.4 | landing 页无 formhash 时导航 `/dollars` 提取 uid | `/dollars` **取不到** `CHOBITS_UID`，应用**首页** |
| §4.2 / DTO | 消息正文字段未明确 | 字段名是 **`message`**（REST 与 WS 一致），不是 `content` |
| §4.3 | `new_messages`（消息数组） | 数组挂在 **`payload`** 键下；`tempId` 挂在**消息对象内** |
| §7 Phase 0 | — | 新增五个实测坑，见本文 §1/§2/§3 |

---

## 8. 遗留

- [ ] 触摸崩溃根因未查明（当前为对症规避，但已确认规避在模拟器与 iOS 27 真机上均有效）
- [x] ~~结论未在 iOS 27 真机复核~~ —— 2026-07-20 已复核通过（见文首）
- [ ] iOS 27 真机崩溃无符号化堆栈（需 Xcode 27 → 需 macOS Tahoe 26.4+）
- [ ] ITP 长期清理行为未观察
- [ ] `chii_auth` 30 天过期后的续期行为未验证
