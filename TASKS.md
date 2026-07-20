# Re:Dollars iOS — 开发进度

> 本文件是**唯一的进度事实源**。任务状态随开发实时更新，规则见 `CLAUDE.md`。
> 蓝图见 `IOS_APP_SPEC.md`，接口实测结论见 `VERIFICATION.md`。

**状态图例**：`[ ]` 未开始 · `[~]` 进行中 · `[x]` 已完成 · `[!]` 阻塞 · `[-]` 已放弃/不做

**最后更新**：2026-07-20 · **当前阶段**：**Phase 1 完成** ✅ —— 下一步 Phase 2（前置：rymk-auth 授权）

> 🎯 **R1（WebView 同源发帖，全项目最高风险）已验证可行** —— 架构主干成立。
>
> ✅ **Phase 1 完成标准已达成**：能装到手机上、看到实时消息、能发出消息。
> 另含历史分页、断线补洞、本地缓存、发送兜底与重试。

> ✅ **已在 iOS 27 Beta 真机复核通过**（登录 / 发帖 / 闭环全链路，零崩溃，tempId 回传 0.35s）。
> 工具链不匹配仍在（Xcode 26.3 不支持 iOS 27），影响是**真机崩溃无符号化堆栈** —— 详见环境约束。

---

## 阻塞项 ⛔

| 项 | 阻塞了什么 | 解除条件 |
|---|---|---|
| [!] 缺 `ANDROID_APP_SPEC.md` | Phase 1 部分细节需对照（认证 §3、序列化 §4） | 向 Android 开发者索取（材料 A1） |

### 已解除

| 项 | 解除时间 | 说明 |
|---|---|---|
| [x] ~~当前开发机是 Linux~~ | 2026-07-20 | 已切到 macOS。Xcode 26.3 (17C529)、iOS SDK 26.2、Swift 6.2.3、真机 iPhone16,2 已配对 |
| [x] ~~设备未信任开发者证书~~ | 2026-07-20 | 已在设备上信任 `me@aronnax.site`，真机安装与启动均正常 |

### ⛔ 工具链与设备版本不匹配（2026-07-20 发现）

| | 版本 |
|---|---|
| 真机 | **iOS 27.0（Developer Beta）** |
| Xcode | 26.3 (17C529) |
| iOS SDK | 26.2 |
| 模拟器 runtime | 26.3.1 |

**Xcode 26.3 不支持 iOS 27 设备。** 调试 iOS 27 需要配套的 Xcode 27 beta。

**但 Xcode 27 在本机装不了** —— 开发机是 macOS Sequoia 15.7.3，而：

| Xcode | 最低 macOS |
|---|---|
| 27 beta | **macOS Tahoe 26.4+**（且不支持 Intel Mac） |
| 26.4 – 26.6 | macOS Tahoe 26.2+ |
| **26.3（当前）** | macOS Sequoia 15.6+ |

→ **Xcode 26.3 是最后一个能跑在 Sequoia 上的版本，当前工具链已到顶。**
→ **实测修正：iOS 27 真机可以构建、安装、运行、验证**，Phase 0 已在真机全链路复核通过。
→ 真正的代价是**真机崩溃拿不到符号化堆栈**，排查需回模拟器复现。
→ 因此 macOS 升级**不是 Phase 1 硬前置**，降级为「调试能力投资」，可择期进行。

**影响**：Phase 0 全天的 WKWebView 崩溃排查（约 10 轮假设，全部证伪）建立在
"设备是 iOS 26.3.1"的错误前提上。该崩溃极可能是 iOS 27 beta 与旧 SDK 的系统层不兼容，
**不在应用代码内**。相关排查结论（崩溃 A/B/C）在换用匹配工具链复测前**一律不可信**。

**教训**：`CLAUDE.md` 的平台检查规则只覆盖了"开发机是不是 macOS"，
**没覆盖"目标设备系统版本是否被当前 Xcode 支持"**。后者同样是硬前提，
且一条 `xcrun devicectl device info details` 即可确认。建议补进 CLAUDE.md。

### 环境备注

- **iOS platform 组件未安装**。`xcodebuild -showsdks` 能看到 iOS SDK 26.2，但构建报 `iOS 26.2 is not installed`。
  **真机构建同样需要这个组件，不是只有模拟器才要** —— 一度误判为可跳过。
  `xcodebuild -downloadPlatform iOS` 已完成（8.39GB），装上 **iOS 26.3.1 (23D8133)** runtime，真机与模拟器 destination 均已可用。
- `xcode-select` 已指向 `/Applications/Xcode-26.3.0.app/Contents/Developer`（2026-07-20 修正，原先指向 CommandLineTools）。
- 签名策略：免费 Apple ID Personal Team，7 天有效期，过期重签（本项目自用直装，见 `CLAUDE.md`）。
  - Team ID **`VZ6Y74S52H`**（Hans Lee (Personal Team)，`isFreeProvisioningTeam=1`）
  - 证书：`Apple Development: me@aronnax.site (Z9ZF8JNTU7)`
  - ⚠️ team 存在 plist 的 **`IDEProvisioningTeamByIdentifier`** 键下，不是 `IDEProvisioningTeams`（查错 key 会误判成"没登录"）
  - 真机构建命令：
    ```
    xcodebuild -project Spike/Spike.xcodeproj -scheme Spike \
      -destination 'id=00008130-00146429218A001C' \
      -allowProvisioningUpdates DEVELOPMENT_TEAM=VZ6Y74S52H build
    ```
  - ⚠️ 安装用 `Build/Products/Debug-iphoneos/Spike.app`，**不要**用 `Index.noindex/` 下的同名副本（那是索引构建产物，装上去会连接失败）

---

## Phase 0 — Spike（风险验证）

**目标**：验证三条 iOS 平台特有的风险路径，任何一条不通就地重新设计。**必须在 macOS 上做。**

- [x] 建最小 Xcode 工程（可弃置代码，不进正式骨架）—— `Spike/`，xcodegen 管理，Swift 6 complete concurrency，iOS 17 底线。
      `xcodebuild -destination 'generic/platform=iOS'` **编译通过、零 warning**（2026-07-20）
- [x] **S1 WKWebView 登录 + 凭证提取** —— **通过**（2026-07-20，iOS 26.3.1 模拟器）
      - [x] 登录 `bgm.tv` 成功
      - [x] **会话跨 App 杀进程 + 冷启动持久**
      - [x] `CHOBITS_UID` = `744160`（从页面 JS 全局变量提取）
      - [x] cookie 明细已记录

      **实测 cookie（登录后 7 个）**：
      `_ga`, `_ga_1109JLGMHN`, `chii_auth`, `chii_cookietime`, `chii_sec_id`, `chii_sid`, `chii_theme`

      | cookie | httpOnly | secure | 过期 |
      |---|---|---|---|
      | `chii_auth` | **true** | false | 2026-08-19（约 30 天） |
      | `chii_sec_id` | false | false | 2027-07-20（约 1 年） |

      → 两者**都有明确过期时间，不是 session cookie**，天然具备跨重启存活条件。
      → `chii_auth` 是 httpOnly，印证蓝图 §1 的判断：后端拿不到它，发帖只能在 WebView 内同源发出。

      #### ⚠️ 实测坑：cookie store 异步加载，冷启动瞬时读会得到空集

      `WKWebsiteDataStore` 从磁盘加载 cookie 是异步的。App 启动瞬间调 `getAllCookies`
      返回**空集**，稍后再读则完整（实测第 2 次尝试就绪）。

      **不处理的后果**：误判已登录用户为未登录，把人踢去重新登录；且只在冷启动偶发，极难排查。
      **解法**：`BangumiWebEngine.bangumiCookiesAtLaunch()` —— 最多 8 次、每次间隔 150ms 重试至非空。
      → **Phase 1 的启动态判定必须用重试版本，不能用瞬时读。**

      #### 待补（非阻塞）
      - `CHOBITS_UID` 冷启动后取不到（它来自页面 JS，冷启动时无页面）。
        Phase 1 应把 uid 持久化（Keychain/UserDefaults），而非每次重新提取。
      - ITP 长期清理行为未验证（需跨天/跨周观察，且模拟器与真机可能不同）。

      ⛔ **已撤回的错误结论（2026-07-20）**：曾记录"登录成功、会话跨重启持久成立"，**该结论作废**。
      成因是登录判据写错：
      ```swift
      static let criticalCookies = ["chii_auth", "chii_sec_id"]
      let hasAuth = cookies.contains { criticalCookies.contains($0.name) }   // ← 任意命中即算登录
      ```
      `chii_sec_id` **匿名访客访问 bgm.tv 也会被种**，而崩溃诊断期间 App 自动加载过
      `bgm.tv/` 与 `bgm.tv/login`，于是种上了匿名 cookie → 判据命中 → 误报"已登录"。
      实际全程无人登录过。

      **修正**：登录判据改为 `chii_auth` 存在且值非空（`S1CredentialsView.isLoggedIn`）；
      日志同时打印全部 cookie 名字，避免只报数量而无法区分匿名会话与真实登录。

      **教训**：验证性断言必须能区分"目标状态"与"看起来像目标状态"。
      cookie 数量、任意关键名命中都不是登录的充分条件。

#### ⚠️ WKWebView 触摸崩溃（**已规避，根因未查明**）

**症状**：`NSInvalidArgumentException: -[__NSArrayM insertObject:atIndex:]: object cannot be nil`
**触发**：触摸 WebView（点击输入框等）
**符号化堆栈**（模拟器，真机无设备符号读不出来）：

```
-[__NSArrayM insertObject:atIndex:]
← -[UIGestureRecognizer _delayTouchesForEvent:inPhase:]
← -[UIGestureRecognizer _delayTouchesForEventIfNeeded:]
← -[UIGestureEnvironment _updateForEvent:window:]
← -[UIWindow sendEvent:]
```

**规避方案**（有效，已应用）：
```swift
webView.scrollView.delaysContentTouches = false
webView.scrollView.canCancelContentTouches = true
```
关掉滚动视图的"延迟触摸"簿记，直接绕开崩溃路径。**这是对症规避，不是根因修复** ——
为什么手势识别器的延迟触摸数组里会出现 nil，仍未查明。

**⛔ 排查过程中提出并被逐一证伪的九个假设**（全部错误，勿重复）：
双重托管 / LogView 的 ScrollViewReader / 缺 UIViewController 容器 / 受限高度尺寸协商 /
cookie store 访问路径 / WebView 与 List 同屏 / delegate 内改 @Observable 状态 /
iOS 27 与 Xcode 26.3 不匹配 / WebView 在宿主间搬迁。

**方法论教训**：
1. 该崩溃堆栈在真机上**无符号**（未装设备符号），纯地址无法定位，靠推理连错九次。
   **换到模拟器一次就拿到符号化堆栈，立刻看清方向。**
   → 遇到系统框架内部崩溃，优先在模拟器复现取符号，不要在真机上硬猜。
2. 多次未控住单一变量（手写对照组时顺手简化无关代码、同时改两处），导致结论无效。
   → 对照组必须由真实视图加开关生成。
3. 反复在"看起来修好了"时过早宣布成功（检查窗口太短、条件不等价）。

以下 A/B/C 三节是排查过程中的**中间记录，结论均已被证伪**，仅保留作为"已排除路径"参考：

#### ~~S1 踩坑：WKWebView 宿主形态（两个独立崩溃）~~（已证伪，见上）

同一个异常签名，实为**两处不同的崩溃**，都表现为：

```
NSInvalidArgumentException: -[__NSArrayM insertObject:atIndex:]: object cannot be nil
```

堆栈全在 UIKit 的 `UpdateCycle` 内，**无任何应用代码帧** —— 靠读堆栈无法定位，只能二分。

**崩溃 A —— 密码框 AutoFill（已解决）**

裸 `UIViewRepresentable` 直接返回 `WKWebView`，加载带密码框的页面即崩。三 URL 二分：

| URL | 结果 |
|---|---|
| `example.com` | 存活 |
| `bgm.tv/`（有 JS，无密码框） | 存活 |
| `bgm.tv/login`（**有密码框**） | **崩溃** |

根因推断：密码 AutoFill 初始化需要完整响应链 / input assistant，裸 UIView 宿主下拿到 nil。
解法：改用 `UIViewControllerRepresentable` + 真实 `UIViewController` 容器。改完三个页面全部存活。

**崩溃 B —— cookie store 访问路径（已定位并绕过）**

改用 VC 容器后暴露的**另一处**崩溃：启动即崩，与页面加载无关。完整二分矩阵（真机 iOS 26.3.1）：

| 场景 | 结果 |
|---|---|
| cookie List 单独（6 行数据） | 存活 |
| WebView 单独（全屏） | 存活 |
| WebView 单独（限高 320 + 边框） | 存活 |
| S1 完整布局但**只摘掉 WebView** | 存活 |
| **空白 WebView 在视图树里 + 读 cookie** | **崩溃** |
| 同上，但 cookie 改走 `WKWebsiteDataStore.default()` | 存活 |

**根因**：WKWebView 挂在视图树里时，经 **`webView.configuration.websiteDataStore.httpCookieStore`**
调 `getAllCookies` 会崩。**与布局、List、页面内容全都无关** —— 空白 WebView 也崩。

**绕法**：改走全局 `WKWebsiteDataStore.default().httpCookieStore`。两者指向同一份存储，
但对象访问路径不同，走全局单例不崩。已应用在 `BangumiWebEngine.bangumiCookies()`。

→ **Phase 1 全程禁止用 `webView.configuration.websiteDataStore` 读 cookie，一律走 `.default()`。**

**崩溃 C —— WebView 与 cookie 列表同屏（已绕过，未深挖根因）**

崩溃 B 绕过后仍崩。补充二分：WebView + 读 cookie**但不渲染** → 存活；
WebView + cookie **渲染进 List** → 崩。即触发条件是**两者同屏共存**。

未继续深挖根因（判断为 iOS 26.3.1 系统 bug，投入产出比低）。
**绕法**：S1 改为**整屏条件切换** —— WebView 屏与凭证列表屏互斥，永不共存。
⚠️ 不能用 `sheet` / `fullScreenCover`：被覆盖的那一屏仍留在视图树里，等于仍然共存。
改完完整四标签 UI 启动稳定（崩溃数 0）。

→ **Phase 1 约束：`BangumiWebView` 所在屏不得同时渲染由 cookie 数据驱动的 List。**

**方法论教训**（这轮踩了三次）：
1. 三次假设（双重托管 / ScrollViewReader / 尺寸协商）全部证伪 —— 该异常堆栈**无应用代码帧**，
   纯靠推理必错，只能二分。
2. 手写"对照组"时顺手简化了无关代码（漏掉 `.foregroundStyle` 与排序），导致一次结论无效。
   **对照组必须由真实视图加开关生成，不要重写。**
3. 模拟器不能替代真机验证此类问题：模拟器无 cookie 数据，条件根本不等价。

诊断脚手架保留在 `SpikeApp.swift` 的 `DiagnosticMode` 枚举（`.off` 为正常模式），
以及 `S1CredentialsView(showWebView:)` 开关。
- [x] **S2 WebView 内同源发帖**（★最高风险 R1）—— **通过**（2026-07-20，iOS 26.3.1 模拟器）

      ```
      [S2] JS 桥发帖：iOS spike 测试消息，请忽略
      [S2] HTTP 200 ok=true body={"status":"ok"}
      ```

      **消息真实出现在 Dollars 聊天室**（人工确认）。→ **R1 风险解除，WebView 同源发帖方案可行。**

      生效配置：
      - WebView 停在 `https://bgm.tv/dollars`（同源前提）
      - `fetch('https://bgm.tv/dollars?ajax=1')`，`credentials: 'include'`
      - 头：`Content-Type: application/x-www-form-urlencoded; charset=UTF-8` + `X-Requested-With: XMLHttpRequest`
      - body：`message=<urlencoded>`（**无需 formhash**，与蓝图 §4.4 一致）

      #### ⚠️ 实测坑：`evaluateJavaScript` 执行 async IIFE 会立即返回"不支持的类型"错误

      JS 用 async IIFE 时返回的是 **Promise**，WebKit 无法序列化回原生，
      于是 `evaluateJavaScript` 的 completion **立刻**带一个错误回调 ——
      **那不是发帖失败**，真正结果几百毫秒后才由 JS 桥的 `postResult` 消息送回。

      早期实现在该错误分支里 `resume(ok: false)`，导致**界面报失败而实际发帖成功**
      （日志 `{"status":"ok"}`，聊天室也确实收到消息）—— 典型的假阴性。

      **解法**：`evaluateJavaScript` 的错误只记录不结束等待；结果**唯一来源是 JS 桥消息**；
      另加 20 秒兜底超时防永久挂起。
      → **Phase 1 的发帖闭环必须以 JS 桥回调为准，不能听 `evaluateJavaScript` 的返回。**

      #### [x] 原生 URLSession 对照组 —— **确认失败，符合预期**

      ```
      [S2-ctrl] HTTP 200 JSON=false body=<!DOCTYPE html>
      ```
      原生栈携带从 WKWebView 拷贝的完整 cookie（含 `chii_auth`）发同一请求，
      Bangumi 返回 **HTTP 200 + 整页 HTML**，消息未发出 —— **静默忽略**。
      → **在 iOS 上坐实了 WebView 同源发帖的必要性**，不再是从 Android 继承的假设。

      #### [x] `pending_message` + tempId 端到端闭环 —— **成立，0.55 秒回传**

      ```
      [S3→] {"type":"identify","uid":"744160"}
      [S3→] {"type":"pending_message","tempId":"961BDCE4-…","content":"…"}
      [S2] HTTP 200 ok=true body={"status":"ok"}
      [S2] ★ tempId 回传命中！帧=new_messages 耗时=0.55s
      ```

      **实测 `new_messages` 帧形状**（⚠️ 数组挂在 **`payload`** 键下，不是裸数组也不是 `messages`）：
      ```json
      { "type": "new_messages", "payload": [ {
          "id": 8439033, "db_id": 8439033, "uid": 744160,
          "bangumi_id": "1784536216744160",   // = timestamp + uid 拼接
          "timestamp": "1784536216",
          "nickname": "Aronnax",
          "avatar": "000/74/41/744160_GBZSk.jpg?r=…&hd=1",   // 相对路径
          "message": "…",                     // ⚠️ 正文字段名
          "color": "#d24b4b", "is_html": false, "type": "text",
          "reply_to_id": null, "is_deleted": false,
          "edited_at": null, "original_content": null,
          "reactions": [], "reply_details": null,
          "tempId": "961BDCE4-…"              // ★ 后端回填，挂在消息级
      } ] }
      ```
      → tempId 挂在**消息对象内**（非帧级），乐观气泡按此替换。
      → 主路径成立，`POST /messages/confirm` 只需作为兜底（`VERIFICATION.md` F1 得证）。

      #### ⚠️ 实测坑：消息正文字段是 `message` 不是 `content`（REST 与 WS 一致）

      早期 `MessageDTO` 写成 `content: String?` —— **可选类型让解码"成功"而正文恒为 nil**，
      界面显示空字符串，20 条全中而未被察觉，还据此报告过"S3 REST 解码成功"。

      → **教训：必填字段不要一律写成可选，否则字段名不匹配会被 Codable 静默吞掉。**
      → Phase 1 的 DTO 必填字段应用非可选类型，或在解码后加非空校验（本 spike 已加正文非空断言）。

      #### ⚠️ 实测坑：`CHOBITS_UID` 只在首页有，`/dollars` 页没有

      多路探测诊断输出：
      ```
      首页 bgm.tv/  → CHOBITS_UID 命中来源：global，uid=744160
      /dollars      → none|url=/dollars|hasGlobal=false|scripts=1
      ```
      `/dollars` 是极简壳页面（**整页只有 1 个 script 标签**），全局变量确实不存在。
      **蓝图 §4.4 把 `/dollars` 写成提取 uid 的兜底路径，与实测相反 —— 应改为首页。**

      #### ⚠️ 实测坑：WS 接收循环不能绑定在标签页生命周期上

      `S3NetworkView` 里的 `.onDisappear { socketTask?.cancel() }` 会在**切换标签页**时触发，
      导致接收循环被取消。症状极具迷惑性：**发送正常、心跳照发、连接看似活着，但再也收不到任何帧**
      （实测整场只收到 1 帧 `online_count_update`，正常应为 ~0.7 帧/秒；4 个 ping 零 pong）。
      → Phase 1 的 WS 生命周期必须挂在 App/Scene 级，不能绑到任何单个视图。

      #### ⚠️ 实测坑：`identify` 必须带 uid，否则 tempId 匹配不上

      后端按 **uid + 内容哈希**登记 pending。冷启动时 `CHOBITS_UID` 为空（来自页面 JS），
      此时连 WS 只能发 `{"type":"identify"}`，pending 无法匹配，闭环必然静默失败。
      → 拿到 uid 后必须补发带 uid 的 identify（`SpikeSocket.reidentify`）。
- [x] **S3 WS + REST 读路径** —— **真机通过**（2026-07-20）
      - WS：`identify` → 连接成功，`ping`/`pong` 往返正常，`online_count_update` 持续推送（在线 22–24 人）
      - REST：`GET /messages?limit=20` 解码成功，**确认是裸数组非信封**（M1 成立）
      - ⚠️ **当时同时报告的"解码成功"是空心的** —— DTO 把正文字段写成 `content`（实为 `message`），
        可选类型静默变 nil，20 条正文全为空而未察觉。详见 S2 小节的字段名踩坑。
        FlexInt64 的形态统计不受影响（那些字段名是对的）。
      - FlexInt64 实测形态（20 条样本，**各字段形态稳定，未出现混用**）：
        | 字段 | 形态 |
        |---|---|
        | `id` / `db_id` / `uid` | number (20/20) |
        | `bangumi_id` / `timestamp` | string (20/20) |
        | `reply_to_id` | string (7/7 有回复的) |
        | `edited_at` | 全 null |
      - `db_id == id` 20/20，证实 M2「同值但分页语义不同」的论断
- [x] 产出 `SPIKE.md`（iOS 版结论，记录与 Android 的行为差异）—— 2026-07-20 完成
      同时更正了 `IOS_APP_SPEC.md`（§4.2 字段名警告、§4.3 payload 形状、§4.4 uid 提取路径）
      与 `VERIFICATION.md`（新增第 6 节：iOS 侧验证结果与更正）

已在 Linux 上预先完成的部分（见 `VERIFICATION.md`）：
- [x] 后端 REST 端点集合与响应形状实测核验
- [x] WS 协议帧实测（45 秒观测，4 类帧）
- [x] FlexInt64 必要性确认（`timestamp`/`reply_to_id` 实为字符串）
- [x] 发现 `pending_message` 机制，发送流程主路径已改写

## Phase 1 — 聊天核心（MVP）

**完成标准**：能装到手机上，看到实时消息，能发出消息。

**UI 基调**：对齐 iMessage（蓝图 §2.3，2026-07-20 确定）。取舍时优先 iMessage 做法。

- [x] 正式工程骨架（`IOS_APP_SPEC.md` §3 目录结构）—— `ReDollars/`，xcodegen，Swift 6 complete concurrency
- [x] SwiftLint 接入 —— `.swiftlint.yml` + preBuildScript（未装时降级为 warning，不阻断构建）
- [x] DTO 层 + `FlexInt64` —— **必填字段用非可选类型**，schema 不匹配立刻抛错
- [x] `RestClient`（actor）：messages 分页 / context / auth。confirm 待发送闭环时补
- [x] `DollarsSocket`（actor + AsyncStream）：identify、心跳、重连、帧解码
- [x] 测试：22 个单元测试全过（FlexInt64 形态、DTO 解码、WS 帧、消息分组）
- [x] iMessage 式排版：`MessageGrouping`（分组 + 时间分隔条）+ `MessageBubble`（气泡尾巴）
- [x] 真机验证：构建、安装、运行于 iOS 27，零崩溃
- [x] 消息列表可见（截图核验，非口头断言）

#### ⚠️ Phase 1 实测坑（首屏白屏 + 头像不显示）

**坑 A：`edited_at` 是 ISO 日期字符串，一条坏数据毁掉整批**

`VERIFICATION.md` 当时的样本里 `edited_at` 恰好全为 null，据此误建模成 `FlexInt64?`。
真实值是 `"2026-07-20T08:11:24.214Z"` —— `Int64(...)` 解析失败即抛错，
**40 条里只要有 1 条被编辑过，首屏就整个空白**。

更深的问题：必填字段用非可选类型（防静默 nil）带来了「全有或全无」的脆弱性。
**解法是两者兼得**：`LenientArray<Element>` —— **单条严格、整批容错**，
坏条目跳过并记录（不静默吞掉），不连累其余。REST 与 WS 两侧都已启用。

**坑 B：视图重算把头像请求饿死（NSURLError -999）**

`ChatScreen.items` 原本是计算属性，每次视图更新都重跑 `MessageGrouping.build`。
而在线人数每秒变一次（自己加的 debounce）会触发视图更新 →
`AsyncImage` 被反复重建 → 正在进行的图片请求被**取消** → 头像永远是灰圈。

**解法**：① 分组结果缓存在 `ChatStore.displayItems`，只在 messages 变化时重算；
② 头像改用 `AvatarView` + 进程级 `AvatarCache` actor，加载生命周期与视图解耦。

→ **Phase 1 约束：列表项的派生数据不要放在 View 的计算属性里；
图片加载不要用 `AsyncImage`（其请求绑定视图实例）。**
- [x] `BangumiSession` 登录态：cookie 判定（`chii_auth` 非空）、uid 提取与持久化、三点菜单授权入口
      **端到端验证通过**（2026-07-20，截图核验）：登录成功 → 指示灯转绿 →
      自己的消息右对齐并渲染为 tint 气泡 → `currentUID` 生效

      #### ⚠️ 实测坑：气泡尾巴不能与主体并进同一条 Path

      手写 `BubbleShape` 时把尾巴作为第二个 subpath 加进圆角矩形的同一条 `Path`，
      两个 subpath **缠绕方向相反**，非零填充规则下重叠区互相抵消，
      在气泡角上挖出一个白色三角缺口。
      **解法**：拆成两个独立 Shape（`RoundedRectangle` + `BubbleTail`）各自填充同一种样式，
      重叠处只是画两遍，不产生抵消。
- [x] `MessageRepository`（actor）：WS 流 + REST 分页 + 补洞合并的单一事实源
- [x] SwiftData 消息缓存 + 冷启动加载 —— **存原始 JSON 而非逐字段建模**：
      后端字段随时可能增减（`edited_at` 已吃过亏），逐字段会把每次协议漂移
      变成一次 SwiftData 迁移；存 payload 则解码集中在 `MessageDTO` 一处
- [x] 消息列表 UI（头像/昵称/时间/颜色）—— iMessage 式排版，对照真机截图校准
- [x] `BangumiWebView` + 发帖 JS 桥
- [-] rymk-auth JWT 登录流 + Keychain 存储 —— **移至 Phase 2 前置**（Phase 1 不需要：
      读走匿名、发帖走 cookie 同源）
- [x] 发送闭环：乐观气泡 → `pending_message` → 发帖 → tempId 回填
      - [x] 兜底：10s 窗口过期走 `POST /messages/confirm`
            ⚠️ 服务端**只回溯 20 秒**（`messagesApi.ts` 的 `cutoff = now - 20`），
            且按 uid + 空白折叠后的正文精确匹配 —— 兜底必须在窗口一到就发起
      - [x] 失败气泡的重试 / 删除入口
- [x] **历史消息分页**（上滑加载更多）—— 顶部哨兵进入可视区即用 `before_id` 翻页
- [x] 断线重连后的 gap recovery —— `__reconnected` 事件触发 `since_db_id` 补洞
- [x] 测试：**55 个，8 个套件**
      - DTO 解码 fixture（含缺必填字段应抛错、ISO 日期 `edited_at`、整批容错）
      - REST 用 `StubURLProtocol` 打桩：裸数组、坏数据跳过、`auth/me` 看 `status`
        而非 HTTP 码、confirm 命中/未命中、**分页游标 `before_id` vs `since_db_id` 不混用**
      - Repository 合并语义：去重、同 id 后到者覆盖、翻页游标取最旧、到顶后不再请求、
        **补洞游标取 `dbId` 而非 `id`**
      - MessageStore：upsert 不产生重复行、`maxDbID` 取 dbId、payload 完整还原、limit 生效

## Phase 2 — 富媒体渲染

### 前置：rymk-auth JWT 授权（2026-07-20 调研完成，未实现）

本项目有**两套独立认证**，Phase 1 只做了第一套：

| | 用途 | 状态 |
|---|---|---|
| Bangumi 会话（cookie） | WebView 同源发帖 | ✅ Phase 1 已做 |
| **rymk-auth JWT** | 后端鉴权接口 + `up.ry.mk` 上传 | ❌ 未做 |

安卓版登录后弹出的「授权一个 Bangumi app」界面即此流程的中间环节。

**流程**（读自 `refs/android` 的 `Config.kt` 与 `ChatViewModel.kt`）：

1. WebView 打开
   `https://auth.ry.mk/api/auth/bangumi/start?mode=popup&client=re-dollars&origin=https://bgm.tv&state=<nonce>`
2. auth.ry.mk 重定向至 **Bangumi OAuth 授权页**（用户看到的授权界面）
3. 用户授权后，callback 页通过 **`window.opener.postMessage`** 回传签名 JWT
4. WebView 需注入 **`window.opener` shim** 接住（真 WebView 无 opener）
5. 拿到 JWT 后**必须把 WebView 导航回 bgm.tv**，否则同源发帖失效

**该 JWT 的用途**：reactions、编辑/删除消息、已读状态、push register、图片上传。
它同时被后端和 `up.ry.mk` 接受，而旧的不透明 `dollars_auth` token 上传服务器不认。

⚠️ **在途保护（安卓源码注释指出的坑）**：OAuth 重定向链会经过仍暴露
`CHOBITS_UID` 的 bgm.tv 页面（`/oauth/authorize`），**会二次触发登录检测** →
重新 mint nonce → 回来的 JWT 因 state 不匹配被拒。必须判断「同一 uid 已有请求在途则忽略」。

- [ ] `Auth/RymkAuth.swift`：start URL 构造、nonce 校验、JWT 存 Keychain
- [ ] `WebBridge` 注入 `window.opener` shim 接 postMessage
- [ ] 流程结束后导航回 bgm.tv
- [ ] 在途保护（同 uid 重复触发时忽略）



- [ ] BBCode 解析层（纯函数 + golden test）
- [ ] 行内渲染：样式、链接、`[user]` 提及、smilies
- [ ] 块级渲染：`[img]`、`[video]`、`[audio]`、`[code]`、`[quote]`
- [ ] `[mask]` 剧透条
- [ ] BMO emoji（移植 BmoCodec + manifest 加载，注意浏览器 UA）
- [ ] 图片 lightbox + 手势
- [ ] 媒体画廊 sheet
- [ ] 上传：相册/拍照/文件（优先走后端 `/upload*`，见材料 B2）
- [ ] 渲染缓存与滚动性能（NSCache + LazyVStack）

## Phase 3 — 社交功能

**完成标准**：功能追平 Android 版（推送除外）。到此即"完成"。

- [ ] 回复（quote）
- [ ] 编辑 / 删除自己的消息
- [ ] Reactions：picker + chips + WS 增量（`reaction_add`/`reaction_remove`）
- [ ] 应用内通知列表 + 已读 / 全部已读
- [ ] 通知跳转到原消息（用 `GET /messages/context/{id}`）
- [ ] 全文搜索 sheet
- [ ] @提及自动补全
- [ ] 用户资料卡（含聊天统计）
- [ ] 按用户屏蔽 + 管理界面
- [ ] 收藏表情
- [ ] typing indicator + presence 订阅（在线人数需 1s 节流）
- [ ] 账户面板（Bangumi 登录态 + JWT 状态）

## Phase 4 — 打磨（无固定终点，按需迭代）

- [ ] Instruments 过滚动帧率与内存
- [ ] 语音消息录制上传
- [ ] 深浅色打磨、Dynamic Type
- [ ] iOS 26 条件增强：Liquid Glass、WebKit-for-SwiftUI 试点
- [ ] （可选，最低优先级）VoiceOver、英文本地化

### 推送通知（待定，前置条件：拿到开发者团队席位）

**不要提前动手** —— 依赖 App 已经日常可用，排在 Phase 3 之后。方案倾向直连 APNs（iOS 侧零第三方依赖）。

- [ ] 前置：确定走 FCM 还是直连 APNs（`IOS_APP_SPEC.md` §2.1）
- [ ] 后端：`sendPushToUser` 的 `SELECT token` 改为 `SELECT token, platform`
      —— **现存缺陷**，platform 入了库但发送时没读，当前无法区分安卓/iOS token
- [ ] 后端：按 platform 分支投递（apns 块 或 直连 APNs 路径）
- [ ] 后端：**指向 APNs 沙盒环境** —— Xcode 直装的 build 是 development entitlement，
      其 device token 只在 `api.sandbox.push.apple.com` 有效；发到生产环境会静默失败
- [ ] iOS：Push Notifications capability + `UNUserNotificationCenter` 权限申请
- [ ] iOS：device token（Data → 十六进制）→ `POST /push/register` 带 `platform:"ios"`
- [ ] iOS：点击通知深链跳转（用 `GET /messages/context/{id}`）
- [ ] iOS：前台已在看聊天时抑制重复通知

---

## 已放弃 / 不做

- [-] **App Store 上架 / TestFlight** —— 改为 Xcode 直装自用设备
- [-] 隐私清单、隐私标签、审核合规、ASO 元数据与截图
- [-] MetricKit 线上遥测（自用无意义）
- [-] WS `ack` 帧（后端是空实现，无人读取）

## 待决定

- [ ] **开发者团队席位** —— 向 rd 后端作者申请加入其 Apple 开发者团队
      （App Store Connect → Users and Access 邀请，**不要共享账号密码**）。
      拿到后一次解决两件事：签名从 7 天变 1 年、推送成为可能。否则需自购 $99/年。
- [ ] **推送通知做不做** —— 取决于上一条。改动清单见 Phase 4 末尾
- [ ] 上传走后端 `/upload*` 还是直连 `up.ry.mk`（待 B2 材料）
- [x] ~~官方 OAuth 发帖路径是否可行（材料 C1）~~ —— **结论：对 Dollars 不可行，WebView 发帖路径保留**

      依据：官方客户端 `refs/bangumi-ios`（github.com/bangumi/Bangumi-iOS，2026-07-20 clone）实测阅读：
      - 官方 App **不用 WebView 登录**，走 OAuth（callback `chii://oauth/callback`），
        API 鉴权用 `Authorization: Bearer <accessToken>`
      - 写操作（发话题/评论/日志等）用 **API + `turnstileToken`**，token 由唯一的
        `App/Components/TurnstileView.swift` 渲染 Cloudflare Turnstile 组件后经 JS 桥取回
      - **但全仓库 298 个 Swift 文件 + `openapi.yaml` 中没有任何 `dollars` 字样** ——
        Dollars 聊天不在官方 API 覆盖范围内，拿不到等价发帖接口
      → R1（WebView 同源发帖）风险**不能**通过官方路径消除，S2 仍是必须验证的最高风险项。
      → 但 Turnstile 的 JS 桥写法可作为我们 `iosPost` 桥的参考实现。
